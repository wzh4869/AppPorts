import SwiftUI
import AppKit

extension ContentView {
    func refreshMASGuidance() {
        guard !isExternalAccessSuppressed(for: externalDriveURL) else { return }
        appStoreInstall.refresh(
            for: externalDriveURL,
            registeredDriveUUIDs: ExternalDriveRegistry.shared.registeredVolumeUUIDs
        )
        if !appStoreInstall.shouldPresentGuidance {
            masGuidanceRequest = nil
            return
        }
        guard mainTab != .settings, !operationState.blocksInteraction,
              masGuidanceRequest == nil, legacyPermissionResetRequest == nil else { return }
        masGuidanceRequest = makeMASGuidanceRequest()
    }

    /// 组装「证书更新后重新授予系统权限」引导弹窗的内容快照。
    func makeLegacyPermissionResetRequest(for prompt: LegacyPermissionResetter.ResetPrompt) -> WarningSheetRequest {
        var bullets: [WarningBullet] = []
        if prompt.permissions.contains(.appManagement) {
            bullets.append(WarningBullet(
                "app.badge.checkmark",
                "App 管理权限：用于迁移、替换或还原“应用程序”文件夹中的应用。".localized
            ))
        }
        if prompt.permissions.contains(.fullDiskAccess) {
            bullets.append(WarningBullet(
                "lock.shield",
                "完全磁盘访问权限：用于读取和迁移受系统保护的应用数据目录。".localized
            ))
        }

        let detail: String
        if prompt.permissions.contains(.fullDiskAccess) {
            detail = "若系统设置中仍看到已开启的旧版 AppPorts，请在“准备情况”中点击“清理旧版授权记录”，或选中旧条目点左下角“-”移除后再重新拖入。".localized
        } else {
            detail = "前往设置后，将悬浮提示中的 AppPorts 图标拖入列表并打开开关即可；若仍见已开启的旧条目，请先点“-”移除再重新添加。".localized
        }

        let primaryAction: WarningAction
        if prompt.permissions == [.appManagement] {
            primaryAction = WarningAction("前往「App 管理」设置".localized, style: .preferred, isDefault: true) {
                FullDiskAccessGuide.shared.openSettings(for: .appManagement, dismiss: {
                    legacyPermissionResetRequest = nil
                })
            }
        } else if prompt.permissions == [.fullDiskAccess] {
            primaryAction = WarningAction("前往「完全磁盘访问权限」设置".localized, style: .preferred, isDefault: true) {
                FullDiskAccessGuide.shared.openSettings(for: .fullDiskAccess, dismiss: {
                    legacyPermissionResetRequest = nil
                })
            }
        } else {
            primaryAction = WarningAction("打开准备情况检查".localized, style: .preferred, isDefault: true) {
                DispatchQueue.main.async {
                    showLegacyReadinessSheet = true
                }
            }
        }

        return WarningSheetRequest(
            title: "需要重新授予系统权限".localized,
            icon: "checkmark.shield.fill",
            tint: .orange,
            intro: "检测到 AppPorts 的签名证书已更新，旧版本留下的系统权限记录已不再适用。AppPorts 已尝试自动清理失效的旧记录，请前往系统设置重新授予以下权限：".localized,
            bullets: bullets,
            detail: detail,
            cancelTitle: "稍后再说".localized,
            actions: [primaryAction]
        )
    }

