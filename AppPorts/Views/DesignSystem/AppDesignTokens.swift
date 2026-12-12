import AppKit
import SwiftUI

// MARK: - 全局排版阶梯（严格 5 级字号体系：20 / 14 / 13 / 12 / 11 pt）

enum AppTypography {
    /// 1 级 · 欢迎页、关于页与引导首屏主标题（20pt Bold）
    static let heroTitle = Font.system(size: 20, weight: .bold)
    /// 2 级 · 模态弹窗标题与工作区面板主标题（14pt Semibold / Medium）
    static let sheetTitle = Font.system(size: 14, weight: .semibold)
    static let paneTitle = Font.system(size: 14, weight: .semibold)
    static let sectionTitle = paneTitle
    static let subtitleMedium = Font.system(size: 14, weight: .medium)
    /// 3 级 · 卡片标题、列表行标题、导航项与标准正文（13pt Semibold / Medium / Regular）
    static let cardTitle = Font.system(size: 13, weight: .semibold)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let body = Font.system(size: 13, weight: .regular)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    /// 4 级 · 分组小标题、次级说明、大小数值与工具栏控件文字（12pt Semibold / Medium / Regular）
    static let groupHeader = Font.system(size: 12, weight: .semibold)
    static let secondaryMedium = Font.system(size: 12, weight: .medium)
    static let secondary = Font.system(size: 12, weight: .regular)
    /// 5 级 · 路径、表头列名、状态徽章、角标与等宽文本（11pt Semibold / Medium / Regular）
    static let captionSemibold = Font.system(size: 11, weight: .semibold)
    static let captionMedium = Font.system(size: 11, weight: .medium)
    static let caption = Font.system(size: 11, weight: .regular)
    static let badge = captionMedium
    static let meta = caption
    static let metaMedium = captionMedium
    static let monoPath = Font.system(size: 11, design: .monospaced)
    static let monoCaption = monoPath
    static let monoCaptionSemibold = Font.system(size: 11, weight: .semibold, design: .monospaced)
}

// MARK: - 全局几何与控件尺寸令牌

enum AppMetrics {
    static let panelCornerRadius: CGFloat = 12
    static let cardCornerRadius: CGFloat = 10
    static let rowCornerRadius: CGFloat = 8
    static let controlCornerRadius: CGFloat = 7
    static let badgeCornerRadius: CGFloat = 5.5
    static let sheetCornerRadius: CGFloat = 16
    static let dialogCornerRadius: CGFloat = sheetCornerRadius

    static let toolbarTopPadding: CGFloat = 8
    static let toolbarBottomPadding: CGFloat = 2
    static let toolbarHeight: CGFloat = 44
    static let toolbarControlHeight: CGFloat = 34
    static let segmentedPickerHeight: CGFloat = 34
    static let tableHeaderHeight: CGFloat = 28
    static let rowActionHeight: CGFloat = 26
    static let paneFooterHeight: CGFloat = 48

    static let pageLeadingInset: CGFloat = 2
    static let pageTrailingInset: CGFloat = 8
    static let pageHorizontalInset: CGFloat = 8
    static let pageBottomInset: CGFloat = 7
    static let sheetPadding: CGFloat = 24
    static let dialogPadding: CGFloat = sheetPadding
    static let hairlineOpacity: Double = 0.08
}

// MARK: - 全局 SF Symbols 图标规格

enum AppIconMetrics {
    static let hero = Font.system(size: 28, weight: .regular)
    static let sheetHeader = Font.system(size: 18, weight: .semibold)
    static let paneHeader = Font.system(size: 15, weight: .medium)
    static let sidebar = Font.system(size: 14, weight: .medium)
    static let row = Font.system(size: 14, weight: .medium)
    static let rowLeadingContainerSize: CGFloat = 32
    static let toolbar = Font.system(size: 13, weight: .medium)
    static let toolbarSemibold = Font.system(size: 13, weight: .semibold)
    static let action = Font.system(size: 12, weight: .medium)
    static let actionSemibold = Font.system(size: 12, weight: .semibold)
    static let badge = Font.system(size: 10, weight: .semibold)
    static let chevron = Font.system(size: 9.5, weight: .semibold)
    static let micro = Font.system(size: 8.5, weight: .bold)

