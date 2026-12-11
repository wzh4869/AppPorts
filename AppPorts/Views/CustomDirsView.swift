//
//  CustomDirsView.swift
//  AppPorts
//
//  Created by Codex on 2026/6/26.
//

import SwiftUI
import AppKit
import Darwin

enum CustomDirRecoveryEligibility {
    static func isRetainedExternalCopy(config: CustomDirConfig, groups: [DataTransferGroup]) -> Bool {
        groups.contains { group in
            group.state == .restored
                && URL(fileURLWithPath: group.originalPath).standardizedFileURL == config.localURL
                && group.retainedCopies.contains { copy in
                    copy.path.map { URL(fileURLWithPath: $0).standardizedFileURL == config.externalDestinationURL } == true
                }
        }
    }

    static func canRestoreMissingSource(config: CustomDirConfig, managedLinks: [ManagedDataLinkRecord]) -> Bool {
        var localEntry = stat()
        guard lstat(config.localURL.path, &localEntry) != 0, errno == ENOENT,
              let indexed = managedLinks.first(where: {
                  URL(fileURLWithPath: $0.originalPath).standardizedFileURL.path == config.localURL.path
              }),
              DataPathTopology.relationship(indexed.destinationPath, config.externalDestinationURL.path) == .same,
              let actual = try? DataPathIdentity.capture(config.externalDestinationURL),
              indexed.destinationIdentity.matchesFilesystemObject(actual) else { return false }
        return true
    }
}

@MainActor
final class CustomDirsRenderCache: ObservableObject {
    struct LocalKey: Equatable {
        let pairs: [CustomDirPair]
        let searchText: String
        let sort: ContentView.AppListSort
        let localeIdentifier: String
    }

    struct ExternalKey: Equatable {
        let pairs: [CustomDirPair]
        let retainedTransfers: [DataTransferRecord]
        let searchText: String
        let sort: ContentView.AppListSort
        let localeIdentifier: String
    }

    private var localKey: LocalKey?
    private var localValue: [CustomDirEntry] = []
    private var externalKey: ExternalKey?
    private var externalValue: [CustomDirEntry] = []

    func resolveLocal(key: LocalKey, compute: () -> [CustomDirEntry]) -> [CustomDirEntry] {
        if localKey == key { return localValue }
        let next = compute()
        localKey = key; localValue = next
        return next
    }

    func resolveExternal(key: ExternalKey, compute: () -> [CustomDirEntry]) -> [CustomDirEntry] {
        if externalKey == key { return externalValue }
        let next = compute()
        externalKey = key; externalValue = next
        return next
    }
}

@MainActor
struct CustomDirsView: View {
    var isActive: Bool = true
    var refreshTrigger: Int = 0
    var addTrigger: Int = 0
    @Binding var searchText: String
    @Binding var selectedPane: ContentView.CustomDirsPaneMode
    var onScanningChanged: ((Bool) -> Void)? = nil
    var onCountsChanged: ((Int?, Int?) -> Void)? = nil

    @AppStorage("customDirsLocalSort") var localSort = ContentView.AppListSort.nameAscending
    @AppStorage("customDirsExternalSort") var externalSort = ContentView.AppListSort.nameAscending

    @Environment(\.locale) var locale
    @ObservedObject var operationState = AppOperationState.shared
    @ObservedObject var migrationTasks = MigrationTaskCenter.shared
    @ObservedObject var configStore = CustomDirConfigStore.shared
    @ObservedObject var diskEjection = DiskEjectionController.shared

