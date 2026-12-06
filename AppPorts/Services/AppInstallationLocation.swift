import AppKit
import SwiftUI

enum AppInstallationLocation {
    struct Failure: LocalizedError {
        var errorDescription: String? {
            "请移动 AppPorts，并从“应用程序”文件夹重新打开后，再继续此操作。".localized
        }
    }

    static func isAllowed(_ url: URL = Bundle.main.bundleURL,
                          homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        url.isFileURL && ContainerMountAgentInstaller.isInApplicationsFolder(
            url.resolvingSymlinksInPath(), homeDirectory: homeDirectory.resolvingSymlinksInPath())
    }

    static func require(_ url: URL = Bundle.main.bundleURL,
                        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        guard isAllowed(url, homeDirectory: homeDirectory) else { throw Failure() }
    }

    @MainActor
    static func confirmIfNeeded(applicationURL: URL = Bundle.main.bundleURL,
                                homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                                present: @MainActor () -> Void = presentGuidance) -> Bool {
        guard !isAllowed(applicationURL, homeDirectory: homeDirectory) else { return true }
        present()
        return false
    }

    @MainActor
    static func makeGuidanceRequest(
        onOpenApplications: @escaping () -> Void = {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
        }
    ) -> WarningSheetRequest {
        WarningSheetRequest(
            title: "请先将 AppPorts 放入“应用程序”文件夹".localized,
            icon: "folder.badge.plus",
            tint: .accentColor,
            intro: Failure().localizedDescription,
            bullets: [
                WarningBullet("checkmark.shield", "macOS 要求在受信任的“应用程序”目录中运行，才能正常迁移应用、挂载卷与同步后台代理".localized),
                WarningBullet("externaldrive", "仅浏览列表、扫描应用和将已有数据迁回本机不受此限制".localized),
                WarningBullet("arrow.right.doc.on.clipboard", "移动 AppPorts 本身不会影响已迁移的应用或外部存储数据".localized)
            ],
            documentationURL: DocumentationLink.url(page: "faststart", anchor: "install"),
            actions: [
                WarningAction("打开应用程序文件夹".localized, style: .preferred, isDefault: true, handler: onOpenApplications)
            ]
        )
    }

    @MainActor
    private static func presentGuidance() {
        WarningSheet.presentModal(makeGuidanceRequest())
    }
}
