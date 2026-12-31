import SwiftUI

/// The sheet retains the validated plan, so a rescan cannot redirect a confirmed action.
struct ExternalDisposalPrompt: Sendable {
    private let title: String
    private let name: String
    private let path: URL
    private let status: String
    private let size: String?
    private let execute: @Sendable () async throws -> Void

    // Keep directory enumeration and portal inspection off the UI thread.
    static func application(_ app: AppItem, library: URL, local: URL, additional: [URL]) async throws -> Self {
        let plan = try ExternalAppDisposal.prepare(app, library: library, localApps: local, additionalLocalApps: additional)
        return Self(title: "删除外部应用".localized, name: app.displayName, path: app.path,
                    status: AppStatus.localized(app.status), size: app.size) { try await plan.execute() }
    }

    static func directory(_ entry: CustomDirEntry) async throws -> Self {
        let plan = try CustomDirectoryDisposal.prepare(entry.config)
        return Self(title: "删除外部数据并移除记录".localized, name: entry.name, path: entry.url,
                    status: CustomDirStatus.localized(entry.status), size: entry.size) { try await plan.execute() }
    }

    @MainActor
    static func present(
        prepare: @escaping @Sendable () async throws -> Self,
        isCurrent: @escaping () -> Bool,
        show: @escaping (WarningSheetRequest) -> Void,
        onSuccess: @escaping () throws -> Void,
        onFailure: @escaping (String) -> Void
    ) {
        perform(publishChanges: false, onFailure: onFailure) {
            guard isCurrent() else { throw ExternalDisposalError.unsafeTarget }
            let prompt = try await Task.detached(priority: .utility) { try await prepare() }.value
            guard !Task.isCancelled, isCurrent() else { return }
            show(prompt.warning {
                perform(publishChanges: true, onFailure: onFailure) {
                    guard isCurrent() else { throw ExternalDisposalError.unsafeTarget }
                    try await prompt.execute()
                    try onSuccess()
                    AppLogger.shared.logContext("外部项目清理完成", details: [("path", prompt.path.path)])
                }
            })
        }
    }

    @MainActor
    private static func perform(publishChanges: Bool, onFailure: @escaping (String) -> Void,
                                operation: @escaping @MainActor () async throws -> Void) {
        let state = AppOperationState.shared
        guard let token = state.begin() else {
            onFailure("其他操作正在进行，请稍后重试。".localized)
            return
        }
        state.startTask(for: token) {
            defer { state.finish(token, publishRecordsChange: publishChanges) }
            do {
                try await operation()
            } catch {
                AppLogger.shared.logError("外部项目清理失败", error: error)
                onFailure(error.localizedDescription)
            }
        }
    }

    private func warning(confirm: @escaping () -> Void) -> WarningSheetRequest {
        WarningSheetRequest(
            title: title, intro: name,
            bullets: [WarningBullet("folder", path.path), WarningBullet("link", status),
                      WarningBullet("internaldrive", size ?? "未知大小".localized)],
            actions: [WarningAction("移入废纸篓".localized, style: .destructive, handler: confirm)]
        )
    }
}
