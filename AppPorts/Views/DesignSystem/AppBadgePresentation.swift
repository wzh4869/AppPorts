import SwiftUI

/// 用未翻译的标签内容在当前语言和栏宽下还原上次扫描的徽章。
struct AppBadgeLayout: Codable, Equatable, Sendable {
    struct Label: Codable, Equatable, Sendable {
        let prefix: String?
        let text: String
        let icon: String

        var tone: AppSemanticTone {
            switch text {
            case AppStatus.linked, "正常链接", "锁定迁移":
                return .success
            case AppStatus.unlinked, AppStatus.external, AppStatus.partialLinked,
                 "非锁定迁移", "签名待检查", "已暂停":
                return .warning
            case AppStatus.orphanedLink, "签名已替换", "异常":
                return .danger
            case "可用", AppStatus.pendingMoveOut, "处理中":
                return .accent
            case "未知", "检测中", "自有", "运行中", "系统", "非原生", "商店", "已重签名", "等待中":
                return .neutral
            default:
                return .neutral
            }
        }

        var color: Color { tone.foreground }

        var displayIcon: String {
            if prefix == "更新" {
                switch text {
                case "可用":
                    return "checkmark.circle"
                case "自有":
                    return "internaldrive"
                default:
                    return "xmark.circle"
                }
            }
            if text == AppStatus.external {
                return "server.rack"
            }
            return icon
        }

        var displayParts: (prefix: String?, text: String) {
            if prefix == "更新" {
                switch text {
                case "可用":
                    return (nil, "自更新".localized)
                case "自有":
                    return (nil, "仅限本机".localized)
                case "检测中", "未知":
                    return (nil, "自更新".localized)
                default:
                    break
                }
            }
            return (prefix.map(localizedStatusBadgeText), localizedStatusBadgeText(text))
        }

        var accessibilityTitle: String {
            if prefix == "更新" {
                switch text {
                case "可用":
                    return "支持自更新".localized
                case "自有":
                    return "仅限本机".localized
                case "检测中", "未知":
                    return "不支持自更新".localized
                default:
                    break
                }
            }
            let parts = displayParts
            if let prefix = parts.prefix { return "\(prefix): \(parts.text)" }
            return parts.text
        }
    }

    let update: Label?
    let status: [Label]
    let signature: Label?
}

extension AppBadgeLayout {
    init(app: AppItem, context: UpdateRecommendationContext) {
        let presentation = AppBadgePresentation(app: app, updateContext: context)
        let badges = presentation.badges
        update = badges.update?.label
        status = badges.status.map(\.label)
        signature = presentation.signature?.label
    }

    init(previewing app: AppItem, context: UpdateRecommendationContext) {
        guard let cached = app.cachedBadgeLayout else {
            self.init(app: app, context: context)
            return
        }
        guard app.hasVerifiedUpdateInspection else { self = cached; return }
        // 更新组件的核对也会读取锁和应用类型。运行及签名仍要等目录扫描返回。
        var preview = app
        preview.isRunning = cached.status.contains { $0.text == "运行中" }
        preview.isSystemApp = preview.isSystemApp || cached.status.contains { $0.text == "系统" }
        preview.isIOSApp = preview.isIOSApp || cached.status.contains { $0.text == "非原生" }
        preview.isAppStoreApp = preview.isAppStoreApp || cached.status.contains { $0.text == "商店" }
        let current = AppBadgePresentation(app: preview, updateContext: context).badges
        self.init(update: current.update?.label, status: current.status.map(\.label), signature: cached.signature)
    }
}

struct BadgeConfig: Identifiable {
    var id: String { prefix.map { "\($0)|\(text)" } ?? text }
    let prefix: String?
    let text: String
    let icon: String
    let isTappable: Bool

    init(prefix: String? = nil, text: String, icon: String, isTappable: Bool) {
        self.prefix = prefix
        self.text = text
        self.icon = icon
        self.isTappable = isTappable
    }

    var label: AppBadgeLayout.Label { .init(prefix: prefix, text: text, icon: icon) }
}

