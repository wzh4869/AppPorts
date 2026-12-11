import AppKit
import SwiftUI

// MARK: - 全局排版阶梯（5 级字号体系）

enum AppTypography {
    /// 欢迎页与关于页首屏主标题（20pt Bold）
    static let heroTitle = Font.system(size: 20, weight: .bold)
    /// 模态弹窗标题与核心分组主标题（15pt Semibold）
    static let sheetTitle = Font.system(size: 15, weight: .semibold)
    /// 工作区面板标题（14pt Semibold）
    static let paneTitle = Font.system(size: 14, weight: .semibold)
    static let sectionTitle = paneTitle
    /// 卡片与子分组标题（13pt Semibold）
    static let cardTitle = Font.system(size: 13, weight: .semibold)
    /// 全应用列表行主标题与导航主项（13pt Medium）
    static let rowTitle = Font.system(size: 13, weight: .medium)
    /// 标准正文、表单文字与弹窗段落（13pt Regular）
    static let body = Font.system(size: 13, weight: .regular)
    /// 强调型正文与主操作按钮文案（13pt Medium）
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    /// 次级说明、大小数值与工具栏控件文字（12pt Regular）
    static let secondary = Font.system(size: 12, weight: .regular)
    /// 工具栏分段切换、排序筛选按钮与行内按钮（12pt Medium）
    static let secondaryMedium = Font.system(size: 12, weight: .medium)
    /// 分组小标题（12pt Semibold）
    static let groupHeader = Font.system(size: 12, weight: .semibold)
    /// 路径、副标题与底部统计辅助文案（11pt Regular）
    static let caption = Font.system(size: 11, weight: .regular)
    /// 表头列名、状态徽章与紧凑提示（11pt Medium）
    static let captionMedium = Font.system(size: 11, weight: .medium)
    /// 计数角标与分组徽标（11pt Semibold）
    static let captionSemibold = Font.system(size: 11, weight: .semibold)
    /// 辅助元数据与次要提示（11.5pt Regular / Medium）
    static let meta = Font.system(size: 11.5, weight: .regular)
    static let metaMedium = Font.system(size: 11.5, weight: .medium)
    /// 徽章与胶囊文案（11pt Medium）
    static let badge = captionMedium
    /// 路径详情等宽字体（11.5pt / 11pt Monospaced）
    static let monoPath = Font.system(size: 11.5, design: .monospaced)
    static let monoCaption = Font.system(size: 11, design: .monospaced)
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
    static let toolbar = Font.system(size: 13, weight: .medium)
    static let sidebar = Font.system(size: 14, weight: .medium)
    static let paneHeader = Font.system(size: 15, weight: .medium)
    static let sheetHeader = Font.system(size: 18, weight: .semibold)
    static let row = Font.system(size: 14, weight: .medium)
    static let rowLeadingContainerSize: CGFloat = 32
    static let action = Font.system(size: 11.5, weight: .medium)
    static let badge = Font.system(size: 9.5, weight: .semibold)
    static let chevron = Font.system(size: 9.5, weight: .semibold)

    static let dialogHeader: CGFloat = 18
    static let sectionHeader: CGFloat = 14
    static let inlineControl: CGFloat = 11.5
    static let emptyState: CGFloat = 26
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
            ? NSColor(srgbRed: 245 / 255, green: 174 / 255, blue: 66 / 255, alpha: 1)
            : NSColor(srgbRed: 180 / 255, green: 98 / 255, blue: 10 / 255, alpha: 1)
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
