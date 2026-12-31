//
//  SparseBundleEncryptionService.swift
//  AppPorts
//
//  Keychain-hosted passphrases for AES-256 encrypted standalone sparsebundle images.
//

import Foundation
import LocalAuthentication
import Security

final class SparseBundleEncryptionService: SparseBundlePassphraseProviding, @unchecked Sendable {
    static let shared = SparseBundleEncryptionService()
    static let defaultServiceName = "com.appports.encrypted-sparse-image"

    enum Failure: LocalizedError {
        case keychain(OSStatus)
        case weakGeneratedPassphrase

        var errorDescription: String? {
            switch self {
            case .keychain(let status): return String(format: "无法读写钥匙串中的加密密码（代码 %d）。".localized, Int(status))
            case .weakGeneratedPassphrase: return "无法生成安全的加密密码，请手动输入。".localized
            }
        }
    }

    let serviceName: String
    private let usesKeychain: Bool
    private let keychainOperations: LegacyKeychainAccess.Operations
    private let lock = NSLock()
    private var transient: [String: String] = [:]

    /// `inMemory` keeps unit tests away from the login keychain.
    init(
        serviceName: String = SparseBundleEncryptionService.defaultServiceName,
        inMemory: Bool = false,
        keychainOperations: LegacyKeychainAccess.Operations = .live
    ) {
        self.serviceName = serviceName
        self.usesKeychain = !inMemory
        self.keychainOperations = keychainOperations
    }

    func passphrase(forVolumeUUID uuid: String, interactive: Bool) throws -> String? {
        let account = Self.account(for: uuid)
        lock.lock()
        let cached = transient[account]
        lock.unlock()
        if let cached { return cached }
        guard usesKeychain else { return nil }
        var request = keychainQuery(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        // Background remounting must never display a keychain or unlock dialog.
        var result: CFTypeRef?
        let status: OSStatus
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            request[kSecUseAuthenticationContext as String] = context
            status = LegacyKeychainAccess.withUserInteractionSuppressed {
                SecItemCopyMatching(request as CFDictionary, &result)
            }
        } else {
            status = SecItemCopyMatching(request as CFDictionary, &result)
        }
        if status == errSecItemNotFound || status == errSecInteractionNotAllowed
            || status == errSecAuthFailed || status == errSecUserCanceled { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw Failure.keychain(status) }
        return value
    }

    func savePassphrase(_ passphrase: String, forVolumeUUID uuid: String, saveToKeychain: Bool) throws {
        try APFSVolumeEncryption.validate(passphrase)
        let account = Self.account(for: uuid)
        lock.lock()
        transient[account] = passphrase
        lock.unlock()
        guard saveToKeychain, usesKeychain else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(passphrase.utf8),
            kSecAttrLabel as String: "AppPorts 加密数据镜像".localized,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = LegacyKeychainAccess.saveReplacingExisting(
            query: keychainQuery(account),
            attributes: attributes,
            operations: keychainOperations
        )
        guard status == errSecSuccess else {
            throw Failure.keychain(status)
        }
    }

    func removePassphrase(forVolumeUUID uuid: String) {
        let account = Self.account(for: uuid)
        lock.lock()
        transient[account] = nil
        lock.unlock()
        guard usesKeychain else { return }
        var request = keychainQuery(account)
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        _ = LegacyKeychainAccess.withUserInteractionSuppressed {
            keychainOperations.delete(request)
        }
    }

    static func account(for uuid: String) -> String { uuid.uppercased() }

    /// 24 random bytes as unpadded Base32: 192 bits, typeable, no padding characters.
    static func generatePassphrase(byteCount: Int = 24) throws -> String {
        guard byteCount > 0 else { throw Failure.weakGeneratedPassphrase }
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else { throw Failure.weakGeneratedPassphrase }
        return Data(bytes).rfc4648Base32()
    }

    private func keychainQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: serviceName,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }
}


private extension Data {
    func rfc4648Base32() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var output = ""
        output.reserveCapacity((count * 8 + 4) / 5)
        var buffer: UInt64 = 0
        var bits = 0
        for byte in self {
            buffer = buffer << 8 | UInt64(byte)
            bits += 8
            while bits >= 5 {
                output.append(alphabet[Int((buffer >> UInt64(bits - 5)) & 0x1F)])
                bits -= 5
            }
        }
        if bits > 0 { output.append(alphabet[Int((buffer << UInt64(5 - bits)) & 0x1F)]) }
        return output
    }
}
