import Darwin
import Foundation
import Security
import LocalAuthentication

/// Coordinates non-interactive reads and ACL-refreshing writes for macOS's
/// legacy file-based login keychain (`login.keychain-db`).
///
/// On macOS, `LAContext.interactionNotAllowed` applies to the Data Protection
/// Keychain and does not suppress legacy `securityd` ACL dialogs when an
/// executable's code signature changes. Resolving
/// `SecKeychain{Get,Set}UserInteractionAllowed` dynamically suppresses those
/// prompts in headless/non-interactive contexts without deprecation warnings.
enum LegacyKeychainAccess {
    struct Operations: Sendable {
        let add: @Sendable ([String: Any]) -> OSStatus
        let delete: @Sendable ([String: Any]) -> OSStatus
        let update: @Sendable ([String: Any], [String: Any]) -> OSStatus

        static let live = Operations(
            add: { SecItemAdd($0 as CFDictionary, nil) },
            delete: { SecItemDelete($0 as CFDictionary) },
            update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) }
        )
    }

    private typealias GetAllowedFn = @convention(c) (UnsafeMutablePointer<UInt8>) -> OSStatus
    private typealias SetAllowedFn = @convention(c) (UInt8) -> OSStatus

    private static let lock = NSLock()
    private static var processInteractionPermanentlyDisabled = false

    private static let securityFrameworkHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/Security.framework/Security",
        RTLD_LAZY | RTLD_LOCAL
    )

    private static let getUserInteractionAllowed: GetAllowedFn? = {
        guard let handle = securityFrameworkHandle,
              let sym = dlsym(handle, "SecKeychainGetUserInteractionAllowed") else { return nil }
        return unsafeBitCast(sym, to: GetAllowedFn.self)
    }()

    private static let setUserInteractionAllowed: SetAllowedFn? = {
        guard let handle = securityFrameworkHandle,
              let sym = dlsym(handle, "SecKeychainSetUserInteractionAllowed") else { return nil }
        return unsafeBitCast(sym, to: SetAllowedFn.self)
    }()

    /// Reads the live macOS legacy `SecKeychain` interaction flag for diagnostics and tests.
    static func currentUserInteractionAllowed() -> Bool? {
        var value: UInt8 = 1
        guard let getter = getUserInteractionAllowed, getter(&value) == errSecSuccess else { return nil }
        return value != 0
    }

    /// Permanently disables legacy file-based keychain prompts for headless
    /// background processes such as `--mount-agent`.
    static func disableUserInteractionForProcess() {
        lock.lock()
        defer { lock.unlock() }
        processInteractionPermanentlyDisabled = true
        _ = setUserInteractionAllowed?(0)
    }

    /// Executes a non-interactive legacy keychain call with `SecKeychain` user
    /// interaction temporarily suppressed and restored on exit.
    static func withUserInteractionSuppressed<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        if processInteractionPermanentlyDisabled {
            _ = setUserInteractionAllowed?(0)
            return try body()
        }
        var previous: UInt8 = 1
        let hadPrevious = (getUserInteractionAllowed?(&previous) == errSecSuccess)
        _ = setUserInteractionAllowed?(0)
        defer {
            _ = setUserInteractionAllowed?(hadPrevious ? previous : 1)
        }
        return try body()
    }

    /// Adds a generic password item; if an item already exists (`errSecDuplicateItem`),
    /// removes and re-adds it so macOS binds the legacy `login.keychain-db` ACL to
    /// the currently running binary instead of preserving a stale build's ACL.
    static func saveReplacingExisting(
        query: [String: Any],
        attributes: [String: Any],
        operations: Operations = .live
    ) -> OSStatus {
        var item = query
        item.merge(attributes) { _, new in new }
        let addStatus = operations.add(item)
        guard addStatus == errSecDuplicateItem else { return addStatus }

        var deleteQuery = query
        let context = LAContext()
        context.interactionNotAllowed = true
        deleteQuery[kSecUseAuthenticationContext as String] = context
        let deleteStatus = withUserInteractionSuppressed {
            operations.delete(deleteQuery)
        }
        if deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound {
            let readdStatus = operations.add(item)
            if readdStatus == errSecSuccess { return errSecSuccess }
            if readdStatus != errSecDuplicateItem { return readdStatus }
        }
        return operations.update(query, attributes)
    }
}

/// Credentials are transient. Only an explicit user choice writes them to the login keychain.
enum APFSVolumeEncryption {
    struct Credentials: Sendable {
        let passphrase: String
        let saveToKeychain: Bool
    }

    /// Thread-safe, process-local storage. Operation caches live until their operation is released.
    final class PassphraseCache: @unchecked Sendable {
        private struct Entry {
            let value: String
            let expiresAt: TimeInterval
        }
        private let lock = NSLock()
        private let lifetime: TimeInterval
        private var entries: [String: Entry] = [:]

        init(lifetime: TimeInterval) { self.lifetime = lifetime }

        func values() -> [String: String] {
            lock.lock(); defer { lock.unlock() }
            let now = ProcessInfo.processInfo.systemUptime
            entries = entries.filter { $0.value.expiresAt > now }
            return entries.mapValues(\.value)
        }

        func value(for uuid: String) -> String? { values()[uuid.uppercased()] }

        func remember(_ value: String, for uuid: String) {
            lock.lock(); defer { lock.unlock() }
            let now = ProcessInfo.processInfo.systemUptime
            entries = entries.filter { $0.value.expiresAt > now }
            entries[uuid.uppercased()] = Entry(value: value, expiresAt: now + lifetime)
        }

