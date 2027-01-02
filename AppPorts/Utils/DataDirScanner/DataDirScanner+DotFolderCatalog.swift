import Foundation

extension DataDirScanner {
    /// 内置工具目录清单，按领域分组组装。
    ///
    /// 约束由 `DataDirScannerTests` 守护：
    /// - 各条目的末段目录名不得重复，避免外置工具槽位冲突；
    /// - 条目之间不得父子嵌套（例如不单列 `.npm/_npx`，不与 `.cache/uv` 并列 `.local/share/uv`）。
    static let knownDotFolders: [KnownDotFolder] = [
        packageAndToolchainFolders,
        aiModelAndDatasetFolders,
        aiAssistantFolders,
        editorAndAutomationFolders,
        runtimeAndUserToolFolders,
        restrictedToolFolders,
        usageOnlyToolFolders,
    ].flatMap { $0 }

    // MARK: - 包管理与语言工具链

    private static let packageAndToolchainFolders: [KnownDotFolder] = [
        .migratable(".npm", name: "npm 缓存", priority: .recommended, description: "Node.js 包管理器本地缓存"),
        .migratable(".m2", name: "Maven 仓库", priority: .recommended, description: "Java Maven 依赖仓库"),
        .migratable(".gradle", name: "Gradle 缓存", priority: .recommended, description: "Gradle 构建缓存、Wrapper 和依赖数据"),
        .migratable(".android", name: "Android 开发数据", priority: .recommended, description: "Android、ADB 和模拟器配置与缓存数据"),
        .migratable(".pub-cache", name: "Flutter/Dart 缓存", priority: .recommended, description: "Dart 和 Flutter Pub 包缓存"),
        .migratable(".bun", name: "Bun 运行时", priority: .recommended, description: "Bun JavaScript 运行时及缓存"),
        .migratable(".conda", name: "Conda 环境", priority: .recommended, description: "Anaconda/Miniconda 环境数据"),
        .migratable(".nexus", name: "Nexus 数据", priority: .optional, description: "Nexus 代理缓存"),
        .migratable(".composer", name: "Composer 包", priority: .optional, description: "PHP Composer 全局包"),
        // 实测确认：工具链与包缓存目录迁出后保持原路径入口，绝对路径自引用继续有效。
        .migratable(".rustup", name: "Rust 工具链", priority: .recommended, description: "rustup 安装的工具链与下载缓存"),
        .migratable(".cargo/registry", name: "Rust Cargo 缓存", priority: .recommended, description: "Cargo 依赖包源码与压缩包缓存"),
        .migratable("go/pkg/mod", name: "Go 模块缓存", priority: .recommended, description: "Go 依赖模块下载缓存"),
        .migratable(".cache/ms-playwright", name: "Playwright 浏览器缓存", description: "Playwright 下载的浏览器与测试工具"),
        .migratable(".cache/uv", name: "uv 包缓存", priority: .recommended, description: "uv 包管理器缓存与虚拟环境源"),
        .migratable("Library/Caches/pip", name: "pip 下载缓存", priority: .optional, description: "pip 下载的包缓存"),
        .migratable("Library/Caches/Homebrew", name: "Homebrew 下载缓存", priority: .optional, description: "Homebrew 下载过的安装包"),
        .migratable("Library/Caches/Yarn", name: "Yarn 缓存", priority: .optional, description: "Yarn 下载缓存"),
        .migratable("Library/Caches/pnpm", name: "pnpm 缓存", priority: .optional, description: "pnpm 元数据与 dlx 临时缓存"),
    ]

    // MARK: - AI 模型与语料

    private static let aiModelAndDatasetFolders: [KnownDotFolder] = [
        .migratable(".ollama", name: "Ollama 模型", priority: .recommended, description: "Ollama 本地大语言模型存储"),
        .migratable(".cache/mlx", name: "MLX 缓存", description: "MLX 本地模型与运行缓存"),
        .migratable(".cache/torch", name: "PyTorch 模型缓存", priority: .recommended, description: "PyTorch 预训练模型权重缓存"),
        .migratable(".cache/whisper", name: "Whisper 语音模型", priority: .recommended, description: "OpenAI Whisper 语音识别模型"),
        .migratable(".keras", name: "Keras 数据", priority: .optional, description: "Keras 模型和数据集"),
        .migratable("nltk_data", name: "Python NLTK 数据", priority: .optional, description: "自然语言处理 NLTK 语料库"),
        .migratable(".cache/huggingface", name: "Hugging Face 模型", priority: .recommended, description: "Hugging Face 下载的模型与数据集"),
        .migratable(".cache/modelscope", name: "ModelScope 模型", priority: .recommended, description: "ModelScope 魔搭下载的模型"),
        .migratable(".lmstudio/models", name: "LM Studio 模型", priority: .optional, description: "LM Studio 本地模型"),
    ]

