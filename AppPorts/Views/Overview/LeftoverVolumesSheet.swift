//
//  LeftoverVolumesSheet.swift
//  AppPorts
//
//  Sheet for inspecting and selecting leftover migrated data volumes whose host
//  applications have been uninstalled, before presenting the destructive WarningSheet.
//

import SwiftUI

struct LeftoverVolumesSheet: View {
    let items: [LeftoverDataVolumeItem]
    let onCancel: () -> Void
    let onDeleteSelected: ([LeftoverDataVolumeItem]) -> Void

    @State private var selectedIDs: Set<String>

    init(
        items: [LeftoverDataVolumeItem],
        initialSelectedIDs: Set<String>? = nil,
        onCancel: @escaping () -> Void,
        onDeleteSelected: @escaping ([LeftoverDataVolumeItem]) -> Void
    ) {
        self.items = items
        self.onCancel = onCancel
        self.onDeleteSelected = onDeleteSelected
        if let initialSelectedIDs {
            _selectedIDs = State(initialValue: initialSelectedIDs)
        } else if items.count == 1, let only = items.first {
            _selectedIDs = State(initialValue: [only.id])
        } else {
            _selectedIDs = State(initialValue: [])
        }
    }

    private var selectedItems: [LeftoverDataVolumeItem] {
        items.filter { selectedIDs.contains($0.id) }
    }

    private var selectedTotalBytes: Int64 {
        selectedItems.compactMap(\.sizeBytes).reduce(0, +)
    }

    private var allSelected: Bool {
        !items.isEmpty && selectedIDs.count == items.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            selectionSummaryBar
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 10)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(items) { item in
                        volumeRow(item)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .frame(maxHeight: 320)

            Divider()
            footer
        }
        .frame(width: 560)
        .appDialogTypography()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "externaldrive.badge.minus")
                .font(.title2)
                .foregroundStyle(Color.orange)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text("管理遗留数据卷".localized)
                    .font(AppDialogTypography.title)
                Text("以下数据卷对应的应用已卸载。请选择要永久删除的数据卷；删除前会再次弹窗确认，删完后不可恢复。".localized)
                    .font(AppDialogTypography.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var selectionSummaryBar: some View {
        HStack(spacing: 10) {
            if selectedTotalBytes > 0 {
                let sizeText = LocalizedByteCountFormatter.string(fromByteCount: selectedTotalBytes)
                Text(String(format: "已选 %d / %d 项（约 %@）".localized, selectedItems.count, items.count, sizeText))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text(String(format: "已选 %d / %d 项".localized, selectedItems.count, items.count))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            Button(allSelected ? "取消全选".localized : "全选".localized) {
                if allSelected {
                    selectedIDs.removeAll()
                } else {
                    selectedIDs = Set(items.map(\.id))
                }
            }
            .buttonStyle(.link)
            .font(.system(size: 12))
        }
    }

    private func volumeRow(_ item: LeftoverDataVolumeItem) -> some View {
        let isSelected = selectedIDs.contains(item.id)
        return HStack(alignment: .center, spacing: 12) {
            Toggle(
                isOn: Binding(
                    get: { isSelected },
                    set: { checked in
                        if checked {
                            selectedIDs.insert(item.id)
                        } else {
                            selectedIDs.remove(item.id)
                        }
                    }
                )
            ) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: "\(item.displayAppName) · \(item.directoryName)")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.engineLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }
                Text(verbatim: item.shortMountPointPath)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: item.record.volumeName)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(item.formattedSize ?? "未知大小".localized)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.red.opacity(0.06) : Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isSelected ? Color.red.opacity(0.28) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected {
                selectedIDs.remove(item.id)
            } else {
                selectedIDs.insert(item.id)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            Button("取消".localized) {
                onCancel()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                onDeleteSelected(selectedItems)
            } label: {
                Text(String(format: "删除所选 (%d)".localized, selectedItems.count))
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(selectedItems.isEmpty)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}
