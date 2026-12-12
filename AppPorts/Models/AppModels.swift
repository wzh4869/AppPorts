//
//  AppModels.swift
//  AppPorts
//
//  Created by shimoko.com on 2026/2/6.
//

import Foundation

// MARK: - 数据模型

enum AppContainerKind: String, Sendable {
    case standaloneApp
    case singleAppContainer
    case appSuiteFolder
}

enum AppBodyMigrationPolicy: Equatable, Sendable {
    case standard, requiresConfirmation, localOnly

    init(bundleIdentifier: String) {
        switch bundleIdentifier {
        case "com.shimoko.AppPorts": self = .localOnly
        case "io.github.clash-verge-rev.clash-verge-rev", "com.microsoft.VSCode",
             "com.microsoft.VSCodeInsiders", "com.apple.dt.Xcode",
             "com.anthropic.claudefordesktop": self = .requiresConfirmation
        default: self = .standard
        }
    }
}

enum AppStatus {
    static let local = "本地"
    static let linked = "已链接"
    static let unlinked = "未链接"
    static let partialLinked = "部分链接"
    static let orphanedLink = "孤立链接"
    static let external = "外部"
    static let pendingMoveOut = "待迁出"

    static func localized(_ status: String) -> String {
        switch status {
        case local:
            return "本地".localized
        case linked:
            return "已迁出".localized
        case unlinked:
            return "仅在外置盘".localized
        case partialLinked:
            return "部分迁出".localized
        case orphanedLink:
            return "找不到外盘文件".localized
        case external:
            return "外部".localized
        case pendingMoveOut:
            return "待迁出".localized
        default:
            return status
        }
    }
}

/// 应用程序项目数据模型
///
/// 代表一个 macOS 应用程序的完整信息，包括基本属性、状态和特殊标识。
/// 该模型支持 Identifiable 协议用于 SwiftUI 列表显示，支持 Equatable 用于状态比较，
/// 支持 Sendable 用于跨并发域安全传递。
///
/// - Note: 该模型是不可变的（使用 let），确保数据一致性
///
/// ## 使用示例
/// ```swift
/// let app = AppItem(
///     name: "Safari.app",
///     path: URL(fileURLWithPath: "/Applications/Safari.app"),
///     status: "本地",
///     isSystemApp: true,
///     isRunning: false
/// )
/// ```
struct AppItem: Identifiable, Equatable, Sendable {
    private final class Storage: @unchecked Sendable {
        var id: String
        var name: String
        var path: URL
        var bundleURL: URL?
        var status: String
        var isSystemApp: Bool
        var isRunning: Bool
        var isAppStoreApp: Bool
        var isMASExternal: Bool
        var isIOSApp: Bool
        var isResigned: Bool
        var signatureReplaced: Bool
        var signatureCheckUnavailable: Bool
        var isElectronApp: Bool
        var isSparkleApp: Bool
        var hasSelfUpdater: Bool
        var needsLock: Bool
        var cachedBadgeLayout: AppBadgeLayout?
        var updateInspection: AppUpdateInspection?
        var updateRoute: AppUpdateRoute
        var bodyMigrationPolicy: AppBodyMigrationPolicy
        var bundleIsLocked: Bool?
        var version: String?
        var size: String?
        var sizeBytes: Int64
        var isFolder: Bool
        var containerKind: AppContainerKind
        var appCount: Int

        nonisolated init(
            id: String, name: String, path: URL, bundleURL: URL?, status: String,
            isSystemApp: Bool, isRunning: Bool, isAppStoreApp: Bool, isMASExternal: Bool,
            isIOSApp: Bool, isResigned: Bool, signatureReplaced: Bool, signatureCheckUnavailable: Bool,
            isElectronApp: Bool, isSparkleApp: Bool, hasSelfUpdater: Bool, needsLock: Bool,
            cachedBadgeLayout: AppBadgeLayout?, updateInspection: AppUpdateInspection?,
            updateRoute: AppUpdateRoute, bodyMigrationPolicy: AppBodyMigrationPolicy,
            bundleIsLocked: Bool?, version: String?, size: String?, sizeBytes: Int64,
            isFolder: Bool, containerKind: AppContainerKind, appCount: Int
        ) {
            self.id = id; self.name = name; self.path = path; self.bundleURL = bundleURL
            self.status = status; self.isSystemApp = isSystemApp; self.isRunning = isRunning
            self.isAppStoreApp = isAppStoreApp; self.isMASExternal = isMASExternal
            self.isIOSApp = isIOSApp; self.isResigned = isResigned
            self.signatureReplaced = signatureReplaced; self.signatureCheckUnavailable = signatureCheckUnavailable
            self.isElectronApp = isElectronApp; self.isSparkleApp = isSparkleApp
            self.hasSelfUpdater = hasSelfUpdater; self.needsLock = needsLock
            self.cachedBadgeLayout = cachedBadgeLayout; self.updateInspection = updateInspection
            self.updateRoute = updateRoute; self.bodyMigrationPolicy = bodyMigrationPolicy
            self.bundleIsLocked = bundleIsLocked; self.version = version
            self.size = size; self.sizeBytes = sizeBytes
            self.isFolder = isFolder; self.containerKind = containerKind; self.appCount = appCount
        }