    static let dialogHeader: CGFloat = 18
    static let sectionHeader: CGFloat = 14
    static let inlineControl: CGFloat = 12
    static let emptyState: CGFloat = 28
}

// MARK: - 极简克制语义色盘（单主色 + 三态语义色 + 中性灰阶）

enum AppSemanticTone: Equatable, Sendable {
    /// 常态属性与辅助信息（运行中、商店、系统、iOS 应用、已重签名、本地、可选、推荐、等待中等）
    case neutral
    /// 品牌主交互态（可用更新、处理中、待迁出等关键正向状态）
    case accent
    /// 就绪与已迁移态（已链接、锁定迁移、已挂载、权限已就绪）
    case success
    /// 待关注与中间态（非锁定迁移、未链接、待挂载、已暂停、待整理、待接回、签名待检查）
    case warning
    /// 异常与危险态（孤立链接、签名已替换、卷丢失、路径冲突、错误）
    case danger

    var foreground: Color {
        switch self {
        case .neutral:
            return .secondary
        case .accent:
            return .accentColor
        case .success:
            return AppPalette.success
        case .warning:
            return AppPalette.warning
        case .danger:
            return AppPalette.danger
        }
    }

    var fill: Color {
        switch self {
        case .neutral:
            return Color.primary.opacity(0.055)
        case .accent:
            return Color.accentColor.opacity(0.11)
        case .success:
            return AppPalette.success.opacity(0.11)
        case .warning:
            return AppPalette.warning.opacity(0.12)
        case .danger:
            return AppPalette.danger.opacity(0.11)
        }
    }

    var border: Color {
        switch self {
        case .neutral:
            return Color.primary.opacity(0.10)
        case .accent:
            return Color.accentColor.opacity(0.22)
        case .success:
            return AppPalette.success.opacity(0.22)
        case .warning:
            return AppPalette.warning.opacity(0.24)
        case .danger:
            return AppPalette.danger.opacity(0.22)
        }
    }
}

enum AppPalette {
    static let success = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 74 / 255, green: 210 / 255, blue: 133 / 255, alpha: 1)
            : NSColor(srgbRed: 18 / 255, green: 128 / 255, blue: 72 / 255, alpha: 1)
    })

    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 88 / 255, green: 186 / 255, blue: 248 / 255, alpha: 1)
            : NSColor(srgbRed: 14 / 255, green: 116 / 255, blue: 184 / 255, alpha: 1)
    })

    static let danger = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 248 / 255, green: 113 / 255, blue: 113 / 255, alpha: 1)
            : NSColor(srgbRed: 204 / 255, green: 43 / 255, blue: 43 / 255, alpha: 1)
    })

    static let subtleFill = Color.primary.opacity(0.035)
    static let hairline = Color.primary.opacity(AppMetrics.hairlineOpacity)
    static let controlBorder = Color.primary.opacity(0.11)
}

// MARK: - 界面视觉模式（经典模式 / 液态玻璃模式）

enum AppVisualStyle: String, CaseIterable, Identifiable, Sendable {
    case classic
    case liquidGlass

    static let defaultsKey = "appVisualStyle"
    var id: String { rawValue }
    static var supportsLiquidGlass: Bool { if #available(macOS 26.0, *) { return true }; return false }
    static var defaultStyle: AppVisualStyle { supportsLiquidGlass ? .liquidGlass : .classic }
    var effective: AppVisualStyle { Self.supportsLiquidGlass ? self : .classic }
    var usesNativeLiquidGlass: Bool { effective == .liquidGlass }

    var localizedTitle: String {
        switch self {
        case .classic: return "经典模式".localized
        case .liquidGlass: return "液态玻璃模式".localized
        }
    }
}

// MARK: - 全局液态玻璃主题体系（默认蓝色 + 透明/白色 + 粉色 + 绿色 + 紫色）

enum AppGlassTheme: String, CaseIterable, Identifiable, Sendable {
    case blue
    case clear
    case pink
    case green
    case purple