func localizedStatusBadgeText(_ text: String) -> String {
    switch text {
    case AppStatus.linked, AppStatus.unlinked, AppStatus.partialLinked,
         AppStatus.orphanedLink, AppStatus.external, AppStatus.pendingMoveOut:
        return AppStatus.localized(text)
    case "正常链接": return "正常链接".localized
    case "异常": return "异常".localized
    case "更新": return "更新".localized
    case "自有": return "仅限本机".localized
    case "可用": return "自更新".localized
    case "检测中", "未知": return "自更新".localized
    case "锁定迁移": return "已固定版本".localized
    case "非锁定迁移": return "可应用内更新".localized
    case "运行中": return "运行中".localized
    case "系统": return "系统".localized
    case "非原生": return "iOS 应用".localized
    case "商店": return "商店".localized
    case "已重签名": return "已本地签名".localized
    case "签名已替换": return "签名需修复".localized
    case "签名待检查": return "签名待检查".localized
    case "处理中": return "处理中".localized
    case "等待中": return "等待中".localized
    case "已暂停": return "已暂停".localized
    default: return text
    }
}

private struct UpdateRecommendationKey: EnvironmentKey {
    static let defaultValue = UpdateRecommendationContext(guardian: .unavailable)
}

extension EnvironmentValues {
    var updateRecommendation: UpdateRecommendationContext {
        get { self[UpdateRecommendationKey.self] }
        set { self[UpdateRecommendationKey.self] = newValue }
    }
}

struct AppBadgePresentation {
    let app: AppItem
    let updateContext: UpdateRecommendationContext

    var updateAvailability: UpdateAvailability {
        if app.updateRoute == .appPorts { return .appPorts }
        guard app.bundleIsLocked == false else { return .unknown }
        return app.updateRoute.availability(
            in: updateContext,
            beforeStoreMigration: app.willMigrateToStoreDirectory
        )
    }

    /// 所有适用的标签列表（统一采用线性/平衡字重 SF Symbols）
    var badges: (update: BadgeConfig?, status: [BadgeConfig]) {
        var result: [BadgeConfig] = []

        // 1. 锁状态标签（纯迁移/链接状态由独立「状态」列承载，此处不再重复）
        if app.status == AppStatus.linked,
           let locked = app.bundleIsLocked, locked || app.needsLock {
            result.append(BadgeConfig(
                text: locked ? "锁定迁移" : "非锁定迁移",
                icon: locked ? "lock" : "lock.open",
                isTappable: true
            ))
        }

        // 2. 运行与类型标签（解耦运行态与来源类型，避免运行中遮挡商店/系统/iOS 徽章）
        if app.isRunning {
            result.append(BadgeConfig(text: "运行中", icon: "play.circle", isTappable: false))
        }
        if app.isSystemApp {
            result.append(BadgeConfig(text: "系统", icon: "lock", isTappable: false))
        } else if app.isIOSApp {
            result.append(BadgeConfig(text: "非原生", icon: "iphone", isTappable: false))
        } else if app.isAppStoreApp {
            result.append(BadgeConfig(text: "商店", icon: "applelogo", isTappable: AppMigrationService.isMASExternalInstallSupported))
        }

        if app.updateRoute == .appPorts {
            return (
                BadgeConfig(
                    prefix: "更新",
                    text: updateAvailability.badgeTitle,
                    icon: "internaldrive",
                    isTappable: true
                ),
                result
            )
        }

        if !app.isSystemApp && !app.isIOSApp && !app.isFolder &&
            app.status != AppStatus.orphanedLink && app.status != AppStatus.pendingMoveOut {
            if app.bundleIsLocked == true && [AppStatus.external, AppStatus.unlinked].contains(app.status) {
                result.append(BadgeConfig(text: "锁定迁移", icon: "lock", isTappable: true))
            } else if app.bodyMigrationPolicy == .standard && (app.bundleIsLocked != true || app.status == AppStatus.local) {
                let available = updateAvailability.isAvailable
                if available && updateContext.guardian != .disabled {
                    result.removeAll { $0.text == "非锁定迁移" }
                } else if !available && result.contains(where: { $0.text == "非锁定迁移" }) {
                    return (nil, result)
                }
                let update = BadgeConfig(
                    prefix: "更新",
                    text: updateAvailability.badgeTitle,
                    icon: available ? "checkmark.circle" : "xmark.circle",
                    isTappable: true
                )
                return (update, result)
            }
        }
        return (nil, result)
    }

