import SwiftUI

// MARK: - 舞台 6：工具目录扩充至 53 项与 ~/.local 细分

@MainActor
struct ToolDirsCatalogStage: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// 是否已完成 `~/.local` 从整体不可迁移拆分为细分目录。
    @State var isLocalSplit = false
    /// 拆分后当前已插入展示的目录行数（从 4 逐条快速插入到 20，对应顶部计数 37 → 53）。
    @State var insertedCount = 0
    @State var contentVisible = true

    static let rowHeight: CGFloat = 44
    static let rowSpacing: CGFloat = 6
    static let rowStride: CGFloat = rowHeight + rowSpacing
    static let visibleWindowRows = 4
    static let viewportHeight: CGFloat =
        CGFloat(visibleWindowRows) * rowHeight + CGFloat(visibleWindowRows - 1) * rowSpacing

    enum BadgeKind {
        case none
        case recommended
        case optional
    }

    enum StatusKind {
        case nonMigratable
        case mountAction
        case local
    }

    struct DemoToolRow: Identifiable {
        let id: String
        let name: String
        let path: String
        let size: String
        let badge: BadgeKind
        let status: StatusKind
        let iconColor: Color
    }

    static var legacyLocalRow: DemoToolRow {
        DemoToolRow(
            id: "legacy-local",
            name: "~/.local",
            path: "~/.local",
            size: "26.8 GB",
            badge: .none,
            status: .nonMigratable,
            iconColor: .secondary
        )
    }

    /// `~/.local` 拆分后的 4 行起始条目，随后快速边滚边插入的 16 条新增开发/AI 工具目录（共 20 行，对应 33 → 53）。
    static var expandedStreamRows: [DemoToolRow] {
        [
            // 第 1 组：~/.local 精细拆分（4 行，对应 33 → 37）
            DemoToolRow(
                id: "opencode-storage",
                name: "OpenCode 会话数据".localized,
                path: "~/.local/share/opencode/storage",
                size: "20.1 GB",
                badge: .recommended,
                status: .mountAction,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "fnm-node",
                name: "fnm Node 版本".localized,
                path: "~/.local/share/fnm",
                size: "4.9 GB",
                badge: .recommended,
                status: .mountAction,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "local-bin",
                name: "用户命令行工具".localized,
                path: "~/.local/bin",
                size: "792 MB",
                badge: .recommended,
                status: .mountAction,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "local-lib",
                name: ".local（其余）".localized,
                path: "~/.local/lib",
                size: "1.8 GB",
                badge: .optional,
                status: .nonMigratable,
                iconColor: .secondary
            ),
            // 第 2 组：快速边滚边插入的新增开发与 AI 工具目录（16 行，计数 38 → 53）
            DemoToolRow(
                id: "cargo-registry",
                name: "Rust Cargo 缓存".localized,
                path: "~/.cargo/registry",
                size: "2.8 GB",
                badge: .recommended,
                status: .local,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "go-mod",
                name: "Go 模块缓存".localized,
                path: "~/go/pkg/mod",
                size: "6.4 GB",
                badge: .recommended,
                status: .local,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "uv-cache",
                name: "uv 包缓存".localized,
                path: "~/.cache/uv",
                size: "3.9 GB",
                badge: .recommended,
                status: .local,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "pip-cache",
                name: "pip 下载缓存".localized,
                path: "~/Library/Caches/pip",
                size: "1.6 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "homebrew-cache",
                name: "Homebrew 下载缓存".localized,
                path: "~/Library/Caches/Homebrew",
                size: "4.2 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "yarn-cache",
                name: "Yarn 缓存".localized,
                path: "~/Library/Caches/Yarn",
                size: "2.1 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "puppeteer",
                name: "Puppeteer 浏览器".localized,
                path: "~/.cache/puppeteer",
                size: "860 MB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "modelscope",
                name: "ModelScope 模型".localized,
                path: "~/.cache/modelscope",
                size: "9.4 GB",
                badge: .recommended,
                status: .local,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "lmstudio",
                name: "LM Studio 模型".localized,
                path: "~/.lmstudio/models",
                size: "14.1 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "pipx",
                name: "pipx 环境".localized,
                path: "~/.local/pipx",
                size: "520 MB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "opencode-snapshot",
                name: "OpenCode 快照".localized,
                path: "~/.local/share/opencode/snapshot",
                size: "3.4 GB",
                badge: .recommended,
                status: .local,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "antigravity-ide",
                name: "Antigravity IDE 数据".localized,
                path: "~/.gemini/antigravity-ide",
                size: "1.9 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            // 最终停驻展示的 4 条代表性大体积目录
            DemoToolRow(
                id: "rustup",
                name: "Rust 工具链".localized,
                path: "~/.rustup",
                size: "11.2 GB",
                badge: .recommended,
                status: .local,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "huggingface",
                name: "Hugging Face 模型".localized,
                path: "~/.cache/huggingface",
                size: "18.6 GB",
                badge: .recommended,
                status: .local,
                iconColor: AppPalette.warning
            ),
            DemoToolRow(
                id: "antigravity",
                name: "Antigravity 数据".localized,
                path: "~/.gemini/antigravity",
                size: "3.2 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            ),
            DemoToolRow(
                id: "workbuddy-binaries",
                name: "WorkBuddy 运行时".localized,
                path: "~/.workbuddy/binaries",
                size: "1.4 GB",
                badge: .optional,
                status: .local,
                iconColor: BoundaryConsensusStyle.mutedSlateBlue
            )
        ]
    }
}
