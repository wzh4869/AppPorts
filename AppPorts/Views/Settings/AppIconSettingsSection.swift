//
//  AppIconSettingsSection.swift
//  AppPorts
//

import SwiftUI

/// 响应式展示当前生效的 AppPorts 应用图标。
struct AppPortsBrandIconView: View {
    @ObservedObject private var appIconManager = AppIconManager.shared

    var body: some View {
        Image(nsImage: appIconManager.currentIconImage)
            .resizable()
            .aspectRatio(contentMode: .fit)
    }
}

/// 设置页中的应用图标选择分组。
@MainActor
struct AppIconSettingsSection: View {
    @ObservedObject private var appIconManager: AppIconManager
    @ObservedObject private var languageManager = LanguageManager.shared

    init(appIconManager: AppIconManager? = nil) {
        self.appIconManager = appIconManager ?? .shared
    }

    var body: some View {
        AppSettingsGroup(title: "应用图标".localized) {
            AppIconPickerView(appIconManager: appIconManager)
                .padding(AppSettingsStyle.panelInset)
        }
    }
}

/// 可复用的四选一应用图标选择视图，供设置页、欢迎引导页与新版本说明复用。
@MainActor
struct AppIconPickerView: View {
    @ObservedObject private var appIconManager: AppIconManager
    @ObservedObject private var languageManager = LanguageManager.shared
    @State private var hoveredChoice: AppIconChoice?
    private let showsFootnote: Bool

    init(appIconManager: AppIconManager? = nil, showsFootnote: Bool = true) {
        self.appIconManager = appIconManager ?? .shared
        self.showsFootnote = showsFootnote
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ForEach(AppIconChoice.allCases) { choice in
                    iconChoiceButton(for: choice)
                }
            }

            if showsFootnote, appIconManager.bundleIconPersistenceDegraded {
                Text("仅在应用运行时生效；退出后，访达中仍显示默认图标。".localized)
                    .font(AppSettingsStyle.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func iconChoiceButton(for choice: AppIconChoice) -> some View {
        let isSelected = appIconManager.selectedChoice == choice
        let isHovered = hoveredChoice == choice

        return Button {
            appIconManager.select(choice)
        } label: {
            VStack(spacing: 8) {
                Image(nsImage: appIconManager.previewImage(for: choice))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 60, height: 60)
                    .accessibilityHidden(true)

                Text(choice.localizedTitle)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tileBackground(isSelected: isSelected, isHovered: isHovered))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? Color.accentColor
                            : Color.primary.opacity(isHovered ? 0.16 : 0.08),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(7)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredChoice = hovering ? choice : (hoveredChoice == choice ? nil : hoveredChoice)
        }
        .accessibilityLabel(choice.localizedTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func tileBackground(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return Color.accentColor.opacity(0.08)
        }
        if isHovered {
            return Color.primary.opacity(0.045)
        }
        return Color.primary.opacity(0.02)
    }
}