    /// 组装迁移前「App 管理」权限或「受保护应用」预警的内容快照。
    func makeProtectedAppsRequest(needsAppManagement: Bool) -> WarningSheetRequest {
        let names = pendingProtectedApps.map { $0.displayName }.localizedListJoined
        let clearPending: () -> Void = {
            pendingProtectedApps = []
            pendingMigrationAfterWarning = []
        }
        let continueMigration: () -> Void = {
            let apps = pendingMigrationAfterWarning
            clearPending()
            if let dest = externalDriveURL {
                DispatchQueue.main.async {
                    proceedWithMigration(validApps: apps, dest: dest)
                }
            }
        }
        let openAppManagementSettings: () -> Void = {
            clearPending()
            FullDiskAccessGuide.shared.openSettings(for: .appManagement, dismiss: {
                protectedAppsRequest = nil
            })
        }

        if needsAppManagement {
            let intro: String
            if pendingProtectedApps.isEmpty {
                intro = "AppPorts 尚未获得系统的「App 管理」权限。继续迁移可能在切换本地入口或清理旧副本时被系统拒绝。\n\n建议先前往系统设置开启权限，再开始迁移。".localized
            } else {
                intro = String(
                    format: "以下应用来自 App Store 或归属系统（root），受 macOS 保护：\n\n%@\n\n当前 AppPorts 尚未获得「App 管理」权限。建议先开启该权限，否则可能在切换本地入口时被系统拒绝；切换入口和清理旧副本时，系统也可能请求输入管理员密码。".localized,
                    names
                )
            }
            return WarningSheetRequest(
                title: pendingProtectedApps.isEmpty ? "需要「App 管理」权限".localized : "受保护的应用".localized,
                icon: "app.badge.checkmark",
                tint: .orange,
                intro: intro,
                onCancel: clearPending,
                actions: [
                    WarningAction("仍然继续".localized, style: .normal, handler: continueMigration),
                    WarningAction("前往「App 管理」设置".localized, style: .preferred, isDefault: true, handler: openAppManagementSettings)
                ]
            )
        }

        return WarningSheetRequest(
            title: "受保护的应用".localized,
            tint: .orange,
            intro: String(format: "以下应用来自 App Store 或归属系统（root），受 macOS 保护：\n\n%@\n\n迁移时 AppPorts 会先将应用完整复制到外部存储并核验签名，再切换本地入口并清理旧副本。\n\n切换本地入口和清理旧副本时，系统可能会请求输入管理员密码，确认后 AppPorts 会自动完成后续步骤。".localized, names),
            onCancel: clearPending,
            actions: [
                WarningAction("继续迁移".localized, style: .preferred, handler: continueMigration)
            ]
        )
    }

    /// 组装「目标存储无法保存部分应用信息」提示。
    func makeStorageLimitationRequest(_ capabilities: StorageCapabilities, dest: URL) -> WarningSheetRequest {
        let driveName = MountMigrationGuidance.driveName(for: dest.path)
        let items = capabilities.missing.map { $0.localizedDescription }.joined(separator: "\n")
        AppLogger.shared.logContext(
            "迁移目标无法保存部分应用信息",
            details: [
                ("destination", dest.path),
                ("drive_name", driveName),
                ("missing", capabilities.missing.map(\.rawValue).joined(separator: ","))
            ],
            level: "WARN"
        )
        return WarningSheetRequest(
            title: "迁移目标无法保存部分应用信息".localized,
            tint: .orange,
            intro: String(format: "目标磁盘「%@」不支持以下项目：\n\n%@\n\n迁移后应用仍可正常打开和使用，应用签名校验也仍然通过。但上面这些信息无法保留：文件权限会变成磁盘的固定默认值，部分应用内部共用的文件会各存一份（占用更多空间），少数应用的自定义图标等资源可能缺失。\n\n如果这个应用带有需要管理员权限的后台服务，迁移后可能无法正常工作。这种情况建议改用 APFS 格式的磁盘。".localized, driveName, items),
            documentationURL: DocumentationLink.url(page: "storage-capabilities", anchor: "summary"),
            onCancel: { pendingStorageLimitationApps = [] },
            actions: [
                WarningAction("仍要迁移".localized, style: .preferred) {
                    let apps = pendingStorageLimitationApps
                    pendingStorageLimitationApps = []
                    storageLimitationRequest = nil
                    DispatchQueue.main.async {
                        proceedWithMigration(
                            validApps: apps,
                            dest: dest,
                            skipStorageLimitationCheck: true
                        )
                    }
                }
            ]
        )
    }

