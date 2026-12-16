import Foundation

extension DataDirScanner {
    static let knownDotFolders: [KnownDotFolder] = [
        // ── 开发工具 / 包管理 ────────────────────────────────────
        KnownDotFolder(
            name: "npm 缓存",
            relativePath: ".npm",
            priority: .recommended,
            description: "Node.js 包管理器本地缓存"
        ),
        KnownDotFolder(
            name: "Maven 仓库",
            relativePath: ".m2",
            priority: .recommended,
            description: "Java Maven 依赖仓库"
        ),
        KnownDotFolder(
            name: "Gradle 缓存",
            relativePath: ".gradle",
            priority: .recommended,
            description: "Gradle 构建缓存、Wrapper 和依赖数据"
        ),
        KnownDotFolder(
            name: "Android 开发数据",
            relativePath: ".android",
            priority: .recommended,
            description: "Android、ADB 和模拟器配置与缓存数据"
        ),
        KnownDotFolder(
            name: "Flutter/Dart 缓存",
            relativePath: ".pub-cache",
            priority: .recommended,
            description: "Dart 和 Flutter Pub 包缓存"
        ),
        KnownDotFolder(
            name: "Bun 运行时",
            relativePath: ".bun",
            priority: .recommended,
            description: "Bun JavaScript 运行时及缓存"
        ),
        KnownDotFolder(
            name: "Conda 环境",
            relativePath: ".conda",
            priority: .recommended,
            description: "Anaconda/Miniconda 环境数据"
        ),
        KnownDotFolder(
            name: "Nexus 数据",
            relativePath: ".nexus",
            priority: .optional,
            description: "Nexus 代理缓存"
        ),
        KnownDotFolder(
            name: "Composer 包",
            relativePath: ".composer",
            priority: .optional,
            description: "PHP Composer 全局包"
        ),

        // ── AI / ML 工具 ─────────────────────────────────────────
        KnownDotFolder(
            name: "Ollama 模型",
            relativePath: ".ollama",
            priority: .recommended,
            description: "Ollama 本地大语言模型存储"
        ),
        KnownDotFolder(
            name: "PyTorch 模型缓存",
            relativePath: ".cache/torch",
            priority: .recommended,
            description: "PyTorch 预训练模型权重缓存"
        ),
        KnownDotFolder(
            name: "Whisper 语音模型",
            relativePath: ".cache/whisper",
            priority: .recommended,
            description: "OpenAI Whisper 语音识别模型"
        ),
        KnownDotFolder(
            name: "Keras 数据",
            relativePath: ".keras",
            priority: .optional,
            description: "Keras 模型和数据集"
        ),

        // ── AI 编程助手 ──────────────────────────────────────────
        KnownDotFolder(
            name: "灵码（Lingma）数据",
            relativePath: ".lingma",
            priority: .optional,
            description: "阿里云灵码 AI 编程助手数据"
        ),
        KnownDotFolder(
            name: "Trae IDE 数据",
            relativePath: ".trae",
            priority: .optional,
            description: "字节跳动 Trae IDE 运行数据",
            associatedAppBundleIdentifiers: ["com.trae.app"],
            associatedAppNames: ["Trae.app"]
        ),
        KnownDotFolder(
            name: "Trae CN 数据",
            relativePath: ".trae-cn",
            priority: .optional,
            description: "字节跳动 Trae IDE 国内版数据",
            associatedAppBundleIdentifiers: ["cn.trae.app"],
            associatedAppNames: ["Trae CN.app"]
        ),
        KnownDotFolder(
            name: "Trae AICC 数据",
            relativePath: ".trae-aicc",
            priority: .optional,
            description: "字节跳动 Trae AICC 数据",
            associatedAppBundleIdentifiers: ["com.trae.aicc", "com.trae.app", "cn.trae.app"],
            associatedAppNames: ["Trae AICC.app", "Trae.app", "Trae CN.app"]
        ),
        KnownDotFolder(
            name: "MarsCode 数据",
            relativePath: ".marscode",
            priority: .optional,
            description: "字节跳动 MarsCode IDE 数据",
            associatedAppBundleIdentifiers: ["com.marscode.desktop"],
            associatedAppNames: ["MarsCode.app"]
        ),
        KnownDotFolder(
            name: "CodeBuddy 数据",
            relativePath: ".codebuddy",
            priority: .optional,
            description: "腾讯 CodeBuddy AI 助手数据",
            associatedAppBundleIdentifiers: ["com.tencent.codebuddy"],
            associatedAppNames: ["CodeBuddy.app"]
        ),
        KnownDotFolder(
            name: "CodeBuddy CN 数据",
            relativePath: ".codebuddycn",
            priority: .optional,
            description: "腾讯 CodeBuddy 国内版数据",
            associatedAppBundleIdentifiers: ["com.tencent.codebuddycn"],
            associatedAppNames: ["CodeBuddy CN.app"]
        ),
        KnownDotFolder(
            name: "Qwen 数据",
            relativePath: ".qwen",
            priority: .optional,
            description: "阿里通义千问相关数据"
        ),
        KnownDotFolder(
            name: "ClawBOT 数据",
            relativePath: ".clawdbot",
            priority: .optional,
            description: "ClawdBOT AI 工具数据"
        ),
        KnownDotFolder(
            name: "Antigravity 数据",
            relativePath: ".gemini/antigravity",
            priority: .optional,
            description: "Antigravity 会话、产物与插件运行数据",
            associatedAppBundleIdentifiers: ["com.google.antigravity"],
            associatedAppNames: ["Antigravity.app"]
        ),
        KnownDotFolder(
            name: "Antigravity IDE 数据",
            relativePath: ".gemini/antigravity-ide",
            priority: .optional,
            description: "Antigravity IDE 历史会话与浏览器录制数据",
            associatedAppBundleIdentifiers: ["com.google.antigravity-ide"],
            associatedAppNames: ["Antigravity IDE.app"]
        ),
        KnownDotFolder(
            name: "WorkBuddy 运行时",
            relativePath: ".workbuddy/binaries",
            priority: .optional,
            description: "WorkBuddy 内置 Node.js 与 Python 运行时",
            associatedAppBundleIdentifiers: ["com.tencent.workbuddy.mac"],
            associatedAppNames: ["WorkBuddy.app"]
        ),
        KnownDotFolder(
            name: "WorkBuddy 插件",
            relativePath: ".workbuddy/plugins",
            priority: .optional,
            description: "WorkBuddy 已安装的插件与扩展数据",
            associatedAppBundleIdentifiers: ["com.tencent.workbuddy.mac"],
            associatedAppNames: ["WorkBuddy.app"]
        ),

        // ── 浏览器 / 测试自动化 ───────────────────────────────────
        KnownDotFolder(
            name: "Selenium 浏览器",
            relativePath: ".cache/selenium",
            priority: .optional,
            description: "Selenium 自动下载的浏览器驱动"
        ),
        KnownDotFolder(
            name: "Chromium 快照",
            relativePath: ".chromium-browser-snapshots",
            priority: .optional,
            description: "Playwright/Selenium 使用的 Chromium 浏览器快照"
        ),
        KnownDotFolder(
            name: "WDM 浏览器驱动",
            relativePath: ".wdm",
            priority: .optional,
            description: "WebDriver Manager 下载的驱动程序"
        ),

        // ── 编辑器 / IDE ─────────────────────────────────────────
        KnownDotFolder(
            name: "VSCode 数据",
            relativePath: ".vscode",
            priority: .optional,
            description: "Visual Studio Code 扩展及配置"
        ),
        KnownDotFolder(
            name: "Cursor 数据",
            relativePath: ".cursor",
            priority: .optional,
            description: "Cursor AI 编辑器数据"
        ),
        KnownDotFolder(
            name: "STS4 数据",
            relativePath: ".sts4",
            priority: .optional,
            description: "Spring Tool Suite 4 数据"
        ),

        // ── 运行时环境 ────────────────────────────────────────────
        KnownDotFolder(
            name: "Docker CLI 配置",
            relativePath: ".docker",
            priority: .optional,
            description: "Docker Desktop CLI 配置和上下文"
        ),
        KnownDotFolder(
            name: "OpenClaw 数据",
            relativePath: ".openclaw",
            priority: .optional,
            description: "OpenClaw 工具数据"
        ),
        KnownDotFolder(
            name: "Python NLTK 数据",
            relativePath: "nltk_data",
            priority: .optional,
            description: "自然语言处理 NLTK 语料库"
        ),

        // ── 语言工具链与包缓存 ────────────────────────────────────
        // 实测确认：这些目录整体以符号链接搬家后，工具链与命令行工具均正常
        // （rustc/cargo 编译、node/npm 运行、.local/bin 下的 Mach-O 与脚本执行）。
        // 迁移保留原路径，目录内的绝对路径自引用因此继续有效。
        KnownDotFolder(
            name: "Rust 工具链",
            relativePath: ".rustup",
            priority: .recommended,
            description: "rustup 安装的工具链与下载缓存"
        ),
        KnownDotFolder(
            name: "Rust Cargo 缓存",
            relativePath: ".cargo/registry",
            priority: .recommended,
            description: "Cargo 依赖包源码与压缩包缓存"
        ),
        KnownDotFolder(
            name: "Go 模块缓存",
            relativePath: "go/pkg/mod",
            priority: .recommended,
            description: "Go 依赖模块下载缓存"
        ),
        KnownDotFolder(
            name: "uv 包缓存",
            relativePath: ".cache/uv",
            priority: .recommended,
            description: "uv 包管理器缓存与虚拟环境源"
        ),
        // 注：`.npm/_npx` 嵌在 `.npm` 内部，清单里已有 `.npm` 条目，
        // 父子同时出现会让外部目录重叠、大小重复统计，因此不再单列。
        KnownDotFolder(
            name: "pip 下载缓存",
            relativePath: "Library/Caches/pip",
            priority: .optional,
            description: "pip 下载的包缓存"
        ),
        KnownDotFolder(
            name: "Homebrew 下载缓存",
            relativePath: "Library/Caches/Homebrew",
            priority: .optional,
            description: "Homebrew 下载过的安装包"
        ),
        KnownDotFolder(
            name: "Yarn 缓存",
            relativePath: "Library/Caches/Yarn",
            priority: .optional,
            description: "Yarn 下载缓存"
        ),
        KnownDotFolder(
            name: "Puppeteer 浏览器",
            relativePath: ".cache/puppeteer",
            priority: .optional,
            description: "Puppeteer 下载的浏览器"
        ),

        // ── 本地模型 ──────────────────────────────────────────────
        KnownDotFolder(
            name: "Hugging Face 模型",
            relativePath: ".cache/huggingface",
            priority: .recommended,
            description: "Hugging Face 下载的模型与数据集"
        ),
        KnownDotFolder(
            name: "ModelScope 模型",
            relativePath: ".cache/modelscope",
            priority: .recommended,
            description: "ModelScope 魔搭下载的模型"
        ),
        KnownDotFolder(
            name: "LM Studio 模型",
            relativePath: ".lmstudio/models",
            priority: .optional,
            description: "LM Studio 本地模型"
        ),

        // ── 用户级工具安装（.local 细分）──────────────────────────
        // .local 整体迁移会波及 lib/share/state，粒度过粗；这里按可迁移性拆开。
        KnownDotFolder(
            name: "用户命令行工具",
            relativePath: ".local/bin",
            priority: .recommended,
            description: "pipx 等安装的用户级命令行工具",
            checksEscapingRelativeSymlinks: true
        ),
        KnownDotFolder(
            name: "pipx 环境",
            relativePath: ".local/pipx",
            priority: .optional,
            description: "pipx 安装的 Python 应用环境"
        ),
        KnownDotFolder(
            name: "fnm Node 版本",
            relativePath: ".local/share/fnm",
            priority: .recommended,
            description: "fnm 安装的多个 Node.js 版本"
        ),
        // 注：`.local/share/uv` 与 `.cache/uv` 迁移后外部目录同名（都取末段 `uv`），
        // 会造成两个条目指向同一个外部目录，因此只保留体积更大的 `.cache/uv`。
        KnownDotFolder(
            name: "OpenCode 会话数据",
            relativePath: ".local/share/opencode/storage",
            priority: .recommended,
            description: "OpenCode 的会话历史与消息记录"
        ),
        KnownDotFolder(
            name: "OpenCode 快照",
            relativePath: ".local/share/opencode/snapshot",
            priority: .recommended,
            description: "OpenCode 的文件快照仓库"
        ),

        // ── 不可整体迁移（危险目录，只展示）────────────────────────
        KnownDotFolder(
            name: ".local（其余）",
            relativePath: ".local/lib",
            priority: .optional,
            description: ".local 下的库与共享数据",
            isMigratable: false,
            nonMigratableReason: "该目录与工具运行环境耦合，整体迁移可能导致命令行工具失效"
        ),
        KnownDotFolder(
            name: ".config（工具配置）",
            relativePath: ".config",
            priority: .critical,
            description: "多个命令行工具的配置目录，包含硬编码路径",
            isMigratable: false,
            nonMigratableReason: "该目录包含绝对路径配置，整体迁移可能导致工具配置失效"
        ),
    ]

}
