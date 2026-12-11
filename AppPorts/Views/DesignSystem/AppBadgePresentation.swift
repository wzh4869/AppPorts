import SwiftUI

/// 用未翻译的标签内容在当前语言和栏宽下还原上次扫描的徽章。
struct AppBadgeLayout: Codable, Equatable, Sendable {
    struct Label: Codable, Equatable, Sendable {
        let prefix: String?
        let text: String
        let icon: String

        var tone: AppSemanticTone {
            switch text {
            case AppStatus.linked, "锁定迁移":
                return .success
            case AppStatus.unlinked, AppStatus.external, AppStatus.partialLinked,
                 "非锁定迁移", "签名待检查", "已暂停":
                return .warning
            case AppStatus.orphanedLink, "签名已替换":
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
                    return "arrow.triangle.2.circlepath"
                case "自有":
                    return "laptopcomputer"
                default:
                    return "minus.circle"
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
                    return (nil, "支持自更新".localized)
                case "自有":
                    return (nil, "仅限本机".localized)
                case "检测中", "未知":
                    return (nil, "不支持自更新".localized)
                default:
                    break
                }
            }
            return (prefix.map(localizedStatusBadgeText), localizedStatusBadgeText(text))
        }

        var accessibilityTitle: String {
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
    case "更新": return "更新".localized
    case "自有": return "仅限本机".localized
    case "可用": return "支持自更新".localized
    case "检测中", "未知": return "不支持自更新".localized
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

        // 1. 链接状态标签
        if app.status == AppStatus.linked {
            if let locked = app.bundleIsLocked, locked || app.needsLock {
                result.append(BadgeConfig(
                    text: locked ? "锁定迁移" : "非锁定迁移",
                    icon: locked ? "lock" : "lock.open",
                    isTappable: true
                ))
            } else {
                result.append(BadgeConfig(text: AppStatus.linked, icon: "link", isTappable: false))
            }
        } else if app.status == AppStatus.partialLinked {
            result.append(BadgeConfig(text: AppStatus.partialLinked, icon: "link.badge.plus", isTappable: false))
        } else if app.status == AppStatus.orphanedLink {
            result.append(BadgeConfig(text: AppStatus.orphanedLink, icon: "exclamationmark.triangle", isTappable: false))
        } else if app.status == AppStatus.unlinked {
            result.append(BadgeConfig(text: AppStatus.unlinked, icon: "externaldrive.badge.xmark", isTappable: false))
        } else if app.status == AppStatus.external {
            result.append(BadgeConfig(text: AppStatus.external, icon: "server.rack", isTappable: false))
        } else if app.status == AppStatus.pendingMoveOut {
            result.append(BadgeConfig(text: AppStatus.pendingMoveOut, icon: "arrow.up.right.circle", isTappable: true))
        }

        // 2. 类型标签
        if app.isRunning {
            result.append(BadgeConfig(text: "运行中", icon: "play.circle", isTappable: false))
        } else if app.isSystemApp {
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
                    icon: "laptopcomputer",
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
                    icon: available ? "arrow.triangle.2.circlepath" : "minus.circle",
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