    var signature: BadgeConfig? {
        if app.signatureReplaced {
            return BadgeConfig(text: "签名已替换", icon: "exclamationmark.triangle", isTappable: true)
        }
        if app.signatureCheckUnavailable {
            return BadgeConfig(text: "签名待检查", icon: "questionmark.circle", isTappable: true)
        }
        if app.isResigned {
            return BadgeConfig(text: "已重签名", icon: "checkmark.seal", isTappable: false)
        }
        return nil
    }
}

/// 应用迁移独立「状态」列展示模型，按本地/外部视图及进行中任务解析标签文案、颜色与悬停说明。
struct AppStatusColumnPresentation: Equatable, Sendable {
    let title: String
    let icon: String
    let tone: AppSemanticTone
    let explanation: String?
    let triggersTaskDetail: Bool

    static func resolve(
        app: AppItem,
        pane: ContentView.AppsPaneMode,
        activeTaskStatus: String? = nil
    ) -> AppStatusColumnPresentation {
        if let activeTaskStatus {
            switch activeTaskStatus {
            case "已暂停":
                return AppStatusColumnPresentation(
                    title: "已暂停".localized,
                    icon: "pause.circle",
                    tone: .warning,
                    explanation: nil,
                    triggersTaskDetail: true
                )
            case "等待中":
                return AppStatusColumnPresentation(
                    title: "等待中".localized,
                    icon: "clock",
                    tone: .neutral,
                    explanation: nil,
                    triggersTaskDetail: true
                )
            case "处理中":
                return AppStatusColumnPresentation(
                    title: "处理中".localized,
                    icon: "arrow.triangle.2.circlepath",
                    tone: .accent,
                    explanation: nil,
                    triggersTaskDetail: true
                )
            default:
                return AppStatusColumnPresentation(
                    title: activeTaskStatus.localized,
                    icon: "arrow.triangle.2.circlepath",
                    tone: .accent,
                    explanation: nil,
                    triggersTaskDetail: true
                )
            }
        }

        switch pane {
        case .local:
            switch app.status {
            case AppStatus.linked:
                return AppStatusColumnPresentation(
                    title: "已迁出".localized,
                    icon: "link",
                    tone: .success,
                    explanation: nil,
                    triggersTaskDetail: false
                )
            case AppStatus.pendingMoveOut:
                return AppStatusColumnPresentation(
                    title: "待迁出".localized,
                    icon: "arrow.up.right.circle",
                    tone: .accent,
                    explanation: UpdateAvailability.moveOut.explanation,
                    triggersTaskDetail: false
                )
            case AppStatus.orphanedLink:
                return AppStatusColumnPresentation(
                    title: "异常".localized,
                    icon: "exclamationmark.triangle",
                    tone: .danger,
                    explanation: "本地入口指向的外部应用文件不存在，请检查外置盘连接或清理失效入口。".localized,
                    triggersTaskDetail: false
                )
            default:
                return AppStatusColumnPresentation(
                    title: "本地".localized,
                    icon: "internaldrive",
                    tone: .neutral,
                    explanation: nil,
                    triggersTaskDetail: false
                )
            }
        case .external:
            switch app.status {
            case AppStatus.linked:
                return AppStatusColumnPresentation(
                    title: "正常链接".localized,
                    icon: "link",
                    tone: .success,
                    explanation: nil,
                    triggersTaskDetail: false
                )
            case AppStatus.partialLinked:
                return AppStatusColumnPresentation(
                    title: "异常".localized,
                    icon: "exclamationmark.triangle",
                    tone: .danger,
                    explanation: "文件夹内仅部分应用已在本地创建入口，可点击下方「创建本地入口」补齐。".localized,
                    triggersTaskDetail: false
                )
            case AppStatus.orphanedLink:
                return AppStatusColumnPresentation(
                    title: "异常".localized,
                    icon: "exclamationmark.triangle",
                    tone: .danger,
                    explanation: "本地入口指向的外部应用文件不存在，请检查外置盘连接或清理失效入口。".localized,
                    triggersTaskDetail: false
                )
            default:
                return AppStatusColumnPresentation(
                    title: "异常".localized,
                    icon: "exclamationmark.triangle",
                    tone: .danger,
                    explanation: "本地缺少对应入口或指向不一致，可点击下方「创建本地入口」恢复。".localized,
                    triggersTaskDetail: false
                )
            }
        }
    }
}