        nonisolated init(copying o: Storage) {
            self.id = o.id; self.name = o.name; self.path = o.path; self.bundleURL = o.bundleURL
            self.status = o.status; self.isSystemApp = o.isSystemApp; self.isRunning = o.isRunning
            self.isAppStoreApp = o.isAppStoreApp; self.isMASExternal = o.isMASExternal
            self.isIOSApp = o.isIOSApp; self.isResigned = o.isResigned
            self.signatureReplaced = o.signatureReplaced; self.signatureCheckUnavailable = o.signatureCheckUnavailable
            self.isElectronApp = o.isElectronApp; self.isSparkleApp = o.isSparkleApp
            self.hasSelfUpdater = o.hasSelfUpdater; self.needsLock = o.needsLock
            self.cachedBadgeLayout = o.cachedBadgeLayout; self.updateInspection = o.updateInspection
            self.updateRoute = o.updateRoute; self.bodyMigrationPolicy = o.bodyMigrationPolicy
            self.bundleIsLocked = o.bundleIsLocked; self.version = o.version
            self.size = o.size; self.sizeBytes = o.sizeBytes
            self.isFolder = o.isFolder; self.containerKind = o.containerKind; self.appCount = o.appCount
        }
    }

    private var storage: Storage

    private mutating func set<T>(_ keyPath: ReferenceWritableKeyPath<Storage, T>, _ value: T) {
        if !isKnownUniquelyReferenced(&storage) {
            storage = Storage(copying: storage)
        }
        storage[keyPath: keyPath] = value
    }

