//
//  ContentView.swift
//  AppPorts
//
//  Created by shimoko.com on 2025/11/18.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

// NOTE: AppItem and AppMoverError are in AppModels.swift
// NOTE: AppLogger is in Services/AppLogger.swift

// MARK: - UI 组件 (已提取到 Views/Components/)
// ProgressOverlay -> Views/Components/ProgressOverlay.swift
// StatusBadge -> Views/Components/StatusBadge.swift
// AppIconView -> Views/Components/AppIconView.swift
// AppRowView -> Views/Components/AppRowView.swift



// MARK: - 主视图
struct ContentView: View {

    @Environment(\.locale) var locale
    @AppStorage(MainWindowAppearance.defaultsKey) var appAppearance = "system"
    @ObservedObject var operationState = AppOperationState.shared
    @ObservedObject var migrationTasks = MigrationTaskCenter.shared
    @ObservedObject var diskEjection = DiskEjectionController.shared
    typealias ScanRequest = AppListScanState.Request
    @State var localScanState = AppListScanState()
    @State var externalScanState = AppListScanState()
    @State var appScanTask: Task<Void, Never>?
    @State var unmountingVolumePaths: Set<String> = []
    @State var unmountGraceTask: Task<Void, Never>?
    @State var isVisible = false
    @State var needsAppRescan = false
    @State var runningStateGeneration: UInt64 = 0
    @State var runningStateRefreshTask: Task<Void, Never>?

    @State var localApps: [AppItem] = []
    @State var externalApps: [AppItem] = []
    /// 应用体积缓存（key = AppItem.id），独立保存并在下次启动恢复。
    @State var sizeCache: [String: CachedAppSize] = [:]
    @State var hasRestoredSizeCache = false
    
    @State var searchText: String = ""
    enum ToolbarSearchTarget: Hashable {
        case apps, appDirs, toolDirs, customDirs
    }
    @FocusState var focusedToolbarSearch: ToolbarSearchTarget?
    @State var appFilterState = AppListFilterState()
    @State var selectedAppsPane: AppsPaneMode = .local
    @State var selectedCustomDirsPane: CustomDirsPaneMode = .local
    @State var toolDirsScopeFilter: ToolDirsScopeFilter = .local
    @State var appDataScopeFilter: AppDataScopeFilter = .unmigrated

    enum AppsPaneMode: String, CaseIterable, Hashable {
        case local, external

        var title: String {
            switch self {
            case .local: return "本地".localized
            case .external: return "外部".localized
            }
        }

        var helpText: String {
            switch self {
            case .local: return "Mac 本地应用".localized
            case .external: return "外部应用库".localized
            }
        }
    }

    enum CustomDirsPaneMode: String, CaseIterable, Hashable {
        case local, external

        var title: String {
            switch self {
            case .local: return "本地".localized
            case .external: return "外部".localized
            }
        }

        var helpText: String {
            switch self {
            case .local: return "本地文件夹".localized
            case .external: return "外部目录".localized
            }
        }
    }

    enum ToolDirsScopeFilter: String, CaseIterable, Hashable {
        case local, migrated

        var title: String {
            switch self {
            case .local: return "本地".localized
            case .migrated: return "已迁出".localized
            }
        }
    }


    let localAppsURL = URL(fileURLWithPath: "/Applications")
    @State var externalDriveURL: URL?
    @State var customLocalScanPaths: [String] = UserDefaults.standard.stringArray(forKey: "customLocalScanPaths") ?? []
    @State var customLocalMonitors: [FolderMonitor] = []

    // 多选支持
    @State var selectedLocalApps: Set<String> = []
    @State var selectedExternalApps: Set<String> = []
    
    @State var showAlert = false
    @State var alertTitle = ""
    @State var alertMessage = ""
    
    @State var availableUpdate: AppUpdateInfo?
    
    // 受保护应用迁移预警（App Store / root 拥有，自动迁移可能因权限失败）
    @State var protectedAppsRequest: WarningSheetRequest?
    @State var appMigrationRiskRequest: WarningSheetRequest?
    // 经典模式下重签名沙盒应用前的二次确认
    @State var manualResignRequest: WarningSheetRequest?
    @State var pendingManualResignApp: AppItem? = nil
    @State var pendingManualResignTarget: DataMigrationWorkflow.SigningTarget?
    @State var pendingProtectedApps: [AppItem] = []
    @State var pendingMigrationAfterWarning: [AppItem] = []
    /// Apps held back by the target-volume capability warning.
    @State var pendingStorageLimitationApps: [AppItem] = []
    @State var storageLimitationRequest: WarningSheetRequest?
    /// Apps held back because the external copy being restored already lost
    /// metadata on the volume it lives on.
    @State var pendingDegradedRestoreApps: [AppItem] = []
    @State var degradedRestoreRequest: WarningSheetRequest?

    // 自更新应用迁移确认（Sparkle/Electron，锁定模式保护）
    @State var updateProtectionSelection: UpdateProtectionSelection?
    @State var appReplacementRequest: WarningSheetRequest?
    @State var deleteLinkConfirmationRequest: WarningSheetRequest?
    @StateObject var homeListRenderCache = HomeListRenderCache()

    
    // 进度弹窗状态
    @State var showProgress = false
    @State var progressTitle = "正在迁移应用".localized
    @State var progressCurrent = 0
    @State var progressTotal = 0
    @State var progressAppName = ""
    
    // App Store 外部安装引导
    @State var masGuidanceRequest: WarningSheetRequest?
    @ObservedObject var guardianSync = AppLibraryAgentSync.shared
    @AppStorage(BackgroundAgentPreferences.updateGuardianKey) var guardianEnabled = true
    @ObservedObject var appStoreInstall = AppStoreExternalInstallSettings.shared

