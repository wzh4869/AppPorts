import SwiftUI

/// 按 `DataDirType` 聚合的数据目录分组模型。
struct DataDirGroup {
    let type: DataDirType
    let items: [DataDirItem]
}

/// 数据目录管理主视图，承载「工具目录」与「应用数据」两个子页面。
struct DataDirsView: View {
    @Environment(\.locale) var locale
    @ObservedObject var languageManager = LanguageManager.shared
    @ObservedObject var operationState = AppOperationState.shared
    @ObservedObject var migrationTasks = MigrationTaskCenter.shared
    @ObservedObject var diskEjection = DiskEjectionController.shared

    var isActive: Bool = true
    /// 当前活动外置存储目录（与主界面共享）。
    let externalDriveURL: URL?
    /// 本地已扫描的应用列表，供「应用数据」子页展示与检索。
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
    /// 打开面板选择外置存储目录的回调。
    let onSelectExternalDrive: () -> URL?
    /// 多盘场景下切换当前活动外置盘的回调
    var onSwitchExternalDrive: ((URL) -> Void)? = nil
    /// 打开签名修复面板
    var onRepairSignature: ((AppItem) -> Void)? = nil
    /// 独立手动重签，不与迁移组成一个操作。
    let onResignApp: ((AppItem) -> Void)?
    /// 恢复已重签名应用的原始签名（由右侧面板触发，避免页面顶栏动态跳动）
    var onRestoreSignature: ((AppItem) -> Void)? = nil
    /// 工具目录页搜索关键词（与统一顶栏联动）
    @Binding var toolDirsSearchText: String
    /// 工具目录页迁移状态筛选（与统一顶栏分段控件联动）
    @Binding var toolDirsMigrationFilter: ToolDirectoryMigrationFilter
    /// 应用数据左侧应用搜索关键词（与统一顶栏联动）
    @Binding var appSearchText: String
    /// 左侧应用批量测算状态变化回调（供统一顶栏排序按钮展示进度）
    var onBatchSizingChanged: ((Bool) -> Void)? = nil
    /// 解析应用真实路径（已链接→外部，未链接→本地），不返回假壳路径
    let resolveRealAppURL: (AppItem) throws -> URL

    init(
        isActive: Bool = true,
        externalDriveURL: URL?,
        localApps: [AppItem],
        selectedTab: Binding<DataTab>,
        selectedApp: Binding<AppItem?>,
        appDataSizeSummaries: Binding<[String: AppDataRowSizeSummary]>,
        isScanning: Binding<Bool>,
        isScanningApps: Bool = false,
        classicModeActive: Bool,
        refreshTrigger: Int,
        toolDirsSearchText: Binding<String> = .constant(""),
        toolDirsMigrationFilter: Binding<ToolDirectoryMigrationFilter> = .constant(.all),
        appSearchText: Binding<String> = .constant(""),
        onBatchSizingChanged: ((Bool) -> Void)? = nil,
        onSelectExternalDrive: @escaping () -> URL?,
        onSwitchExternalDrive: ((URL) -> Void)? = nil,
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
        self._appDataSizeSummaries = appDataSizeSummaries
        self._isScanning = isScanning
        self.isScanningApps = isScanningApps
        self.classicModeActive = classicModeActive
        self.refreshTrigger = refreshTrigger
        self._toolDirsSearchText = toolDirsSearchText
        self._toolDirsMigrationFilter = toolDirsMigrationFilter
        self._appSearchText = appSearchText
        self.onBatchSizingChanged = onBatchSizingChanged
        self.onSelectExternalDrive = onSelectExternalDrive
        self.onSwitchExternalDrive = onSwitchExternalDrive
        self.onRepairSignature = onRepairSignature
        self.onResignApp = onResignApp
        self.onRestoreSignature = onRestoreSignature
        self.resolveRealAppURL = resolveRealAppURL
    }

