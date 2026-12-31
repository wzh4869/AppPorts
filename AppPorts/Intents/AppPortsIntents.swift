import AppIntents
import Foundation

@available(macOS 13.0, *)
struct ExternalDriveEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "AppPorts 外置盘")
    static let defaultQuery = ExternalDriveEntityQuery()

    let id: String

    @Property(title: "外置盘名称")
    var name: String

    @Property(title: "路径")
    var path: String

    init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }

    init(drive: RegisteredExternalDrive) {
        self.init(id: drive.id, name: drive.displayName, path: drive.path)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(path)")
    }
}

@available(macOS 13.0, *)
struct ExternalDriveEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ExternalDriveEntity] {
        let wanted = Set(identifiers)
        return await AppIntentsService().availableDrives()
            .filter { wanted.contains($0.id) }
            .map(ExternalDriveEntity.init(drive:))
    }

    func suggestedEntities() async throws -> [ExternalDriveEntity] {
        await AppIntentsService().availableDrives().map(ExternalDriveEntity.init(drive:))
    }
}

@available(macOS 13.0, *)
struct ExternalDriveStatusEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "外置盘状态")
    static let defaultQuery = ExternalDriveStatusEntityQuery()

    let id: String

    @Property(title: "外置盘名称")
    var driveName: String

    @Property(title: "是否在线")
    var isOnline: Bool

    @Property(title: "是否已暂停自动挂载")
    var isPaused: Bool

    @Property(title: "文件系统")
    var fileSystem: String

    @Property(title: "可用空间")
    var availableSpace: String

    @Property(title: "总容量")
    var totalCapacity: String

    @Property(title: "已释放空间")
    var freedSpace: String

    @Property(title: "已迁移应用数")
    var migratedAppCount: Int

    @Property(title: "已挂载数据卷数")
    var mountedVolumeCount: Int

    @Property(title: "状态摘要")
    var summary: String

    init(summary: ShortcutDriveSummary) {
        self.id = summary.id
        self.driveName = summary.displayName
        self.isOnline = summary.isOnline
        self.isPaused = summary.isPaused
        self.fileSystem = summary.formatBadge
        self.availableSpace = summary.availableBytes.map { LocalizedByteCountFormatter.string(fromByteCount: $0) } ?? "—"
        self.totalCapacity = summary.totalBytes.map { LocalizedByteCountFormatter.string(fromByteCount: $0) } ?? "—"
        self.freedSpace = LocalizedByteCountFormatter.string(fromByteCount: summary.freedBytes)
        self.migratedAppCount = summary.migratedAppCount
        self.mountedVolumeCount = summary.mountedVolumeCount
        self.summary = summary.dialogSummary
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(driveName)", subtitle: "\(summary)")
    }
}

@available(macOS 13.0, *)
struct ExternalDriveStatusEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ExternalDriveStatusEntity] {
        let service = AppIntentsService()
        var results: [ExternalDriveStatusEntity] = []
        for id in identifiers {
            if let summary = try? await service.queryDriveStatus(driveID: id) {
                results.append(ExternalDriveStatusEntity(summary: summary))
            }
        }
        return results
    }

    func suggestedEntities() async throws -> [ExternalDriveStatusEntity] {
        let service = AppIntentsService()
        var results: [ExternalDriveStatusEntity] = []
        for drive in await service.availableDrives() {
            if let summary = try? await service.queryDriveStatus(driveID: drive.id) {
                results.append(ExternalDriveStatusEntity(summary: summary))
            }
        }
        return results
    }
}

@available(macOS 13.0, *)
struct EjectExternalDriveIntent: AppIntent {
    static let title: LocalizedStringResource = "安全弹出 AppPorts 外置盘"
    static let description = IntentDescription("卸载受管数据卷与映像后安全弹出指定外置盘；默认不自动退出占用应用。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "外置盘")
    var drive: ExternalDriveEntity?

    @Parameter(title: "自动温和退出占用应用", default: false)
    var gracefullyQuitBlockingApps: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AppIntentsService().ejectExternalDrive(
            driveID: drive?.id,
            gracefullyQuitBlockingApps: gracefullyQuitBlockingApps
        )
        return .result(value: result.message, dialog: IntentDialog(stringLiteral: result.message))
    }
}

@available(macOS 13.0, *)
struct QueryExternalDriveStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "查询外置盘状态与释放空间"
    static let description = IntentDescription("快速读取指定外置盘的在线状态、剩余容量与 AppPorts 释放空间。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "外置盘")
    var drive: ExternalDriveEntity?

    func perform() async throws -> some IntentResult & ReturnsValue<ExternalDriveStatusEntity> & ProvidesDialog {
        let summary = try await AppIntentsService().queryDriveStatus(driveID: drive?.id)
        let entity = ExternalDriveStatusEntity(summary: summary)
        return .result(value: entity, dialog: IntentDialog(stringLiteral: summary.dialogSummary))
    }
}

@available(macOS 13.0, *)
struct RemountDataVolumesIntent: AppIntent {
    static let title: LocalizedStringResource = "重新挂载数据卷"
    static let description = IntentDescription("尝试重新挂载已连接的外置数据卷及应用库映像。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "同时恢复已暂停的外置盘", default: false)
    var resumePausedDrives: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let result = try await AppIntentsService().remountDataVolumes(
            resumePausedDrives: resumePausedDrives
        )
        return .result(value: result.message, dialog: IntentDialog(stringLiteral: result.message))
    }
}

@available(macOS 13.0, *)
struct AppPortsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: EjectExternalDriveIntent(),
            phrases: [
                "弹出 \(.applicationName) 外置盘",
                "安全弹出 \(.applicationName) 外置盘"
            ],
            shortTitle: "安全弹出外置盘",
            systemImageName: "eject"
        )
        AppShortcut(
            intent: QueryExternalDriveStatusIntent(),
            phrases: [
                "查询 \(.applicationName) 外置盘状态",
                "查看 \(.applicationName) 释放空间"
            ],
            shortTitle: "查询外置盘状态",
            systemImageName: "externaldrive.badge.checkmark"
        )
        AppShortcut(
            intent: RemountDataVolumesIntent(),
            phrases: [
                "重新挂载 \(.applicationName) 数据卷"
            ],
            shortTitle: "重新挂载数据卷",
            systemImageName: "arrow.triangle.2.circlepath"
        )
    }
}
