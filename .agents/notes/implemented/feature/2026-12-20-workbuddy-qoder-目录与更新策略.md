# Agent Note: WorkBuddy 与 Qoder 目录收敛及更新策略

Status: implemented

## Problem

实机反查 `WorkBuddy.app`（`com.tencent.workbuddy.mac`）主进程发现两个与既有假设不符的约束：

1. **应用本体无法在外置存储直接应用内更新**：`main/mac-dmg-launch.js` 中的 `isNonUpdatableMacAppPath` 会把所有路径包含 `AppTranslocation` 或以 `/Volumes/` 开头的可执行文件判定为「从 DMG 运行」，触发 `update.dmg.blockedMessage` 并要求迁回「应用程序」文件夹。既有更新路由却将 WorkBuddy 登记为 `.shipIt`（「可用」），导致列表徽章与实际更新行为矛盾，迁移前也缺少明确告知。
2. **`~/.workbuddy` 根目录及插件目录拒绝符号链接**：主进程（`main/index.js`、`main/authority-snapshot.js`、`main/daemon-bootstrap.js`）多处检查 `lstat().isSymbolicLink()` 并校验 `realpath(path) === path`，且 `binaries` 与锁文件依赖内部硬链。既有工具目录清单只收录 `.workbuddy/binaries` 与 `.workbuddy/plugins` 两个子目录，既未覆盖根目录，又未阻止软链踩坑；而直接替换清单条目会影响已迁移子目录的老用户还原与嵌套安全。

同时，社区反馈希望补充 Qoder 国际版与国内版根目录（`~/.qoder` 与 `~/.qoder-cn`）迁移支持。

## Decision

1. **WorkBuddy 更新路径与迁移前告知**：
   - `AppUpdateRoute` 新增 `.moveBackToUpdate`，`UpdateAvailability` 新增对应状态（橙色徽章「需迁回」，`isAvailable == false`），解释文案明确提示需先迁回本机更新后再重新迁出。
   - `AppUpdateRoute.verifiedApplications` 将 `com.tencent.workbuddy.mac` 从 `.shipIt` 改为 `.moveBackToUpdate`。
   - `AppMigrationService.usesOrdinaryUpdateMigration` 仍保留 `com.tencent.workbuddy.mac`，不弹锁定/非锁定选择且不加 `uchg` 锁；新增 `moveBackUpdateNoticeBundles(for:)`，按真实包身份识别需迁回更新的应用包（兼容改名与文件夹子应用）。
   - `ContentView.prepareAppTransfers` 在 `migrationRiskRequest` 之后串联 `moveBackUpdateNoticeRequest`，单选提供「继续迁移」，混选额外提供「仅迁移其他应用」。

2. **`~/.workbuddy` 根目录收口为仅支持挂载迁移，并兼容历史子目录**：
   - `KnownDotFolder` 新增 `symlinkMigrationBlockedReason: String?`，支持声明静态挂载专用目录。
   - 主清单 `DataDirScanner.knownDotFolders` 将 `.workbuddy/binaries` 与 `.workbuddy/plugins` 替换为 `.workbuddy`（「WorkBuddy 数据」），设置 `symlinkMigrationBlockedReason`，强制走挂载迁移（APFS 外置盘走物理 APFS 子卷，非 APFS 外置盘在非经典模式下走 APFS 稀疏磁盘镜像）。此类目录在本地缺失时不会生成基于软链的 `pendingRelink`。
   - 两条旧子目录移入独立的 `DataDirScanner.legacyMigratedDotFolders`，主清单继续保持无父子嵌套与末段唯一约束。
   - `DataDirScanner.scanKnownDotFolders` 仅在检测到旧子目录已处于非本地状态或存在受管链接/挂载/恢复记录（且不是已被 `.workbuddy` 根挂载覆盖时的 `parentRestricted`）时展示旧子项以便还原，同时将本地 `.workbuddy` 标为 `isMigratable = false`，提示先还原已迁移的子目录再迁移根目录，避免套娃嵌套。
   - `DataDirScanner.allKnownDotFoldersForMetadata` 合并主清单与历史兼容子目录，供 `LeftoverDataVolumeService`、`ExternalDirectoryConsolidationService` 与 `DataDirMover` 查询元数据与遗留卷归属。