    nonisolated private static func normalizedID(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    // MARK: - 基本属性与状态（写时复制单指针存储，降低滚动与 Diff 拷贝开销）

    var id: String { storage.id }
    var name: String { get { storage.name } set { set(\.name, newValue) } }
    var path: URL {
        get { storage.path }
        set {
            set(\.path, newValue)
            set(\.id, Self.normalizedID(for: newValue))
        }
    }
    var bundleURL: URL? { get { storage.bundleURL } set { set(\.bundleURL, newValue) } }
    var status: String { get { storage.status } set { set(\.status, newValue) } }
    var isSystemApp: Bool { get { storage.isSystemApp } set { set(\.isSystemApp, newValue) } }
    var isRunning: Bool { get { storage.isRunning } set { set(\.isRunning, newValue) } }
    var isAppStoreApp: Bool { get { storage.isAppStoreApp } set { set(\.isAppStoreApp, newValue) } }
    var isMASExternal: Bool { get { storage.isMASExternal } set { set(\.isMASExternal, newValue) } }
    var isIOSApp: Bool { get { storage.isIOSApp } set { set(\.isIOSApp, newValue) } }
    var isResigned: Bool { get { storage.isResigned } set { set(\.isResigned, newValue) } }
    var signatureReplaced: Bool { get { storage.signatureReplaced } set { set(\.signatureReplaced, newValue) } }
    var signatureCheckUnavailable: Bool { get { storage.signatureCheckUnavailable } set { set(\.signatureCheckUnavailable, newValue) } }
    var needsSignatureAttention: Bool { storage.signatureReplaced || storage.signatureCheckUnavailable }
    var isElectronApp: Bool { get { storage.isElectronApp } set { set(\.isElectronApp, newValue) } }
    var isSparkleApp: Bool { get { storage.isSparkleApp } set { set(\.isSparkleApp, newValue) } }
    var hasSelfUpdater: Bool { get { storage.hasSelfUpdater } set { set(\.hasSelfUpdater, newValue) } }
    var needsLock: Bool { get { storage.needsLock } set { set(\.needsLock, newValue) } }
    var cachedBadgeLayout: AppBadgeLayout? { get { storage.cachedBadgeLayout } set { set(\.cachedBadgeLayout, newValue) } }
    var updateInspection: AppUpdateInspection? { get { storage.updateInspection } set { set(\.updateInspection, newValue) } }
    var updateRoute: AppUpdateRoute { get { storage.updateRoute } set { set(\.updateRoute, newValue) } }
    var bodyMigrationPolicy: AppBodyMigrationPolicy { get { storage.bodyMigrationPolicy } set { set(\.bodyMigrationPolicy, newValue) } }
    var showsAppData: Bool { !storage.isFolder && storage.bodyMigrationPolicy != .localOnly }
    var bundleIsLocked: Bool? { get { storage.bundleIsLocked } set { set(\.bundleIsLocked, newValue) } }
    var hasVerifiedUpdateInspection: Bool { storage.updateInspection != nil && storage.bundleIsLocked != nil }
    var version: String? { get { storage.version } set { set(\.version, newValue) } }
    var size: String? { get { storage.size } set { set(\.size, newValue) } }
    var sizeBytes: Int64 { get { storage.sizeBytes } set { set(\.sizeBytes, newValue) } }
    var isFolder: Bool { get { storage.isFolder } set { set(\.isFolder, newValue) } }
    var containerKind: AppContainerKind { get { storage.containerKind } set { set(\.containerKind, newValue) } }
    var appCount: Int { get { storage.appCount } set { set(\.appCount, newValue) } }

    nonisolated init(
        name: String,
        path: URL,
        bundleURL: URL? = nil,
        status: String,
        isSystemApp: Bool = false,
        isRunning: Bool = false,
        isAppStoreApp: Bool = false,
        isMASExternal: Bool = false,
        isIOSApp: Bool = false,
        isResigned: Bool = false,
        signatureReplaced: Bool = false,
        signatureCheckUnavailable: Bool = false,
        isElectronApp: Bool = false,
        isSparkleApp: Bool = false,
        hasSelfUpdater: Bool = false,
        needsLock: Bool = false,
        cachedBadgeLayout: AppBadgeLayout? = nil,
        updateInspection: AppUpdateInspection? = nil,
        updateRoute: AppUpdateRoute = .unknown,
        bodyMigrationPolicy: AppBodyMigrationPolicy = .standard,
        bundleIsLocked: Bool? = nil,
        version: String? = nil,
        size: String? = nil,
        sizeBytes: Int64 = 0,
        isFolder: Bool = false,
        containerKind: AppContainerKind = .standaloneApp,
        appCount: Int = 0
    ) {
        self.storage = Storage(
            id: Self.normalizedID(for: path), name: name, path: path, bundleURL: bundleURL, status: status,
            isSystemApp: isSystemApp, isRunning: isRunning, isAppStoreApp: isAppStoreApp,
            isMASExternal: isMASExternal, isIOSApp: isIOSApp, isResigned: isResigned,
            signatureReplaced: signatureReplaced, signatureCheckUnavailable: signatureCheckUnavailable,
            isElectronApp: isElectronApp, isSparkleApp: isSparkleApp, hasSelfUpdater: hasSelfUpdater,
            needsLock: needsLock, cachedBadgeLayout: cachedBadgeLayout, updateInspection: updateInspection,
            updateRoute: updateRoute, bodyMigrationPolicy: bodyMigrationPolicy,
            bundleIsLocked: bundleIsLocked, version: version, size: size, sizeBytes: sizeBytes,
            isFolder: isFolder, containerKind: containerKind, appCount: appCount
        )
    }

    /// 用于 UI 显示的名称
    nonisolated var displayName: String {
        if storage.isFolder {
            return "%@ (%lld 个应用)".localizedFormat(storage.name, Int64(storage.appCount))
        }
        if let bundleURL = storage.bundleURL {
            return bundleURL.lastPathComponent
        }
        return storage.name
    }

    /// UI 展示图标与 bundle 元数据时使用的 URL
    nonisolated var displayURL: URL {
        storage.bundleURL ?? storage.path
    }

    /// 是否按“整个文件夹”执行迁移/还原/链接
    nonisolated var usesFolderOperation: Bool {
        storage.isFolder || storage.containerKind == .singleAppContainer
    }

    nonisolated var willMigrateToStoreDirectory: Bool {
        storage.status == AppStatus.local && storage.isAppStoreApp && !usesFolderOperation
    }

    // MARK: - Equatable 实现

    static func == (lhs: AppItem, rhs: AppItem) -> Bool {
        if lhs.storage === rhs.storage { return true }
        let l = lhs.storage
        let r = rhs.storage
        return l.id == r.id &&
            l.name == r.name &&
            l.status == r.status &&
            l.isRunning == r.isRunning &&
            l.size == r.size &&
            l.sizeBytes == r.sizeBytes &&
            l.isAppStoreApp == r.isAppStoreApp &&
            l.isMASExternal == r.isMASExternal &&
            l.isIOSApp == r.isIOSApp &&
            l.isResigned == r.isResigned &&
            l.signatureReplaced == r.signatureReplaced &&
            l.signatureCheckUnavailable == r.signatureCheckUnavailable &&
            l.isElectronApp == r.isElectronApp &&
            l.isSparkleApp == r.isSparkleApp &&
            l.hasSelfUpdater == r.hasSelfUpdater &&
            l.needsLock == r.needsLock &&
            l.cachedBadgeLayout == r.cachedBadgeLayout &&
            l.updateInspection == r.updateInspection &&
            l.updateRoute == r.updateRoute &&
            l.bodyMigrationPolicy == r.bodyMigrationPolicy &&
            l.bundleIsLocked == r.bundleIsLocked &&
            l.bundleURL == r.bundleURL &&
            l.containerKind == r.containerKind &&
            l.isSystemApp == r.isSystemApp &&
            l.isFolder == r.isFolder &&
            l.appCount == r.appCount &&
            l.version == r.version
    }
}

/// 应用列表已测量项的展示体积汇总；仅用于界面展示，不代表本机已释放空间，也不参与迁移准入判断。
struct AppListDisplaySizeSummary: Equatable {
    let bytes: Int64
    let isCalculating: Bool
    let itemCount: Int