    // MARK: - AI 编程与桌面助手

    private static let aiAssistantFolders: [KnownDotFolder] = [
        .migratable(".lingma", name: "灵码（Lingma）数据", priority: .optional, description: "阿里云灵码 AI 编程助手数据"),
        .migratable(
            ".trae",
            name: "Trae IDE 数据",
            priority: .optional,
            description: "字节跳动 Trae IDE 运行数据",
            bundleIDs: ["com.trae.app"],
            appNames: ["Trae.app"]
        ),
        .migratable(
            ".trae-cn",
            name: "Trae CN 数据",
            priority: .optional,
            description: "字节跳动 Trae IDE 国内版数据",
            bundleIDs: ["cn.trae.app"],
            appNames: ["Trae CN.app"]
        ),
        .migratable(
            ".trae-aicc",
            name: "Trae AICC 数据",
            priority: .optional,
            description: "字节跳动 Trae AICC 数据",
            bundleIDs: ["com.trae.aicc", "com.trae.app", "cn.trae.app"],
            appNames: ["Trae AICC.app", "Trae.app", "Trae CN.app"]
        ),
        .migratable(
            ".marscode",
            name: "MarsCode 数据",
            priority: .optional,
            description: "字节跳动 MarsCode IDE 数据",
            bundleIDs: ["com.marscode.desktop"],
            appNames: ["MarsCode.app"]
        ),
        .migratable(
            ".codebuddy",
            name: "CodeBuddy 数据",
            priority: .optional,
            description: "腾讯 CodeBuddy AI 助手数据",
            bundleIDs: ["com.tencent.codebuddy"],
            appNames: ["CodeBuddy.app"]
        ),
        .migratable(
            ".codebuddycn",
            name: "CodeBuddy CN 数据",
            priority: .optional,
            description: "腾讯 CodeBuddy 国内版数据",
            bundleIDs: ["com.tencent.codebuddycn"],
            appNames: ["CodeBuddy CN.app"]
        ),
        .migratable(".qwen", name: "Qwen 数据", priority: .optional, description: "阿里通义千问相关数据"),
        .migratable(".clawdbot", name: "ClawBOT 数据", priority: .optional, description: "ClawdBOT AI 工具数据"),
        .migratable(
            ".gemini/antigravity",
            name: "Antigravity 数据",
            priority: .optional,
            description: "Antigravity 会话、产物与插件运行数据",
            bundleIDs: ["com.google.antigravity"],
            appNames: ["Antigravity.app"]
        ),
        .migratable(
            ".gemini/antigravity-ide",
            name: "Antigravity IDE 数据",
            priority: .optional,
            description: "Antigravity IDE 历史会话与浏览器录制数据",
            bundleIDs: ["com.google.antigravity-ide"],
            appNames: ["Antigravity IDE.app"]
        ),
        .migratable(
            ".workbuddy",
            name: "WorkBuddy 数据",
            priority: .optional,
            description: "WorkBuddy 运行时、插件与本地会话数据",
            symlinkMigrationBlockedReason: "WorkBuddy 会校验目录与插件是否为符号链接，仅支持挂载迁移（APFS 盘使用 APFS 卷，非 APFS 盘使用稀疏磁盘镜像）",
            bundleIDs: ["com.tencent.workbuddy.mac"],
            appNames: ["WorkBuddy.app"]
        ),
        .migratable(
            ".qoder",
            name: "Qoder 数据",
            priority: .optional,
            description: "Qoder 国际版运行时、插件与会话数据",
            bundleIDs: ["com.qoder.app"],
            appNames: ["Qoder.app"]
        ),
        .migratable(
            ".qoder-cn",
            name: "Qoder CN 数据",
            priority: .optional,
            description: "Qoder CN 国内版运行时、插件与会话数据",
            bundleIDs: ["com.qodercn.app"],
            appNames: ["Qoder CN.app"]
        ),
    ]

    /// 曾作为独立子目录收录、现已收敛到父根目录的历史工具目录条目。
    /// 仅当检测到老用户已有迁移/挂载/软链记录时展示以便还原，同时阻止父目录重叠迁移。
    static let legacyMigratedDotFolders: [KnownDotFolder] = [
        .migratable(
            ".workbuddy/binaries",
            name: "WorkBuddy 运行时",
            priority: .optional,
            description: "WorkBuddy 内置 Node.js 与 Python 运行时",
            bundleIDs: ["com.tencent.workbuddy.mac"],
            appNames: ["WorkBuddy.app"]
        ),
        .migratable(
            ".workbuddy/plugins",
            name: "WorkBuddy 插件",
            priority: .optional,
            description: "WorkBuddy 已安装的插件与扩展数据",
            bundleIDs: ["com.tencent.workbuddy.mac"],
            appNames: ["WorkBuddy.app"]
        ),
    ]

