//
//  DataDirsView.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/3/4.
//

import SwiftUI

// MARK: - 数据目录分组

/// 按数据类型分组的目录集合
struct DataDirGroup {
    let type: DataDirType
    let items: [DataDirItem]
}

@MainActor
final class DataDirsRenderCache: ObservableObject {
    struct LeftAppsKey: Equatable {
        let localApps: [AppItem]
        let searchText: String
        let scope: AppDataScopeFilter
        let mode: AppDataAppListSortMode
        let migratedIDs: Set<String>
        let sizeSummaries: [String: AppDataRowSizeSummary]?
        let migratedFromSummaries: Set<String>
        let localeIdentifier: String
    }

    struct DotFoldersKey: Equatable {
        let items: [DataDirItem]
        let searchText: String
        let scope: ContentView.ToolDirsScopeFilter
        let sort: DataDirsView.ToolDirListSort
        let showZero: Bool
        let showNonMigratable: Bool
        let localeIdentifier: String
    }

    struct LibraryKey: Equatable {
        let items: [DataDirItem]
        let sortMode: DataDirsView.AppDataSortMode
        let localeIdentifier: String
    }

    private var leftAppsKey: LeftAppsKey?
    private var leftAppsValue: [AppItem] = []
    private var dotFoldersKey: DotFoldersKey?
    private var dotFoldersValue: [DataDirItem] = []
    private var libraryKey: LibraryKey?
    private var libraryValue: [DataDirItem] = []

    func resolveLeftApps(key: LeftAppsKey, compute: () -> [AppItem]) -> [AppItem] {
        if leftAppsKey == key { return leftAppsValue }
        let next = compute(); leftAppsKey = key; leftAppsValue = next; return next
    }

    func resolveDotFolders(key: DotFoldersKey, compute: () -> [DataDirItem]) -> [DataDirItem] {
        if dotFoldersKey == key { return dotFoldersValue }
        let next = compute(); dotFoldersKey = key; dotFoldersValue = next; return next
    }

    func resolveLibrary(key: LibraryKey, compute: () -> [DataDirItem]) -> [DataDirItem] {
        if libraryKey == key { return libraryValue }
        let next = compute(); libraryKey = key; libraryValue = next; return next
    }
}

// MARK: - 数据目录主视图

/// 数据目录管理视图（主界面 Tab 三）
///
/// 展示两类数据目录：
/// - 已知工具 dotFolder（~/.npm、~/.m2 等）
/// - 本地应用在 ~/Library/ 下的关联数据（需用户选择应用）
struct DataDirsView: View {
    @Environment(\.locale) var locale
    @ObservedObject var languageManager = LanguageManager.shared
    @ObservedObject var operationState = AppOperationState.shared
    @ObservedObject var migrationTasks = MigrationTaskCenter.shared
    @ObservedObject var diskEjection = DiskEjectionController.shared