    @State var showSearchExclusion = false

    let fileManager = FileManager.default

    // Monitors
    @State var localMonitor: FolderMonitor?
    @State var externalMonitor: FolderMonitor?
    @State var externalLibraryMonitor: FolderMonitor?

    // Monitor 防抖：合并两个 monitor 的扫描请求
    @State var monitorRescanDebouncer = RescanDebouncer()

    // Track previous external drive URL for logging
    @State var previousExternalDriveURL: URL?

    // 插盘通知：重新挂载容器卷
    @State var libraryVolumeObserver: AppLibraryVolumeObserver?

    enum SortOption {
        case name, status, size
    }

    enum AppListSort: String {
        case nameAscending, nameDescending
        case statusAscending, statusDescending
        case sizeAscending, sizeDescending

        var option: SortOption {
            switch self {
            case .nameAscending, .nameDescending: return .name
            case .statusAscending, .statusDescending: return .status
            case .sizeAscending, .sizeDescending: return .size
            }
        }

        var ascending: Bool {
            self == .nameAscending || self == .statusAscending || self == .sizeAscending
        }

        mutating func select(_ option: SortOption) {
            switch option {
            case .name: self = self == .nameAscending ? .nameDescending : .nameAscending
            case .status: self = self == .statusAscending ? .statusDescending : .statusAscending
            case .size: self = self == .sizeDescending ? .sizeAscending : .sizeDescending
            }
        }
    }

    @AppStorage("homeLocalAppSort") var localAppSort = AppListSort.nameAscending
    @AppStorage("homeExternalAppSort") var externalAppSort = AppListSort.nameAscending

    // MARK: - Tab
    enum MainTab { case overview, apps, dataDirs, customDirs, tasks, settings }
    @State var mainTab: MainTab
    @State var hasOpenedDataDirs: Bool
    @State var hasOpenedCustomDirs: Bool
    @State var operationTab: MainTab?
    @State var operationDataTab: DataDirsView.DataTab?
    @State var selectedDataDirsTab: DataDirsView.DataTab

    init() {
        let launchPage = MigrationPreferences.defaultLaunchPage
        switch launchPage {
        case .overview:
            _mainTab = State(initialValue: .overview)
            _selectedDataDirsTab = State(initialValue: .appDirs)
            _hasOpenedDataDirs = State(initialValue: false)
            _hasOpenedCustomDirs = State(initialValue: false)
        case .apps:
            _mainTab = State(initialValue: .apps)
            _selectedDataDirsTab = State(initialValue: .appDirs)
            _hasOpenedDataDirs = State(initialValue: false)
            _hasOpenedCustomDirs = State(initialValue: false)
        case .appDirs:
            _mainTab = State(initialValue: .dataDirs)
            _selectedDataDirsTab = State(initialValue: .appDirs)
            _hasOpenedDataDirs = State(initialValue: true)
            _hasOpenedCustomDirs = State(initialValue: false)
        case .toolDirs:
            _mainTab = State(initialValue: .dataDirs)
            _selectedDataDirsTab = State(initialValue: .toolDirs)
            _hasOpenedDataDirs = State(initialValue: true)
            _hasOpenedCustomDirs = State(initialValue: false)
        case .customDirs:
            _mainTab = State(initialValue: .customDirs)
            _selectedDataDirsTab = State(initialValue: .appDirs)
            _hasOpenedDataDirs = State(initialValue: false)
            _hasOpenedCustomDirs = State(initialValue: true)
        }
    }
    @State var selectedDataDirsApp: AppItem? = nil
    @State var isDataDirsScanning = false
    @State var dataDirsRefreshTrigger = 0
    @State var customDirsRefreshTrigger = 0
    @State var customDirsAddTrigger = 0
    @State var toolDirsSearchText = ""
    @State var appDataSearchText = ""
    @State var isAppDataBatchSizing = false
    @AppStorage("appDataAppListSortMode") var appDataAppListSortModeRaw = AppDataAppListSortMode.size.rawValue
    @State var customDirsSearchText = ""
    @State var isCustomDirsScanning = false
    @State var customDirsLocalCount: Int? = nil
    @State var customDirsExternalCount: Int? = nil
    @State var toolDirsLocalCount: Int? = nil
    @State var toolDirsMigratedCount: Int? = nil
    @State var appDataUnmigratedCount: Int? = nil
    @State var appDataMigratedCount: Int? = nil
    @AppStorage(MigrationPreferences.classicDataMigrationKey) var classicDataMigrationEnabled = false

    // 签名被替换的应用：启动提醒与修复面板
    @State var signatureRepairApp: AppItem? = nil
    @State var signatureRepairReminderRequest: WarningSheetRequest?
    @State var signatureRestoreSourceRequest: WarningSheetRequest?
    @State var signatureRepairReminderApps: [SignatureReplacedApp] = []
    @State var hasShownSignatureRepairReminder = false
    @State var legacyPermissionResetRequest: WarningSheetRequest?
    @State var showLegacyReadinessSheet = false
    @State var hasEvaluatedLegacyPermissionReset = false
    @ObservedObject var permissionReadiness = PermissionReadiness.shared
    @State var localAppFilter: LocalAppFilter = .all

    enum LocalAppFilter { case all, signatureReplaced }

    /// 经典模式生效：用户开启且系统版本允许
    var classicModeActive: Bool {
        classicDataMigrationEnabled && MigrationPreferences.isClassicModeSupported
    }

}
