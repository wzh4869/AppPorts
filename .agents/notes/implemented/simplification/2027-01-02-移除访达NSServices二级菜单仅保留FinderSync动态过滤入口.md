# Agent Note: 移除访达 NSServices 二级菜单仅保留 FinderSync 动态过滤入口

Status: implemented

## Problem

[访达右键服务复用总览迁移校验](../feature/2026-12-29-访达右键服务复用总览迁移校验.md) 此前在提供 `AppPortsFinderSync.appex` 一级菜单的同时，保留了 `Info.plist` 中的 `NSServices` 作为免启用扩展的兜底入口。但 macOS `NSServices` 只能按 UTI 类型（`com.apple.application-bundle`、`public.folder`）静态注册，无法在弹出右键菜单前按真实路径动态隐藏，导致用户右键外置盘目录、受保护主目录、已迁移启动入口或 AppPorts 本体时仍会在「服务 / 快速操作」二级菜单中看到「使用 AppPorts 迁往外置盘…」，误导用户尝试迁移不允许迁移的对象，并造成一级与二级菜单重复出现。

## Decision

移除 `NSServices` 二级菜单注册，访达右键迁移统一收敛到可动态路径过滤的 `AppPortsFinderSync.appex` 一级菜单：

- 从 `Tools/DockTilePlugin/AppPorts-Info.plist` 删除 `NSServices` 配置项，保留 `CFBundleURLTypes`（`appports://`）与 `NSDockTilePlugIn`。
- 从 `AppDelegate.applicationDidFinishLaunching` 移除 `NSApp.servicesProvider` 赋值，保留 `NSUpdateDynamicServices()` 调用以在旧版升级后主动刷新 macOS `pbs` 服务缓存、清掉残留二级菜单项。
- 保留 `AppPorts/ServicesMenu.xcstrings`（供 `script/build_finder_sync_extension.sh` 生成扩展 22 语言 `.lproj`）与 `FinderMigrationServiceProvider`（继续承接 `appports://migrate` URL 队列）。

## Existing-note audit

- [访达右键服务复用总览迁移校验](../feature/2026-12-29-访达右键服务复用总览迁移校验.md)：部分取代其中「保留 `NSServices` 兜底」的决定，保留 Finder Sync 扩展、设置开关、`WriterAdmission` 排除规则与 `appports://migrate` 队列设计，双向互链。

## Alternatives considered

- **保留 `NSServices` 并在点击后由总览页拦截报错**：无需删除 `Info.plist` 配置，但外置盘、受保护目录和已迁移入口的右键二级菜单仍持续暴露无效入口，徒增困惑与误点；未启用扩展的用户本来就可以直接拖入总览窗口，无需低精度兜底。

## Consequences

- **收益**：消除访达「服务 / 快速操作」中的重复与误导入口，用户在访达右键仅在允许迁移的本机 `.app` 与用户子目录上看到带图标的一级菜单。
- **代价**：未在「设置 → 访达右键菜单」启用 `AppPortsFinderSync.appex` 时，访达右键不再提供兜底服务项；用户仍可在设置页或新版本说明页一键开启，或直接将项目拖入总览窗口迁移。

## Verification

- `FinderMigrationServiceTests` 与 `LocalizationAuditTests` 保持通过，`verify-agent-note-*.ts` 全部通过，且升级安装后 `pbs` 不再展示「服务」下的重复菜单项。