    // MARK: - 外部依赖
    var isActive: Bool = true
    /// 外部存储路径（共用 ContentView 中的选择）
    let externalDriveURL: URL?
    /// 本地已扫描的应用列表（供用户选择查关联目录用）
    let localApps: [AppItem]
    /// 当前数据目录子页面，由 ContentView 顶部工具栏统一控制
    @Binding var selectedTab: DataTab
    /// 当前选中的应用数据来源应用，由 ContentView 顶部工具栏读取重签名状态。
    @Binding var selectedApp: AppItem?
    /// 当前扫描状态，由 ContentView 顶部刷新按钮读取。
    @Binding var isScanning: Bool
    /// 本地应用列表是否仍在扫描；用于区分“还没扫完”和“扫完了确实没有”。
    var isScanningApps: Bool = false
    /// 经典数据迁移模式生效：容器目录允许符号链接迁移，沙盒应用允许重签名。
    let classicModeActive: Bool
    /// 父级工具栏触发刷新时递增。
    let refreshTrigger: Int
    /// 选择外部存储路径的回调
    let onSelectExternalDrive: () -> URL?
    /// 打开签名修复面板
    var onRepairSignature: ((AppItem) -> Void)? = nil
    /// 独立手动重签，不与迁移组成一个操作。
    let onResignApp: ((AppItem) -> Void)?
    /// 恢复已重签名应用的原始签名（由右侧面板触发，避免页面顶栏动态跳动）
    var onRestoreSignature: ((AppItem) -> Void)? = nil
    /// 工具目录页搜索关键词（与统一顶栏联动）
    @Binding var toolDirsSearchText: String
    /// 工具目录页右上角范围筛选（本地 / 已迁出）
    var toolDirsScopeFilter: ContentView.ToolDirsScopeFilter = .local
    /// 应用数据左侧应用搜索关键词（与统一顶栏联动）
    @Binding var appSearchText: String
    /// 应用数据顶栏范围筛选（未迁移 / 已迁移）
    var appDataScopeFilter: AppDataScopeFilter = .unmigrated
    /// 左侧应用批量测算状态变化回调（供统一顶栏排序按钮展示进度）
    var onBatchSizingChanged: ((Bool) -> Void)? = nil
    /// 工具目录顶部切换器实时数量回调（本地 / 已迁出）
    var onToolDirCountsChanged: ((Int?, Int?) -> Void)? = nil
    /// 应用数据顶部切换器实时数量回调（未迁移 / 已迁移）
    var onAppDataCountsChanged: ((Int?, Int?) -> Void)? = nil
    /// 解析应用真实路径（已链接→外部，未链接→本地），不返回假壳路径
    let resolveRealAppURL: (AppItem) throws -> URL

    init(
        isActive: Bool = true,
        externalDriveURL: URL?,
        localApps: [AppItem],
        selectedTab: Binding<DataTab>,
        selectedApp: Binding<AppItem?>,
        isScanning: Binding<Bool>,
        isScanningApps: Bool = false,
        classicModeActive: Bool,
        refreshTrigger: Int,
        toolDirsSearchText: Binding<String> = .constant(""),
        toolDirsScopeFilter: ContentView.ToolDirsScopeFilter = .local,
        appSearchText: Binding<String> = .constant(""),
        appDataScopeFilter: AppDataScopeFilter = .unmigrated,
        onBatchSizingChanged: ((Bool) -> Void)? = nil,
        onToolDirCountsChanged: ((Int?, Int?) -> Void)? = nil,
        onAppDataCountsChanged: ((Int?, Int?) -> Void)? = nil,
        onSelectExternalDrive: @escaping () -> URL?,
        onRepairSignature: ((AppItem) -> Void)? = nil,
        onResignApp: ((AppItem) -> Void)?,
        onRestoreSignature: ((AppItem) -> Void)? = nil,
        resolveRealAppURL: @escaping (AppItem) throws -> URL
    ) {
        self.isActive = isActive
        self._isVisible = State(initialValue: isActive)
        self.externalDriveURL = externalDriveURL
        self.localApps = localApps
        self._selectedTab = selectedTab
        self._selectedApp = selectedApp
        self._isScanning = isScanning
        self.isScanningApps = isScanningApps
        self.classicModeActive = classicModeActive
        self.refreshTrigger = refreshTrigger
        self._toolDirsSearchText = toolDirsSearchText
        self.toolDirsScopeFilter = toolDirsScopeFilter
        self._appSearchText = appSearchText
        self.appDataScopeFilter = appDataScopeFilter
        self.onBatchSizingChanged = onBatchSizingChanged
        self.onToolDirCountsChanged = onToolDirCountsChanged
        self.onAppDataCountsChanged = onAppDataCountsChanged
        self.onSelectExternalDrive = onSelectExternalDrive
        self.onRepairSignature = onRepairSignature
        self.onResignApp = onResignApp
        self.onRestoreSignature = onRestoreSignature
        self.resolveRealAppURL = resolveRealAppURL
    }

    struct EncryptedMigrationRequest: Identifiable {
        let id = UUID()
        let item: DataDirItem
        var volumeUUID: String? = nil
        var retryToken: MigrationJob.RetryToken? = nil
        var retry: (() -> Void)? = nil
    }
    @State var encryptedMigrationRequest: EncryptedMigrationRequest?