    /// 组装「外部副本可能已降级」提示。
    ///
    /// A restore copies the bundle *from* the external volume. If that volume
    /// could not store ACLs, hard links, resource forks or permission bits, the
    /// copy it holds was written without them — the loss happened during the
    /// migration and restoring cannot recover it. Say so before the user acts,
    /// because afterwards the external original is deleted and the gap becomes
    /// permanent.
    func makeDegradedRestoreRequest(apps: [AppItem], source: URL,
                                            capabilities: StorageCapabilities? = nil) -> WarningSheetRequest {
        let names = apps.map { $0.displayName }.localizedListJoined
        let driveName = MountMigrationGuidance.driveName(for: source.path)
        let resolvedCapabilities = capabilities ?? StorageCapabilityProbe.probe(destination: source)
        let items = (resolvedCapabilities?.missing ?? []).map { $0.localizedDescription }.joined(separator: "\n")
        AppLogger.shared.logContext(
            "还原的外部副本可能已降级",
            details: [
                ("source", source.path),
                ("drive_name", driveName),
                ("apps", names),
                ("missing", capabilities?.missing.map(\.rawValue).joined(separator: ",") ?? "(unknown)")
            ],
            level: "WARN"
        )
        return WarningSheetRequest(
            title: "外部存储上的应用包可能已降级".localized,
            tint: .orange,
            intro: String(format: "以下应用目前存放在「%@」上，这块磁盘不支持以下项目：\n\n%@\n\n这些应用是在迁出时被复制到这里的，当时就已经无法保留上述信息。还原会把这份副本复制回本机，但无法补回已经丢失的部分——还原完成后，外部原件会被删除，这些缺失将变成永久的。\n\n如果这些应用对权限或访问控制有要求，建议不要在此时还原，而是重新安装官方版本。".localized, driveName, items),
            documentationURL: DocumentationLink.url(page: "storage-capabilities", anchor: "degraded"),
            onCancel: { pendingDegradedRestoreApps = [] },
            actions: [
                WarningAction("仍要还原".localized, style: .preferred) {
                    let pending = pendingDegradedRestoreApps
                    pendingDegradedRestoreApps = []
                    degradedRestoreRequest = nil
                    if pending.count == 1 { executeMoveBack(app: pending[0]) }
                    else { executeBatchMoveBack(validApps: pending) }
                }
            ]
        )
    }

    /// 组装「自更新应用迁移」确认弹窗的内容快照。
    func confirmUpdateProtection(for apps: [AppItem], onChoice: @escaping (Bool) -> Void) {
        guard let selection = UpdateProtectionSelection(apps: apps, service: AppMigrationService(), onChoice: onChoice) else {
            onChoice(false)
            return
        }
        updateProtectionSelection = selection
    }

    struct UpdateProtectionSelection: Identifiable {
        let id = UUID()
        let names: String
        let routes: [(route: AppUpdateRoute, beforeStoreMigration: Bool)]
        let onChoice: (Bool) -> Void

        init?(apps: [AppItem], service: AppMigrationService, onChoice: @escaping (Bool) -> Void) {
            var names: [String] = []
            var routes: [(AppUpdateRoute, Bool)] = []
            for app in apps {
                let bundles = service.updateConfirmationBundles(for: app)
                if bundles.isEmpty { continue }
                names.append(app.displayName)
                for url in bundles {
                    let route: AppUpdateRoute
                    if case .success(let identity) = AppIdentityResolver.resolve(at: url), identity.bundleIsLocked == false {
                        route = AppUpdateRoute.inspect(identity)
                    } else {
                        route = .unknown
                    }
                    routes.append((route, app.willMigrateToStoreDirectory))
                }
            }
            guard !routes.isEmpty else { return nil }
            self.names = names.localizedListJoined
            self.routes = routes
            self.onChoice = onChoice
        }
    }

    struct UpdateProtectionDialog: View {
        let selection: UpdateProtectionSelection
        let dismiss: () -> Void
        @Environment(\.updateRecommendation) private var context

        var body: some View {
            WarningSheet(ContentView.updateProtectionRequest(for: selection, context: context), onResolve: dismiss)
        }
    }