    static let defaultsKey = "appGlassTheme"
    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .blue: return "蓝色".localized
        case .clear: return "透明".localized
        case .pink: return "粉色".localized
        case .green: return "绿色".localized
        case .purple: return "紫色".localized
        }
    }

    /// 主题预览色点与图标色（两种模式下始终保持原本清透色相）。
    var swatchColor: Color { swatchColor(for: .liquidGlass) }

    func swatchColor(for visualStyle: AppVisualStyle) -> Color {
        switch self {
        case .blue: return Color(.sRGB, red: 0.00, green: 0.48, blue: 1.00)
        case .clear: return Color(.sRGB, white: 0.96)
        case .pink: return Color(.sRGB, red: 0.95, green: 0.26, blue: 0.55)
        case .green: return Color(.sRGB, red: 0.12, green: 0.70, blue: 0.40)
        case .purple: return Color(.sRGB, red: 0.54, green: 0.30, blue: 0.94)
        }
    }

    /// 全局强调文字、图标与按钮前景色（注入 SwiftUI `.accentColor`，保持原本清透 5 色）。
    func accentColor(for scheme: ColorScheme, visualStyle: AppVisualStyle = .liquidGlass) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .blue: return isDark ? Color(.sRGB, red: 0.28, green: 0.65, blue: 1.00) : Color(.sRGB, red: 0.00, green: 0.46, blue: 0.98)
        case .clear: return .primary
        case .pink: return isDark ? Color(.sRGB, red: 1.00, green: 0.44, blue: 0.68) : Color(.sRGB, red: 0.86, green: 0.19, blue: 0.48)
        case .green: return isDark ? Color(.sRGB, red: 0.28, green: 0.84, blue: 0.55) : Color(.sRGB, red: 0.08, green: 0.58, blue: 0.33)
        case .purple: return isDark ? Color(.sRGB, red: 0.72, green: 0.54, blue: 1.00) : Color(.sRGB, red: 0.47, green: 0.24, blue: 0.88)
        }
    }

    /// 原生控件（开关、复选框、焦点环、borderedProminent）使用的 `.tint` 颜色。
    func swiftUITint(for scheme: ColorScheme, visualStyle: AppVisualStyle = .liquidGlass) -> Color {
        if self == .clear {
            return scheme == .dark ? Color(.sRGB, white: 0.68) : Color(.sRGB, white: 0.42)
        }
        return accentColor(for: scheme, visualStyle: visualStyle)
    }

    /// 侧栏磁盘容量条与任务进度条填充色（经典模式下采用明亮饱满的纯色）。
    func progressTint(for scheme: ColorScheme, visualStyle: AppVisualStyle = .liquidGlass) -> Color {
        guard visualStyle == .classic else { return swiftUITint(for: scheme) }
        let isDark = scheme == .dark
        switch self {
        case .blue: return isDark ? Color(.sRGB, red: 0.12, green: 0.56, blue: 1.00) : Color(.sRGB, red: 0.00, green: 0.48, blue: 1.00)
        case .clear: return isDark ? Color(.sRGB, red: 0.76, green: 0.78, blue: 0.82) : Color(.sRGB, red: 0.32, green: 0.34, blue: 0.38)
        case .pink: return isDark ? Color(.sRGB, red: 0.98, green: 0.38, blue: 0.63) : Color(.sRGB, red: 0.95, green: 0.28, blue: 0.56)
        case .green: return isDark ? Color(.sRGB, red: 0.22, green: 0.78, blue: 0.50) : Color(.sRGB, red: 0.12, green: 0.70, blue: 0.40)
        case .purple: return isDark ? Color(.sRGB, red: 0.64, green: 0.44, blue: 1.00) : Color(.sRGB, red: 0.54, green: 0.31, blue: 0.94)
        }
    }

    /// 统一的选中行、侧栏导航、目标存储卡片与强调胶囊玻璃染色。
    func surfaceGlassTint(for scheme: ColorScheme, visualStyle: AppVisualStyle = .liquidGlass) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .blue: return isDark ? Color(.sRGB, red: 0.08, green: 0.54, blue: 1.00) : Color(.sRGB, red: 0.00, green: 0.48, blue: 1.00)
        case .clear: return isDark ? Color.white : Color.primary
        case .pink: return isDark ? Color(.sRGB, red: 1.00, green: 0.36, blue: 0.62) : Color(.sRGB, red: 0.95, green: 0.26, blue: 0.55)
        case .green: return isDark ? Color(.sRGB, red: 0.22, green: 0.80, blue: 0.50) : Color(.sRGB, red: 0.12, green: 0.70, blue: 0.40)
        case .purple: return isDark ? Color(.sRGB, red: 0.66, green: 0.46, blue: 1.00) : Color(.sRGB, red: 0.54, green: 0.30, blue: 0.94)
        }
    }

    /// 统一的二级液态玻璃表层透明度（侧栏选中项、目标存储卡、列表选中行、顶栏强调按钮完全一致）。
    func surfaceGlassOpacity(for scheme: ColorScheme, isHovered: Bool = false) -> Double {
        let isDark = scheme == .dark
        if self == .clear {
            return isDark ? (isHovered ? 0.18 : 0.13) : (isHovered ? 0.085 : 0.055)
        }
        return isDark ? (isHovered ? 0.30 : 0.26) : (isHovered ? 0.20 : 0.16)
    }

    /// 经典模式下主操作按钮（底部主按钮、行内「迁移」按钮、顶栏强调按钮）的明亮饱满纯色填充。
    func classicPrimaryButtonFill(for scheme: ColorScheme, isHovered: Bool = false) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .blue:
            return isDark
                ? (isHovered ? Color(.sRGB, red: 0.18, green: 0.58, blue: 1.00) : Color(.sRGB, red: 0.08, green: 0.52, blue: 1.00))
                : (isHovered ? Color(.sRGB, red: 0.00, green: 0.41, blue: 0.91) : Color(.sRGB, red: 0.00, green: 0.48, blue: 1.00))
        case .clear:
            return isDark
                ? (isHovered ? Color(.sRGB, red: 0.96, green: 0.97, blue: 0.98) : Color(.sRGB, red: 0.90, green: 0.91, blue: 0.93))
                : (isHovered ? Color(.sRGB, red: 0.10, green: 0.11, blue: 0.14) : Color(.sRGB, red: 0.18, green: 0.19, blue: 0.22))
        case .pink:
            return isDark
                ? (isHovered ? Color(.sRGB, red: 1.00, green: 0.42, blue: 0.66) : Color(.sRGB, red: 0.96, green: 0.34, blue: 0.60))
                : (isHovered ? Color(.sRGB, red: 0.88, green: 0.21, blue: 0.50) : Color(.sRGB, red: 0.95, green: 0.28, blue: 0.56))
        case .green:
            return isDark
                ? (isHovered ? Color(.sRGB, red: 0.26, green: 0.82, blue: 0.54) : Color(.sRGB, red: 0.18, green: 0.76, blue: 0.47))
                : (isHovered ? Color(.sRGB, red: 0.09, green: 0.62, blue: 0.35) : Color(.sRGB, red: 0.12, green: 0.70, blue: 0.40))
        case .purple:
            return isDark
                ? (isHovered ? Color(.sRGB, red: 0.67, green: 0.46, blue: 1.00) : Color(.sRGB, red: 0.60, green: 0.38, blue: 0.98))
                : (isHovered ? Color(.sRGB, red: 0.47, green: 0.24, blue: 0.86) : Color(.sRGB, red: 0.54, green: 0.31, blue: 0.94))
        }
    }

    /// 底部主操作按钮（如「迁移到外部」）的高通透 `Glass.clear` 染色。
    func primaryCTAGlassTint(for scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .blue: return isDark ? Color(.sRGB, red: 0.08, green: 0.50, blue: 1.00) : Color(.sRGB, red: 0.00, green: 0.44, blue: 1.00)
        case .clear: return isDark ? Color.white : Color.primary
        case .pink: return isDark ? Color(.sRGB, red: 0.98, green: 0.34, blue: 0.60) : Color(.sRGB, red: 0.90, green: 0.22, blue: 0.50)
        case .green: return isDark ? Color(.sRGB, red: 0.16, green: 0.74, blue: 0.45) : Color(.sRGB, red: 0.08, green: 0.64, blue: 0.36)
        case .purple: return isDark ? Color(.sRGB, red: 0.62, green: 0.42, blue: 0.98) : Color(.sRGB, red: 0.50, green: 0.26, blue: 0.90)
        }
    }

    func primaryCTAOpacity(for scheme: ColorScheme, isHovered: Bool = false) -> Double {
        let isDark = scheme == .dark
        switch self {
        case .clear: return isDark ? (isHovered ? 0.25 : 0.18) : (isHovered ? 0.13 : 0.08)
        case .green: return isDark ? (isHovered ? 0.68 : 0.58) : (isHovered ? 0.74 : 0.64)
        case .blue, .pink, .purple: return isDark ? (isHovered ? 0.68 : 0.58) : (isHovered ? 0.72 : 0.62)
        }
    }

    func primaryCTAForeground(for scheme: ColorScheme, visualStyle: AppVisualStyle = .liquidGlass) -> Color {
        if visualStyle == .classic, self == .clear {
            return scheme == .dark ? .black : .white
        }
        return self == .clear ? .primary : .white
    }

    /// 实心主题色底（如侧栏数字角标、行操作按钮悬停态）上的高对比前景字色。
    func solidAccentForeground(for scheme: ColorScheme) -> Color {
        (self == .clear && scheme == .dark) ? .black : .white
    }

    /// 主工作区画布叠加的极淡主题氛围色（保持页面通透明亮且与液态玻璃色温统一）。
    func canvasTintOverlay(for scheme: ColorScheme, visualStyle: AppVisualStyle = .liquidGlass) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .clear: return .clear
        case .blue: return surfaceGlassTint(for: scheme, visualStyle: visualStyle).opacity(isDark ? 0.045 : 0.032)
        case .pink: return surfaceGlassTint(for: scheme, visualStyle: visualStyle).opacity(isDark ? 0.045 : 0.035)
        case .green: return surfaceGlassTint(for: scheme, visualStyle: visualStyle).opacity(isDark ? 0.042 : 0.032)
        case .purple: return surfaceGlassTint(for: scheme, visualStyle: visualStyle).opacity(isDark ? 0.048 : 0.032)
        }
    }

    /// 侧边栏浮层底板的极微弱同源氛围色。
    func sidebarAmbientTint(for scheme: ColorScheme) -> Color {
        guard self != .clear else { return .clear }
        return surfaceGlassTint(for: scheme).opacity(scheme == .dark ? 0.035 : 0.025)
    }
}

