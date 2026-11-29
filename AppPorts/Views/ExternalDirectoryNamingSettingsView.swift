//
//  ExternalDirectoryNamingSettingsView.swift
//  AppPorts
//

import SwiftUI

/// 设置页里的「外置目录名」区域：允许自定义各类型数据在外置盘上的分类目录名。
///
/// 设计要点：
/// - 编辑走草稿（`drafts`），点“保存”才落库，避免边输入边改变路径解析结果；
/// - 只影响之后的新迁移，已有迁移记录里的绝对路径不会被回写或重算；
/// - 如果新名字的目录还不存在、旧名字的目录已在用，解析会自动回退到旧名字，
///   所以改名不会让现存的「已链接 / 待接回」误判成丢失。
struct ExternalDirectoryNamingSettingsView: View {
    @State private var drafts: [DataDirType: String] = [:]
    @State private var savedNotice: String?

    private var invalidTypes: [DataDirType] {
        DataDirType.allCases.filter { type in
            guard let draft = drafts[type] else { return false }
            return ExternalDirectoryNaming.validationMessage(for: draft) != nil
        }
    }

    private var hasChanges: Bool {
        DataDirType.allCases.contains { type in
            let draft = drafts[type] ?? ""
            return draft != ExternalDirectoryNaming.displayName(for: type)
        }
    }

    var body: some View {
        AppSettingsSection(title: "外置目录名".localized) {
            VStack(alignment: .leading, spacing: AppSettingsStyle.sectionGap) {
                Text("只影响之后的新迁移，已有的迁移关系不会被改动。".localized)
                    .font(AppSettingsStyle.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(DataDirType.allCases, id: \.self) { type in
                    row(for: type)
                }

                HStack(spacing: AppSettingsStyle.rowGap) {
                    Button("保存".localized) { save() }
                        .disabled(!hasChanges || !invalidTypes.isEmpty)
                    Button("恢复默认".localized) { resetAll() }
                        .disabled(!DataDirType.allCases.contains { ExternalDirectoryNaming.isCustomized($0) })
                    Spacer()
                    if let savedNotice {
                        Text(savedNotice)
                            .font(AppSettingsStyle.secondaryFont)
                            .foregroundStyle(.secondary)
                    }
                }

                // TODO: 目前改名只对新迁移生效。后续可增加「批量把现存外置目录改名到
                // 新名称」的异步迁移任务：逐条读回迁移记录、校验卷与软链，在同一任务
                // 内改名并回写记录，失败可回滚。
                Text("后续将支持把已有目录批量改名。".localized)
                    .font(AppSettingsStyle.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: loadDrafts)
    }

    @ViewBuilder
    private func row(for type: DataDirType) -> some View {
        let draft = drafts[type] ?? ""
        let message = ExternalDirectoryNaming.validationMessage(for: draft)

        VStack(alignment: .leading, spacing: AppSettingsStyle.relatedGap) {
            HStack(alignment: .firstTextBaseline, spacing: AppSettingsStyle.rowGap) {
                Text(type.localizedTitle)
                    .font(AppSettingsStyle.secondaryFont)
                    .frame(width: 130, alignment: .leading)

                // 占位符展示该类型的默认目录名，方便看出“现在用的是什么”。
                TextField(type.defaultExternalDirectoryName, text: binding(for: type))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .help("不能包含斜杠或冒号，不能以点开头，首尾不能有空白。".localized)

                if ExternalDirectoryNaming.isCustomized(type) {
                    Button("恢复默认".localized) {
                        ExternalDirectoryNaming.reset(type)
                        loadDrafts()
                        savedNotice = "已保存".localized
                    }
                    .buttonStyle(.link)
                    .fixedSize()
                }

                Spacer()
            }

            if let message {
                Text(message)
                    .font(AppSettingsStyle.secondaryFont)
                    .foregroundStyle(AppSettingsStyle.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 130 + AppSettingsStyle.rowGap)
            }
        }
    }

    private func binding(for type: DataDirType) -> Binding<String> {
        Binding(
            get: { drafts[type] ?? ExternalDirectoryNaming.displayName(for: type) },
            set: { drafts[type] = $0 }
        )
    }

    private func loadDrafts() {
        var values: [DataDirType: String] = [:]
        for type in DataDirType.allCases {
            values[type] = ExternalDirectoryNaming.displayName(for: type)
        }
        drafts = values
        savedNotice = nil
    }

    private func save() {
        for type in DataDirType.allCases {
            guard let draft = drafts[type] else { continue }
            ExternalDirectoryNaming.setDirectoryName(draft, for: type)
        }
        loadDrafts()
        savedNotice = "已保存".localized
    }

    private func resetAll() {
        ExternalDirectoryNaming.resetAll()
        loadDrafts()
        savedNotice = "已保存".localized
    }
}