    struct EncryptedMigrationRequest: Identifiable {
        let id = UUID()
        let item: DataDirItem
        var destination: URL? = nil
        var volumeUUID: String? = nil
        var retryToken: MigrationJob.RetryToken? = nil
        var retry: (() -> Void)? = nil
    }
    @State var encryptedMigrationRequest: EncryptedMigrationRequest?

    struct DataDirTargetDrivePickerRequest: Identifiable {
        let id = UUID()
        let item: DataDirItem
        let isMountMigration: Bool
    }
    @State var targetDrivePickerRequest: DataDirTargetDrivePickerRequest?

    // 页面内部状态
    @State var weChatPreferenceRevision = 0
    @State var weChatContainerIdentifier = PartialWeChatMigrationPolicy.bundleIdentifier
    @State var weChatMigrationItem: DataDirItem?
    @State var weChatMigrationDestination: URL?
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
    @AppStorage("toolDirectorySortMode") var toolDirectorySortMode = DataDirSortMode.size

    @State var selectedPriorityFilters: Set<DataDirPriority> = []
    @State var selectedStatusFilters: Set<String> = []
    @State var selectedTypeFilters: Set<DataDirType> = []
    @State var selectedAppDataSortMode: DataDirSortMode = .defaultOrder
    @AppStorage("appDataAppListSortMode") var appListSortModeRaw = AppDataAppListSortMode.size.rawValue
    var appListSortMode: AppDataAppListSortMode {
        AppDataAppListSortMode(rawValue: appListSortModeRaw) ?? .size
    }

    // 二次确认与风险弹窗状态
    @State var confirmRequest: WarningSheetRequest?
    @State var managedLinkNormalizationRequest: WarningSheetRequest?
    @State var managedLinkNormalizationItem: DataDirItem? = nil
    @State var managedLinkNormalizationCurrentTarget: URL? = nil
    @State var migrationRiskRequest: WarningSheetRequest?

    // 挂载迁移（沙盒应用容器数据）
    @State var mountMigrationRequest: WarningSheetRequest?
    /// 挂载迁移前正在检查目标盘；检查期间忽略重复点击
    @State var isCheckingMountDestination = false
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

    // 错误提示与列表选中态
    @State var showError = false
    @State var errorMessage = ""
    @State var selectedItemID: String? = nil
    @State var dotFolderScanToken = UUID()
    @State var libraryScanToken = UUID()
    @State var directoryScanTask: Task<Void, Never>?
    @State var hasLoadedDirectories = false
    @State var displayedAppDataContext: AppDataScanCache.Context?
    @State var recordRefreshTask: Task<Void, Never>?
    @State var recordRefreshToken = UUID()
    @Binding var appDataSizeSummaries: [String: AppDataRowSizeSummary]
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
    @State var hasOpenedToolDirs = false
    @State var hasOpenedAppDirs = false
    @State var lastObservedTab: DataTab?
    @State var isVisible: Bool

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
        case toolDirs = "工具目录"
        case appDirs = "应用数据"
    }

    enum ToolDirectoryMigrationFilter: String, CaseIterable {
        case all, migrated, unmigrated

        var title: String {
            switch self {
            case .all: return "全部".localized
            case .migrated: return "已迁移".localized
            case .unmigrated: return "未迁移".localized
            }
        }

        func matches(_ item: DataDirItem) -> Bool {
            switch self {
            case .all:
                return true
            case .migrated:
                return item.isToolDirectoryMigrated
            case .unmigrated:
                return !item.isToolDirectoryMigrated
            }
        }
    }

    let appDataStatusOrder = [
        DataDirStatus.local,
        DataDirStatus.restored,
        DataDirStatus.linked,
        DataDirStatus.mounted,
        DataDirStatus.pendingMount,
        DataDirStatus.waitingForUnlock,
        DataDirStatus.volumeMissing,
        DataDirStatus.needsNormalization,
        DataDirStatus.existingSymlink,
        "用户目录入口",
        DataDirStatus.pendingRelink,
        DataDirStatus.pendingCompletion,
        DataDirStatus.missing,
    ]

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
}