private struct AppGlassThemeKey: EnvironmentKey {
    static let defaultValue: AppGlassTheme = .blue
}

private struct AppVisualStyleKey: EnvironmentKey {
    static let defaultValue: AppVisualStyle = AppVisualStyle.defaultStyle
}

extension EnvironmentValues {
    var appGlassTheme: AppGlassTheme {
        get { self[AppGlassThemeKey.self] }
        set { self[AppGlassThemeKey.self] = newValue }
    }

    var appVisualStyle: AppVisualStyle {
        get { self[AppVisualStyleKey.self] }
        set { self[AppVisualStyleKey.self] = newValue }
    }
}

struct AppGlassThemeEnvironmentModifier: ViewModifier {
    @AppStorage(AppGlassTheme.defaultsKey) private var themeRaw = AppGlassTheme.blue.rawValue
    @AppStorage(AppVisualStyle.defaultsKey) private var visualStyleRaw = AppVisualStyle.defaultStyle.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var theme: AppGlassTheme {
        AppGlassTheme(rawValue: themeRaw) ?? .blue
    }

    private var visualStyle: AppVisualStyle {
        (AppVisualStyle(rawValue: visualStyleRaw) ?? AppVisualStyle.defaultStyle).effective
    }

    func body(content: Content) -> some View {
        content
            .environment(\.appGlassTheme, theme)
            .environment(\.appVisualStyle, visualStyle)
            .tint(theme.swiftUITint(for: colorScheme, visualStyle: visualStyle))
            .accentColor(theme.accentColor(for: colorScheme, visualStyle: visualStyle))
            .onChange(of: themeRaw) { newRaw in
                let next = AppGlassTheme(rawValue: newRaw) ?? .blue
                AppIconManager.shared.applyGlassTheme(next)
            }
            .onAppear {
                AppIconManager.shared.applyGlassTheme(theme)
            }
    }
}