    var configs: [CustomDirConfig] { configStore.configs }
    @State var pairs: [CustomDirPair] = []
    @State var selectedLocalIDs: Set<String> = []
    @State var selectedExternalIDs: Set<String> = []
    @State var isScanning = false
    @State var refreshRequestID: UUID?
    @State var directoryRefreshTask: Task<Void, Never>?
    @State var recordRefreshTask: Task<Void, Never>?
    @State var isVisible = false
    @State var showAddSheet = false
    @State var showError = false
    @State var errorMessage = ""
    @State var retainedTransfers: [DataTransferRecord] = []
    @State var managedLinks: [ManagedDataLinkRecord] = []
    @State var carrierChoiceRequest: WarningSheetRequest?
    @State var pendingCarrierPairs: [CustomDirPair] = []
    @State var unlockRequest: CustomDirUnlockRequest?
    @State var ownershipAdvisoryRequest: WarningSheetRequest?
    @StateObject var renderCache = CustomDirsRenderCache()

    var transferGroups: [DataTransferGroup] { DataTransferGroup.groups(from: retainedTransfers) }

    struct CustomDirUnlockRequest: Identifiable {
        let id = UUID()
        let mountPointPath: String
        let volumeUUID: String
        var retryToken: MigrationJob.RetryToken? = nil
        let retry: @MainActor () -> Void
    }

    init(
        isActive: Bool = true,
        refreshTrigger: Int = 0,
        addTrigger: Int = 0,
        searchText: Binding<String> = .constant(""),
        selectedPane: Binding<ContentView.CustomDirsPaneMode> = .constant(.local),
        onScanningChanged: ((Bool) -> Void)? = nil,
        onCountsChanged: ((Int?, Int?) -> Void)? = nil
    ) {
        self.isActive = isActive
        self.refreshTrigger = refreshTrigger
        self.addTrigger = addTrigger
        self._searchText = searchText
        self._selectedPane = selectedPane
        self.onScanningChanged = onScanningChanged
        self.onCountsChanged = onCountsChanged
    }

