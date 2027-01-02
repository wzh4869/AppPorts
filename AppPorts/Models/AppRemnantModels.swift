import Foundation

/// Resolved identity and metadata snapshot for a single `.app` bundle during remnant scanning.
struct AppRemnantIdentity: Sendable, Equatable {
    let bundleURL: URL
    let bundleIdentifier: String
    let appName: String
    let bundleShortName: String?
    let executableName: String?
    let applicationGroups: [String]
    let embeddedBundleIdentifiers: [String]
    let declaredPrivilegedHelpers: [String]
    let jetBrainsPathsSelector: String?
    let matchProfile: AppMatchProfile
}

/// Discovered local, managed-external, or system-level remnant associated with an external application.
struct AppRemnantCandidate: Identifiable, Sendable, Equatable {
    enum ItemKind: Sendable, Equatable {
        case directory
        case regularFile
        case symlink
        case managedLink
        case managedMount
    }

    enum Category: String, Sendable, CaseIterable {
        case cacheAndLogs
        case appIdentifierData
        case preferencesAndState
        case container
        case groupContainer
        case launchAgent
        case pluginOrExtension
        case dotFolderOrXDG
        case appSpecific
        case systemLevel
    }

    enum Section: String, Sendable, CaseIterable {
        case safeAuto
        case personalHoldback
        case managedExternal
        case systemReadOnly
    }

    enum SelectionPolicy: Sendable, Equatable {
        case preselected
        case unselectedHoldback
        case readOnlySystem
        case blocked(String)

        var isSelectable: Bool {
            switch self {
            case .preselected, .unselectedHoldback: return true
            case .readOnlySystem, .blocked: return false
            }
        }
    }

    enum ExecutionAction: Sendable, Equatable {
        case trashLocal(LocalTrashTarget)
        case unloadAndTrashLaunchAgent(LocalTrashTarget, label: String?)
        case trashManagedLinkAndExternal(
            localLink: LocalTrashTarget,
            externalTarget: ExternalTrashTarget,
            record: ManagedDataLinkRecord?
        )
        case mountedVolumeNotice(ContainerMountRecord)
        case none
    }

    let id: String
    let url: URL
    let ownerBundleIdentifier: String
    let itemKind: ItemKind
    let category: Category
    let section: Section
    let detailNote: String?
    var sizeBytes: Int64?
    let selectionPolicy: SelectionPolicy
    let action: ExecutionAction

    var displayPath: String {
        if case .trashManagedLinkAndExternal(_, let externalTarget, _) = action {
            let localDisplay = (url.path as NSString).abbreviatingWithTildeInPath
            return "\(localDisplay) → \(externalTarget.url.path)"
        }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    var formattedSize: String? {
        guard let sizeBytes, sizeBytes >= 0 else { return nil }
        return LocalizedByteCountFormatter.string(fromByteCount: sizeBytes)
    }
}

/// Checks whether another live copy of the same app or a sibling channel remains installed.
enum SurvivingCopyStatus: Sendable, Equatable {
    case none
    case sameBundleInstalled(URL)
    case familySiblingInstalled(baseName: String, survivingURL: URL)
}

/// Identifies which kind of application target is being disposed.
enum AppDisposalKind: Sendable, Equatable {
    case unlinkedExternal
    case linkedApp(localPortalURLs: [URL])
    case localApp
}

/// Pre-flight disposal plan bound directly to the confirmation sheet.
struct ExternalAppDisposalPlan: Sendable {
    let kind: AppDisposalKind
    let externalDisposal: ExternalAppDisposal
    let app: AppItem
    let identity: AppRemnantIdentity?
    let survivingCopy: SurvivingCopyStatus
    let officialUninstallerVendor: String?
    let candidates: [AppRemnantCandidate]
    let mountedVolumes: [ContainerMountRecord]
    let isMultiAppFolderSkipped: Bool
    let localPortalSizes: [String: Int64]

    init(
        kind: AppDisposalKind = .unlinkedExternal,
        externalDisposal: ExternalAppDisposal,
        app: AppItem,
        identity: AppRemnantIdentity?,
        survivingCopy: SurvivingCopyStatus,
        officialUninstallerVendor: String?,
        candidates: [AppRemnantCandidate],
        mountedVolumes: [ContainerMountRecord],
        isMultiAppFolderSkipped: Bool,
        localPortalSizes: [String: Int64] = [:]
    ) {
        self.kind = kind
        self.externalDisposal = externalDisposal
        self.app = app
        self.identity = identity
        self.survivingCopy = survivingCopy
        self.officialUninstallerVendor = officialUninstallerVendor
        self.candidates = candidates
        self.mountedVolumes = mountedVolumes
        self.isMultiAppFolderSkipped = isMultiAppFolderSkipped
        self.localPortalSizes = localPortalSizes
    }

    var localPortalURLs: [URL] {
        if case .linkedApp(let urls) = kind { return urls }
        return []
    }

    var totalLocalPortalBytes: Int64 {
        localPortalURLs.reduce(0) { sum, url in
            sum + max(0, localPortalSizes[url.standardizedFileURL.path] ?? 0)
        }
    }

    func formattedLocalPortalSize(for url: URL) -> String? {
        guard let bytes = localPortalSizes[url.standardizedFileURL.path], bytes >= 0 else {
            return nil
        }
        return LocalizedByteCountFormatter.string(fromByteCount: bytes)
    }

    var selectableCandidates: [AppRemnantCandidate] {
        candidates.filter { $0.selectionPolicy.isSelectable }
    }

    var defaultSelectedIDs: Set<String> {
        Set(candidates.compactMap { candidate in
            candidate.selectionPolicy == .preselected ? candidate.id : nil
        })
    }

    var hasDisplayableRemnants: Bool {
        !candidates.isEmpty || !mountedVolumes.isEmpty
    }
}

/// Outcome report returned after coordinated app, portal, and remnant Trash execution.
struct ExternalAppDisposalReport: Sendable, Equatable {
    struct FailedRemnant: Sendable, Equatable {
        let path: URL
        let reason: String
    }

    let trashedExternalApp: Bool
    var trashedLocalPortalPaths: [URL] = []
    var failedLocalPortals: [FailedRemnant] = []
    var trashedRemnantPaths: [URL] = []
    var failedRemnants: [FailedRemnant] = []
    var removedManagedLinks: Int = 0
    var unloadedLaunchAgents: [String] = []
    var cleanedHomebrewCask: Bool = false
    var ledgerWarning: String?
}

/// Live execution progress snapshot streamed into `ExternalAppDisposalSheet`.
struct ExternalAppDisposalProgress: Sendable, Equatable {
    static let externalAppKey = "__external__"

    static func localPortalKey(for url: URL) -> String {
        "__portal__:\(url.standardizedFileURL.path)"
    }

    enum Stage: Sendable, Equatable {
        case verifying
        case trashingExternalApp
        case trashingLocalApp
        case trashingLocalPortal(path: String, index: Int, total: Int)
        case trashingRemnant(id: String, displayName: String, index: Int, total: Int)
        case finalizing
    }

    enum ItemOutcome: Sendable, Equatable {
        case pending
        case inProgress
        case succeeded
        case failed(String)
    }

    let stage: Stage
    let completedUnits: Int
    let totalUnits: Int
    let itemOutcomes: [String: ItemOutcome]
}