3. **新增 `.qoder` 与 `.qoder-cn` 工具目录**：
   - 在 `aiAssistantFolders` 新增 `.qoder`（关联 `com.qoder.app` / `Qoder.app`）与 `.qoder-cn`（关联 `com.qodercn.app` / `Qoder CN.app`）。
   - 本机实查 `Qoder.app` 内部未发现对 `~/.qoder` 根目录执行 `realpath === path` 的强校验，因此保持普通可迁移条目（APFS 盘下默认优先一键挂载迁移，非 APFS 盘支持软链或下拉选稀疏磁盘镜像挂载）。

## Existing note audit

- [非锁定迁移默认选择与普通更新应用](2026-11-16-非锁定迁移默认选择与普通更新应用.md)：部分取代——WorkBuddy 仍保留普通非锁定迁移例外，但新增迁回更新提示弹窗并修正更新路由。
- [应用更新可用性与守护就绪判断](2026-11-21-应用更新可用性与守护就绪判断.md)：部分取代——`com.tencent.workbuddy.mac` 的已验证更新路由由 `.shipIt` 改为 `.moveBackToUpdate`，其余应用路由与守护就绪规则不变。
- `archived/feature/2026-12-05-工具目录补充开发相关目录.md`：历史归档快照，仅作背景参考，不修改。
- 活跃 `proposed/` 与 `rejected/` 中无同职责提案。

## Alternatives considered

- **允许对 `~/.workbuddy` 使用符号链接迁移**：改动更小，但会直接触发 WorkBuddy 的 `realpath` 与 `isSymbolicLink()` 检查，导致扩展校验抛错与插件缓存静默失效，且跨非 APFS 盘无法保留硬链。因此强制收口到挂载迁移。
- **继续只保留 `.workbuddy/binaries` 与 `.workbuddy/plugins`**：避免老用户兼容逻辑，但无法满足迁移完整 `.workbuddy` 根目录的需求，且 `~/.workbuddy/plugins` 本身仍会被主进程反软链检查拦截。
- **直接删除历史子目录定义**：清单更干净，但已迁移 `.workbuddy/binaries` 或 `.workbuddy/plugins` 的老用户会在工具目录页失去还原入口，且可能误对父目录 `.workbuddy` 执行嵌套迁移。改为 `legacyMigratedDotFolders` 按需展示并拦截父目录。
- **复用 `AppBodyMigrationPolicy.requiresConfirmation` 弹出风险确认**：可以少写一个弹窗，但通用风险文案（「应用或依赖它的工具可能无法正常工作」）不能准确说明 WorkBuddy「运行正常、仅应用内更新需迁回本机」的实际行为，因此新增语义独立的 `moveBackUpdateNoticeRequest`。

## Consequences

- WorkBuddy 在应用列表直接显示橙色「更新 · 需迁回」徽章，迁移前明确告知需迁回本机才能更新，同时仍保持非锁定普通迁移。
- `~/.workbuddy` 根目录可安全通过 APFS 子卷或稀疏磁盘镜像迁移，保持真实目录语义与 `realpath` 一致，支持内部硬链、SQLite 与 IPC；代价是外置盘未连接时 WorkBuddy 无法正常读写本地运行状态。
- 老用户若已迁移 `.workbuddy/binaries` 或 `.workbuddy/plugins`，界面仍保留对应还原入口并阻止对 `.workbuddy` 套娃迁移。
- `~/.qoder` 与 `~/.qoder-cn` 可在工具目录中独立迁移，并支持总览遗留数据卷识别。
- 新增 12 条用户可见文案均已补齐全部 22 种支持语言翻译；保留原有 `WorkBuddy 运行时`、`WorkBuddy 插件` 等旧子目录词条供兼容展示使用。

## Verification

- 决策笔记门禁脚本（`verify-agent-note-tree.ts`、`verify-agent-note-format.ts`、`verify-archived-agent-notes.ts`、`check-note-anchors.ts`）通过。
- 专项单元测试覆盖 `AppScannerTests`、`AppTransferTransactionTests`、`DataDirScannerTests`、`LeftoverDataVolumeTests`、`LocalizationAuditTests`。
- Release 洁净构建（`xcodebuild clean build -scheme "AppPorts" -configuration Release`）通过。
- 未在本轮执行真实外置盘对 `~/.workbuddy` / `~/.qoder` / `~/.qoder-cn` 的端到端迁移与启动验收，待维护者实机确认。