    /// 包含主清单与历史兼容子目录的元数据全集，供遗留数据卷识别、旧目录整理与运行态校验查询。
    static let allKnownDotFoldersForMetadata: [KnownDotFolder] = knownDotFolders + legacyMigratedDotFolders

    // MARK: - 编辑器与自动化浏览器

    private static let editorAndAutomationFolders: [KnownDotFolder] = [
        .migratable(".cache/selenium", name: "Selenium 浏览器", priority: .optional, description: "Selenium 自动下载的浏览器驱动"),
        .migratable(".chromium-browser-snapshots", name: "Chromium 快照", priority: .optional, description: "Playwright/Selenium 使用的 Chromium 浏览器快照"),
        .migratable(".wdm", name: "WDM 浏览器驱动", priority: .optional, description: "WebDriver Manager 下载的驱动程序"),
        .migratable(".cache/puppeteer", name: "Puppeteer 浏览器", priority: .optional, description: "Puppeteer 下载的浏览器"),
        .migratable(".vscode", name: "VSCode 数据", priority: .optional, description: "Visual Studio Code 扩展及配置"),
        .migratable(".cursor", name: "Cursor 数据", priority: .optional, description: "Cursor AI 编辑器数据"),
        .migratable(".sts4", name: "STS4 数据", priority: .optional, description: "Spring Tool Suite 4 数据"),
    ]

    // MARK: - 运行时与用户级工具（含 .local 细分）

    private static let runtimeAndUserToolFolders: [KnownDotFolder] = [
        .migratable(".docker", name: "Docker CLI 配置", priority: .optional, description: "Docker Desktop CLI 配置和上下文"),
        .migratable(".openclaw", name: "OpenClaw 数据", priority: .optional, description: "OpenClaw 工具数据"),
        // .local 按安全粒度拆分为可迁出子目录与只读受限目录，避免整体迁移波及运行环境。
        .migratable(
            ".local/bin",
            name: "用户命令行工具",
            priority: .recommended,
            description: "pipx 等安装的用户级命令行工具",
            checksEscapingRelativeSymlinks: true
        ),
        .migratable(".local/pipx", name: "pipx 环境", priority: .optional, description: "pipx 安装的 Python 应用环境"),
        .migratable(".local/share/fnm", name: "fnm Node 版本", priority: .recommended, description: "fnm 安装的多个 Node.js 版本"),
        .migratable(".local/share/opencode/storage", name: "OpenCode 会话数据", priority: .recommended, description: "OpenCode 的会话历史与消息记录"),
        .migratable(".local/share/opencode/snapshot", name: "OpenCode 快照", priority: .recommended, description: "OpenCode 的文件快照仓库"),
    ]

    // MARK: - 仅作只读展示的受限目录

    static let usageOnlyToolFolders: [KnownDotFolder] = [
        .restricted(
            "Library/Developer/Xcode/iOS DeviceSupport",
            name: "iOS 设备支持文件",
            priority: .optional,
            description: "退出 Xcode 后，仅清理不再调试的旧设备系统版本。",
            reason: "调试和解析崩溃日志可能需要这些符号文件。请先备份，勿整体迁移。"
        ),
        .restricted(
            "Library/Developer/CoreSimulator",
            name: "Xcode 模拟器数据",
            priority: .optional,
            description: "在 Xcode 的“设备和模拟器”中移除不用的模拟器。",
            reason: "移除模拟器会删除其中的应用和数据。请先备份，勿整体迁移。"
        ),
    ]

    private static let restrictedToolFolders: [KnownDotFolder] = [
        .restricted(
            ".local/lib",
            name: ".local（其余）",
            priority: .optional,
            description: ".local 下的库与共享数据",
            reason: "该目录与工具运行环境耦合，整体迁移可能导致命令行工具失效"
        ),
        .restricted(
            ".config",
            name: ".config（工具配置）",
            priority: .critical,
            description: "多个命令行工具的配置目录，包含硬编码路径",
            reason: "该目录包含绝对路径配置，整体迁移可能导致工具配置失效"
        ),
        // Note: pnpm store 只读展示与清理引导决策见 .agents/notes/implemented/feature/2026-12-20-pnpm-store-只读展示与清理引导.md
        .restricted(
            "Library/pnpm/store",
            name: "pnpm 包仓库",
            priority: .optional,
            description: "pnpm 全局依赖仓库，建议先运行 pnpm store prune 清理无用缓存",
            reason: "pnpm 依赖仓库需与项目同盘共享文件，迁至外置盘会导致内盘装包退化为完整拷贝，建议运行 pnpm store prune 清理无用缓存"
        ),
    ]
}