        func remove(_ uuid: String) {
            lock.lock(); defer { lock.unlock() }
            entries.removeValue(forKey: uuid.uppercased())
        }
    }

    private static let recentPassphrases = PassphraseCache(lifetime: 30 * 60)

    static func makeOperationCache() -> PassphraseCache {
        let cache = PassphraseCache(lifetime: .infinity)
        for (uuid, value) in recentPassphrases.values() { cache.remember(value, for: uuid) }
        return cache
    }

    /// Only call after diskutil has verified the password for this exact volume.
    static func rememberVerifiedPassphrase(_ value: String, for uuid: String) {
        recentPassphrases.remember(value, for: uuid)
        DataTransferSession.current?.volumePassphrases.remember(value, for: uuid)
    }

    static func reusablePassphrase(for uuid: String) throws -> String? {
        let value = DataTransferSession.current?.volumePassphrases.value(for: uuid)
            ?? recentPassphrases.value(for: uuid)
        if let value {
            rememberVerifiedPassphrase(value, for: uuid)
            return value
        }
        if let value = try savedPassphrase(for: uuid) {
            rememberVerifiedPassphrase(value, for: uuid)
            return value
        }
        return nil
    }

    static func forgetTransientPassphrase(for uuid: String) {
        recentPassphrases.remove(uuid)
        DataTransferSession.current?.volumePassphrases.remove(uuid)
    }

    enum Failure: LocalizedError {
        case invalidPassphrase, commandFailed, encryptionNotVerified, keychain(OSStatus)
        case waitingForUnlock(String)

        var errorDescription: String? {
            switch self {
            case .invalidPassphrase:
                return "密码不能为空，且不能包含换行或空字符，长度不能超过 1024 字节。".localized
            case .commandFailed:
                return "加密卷操作失败，请检查密码和磁盘访问权限后重试。".localized
            case .encryptionNotVerified:
                return "无法确认新数据卷已加密，已停止复制，原数据仍保留。".localized
            case .keychain:
                return "密码未能保存到本机钥匙串，已停止操作。请重试或取消保存密码。".localized
            case .waitingForUnlock:
                return "等待解锁：请解锁数据卷后重试。".localized
            }
        }
    }

    static func validate(_ passphrase: String) throws {
        guard !passphrase.isEmpty, passphrase.utf8.count <= 1024,
              !passphrase.contains("\n"), !passphrase.contains("\r"), !passphrase.contains("\0") else {
            throw Failure.invalidPassphrase
        }
    }

    private static func query(_ uuid: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.appports.encrypted-apfs-volume",
         kSecAttrAccount as String: uuid.uppercased(),
         kSecAttrSynchronizable as String: false]
    }

    static func savedPassphrase(for uuid: String) throws -> String? {
        var request = query(uuid)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        // Background remounting must never display keychain authentication dialogs.
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = LegacyKeychainAccess.withUserInteractionSuppressed {
            SecItemCopyMatching(request as CFDictionary, &result)
        }
        if status == errSecItemNotFound || status == errSecInteractionNotAllowed
            || status == errSecAuthFailed || status == errSecUserCanceled { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw Failure.keychain(status) }
        return value
    }

    static func removeSavedPassphrase(for uuid: String) {
        forgetTransientPassphrase(for: uuid)
        var request = query(uuid)
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        _ = LegacyKeychainAccess.withUserInteractionSuppressed {
            SecItemDelete(request as CFDictionary)
        }
    }

    static func save(_ credentials: Credentials, for uuid: String,
                     operations: LegacyKeychainAccess.Operations = .live) throws {
        try validate(credentials.passphrase)
        rememberVerifiedPassphrase(credentials.passphrase, for: uuid)
        guard credentials.saveToKeychain else { return }
        let request = query(uuid)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(credentials.passphrase.utf8),
            kSecAttrLabel as String: "AppPorts 加密数据卷".localized,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = LegacyKeychainAccess.saveReplacingExisting(
            query: request,
            attributes: attributes,
            operations: operations
        )
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    /// Unlocks/verifies all online encrypted APFS volumes matching the supplied passphrase
    /// and refreshes each matching volume's Keychain item ACL. Volumes using a different
    /// passphrase are skipped unless none of the requested volumes matched.
    static func unlockMatchingVolumes(
        volumeUUIDs: [String],
        credentials: Credentials,
        fetchInfo: (String) async throws -> DiskUtility.VolumeInfo?,
        unlock: (String, String) async throws -> Void,
        verify: (String, String) async throws -> Void,
        save: (Credentials, String) throws -> Void = { try APFSVolumeEncryption.save($0, for: $1) }
    ) async throws -> [String] {
        try validate(credentials.passphrase)
        var seen: Set<String> = []
        let uniqueUUIDs = volumeUUIDs.filter { seen.insert($0.uppercased()).inserted }
        var unlocked: [String] = []
        var lastMismatchError: Error?
        var sawOnlineEncrypted = false

        for uuid in uniqueUUIDs {
            guard let info = try await fetchInfo(uuid), info.isEncrypted else { continue }
            sawOnlineEncrypted = true
            do {
                if info.isLocked {
                    try await unlock(uuid, credentials.passphrase)
                } else {
                    try await verify(uuid, credentials.passphrase)
                }
            } catch Failure.commandFailed {
                lastMismatchError = Failure.commandFailed
                continue
            }
            try save(credentials, uuid)
            unlocked.append(uuid)
        }

        if unlocked.isEmpty {
            if let lastMismatchError { throw lastMismatchError }
            if !sawOnlineEncrypted { throw Failure.commandFailed }
            throw Failure.commandFailed
        }
        return unlocked
    }
}