    init(apps: [AppItem]) {
        var seen = Set<String>()
        var total: Int64 = 0
        var calculating = false
        var count = 0
        for app in apps where seen.insert(app.id).inserted {
            count += 1
            if app.size == nil {
                calculating = true
            } else {
                total += max(0, app.sizeBytes)
            }
        }
        self.bytes = total
        self.isCalculating = calculating
        self.itemCount = count
    }

    var headerText: String? {
        guard itemCount > 0 else { return nil }
        if isCalculating && bytes == 0 {
            return "计算中...".localized
        }
        var text = LocalizedByteCountFormatter.string(fromByteCount: bytes)
        if isCalculating {
            text += "（统计中）".localized
        }
        return text
    }
}

// MARK: - 错误类型

/// 应用迁移操作中可能发生的错误
///
/// 定义了应用迁移、链接创建和删除操作中可能遇到的各种错误情况。
/// 每个错误都提供了本地化的错误描述，方便向用户展示。
///
/// ## 使用示例
/// ```swift
/// do {
///     try moveApp(to: destination)
/// } catch let error as AppMoverError {
///     showAlert(error.errorDescription ?? "未知错误")
/// }
/// ```
enum AppMoverError: LocalizedError {
    
    /// 权限被拒绝
    /// - Parameter Error: 底层的系统错误信息
    /// - Note: 通常需要在"系统设置 > 隐私与安全性"中授予完全磁盘访问权限
    case permissionDenied(Error)
    
    /// 一般性错误
    /// - Parameter Error: 底层的错误详情
    case generalError(Error)
    
    /// 应用正在运行
    /// - Note: 必须先退出应用才能进行迁移或删除操作
    case appIsRunning
    
    // MARK: - LocalizedError 实现
    
    /// 提供用户友好的错误描述
    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return """
            权限不足。请前往“系统设置 > 隐私与安全性 > 完全磁盘访问权限”，\
            允许 AppPorts 访问磁盘，然后重启应用。
            """.localized
            
        case .generalError(let innerError):
            return innerError.localizedDescription
            
        case .appIsRunning:
            return "该应用正在运行。请先退出应用，然后再试。".localized
        }
    }
}

// MARK: - 签名已被替换（启动提醒）

/// 「签名已被替换」提醒使用的轻量条目，只带提醒需要的展示信息。
///
/// 该提醒不依赖完整应用扫描（体积计算、Sparkle 探测等），启动时单独查一次即可，
/// 所以不能复用 `AppItem`——那需要等首次扫描跑完。
struct SignatureReplacedApp: Identifiable, Equatable, Sendable {
    let name: String
    let bundleURL: URL?
    let path: URL

    /// 与完整扫描结果一致的稳定标识，用于记住「以后再说」。
    var dismissalKey: String { (bundleURL ?? path).standardizedFileURL.path }
    var displayName: String { bundleURL?.lastPathComponent ?? name }
    var id: String { dismissalKey }
}

extension AppItem {
    /// 完整扫描结果转成提醒条目，两种来源共用同一份提醒逻辑。
    var signatureRepairEntry: SignatureReplacedApp {
        SignatureReplacedApp(name: name, bundleURL: bundleURL, path: path)
    }
}