    static func updateProtectionRequest(for selection: UpdateProtectionSelection,
                                        context: UpdateRecommendationContext) -> WarningSheetRequest {
        let recommended = selection.routes.allSatisfy {
            $0.route.availability(in: context, beforeStoreMigration: $0.beforeStoreMigration).isAvailable
        }
        let introduction = updateMigrationIntroduction(names: selection.names)
        return WarningSheetRequest(
            title: "自更新应用迁移".localized,
            icon: "arrow.triangle.2.circlepath",
            tint: .orange,
            intro: introduction.plain,
            introText: introduction.text,
            documentationURL: DocumentationLink.url(page: "blog/how-updates-work", anchor: "migration"),
            actions: [
                WarningAction("锁定迁移".localized) {
                    selection.onChoice(true)
                },
                WarningAction(recommended ? "非锁定迁移（推荐）".localized : "非锁定迁移".localized,
                              style: recommended ? .preferred : .normal, isDefault: recommended) {
                    selection.onChoice(false)
                }
            ]
        )
    }

    static func updateMigrationIntroduction(names: String) -> (plain: String, text: Text) {
        let template = "以下应用的更新方式可能受到迁移影响：\n\n%@\n\n• 非锁定迁移：不对应用包加锁，可尝试继续使用应用内更新。在%@中开启“应用更新守护”后，AppPorts 可协助处理更新异常，但无法保证所有应用都能处理成功。\n\n• 锁定迁移：对应用包加锁，应用内更新可能受限。需要更新时，可先通过 AppPorts 迁回本机。\n\n实际更新效果取决于应用自身的更新方式。".localized
        let settings = "设置".localized
        let marker = UUID().uuidString
        let parts = String(format: template, names, marker).components(separatedBy: marker)
        let plain = String(format: template, names, settings)
        guard parts.count == 2 else { return (plain, Text(plain)) }
        let prefix = parts[0].hasSuffix(" ") ? String(parts[0].dropLast()) : parts[0]
        let text = Text(prefix + "\u{202F}") + Text(Image(systemName: "gearshape")) + Text("\u{202F}" + settings) + Text(parts[1])
        return (plain, text)
    }

    /// 应用是否“受保护、难以自动迁移”：App Store 应用或归属 root 的包。
    /// 这类应用从 /Applications 删除/替换通常会因权限被拒（NSFileWriteNoPermissionError 513）。
    func protectedMigrationReason(for app: AppItem) -> String? {
        if app.isAppStoreApp { return "App Store".localized }
        if isRootOwnedBundle(at: app.path) { return "root" }
        return nil
    }

    /// 判断包是否归属 root（且当前用户不是 root）——普通删除会因权限失败。
    func isRootOwnedBundle(at url: URL) -> Bool {
        guard getuid() != 0,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let ownerID = (attrs[.ownerAccountID] as? NSNumber)?.uintValue else {
            return false
        }
        return ownerID == 0
    }

    
    /// Resolve all version choices before creating any candidate in this batch.
    /// The service revalidates the selected source and target under its lock.
    func confirmUnrecognizedAppReplacements(
        apps: [AppItem], destination: URL,
        completion: @escaping ([String: AppMigrationService.ReplacementChoice]) -> Void
    ) {
        do {
            let service = AppMigrationService()
            var choices: [String: AppMigrationService.ReplacementChoice] = [:]
            var paths: [String] = []
            for app in apps {
                let target = AppSearchExclusionService.destination(for: app, in: destination)
                if let choice = try service.replacementChoice(for: app, destinationURL: target),
                   choice.versionComparison == .unrecognized {
                    choices[app.id] = choice
                    paths.append(app.displayName + "\n" + choice.sourceURL.path + "\n→ " + choice.destinationURL.path)
                }
            }
            guard !choices.isEmpty else { completion([:]); return }
            let confirmedChoices = choices
            appReplacementRequest = WarningSheetRequest(
                title: "选择要保留的应用版本".localized,
                icon: "arrow.triangle.swap", tint: .orange,
                intro: "以下位置已有同一应用，但无法自动比较版本。继续会使用本地版本；新副本校验完成后才替换并清理外盘旧版。".localized,
                detail: paths.joined(separator: "\n\n"),
                actions: [WarningAction("使用本地版本并继续".localized, style: .preferred) {
                    completion(confirmedChoices)
                }]
            )
        } catch {
            showError(title: "无法迁移".localized, message: error.localizedDescription)
        }
    }

}
