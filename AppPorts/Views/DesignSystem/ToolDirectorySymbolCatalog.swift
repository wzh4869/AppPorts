import Foundation

/// 统一「工具目录」与「应用数据」目录类型的线性 SF Symbols 映射（兼容 macOS 12+）。
///
/// 消除此前 53 个工具目录千篇一律渲染实心扳手 `wrench.fill`、
/// 以及 `DataDirType` 混排实心 `.fill` 与细线图标的不一致问题。
enum ToolDirectorySymbolCatalog {
    static func symbol(for item: DataDirItem) -> String {
        guard item.type == .dotFolder else {
            return symbol(for: item.type)
        }

        let path = item.path.path.lowercased()

        // 1. 本地大模型与机器学习权重
        if path.contains(".ollama")
            || path.contains("huggingface")
            || path.contains("modelscope")
            || path.contains(".lmstudio")
            || path.contains("/torch")
            || path.contains("/whisper")
            || path.contains(".keras")
            || path.contains("nltk_data") {
            return "cpu"
        }

        // 2. 浏览器与自动化测试驱动
        if path.contains("selenium")
            || path.contains("chromium")
            || path.contains(".wdm")
            || path.contains("puppeteer") {
            return "globe"
        }

        // 3. 编辑器、IDE 与 AI 编程助手
        if path.contains(".vscode")
            || path.contains(".cursor")
            || path.contains(".sts4")
            || path.contains(".trae")
            || path.contains(".marscode")
            || path.contains(".codebuddy")
            || path.contains(".lingma")
            || path.contains("antigravity")
            || path.contains(".workbuddy")
            || path.contains("opencode")
            || path.contains(".qwen")
            || path.contains(".clawdbot")
            || path.contains(".openclaw") {
            return "chevron.left.forwardslash.chevron.right"
        }

        // 4. 移动与平台 SDK
        if path.contains(".android") {
            return "hammer"
        }

        // 5. 命令行工具链与运行时环境
        if path.contains(".bun")
            || path.contains(".conda")
            || path.contains(".rustup")
            || path.contains(".local/bin")
            || path.contains(".local/pipx")
            || path.contains("/fnm")
            || path.contains(".docker") {
            return "terminal"
        }

        // 6. 配置与系统耦合库
        if path.contains(".config") || path.contains(".local/lib") {
            return "slider.horizontal.3"
        }

        // 7. 包管理器与构建依赖缓存（npm / m2 / gradle / pub-cache / cargo / go / uv / pip / brew / yarn / composer / nexus）
        return "shippingbox"
    }

    static func symbol(for type: DataDirType) -> String {
        switch type {
        case .applicationSupport: return "folder"
        case .preferences:        return "slider.horizontal.3"
        case .containers:         return "shippingbox"
        case .groupContainers:    return "square.grid.2x2"
        case .caches:             return "arrow.2.circlepath"
        case .webKit:             return "globe"
        case .httpStorages:       return "network"
        case .applicationScripts: return "scroll"
        case .logs:               return "doc.text"
        case .savedState:         return "clock.arrow.circlepath"
        case .dotFolder:          return "wrench.and.screwdriver"
        case .custom:             return "folder.badge.gearshape"
        }
    }
}