    var filteredPairs: [CustomDirPair] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return pairs }
        return pairs.filter {
            $0.config.displayName.localizedCaseInsensitiveContains(query)
                || $0.config.localURL.path.localizedCaseInsensitiveContains(query)
                || $0.config.externalDestinationURL.path.localizedCaseInsensitiveContains(query)
        }
    }

    func isVolumeBacked(_ pair: CustomDirPair) -> Bool {
        pair.config.isVolumeCarrier && DataDirStatus.mountStatuses.contains(pair.local.status)
    }

    var localEntries: [CustomDirEntry] {
        let key = CustomDirsRenderCache.LocalKey(
            pairs: pairs, searchText: searchText, sort: localSort, localeIdentifier: locale.identifier
        )
        return renderCache.resolveLocal(key: key) {
            sortEntries(filteredPairs.filter { !isVolumeBacked($0) }.map(\.local), sorting: localSort)
        }
    }

    var externalEntries: [CustomDirEntry] {
        let key = CustomDirsRenderCache.ExternalKey(
            pairs: pairs, retainedTransfers: retainedTransfers,
            searchText: searchText, sort: externalSort, localeIdentifier: locale.identifier
        )
        return renderCache.resolveExternal(key: key) {
            let entries = filteredPairs.compactMap { pair -> CustomDirEntry? in
                if pair.config.isVolumeCarrier {
                    return isVolumeBacked(pair) ? pair.local : nil
                }
                var entry = pair.external
                if pair.local.status == CustomDirStatus.local,
                   CustomDirRecoveryEligibility.isRetainedExternalCopy(config: pair.config, groups: transferGroups) {
                    entry.status = CustomDirStatus.retainedCopy
                }
                return entry
            }
            return sortEntries(entries, sorting: externalSort)
        }
    }

    func sortEntries(_ entries: [CustomDirEntry], sorting: ContentView.AppListSort) -> [CustomDirEntry] {
        entries.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sorting.option {
            case .name, .status:
                comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                let lhsMeasured = lhs.size != nil
                let rhsMeasured = rhs.size != nil
                if lhsMeasured != rhsMeasured {
                    return lhsMeasured
                }
                comparison = lhs.sizeBytes == rhs.sizeBytes ? .orderedSame
                    : (lhs.sizeBytes < rhs.sizeBytes ? .orderedAscending : .orderedDescending)
            }
            if comparison == .orderedSame {
                let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
                return nameOrder == .orderedSame ? lhs.id < rhs.id : nameOrder == .orderedAscending
            }
            return sorting.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }

    var selectedLocalPairs: [CustomDirPair] {
        pairs.filter { selectedLocalIDs.contains($0.local.id) }
    }

    var selectedExternalPairs: [CustomDirPair] {
        pairs.filter { pair in
            selectedExternalIDs.contains(pair.external.id)
                || (pair.config.isVolumeCarrier && selectedExternalIDs.contains(pair.local.id))
        }
    }

    func activeJob(for config: CustomDirConfig) -> MigrationJob? {
        migrationTasks.activeJob(overlappingSubject: [config.localURL, config.externalDestinationURL])
    }

    var migratablePairs: [CustomDirPair] {
        selectedLocalPairs.filter { $0.local.status == CustomDirStatus.local && activeJob(for: $0.config) == nil }
    }

    var relinkablePairs: [CustomDirPair] {
        selectedExternalPairs.filter {
            activeJob(for: $0.config) == nil &&
            !$0.config.isVolumeCarrier &&
            $0.external.status == CustomDirStatus.pendingRelink
                && !CustomDirRecoveryEligibility.isRetainedExternalCopy(config: $0.config, groups: transferGroups)
        }
    }

    var volumeRestorablePairs: [CustomDirPair] {
        selectedExternalPairs.filter {
            activeJob(for: $0.config) == nil
                && $0.config.isVolumeCarrier
                && $0.local.status == CustomDirStatus.mounted
        }
    }

    var allRestorablePairs: [CustomDirPair] {
        volumeRestorablePairs + restorablePairs
    }

    var restorablePairs: [CustomDirPair] {
        selectedExternalPairs.filter {
            activeJob(for: $0.config) == nil &&
            !$0.config.isVolumeCarrier && (
                $0.external.status == CustomDirStatus.linked
                    || ($0.external.status == CustomDirStatus.pendingRelink
                        && CustomDirRecoveryEligibility.canRestoreMissingSource(config: $0.config, managedLinks: managedLinks))
            )
        }
    }

    var migrateButtonTitle: String {
        if migratablePairs.isEmpty {
            return "迁移文件夹".localized
        }
        return "迁移 %lld 个文件夹".localizedFormat(Int64(migratablePairs.count))
    }

    var relinkButtonTitle: String {
        if relinkablePairs.isEmpty {
            return "恢复连接".localized
        }
        return "恢复 %lld 个目录连接".localizedFormat(Int64(relinkablePairs.count))
    }

    var restoreButtonTitle: String {
        let count = allRestorablePairs.count
        if count == 0 {
            return "还原文件夹".localized
        }
        return "还原 %lld 个文件夹".localizedFormat(Int64(count))
    }

    static func makeCarrierChoiceRequest(
        onLink: @escaping () -> Void,
        onVolume: @escaping () -> Void,
        onCancel: @escaping () -> Void = {}
    ) -> WarningSheetRequest {
        WarningSheetRequest(
            title: "选择迁移方式".localized,
            icon: "externaldrive.badge.plus",
            tint: .accentColor,
            intro: "为选中的目录选择迁移方式。".localized,
            bullets: [
                WarningBullet("externaldrive.badge.checkmark", "标准无缝模式（推荐）：直接用外置盘空间接管原文件夹，微信等所有软件均无感可用（需 APFS 外置盘）".localized),
                WarningBullet("link", "快捷方式模式：把文件夹搬到外置盘并在原处保留快捷指向，轻量不挑硬盘格式（符号链接）".localized),
                WarningBullet("arrow.uturn.backward.circle", "两种方式均支持随时完整还原回本机".localized)
            ],
            documentationURL: DocumentationLink.url(page: "datamigrae/baseinfo"),
            onCancel: onCancel,
            actions: [
                WarningAction("快捷方式模式".localized, handler: onLink),
                WarningAction("标准无缝模式（推荐）".localized, style: .preferred, isDefault: true, handler: onVolume)
            ]
        )
    }
}
