import AppKit
import SwiftUI

@MainActor
final class PortableAssetModel: ObservableObject {
    static let shared = PortableAssetModel()
    @Published private(set) var candidates: [AdoptionCandidate] = []
    @Published private(set) var loading = false
    @Published private(set) var activeName: String?
    @Published var feedback: [String] = []
    private var task: Task<Void, Never>?
    private let operations = AppOperationState.shared
    private let ejection = DiskEjectionController.shared

    private lazy var owner: UUID = {
        let key = "portableAssetOwner"
        if let stored = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: stored) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }()

    func refresh() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        task?.cancel()
        loading = false
        guard !operations.isBusy, !ejection.isWorking, !ejection.isRequestingEjection else { return }
        loading = true
        task = Task(priority: .utility) {
            defer { if !Task.isCancelled { loading = false } }
            do {
                try await Task.sleep(nanoseconds: 400_000_000)
                let next = try await AssetDiscovery.scan(owner: owner, home: FileManager.default.homeDirectoryForCurrentUser,
                                                        allowWrite: true)
                try Task.checkCancellation()
                candidates = next
            } catch {
                guard !Task.isCancelled else { return }
                candidates = []
                AppLogger.shared.logError("扫描随盘资产失败", error: error)
            }
        }
    }

    func adopt(_ items: [AdoptionCandidate], passwords: [String: String], onRefresh: @escaping () -> Void) {
        guard !items.isEmpty, !loading, !ejection.isWorking,
              let token = operations.begin() else { return }
        feedback = []
        operations.startTask(for: token) { [self] in
            var restored = Set<String>()
            defer {
                activeName = nil
                candidates.removeAll { restored.contains($0.id) }
                operations.finish(token)
                if !restored.isEmpty {
                    CustomDirConfigStore.shared.reloadSavedConfigs()
                    AppLibraryAgentSync.shared.selectionDidChange()
                    onRefresh()
                }
                refresh()
            }
            for item in items {
                if Task.isCancelled { break }
                activeName = item.asset.name
                do {
                    guard !ejection.suppressesVolumeAccess(at: item.root) else { throw AssetError.invalid }
                    try await AssetAdoption().adopt(item, passphrase: passwords[item.id])
                    ExternalDriveRegistry.shared.register(url: item.root, volumeUUID: item.diskUUID,
                        updatePathIfMatched: false, hasMigratedContent: true)
                    restored.insert(item.id)
                } catch {
                    feedback.append(item.asset.name + " · " + error.localizedDescription)
                }
            }
            feedback.insert("已认领 %lld / %lld 项".localizedFormat(Int64(restored.count), Int64(items.count)), at: 0)
        }
    }
}

/// Keep the manifest current even while another tab is selected.
struct PortableAssetObserver: View {
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var ejection = DiskEjectionController.shared
    private let workspace = NSWorkspace.shared.notificationCenter

    var body: some View {
        Color.clear
            .onAppear { PortableAssetModel.shared.refresh() }
            .onChange(of: operations.recordsRevision) { _ in PortableAssetModel.shared.refresh() }
            .onChange(of: operations.isBusy) { _ in PortableAssetModel.shared.refresh() }
            .onChange(of: ejection.isWorking) { _ in PortableAssetModel.shared.refresh() }
            .onChange(of: ejection.yieldRevision) { _ in PortableAssetModel.shared.refresh() }
            .onReceive(workspace.publisher(for: NSWorkspace.didMountNotification)) { _ in PortableAssetModel.shared.refresh() }
            .onReceive(workspace.publisher(for: NSWorkspace.didUnmountNotification)) { _ in PortableAssetModel.shared.refresh() }
            .onReceive(workspace.publisher(for: NSWorkspace.didRenameVolumeNotification)) { _ in PortableAssetModel.shared.refresh() }
    }
}

struct PortableAssetCard: View {
    let onRefresh: () -> Void
    @ObservedObject private var model = PortableAssetModel.shared
    @ObservedObject private var operations = AppOperationState.shared
    @ObservedObject private var ejection = DiskEjectionController.shared
    @State private var selection: Set<String> = []
    @State private var passwords: [String: String] = [:]
    @State private var confirming = false

    private var selected: [AdoptionCandidate] { model.candidates.filter { selection.contains($0.id) } }
    private var blocked: Bool { operations.isBusy || ejection.isWorking || model.loading }

    var body: some View {
        if !model.candidates.isEmpty || !model.feedback.isEmpty {
            AppSettingsGroup(title: "发现历史资产".localized, badge: "BETA") {
                if let name = model.activeName {
                    ProgressView().controlSize(.small)
                    Text(name).lineLimit(1)
                } else if !model.candidates.isEmpty {
                    Button("认领所选项目…".localized) { confirming = true }
                        .disabled(blocked || selected.isEmpty || selected.contains {
                            $0.asset.encrypted == true && passwords[$0.id, default: ""].isEmpty
                        })
                }
            } content: {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.candidates) { candidate in
                        row(candidate).disabled(blocked)
                    }
                    if !model.feedback.isEmpty {
                        HStack(alignment: .top) {
                            Text(model.feedback.joined(separator: "\n")).textSelection(.enabled)
                            Spacer()
                            Button("关闭".localized) { model.feedback = [] }
                        }
                    }
                }
                .padding(12)
            }
            .onChange(of: model.candidates.map { $0.id }) { ids in
                selection.formIntersection(ids)
                passwords = passwords.filter { selection.contains($0.key) }
                confirming = false
            }
            .onDisappear { passwords.removeAll() }
            .alert("认领所选项目？".localized, isPresented: $confirming) {
                Button("取消".localized, role: .cancel) { }
                Button("认领".localized) {
                    model.adopt(selected, passwords: passwords, onRefresh: onRefresh)
                    passwords.removeAll()
                    selection.removeAll()
                }
            } message: {
                Text("仅认领来自可信磁盘的项目。将重建本机入口，跳过已有内容。".localized)
            }
        }
    }

    private func row(_ item: AdoptionCandidate) -> some View {
        let path = item.asset.relativeTarget ?? item.asset.volumeName ?? ""
        let route = item.root.lastPathComponent + " / " + path + " → " + item.asset.local
        return VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(get: { selection.contains(item.id) }, set: { checked in
                if checked { selection.insert(item.id) }
                else { selection.remove(item.id); passwords[item.id] = nil }
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.asset.name).fontWeight(.medium)
                    Text(route)
                        .foregroundStyle(.secondary).font(.caption).textSelection(.enabled)
                }
            }.toggleStyle(.checkbox)
            if item.asset.encrypted == true && selection.contains(item.id) {
                SecureField("密码".localized, text: Binding(get: { passwords[item.id] ?? "" },
                                                        set: { passwords[item.id] = $0 }))
            }
        }
    }
}
