//
//  BackingMountRedLines.swift
//  AppPorts
//
//  Safety validator for sparsebundle-backed mount migrations.
//

import Foundation

struct BackingMountRedLines: BackingMountRedLineValidating {
    /// Exact paths only. Their business subdirectories stay eligible.
    static let exactHomeLocks = [
        "Library/Containers", "Library/Group Containers", "Library/Application Support",
        "Library/Preferences", "Library/Caches", "Library/Logs"
    ]
    static let systemCorePaths = [
        "/", "/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private",
        "/etc", "/var", "/tmp", "/dev"
    ]

    private let policy: DataPathPolicy
    private let homeDirectory: URL

    init(
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory()),
        partialWeChatMigrationEnabled: Bool = false,
        weChatContainerIdentifier: String = PartialWeChatMigrationPolicy.bundleIdentifier
    ) {
        self.policy = DataPathPolicy(homeDirectory: homeDirectory,
                                     partialWeChatMigrationEnabled: partialWeChatMigrationEnabled,
                                     weChatContainerIdentifier: weChatContainerIdentifier)
        self.homeDirectory = homeDirectory.standardizedFileURL
    }

    func validateMountPoint(_ mountPoint: URL, imageURL: URL?, existingManagedPaths: [String]) throws {
        let decision = policy.evaluate(mountPoint)
        guard decision.canMigrate else {
            throw BackingVolumeError.redLineViolation(decision.reason?.localizedDescription ?? "")
        }
        guard mountPoint.isFileURL, mountPoint.path.hasPrefix("/") else {
            throw BackingVolumeError.redLineViolation("")
        }
        let homeLocks = Set(Self.exactHomeLocks.map { homeDirectory.appendingPathComponent($0).standardizedFileURL.path })
        let imageForms = imageURL.map(Self.pathForms(of:)) ?? []
        for form in Self.pathForms(of: mountPoint) {
            let path = form.path
            if Self.isWithin(path, homeDirectory.path) {
                guard path != homeDirectory.path else { throw BackingVolumeError.redLineViolation("home") }
                guard !homeLocks.contains(path) else { throw BackingVolumeError.redLineViolation("library root") }
            } else {
                guard !Self.isSystemCore(path) else { throw BackingVolumeError.redLineViolation("system root") }
            }
            if containsApplicationBundleComponent(path) {
                throw BackingVolumeError.redLineViolation("app bundle")
            }
            for managed in existingManagedPaths where Self.overlap(path, managed) {
                throw BackingVolumeError.redLineViolation("overlap")
            }
            for imageForm in imageForms where Self.overlap(path, imageForm.path) {
                throw BackingVolumeError.redLineViolation("image overlaps mount point")
            }
        }
        guard let image = imageURL else { return }
        try validateImageLocation(imageURL: image, forms: imageForms, existingManagedPaths: existingManagedPaths)
    }

    private func validateImageLocation(imageURL: URL, forms: [URL], existingManagedPaths: [String]) throws {
        guard imageURL.isFileURL, imageURL.path.hasPrefix("/") else {
            throw BackingVolumeError.redLineViolation("image path")
        }
        let home = homeDirectory.resolvingSymlinksInPath().path
        for form in forms {
            let path = form.path
            if Self.isWithin(path, home) {
                throw BackingVolumeError.redLineViolation("image in home")
            }
            if Self.isSystemCore(path) {
                throw BackingVolumeError.redLineViolation("image on system volume")
            }
            for managed in existingManagedPaths where Self.overlap(path, managed) {
                throw BackingVolumeError.redLineViolation("image overlaps managed path")
            }
        }
    }

    private static func isWithin(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    private static func isSystemCore(_ path: String) -> Bool {
        path == "/" || systemCorePaths.contains { root in
            root != "/" && (path == root || path.hasPrefix(root + "/"))
        }
    }

    /// Lexical and symlink-resolved forms. A link pointing back into a
    /// protected tree is caught through its resolved form.
    private static func pathForms(of url: URL) -> [URL] {
        let lexical = url.standardizedFileURL
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        return lexical.path == resolved.path ? [lexical] : [lexical, resolved]
    }

    private static func overlap(_ lhs: String, _ rhs: String) -> Bool {
        DataPathTopology.overlaps(DataPathTopology.relationship(lhs, rhs))
    }

    /// Sandbox container directories are named after bundle identifiers, which
    /// may legitimately end in `.app`.
    private func containsApplicationBundleComponent(_ path: String) -> Bool {
        for lock in ["Library/Containers", "Library/Group Containers"]
        where Self.isWithin(path, homeDirectory.appendingPathComponent(lock).path) {
            return false
        }
        return path.split(separator: "/", omittingEmptySubsequences: true)
            .contains { $0.lowercased().hasSuffix(".app") }
    }
}
