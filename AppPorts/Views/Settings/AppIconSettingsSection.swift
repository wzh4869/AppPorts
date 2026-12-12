//
//  AppIconSettingsSection.swift
//  AppPorts
//

import SwiftUI

/// 响应式展示当前生效的 AppPorts 应用图标。
struct AppPortsBrandIconView: View {
    @ObservedObject private var appIconManager = AppIconManager.shared
    @Environment(\.appGlassTheme) private var glassTheme

    var body: some View {
        Image(nsImage: appIconManager.previewImage(for: appIconManager.selectedChoice, theme: glassTheme))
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appGlassTheme) private var glassTheme
    @Environment(\.appVisualStyle) private var visualStyle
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
                Image(nsImage: appIconManager.previewImage(for: choice, theme: glassTheme))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 60, height: 60)
                    .accessibilityHidden(true)

                Text(choice.localizedTitle(for: glassTheme))
                    .font(isSelected ? AppTypography.groupHeader : AppTypography.secondaryMedium)
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .appLiquidGlassCard(
                cornerRadius: 10,
                tint: isSelected ? .accentColor : nil,
                isHovered: isHovered
            )
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(AppIconMetrics.toolbarSemibold)
                        .foregroundStyle(glassTheme.accentColor(for: colorScheme, visualStyle: visualStyle))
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
        .accessibilityLabel(choice.localizedTitle(for: glassTheme))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 设置页中的全局液态玻璃主题选择分组（蓝色 / 透明 / 粉色 / 绿色 / 紫色）。
@MainActor
struct AppGlassThemeSettingsSection: View {
    @AppStorage(AppGlassTheme.defaultsKey) private var selectedThemeRaw = AppGlassTheme.blue.rawValue
    @AppStorage(AppVisualStyle.defaultsKey) private var visualStyleRaw = AppVisualStyle.defaultStyle.rawValue
    @ObservedObject private var languageManager = LanguageManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appVisualStyle) private var visualStyle
    @State private var hoveredTheme: AppGlassTheme?

    private var selectedTheme: AppGlassTheme {
        AppGlassTheme(rawValue: selectedThemeRaw) ?? .blue
    }

    private var selectedVisualStyle: AppVisualStyle {
        (AppVisualStyle(rawValue: visualStyleRaw) ?? AppVisualStyle.defaultStyle).effective
    }

    var body: some View {
        AppSettingsGroup(title: "液态玻璃主题".localized) {
            HStack(spacing: 10) {
                ForEach(AppGlassTheme.allCases) { theme in
                    themeChoiceButton(for: theme)
                }
            }
            .padding(AppSettingsStyle.panelInset)

            Divider()
            AppSettingsRow(
                title: "界面风格".localized,
                detail: AppVisualStyle.supportsLiquidGlass ? "" : "仅支持 macOS 26 及以上系统。".localized
            ) {
                AppSegmentedPillPicker(
                    options: AppVisualStyle.allCases.map { style in
                        let isDisabled = style == .liquidGlass && !AppVisualStyle.supportsLiquidGlass
                        return AppSegmentedPillOption(
                            value: style,
                            title: style.localizedTitle,
                            help: isDisabled ? "仅支持 macOS 26 及以上系统。".localized : style.localizedTitle,
                            isDisabled: isDisabled
                        )
                    },
                    selection: Binding(
                        get: { selectedVisualStyle },
                        set: { next in
                            guard next == .classic || AppVisualStyle.supportsLiquidGlass else { return }
                            if reduceMotion {
                                visualStyleRaw = next.rawValue
                            } else {
                                withAnimation(AppMotion.interaction) {
                                    visualStyleRaw = next.rawValue
                                }
                            }
                        }
                    )
                )
            }
        }
    }

    private func themeChoiceButton(for theme: AppGlassTheme) -> some View {
        let isSelected = selectedTheme == theme
        let isHovered = hoveredTheme == theme

        return Button {
            if reduceMotion {
                selectedThemeRaw = theme.rawValue
            } else {
                withAnimation(AppMotion.interaction) {
                    selectedThemeRaw = theme.rawValue
                }
            }
        } label: {
            VStack(spacing: 8) {
                themeSwatch(for: theme)
                Text(theme.localizedTitle)
                    .font(isSelected ? AppTypography.groupHeader : AppTypography.secondaryMedium)
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .padding(.horizontal, 6)
            .appLiquidGlassCard(
                cornerRadius: 10,
                tint: isSelected ? .accentColor : nil,
                isHovered: isHovered
            )
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(AppIconMetrics.toolbarSemibold)
                        .foregroundStyle(selectedTheme.accentColor(for: colorScheme, visualStyle: visualStyle))
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredTheme = hovering ? theme : (hoveredTheme == theme ? nil : hoveredTheme)
        }
        .accessibilityLabel(theme.localizedTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func themeSwatch(for theme: AppGlassTheme) -> some View {
        ZStack {
            Circle()
                .fill(
                    theme == .clear
                        ? (colorScheme == .dark ? Color.white.opacity(0.24) : Color.white.opacity(0.92))
                        : theme.swatchColor(for: visualStyle)
                )
            Circle()
                .strokeBorder(
                    theme == .clear
                        ? Color.primary.opacity(colorScheme == .dark ? 0.32 : 0.18)
                        : Color.white.opacity(0.38),
                    lineWidth: 1
                )
        }
        .frame(width: 24, height: 24)
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 2, y: 1)
        .accessibilityHidden(true)
    }
}