    // MARK: - 内部状态
    @State var weChatPreferenceRevision = 0
    @State var weChatContainerIdentifier = PartialWeChatMigrationPolicy.bundleIdentifier
    @State var weChatMigrationItem: DataDirItem?
    @State var weChatMigrationMode: WeChatAccountMigrationService.Mode = .whole
    @State var dotFolderItems: [DataDirItem] = []
    @State var libraryItems:   [DataDirItem] = []
    @State var appDataScanCache = AppDataScanCache()
    @State var appDataPermissionIncomplete = false
    @State var migratedAppDataIDs: Set<String> = []
    @State var directoryRevealRequest: DataDirTree.RevealRequest?
    @State var summaryFilter: DataDirTree.SummaryFilter?
    @State var dotFolderReadIssues: [DataDirReadIssue] = []
    @State var libraryReadIssues: [DataDirReadIssue] = []
    @State var libraryIdentityIssue: AppIdentityIssue?
    @State var selectedAppIsWeChat = false
    @State var showReadinessCheck = false
    @AppStorage("showZeroByteDataDirectories") var showZeroByteDirectories = false
    @AppStorage("showLockedAppDataDirectoryStructure") var showLockedDirectoryStructure = false
    @AppStorage("showNonMigratableAppDataDirectories") var showNonMigratableDirectories = false
    @AppStorage("showNonMigratableToolDirectories") var showNonMigratableToolDirectories = false

    @State var selectedPriorityFilters: Set<DataDirPriority> = []
    @State var selectedStatusFilters: Set<String> = []
    @State var selectedTypeFilters: Set<DataDirType> = []
    @State var selectedAppDataSortMode: AppDataSortMode = .defaultOrder
    @AppStorage("toolDirsSort") var toolDirsSort = ToolDirListSort.sizeDescending
    @AppStorage("appDataAppListSortMode") var appListSortModeRaw = AppDataAppListSortMode.size.rawValue
    var appListSortMode: AppDataAppListSortMode {
        AppDataAppListSortMode(rawValue: appListSortModeRaw) ?? .size
    }

    // 确认弹窗
    @State var confirmRequest: WarningSheetRequest?
    @State var managedLinkNormalizationRequest: WarningSheetRequest?
    @State var managedLinkNormalizationItem: DataDirItem? = nil
    @State var managedLinkNormalizationCurrentTarget: URL? = nil
    @State var migrationRiskRequest: WarningSheetRequest?

    // 挂载迁移（沙盒应用容器数据）
    @State var mountMigrationRequest: WarningSheetRequest?
    /// 挂载迁移前正在检查目标盘；检查期间忽略重复点击
    @State var isCheckingMountDestination = false
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.appGlassTheme) var glassTheme
    @Environment(\.appVisualStyle) var visualStyle
    /// 目标外部存储在线且为原生 APFS 时，非容器目录主按钮默认走「挂载迁移」。
    @State var externalDrivePrefersMountMigration = false
    @State var pendingCleanups: [ContainerCleanupRecord] = []
    @State var dataTransfers: [DataTransferRecord] = []
    @State var preservedMaterials: [DataTransferMaterial] = []
    @State var currentDataPaths: [UUID: String] = [:]
    enum CleanupResolution: Hashable, Identifiable {
        case all
        case restored(Set<String>)

        var id: Self { self }
    }

    @State var cleanupResolution: CleanupResolution?
    @State var requestedRestoredPaths: Set<String>?

    // 错误弹窗
    @State var showError = false
    @State var errorMessage = ""

    // 选中项（用于高亮与工具目录多选批量操作）
    @State var selectedItemID: String? = nil
    @State var selectedToolDirIDs: Set<String> = []
    @State var toolDirCarrierChoiceRequest: WarningSheetRequest?
    @State var dotFolderScanToken = UUID()
    @State var libraryScanToken = UUID()
    @State var directoryScanTask: Task<Void, Never>?
    @State var hasLoadedDirectories = false
    @State var displayedAppDataContext: AppDataScanCache.Context?
    @State var recordRefreshTask: Task<Void, Never>?
    @State var recordRefreshToken = UUID()
    @State var appDataSizeSummaries: [String: AppDataRowSizeSummary] = [:]
    @State var isBatchSizingApps = false
    @State var appListSizeTask: Task<Void, Never>?
    @State var appListSizeScanToken = UUID()
    @State var completedBatchSizedAppIDs: Set<String> = []
    @State var inFlightBatchSizedAppIDs: Set<String> = []
    @State var lastObservedAppIdentities: [LocalAppIdentityToken] = []
    @State var appListSizeNeedsResume = false

    struct LocalAppIdentityToken: Equatable {
        let id: String
        let status: String
        let bundleURL: URL?
        let isResigned: Bool
        let signatureReplaced: Bool
        let signatureCheckUnavailable: Bool
        let isRunning: Bool

        init(_ app: AppItem) {
            self.id = app.id
            self.status = app.status
            self.bundleURL = app.bundleURL
            self.isResigned = app.isResigned
            self.signatureReplaced = app.signatureReplaced
            self.signatureCheckUnavailable = app.signatureCheckUnavailable
            self.isRunning = app.isRunning
        }
    }
    @State var deferredTabReloadAfterBusy = false
    @State var lastObservedTab: DataTab?
    @State var isVisible: Bool
    @StateObject var renderCache = DataDirsRenderCache()

    struct ActiveTabKey: Equatable {
        let isActive: Bool
        let tab: DataTab
    }

    var activeTabKey: ActiveTabKey {
        ActiveTabKey(isActive: isActive, tab: selectedTab)
    }

    // 搜索
    @State var directorySearchText = ""

    enum DataTab: String, CaseIterable {
        case toolDirs  = "工具目录"
        case appDirs   = "应用数据"
    }

    enum ToolDirSortOption: Equatable {
        case name, size
    }

    enum ToolDirListSort: String {
        case nameAscending, nameDescending
        case sizeDescending, sizeAscending

        var option: ToolDirSortOption {
            switch self {
            case .nameAscending, .nameDescending: return .name
            case .sizeDescending, .sizeAscending: return .size
            }
        }

        var ascending: Bool {
            self == .nameAscending || self == .sizeAscending
        }

        mutating func select(_ option: ToolDirSortOption) {
            switch option {
            case .name:
                self = self == .nameAscending ? .nameDescending : .nameAscending
            case .size:
                self = self == .sizeDescending ? .sizeAscending : .sizeDescending
            }
        }
    }

    enum AppDataSortMode: String, CaseIterable {
        case defaultOrder = "默认"
        case size = "按大小"
        case alphabetical = "按首字母"

        var localizedTitle: String {
            switch self {
            case .defaultOrder:
                return "默认".localized
            case .size:
                return "按大小".localized
            case .alphabetical:
                return "按首字母".localized
            }
        }
    }

    let appDataStatusOrder = ["本地", DataDirStatus.restored, "已链接", "已挂载", "待挂载", "等待解锁", "卷丢失", "待规范", "现有软链", "用户目录入口", "待接回", "待完成", "未找到"]

    var partialWeChatMigrationEnabled: Bool {
        _ = weChatPreferenceRevision
        return selectedApp.map { MigrationPreferences.isPartialWeChatMigrationEnabled(for: $0.path) } ?? false
    }

    var selectedWeChatPolicy: PartialWeChatMigrationPolicy {
        PartialWeChatMigrationPolicy(containerIdentifier: weChatContainerIdentifier)
    }

    var partialWeChatMigrationBinding: Binding<Bool> {
        Binding(get: { partialWeChatMigrationEnabled }, set: { enabled in
            guard let app = selectedApp else { return }
            MigrationPreferences.setPartialWeChatMigrationEnabled(enabled, for: app.path)
            weChatPreferenceRevision += 1
            clearAppDataFilters()
            directorySearchText = ""
            clearSizeCache()
            scanLibraryDirs(for: app)
        })
    }

    // MARK: - Body

}
