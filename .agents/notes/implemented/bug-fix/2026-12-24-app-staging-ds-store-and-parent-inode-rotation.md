# Agent Note: 应用暂存目录清理 Finder 元数据与系统父目录 inode 轮换适配

Status: implemented

## Problem

Issue #138 暴露了应用本体迁移收尾链上的三条叠加缺陷，会导致已提交的外置盘暂存目录（`.appports-transfer-<UUID>`）及部分未切换的应用迁移记录永久卡死，并每 60 秒向日志重复输出告警：

1. **暂存目录仅含 `.DS_Store` 即永久记为 `unclaimedPaths`**：`AppTransferTransaction.removeEmptyStage` 直接用 `contentsOfDirectory(atPath:).isEmpty` 判空；只要 Finder 写入过常规隐藏 `.DS_Store`，目录就被保留进 `unclaimedPaths` 且 `stagingCleanupComplete` 永不为 `true`，而仓库内 `TreeCopySession` 与 `ExternalDirectoryReadmeService` 已将普通单链接 `.DS_Store` 视为可丢弃元数据。
2. **macOS 系统更新会轮换 `/Applications` 与 `/Applications/Utilities` 的 inode，永久阻断重试**：实测 macOS 27.3（26C62）上 `/System/Volumes/Data/Applications` 与 `/Applications/Utilities` 的创建时间戳与 `SystemVersion.plist` 完全一致，说明 macOS SSV 更新会重建这两个 firmlink 目标目录并赋予新 inode（同一引导 Data 卷 `volumeUUID` 及内部用户 `.app` inode 保持不变）。而 `continueTransfer`、`observeActivation`、`removeEmptyStage`、`requireActive`、`reconcileSignatureFacts`、`AppTransferForceRecovery`、`PrivilegedAppTransfer` 及 `AppMigrationService.retryDisposition` 均对父目录做精确 `inode` 匹配，且已提交清理还会跨侧校验对侧父目录并反复重检已删除的 `portalStagePath`，导致任何跨系统更新残留的应用迁移记录都无法完成清理、取消或自动收束。
3. **应用迁移自动维护缺少退避，且隐藏暂存目录在 Finder 中难以定位**：`OperationMaintenance.performMaintenance` 未对 `AppTransferRecord` 施加 `CleanupRetryBackoff`；当暂存目录真实残留用户未知文件或遭遇不可推进错误时，每 60 秒重复重试刷屏日志。此外，旧按钮对点号开头的隐藏暂存目录调用 `activateFileViewerSelecting`，Finder 仅打开上级目录而不会展示隐藏文件夹内容。

## Decision

- **在 `removeEmptyStage` 中仅安全清理受检的 Finder 一次性元数据**：
  - 当 `stageIdentity` 匹配且以 `open(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)` 固定目录描述符后，经 `fstat` + `DataPathIdentity.capture` 二次核验目录身份，仅当目录内**全部**条目均为同设备（`st_dev == dirInfo.st_dev`）、普通文件（`S_IFREG`）、单链接（`st_nlink == 1`）的 `.DS_Store` 或 `._.DS_Store` 时，经 `store.recheckWriterAdmission()` 后通过 `unlinkat` 移除并执行 `rmdir`（对瞬时 `ENOTEMPTY` 最多复试一次）。
  - 同名子目录、符号链接、共享硬链接（`st_nlink > 1`）或与任意其他文件共存时，必须保持零删除并保留在 `unclaimedPaths`。
- **窄化放行 macOS 系统维护的 Applications 父目录 inode 轮换，同时守住任意目录替换红线**：
  - `AppTransferTransaction.verifiedLiveParentIdentity` 仅对显式白名单 `defaultSystemManagedParentPaths`（`["/Applications", "/Applications/Utilities"]`，可通过 `AppTransferHooks.systemManagedParentPaths` 在测试中注入）在**同非空 `volumeUUID`、无符号链接祖先、真实目录（`S_IFDIR`）**前提下接受轮换后的新 inode；外置盘、自定义目录及测试目录继续强制精确 inode 匹配，维持 `testSuccessorReceiptRejectsReplacedParent`、`testCommittedStageWarningDoesNotDisappearWithReplacedParent` 与 `testOfflineVolumeDoesNotRetireMissingCandidate` 的既有安全不变量。
  - 在任何单次同步屏障（`synchronizeStagingParent`、`synchronizeCleanupParent`、`AppTransferForceRecovery` 复制前后、`PrivilegedAppTransfer` 描述符核验）内部，始终用进入屏障前捕获的实时 `liveParentIdentity` 做严格精确 inode 核对，确保操作中途的目录替换仍被拒绝。
  - 对已提交记录（`isSwitchComplete == true`），`continueTransfer` 与 `requireActive` 不再跨侧要求对侧父目录，由 `observeActivation` 与各待办步骤各自核验自身所在父目录；`recordCommit` 在 `phase == .committed && !cleanupItems.isEmpty` 时只复核 `observeActivation`；`AppTransferRecord` 新增向后兼容可选字段 `stageRemoved` / `portalStageRemoved`，避免已清理一侧在后续重试时再次触发对侧检查。
  - `AppMigrationService.retryDisposition` 在未切换记录的父目录位于系统维护根路径之下（如 `/Applications/<Vendor>`）且与在线引导 Data 卷 `volumeUUID` 一致、但该子目录已缺失或被替换且无已切换入口时，判定为 `.terminal` 交由 `retireUnrecoverableTransfers()` 仅归档账本（不删任何应用或文件），避免永久阻塞原路径。
- **保留真实未知材料，采用指数退避 + 一键打开 Finder + 返回即自动收尾（方案 A）**：
  - `AppTransferRecord` 新增向后兼容可选字段 `retryFailureCount` / `nextAutomaticRetryAt`，`OperationMaintenance.performAppTransferMaintenance` 复用 `CleanupRetryBackoff`（`60s → 300s → 1800s → 7200s → 86400s`），失败后从结束时刻计时退避；前台手动重试、总览「重新检查」（`ignoresAppTransferBackoff: true`）以及存在仅剩未知文件记录时从 Finder 切回主窗口（`NSApplication.didBecomeActiveNotification`）均绕过退避立即复核，使在 Finder 删除未知文件后待办卡片可即时自动消失；处于拔盘暂停（`DiskEjectionError.paused`）时静默跳过而不累积失败计数。
  - 新增 `AppTransferFinderReveal`：对存在的普通非包目录（特别是隐藏的 `.appports-transfer-*` / `.appports-entry-*` 暂存目录）直接调用 `NSWorkspace.shared.open` 打开目录内部，对 `.app` 包或常规文件继续使用 `activateFileViewerSelecting`（绝不误启动应用包）。总览卡片在已提交记录仅剩单个 `unclaimedPaths` 时直接提供一键「在访达中查看」主动作；应用恢复弹窗与数据异常处理弹窗（`DataCleanupResolutionSheet` 的 `pendingCleanups`、`preservedMaterials` 与未切换数据迁移项）统一提供一键直达目录内部的 Finder 入口。
- **零数据空壳自动清扫与总览「已保留」统一透明展示**：
  - `AppTransferTransaction.sweepEmptyOrphanStagingDirectories` 在持锁与 `WriterAdmission` 保护下，仅清理精确匹配 `.appports-transfer-<UUID>` / `.appports-entry-<UUID>`、未被任何活跃或损坏记录引用、非符号链接且目录内为空（或仅含普通单链接 `.DS_Store` / `._.DS_Store`）的历史空壳目录；`AppTransferForceRecovery.removeEmptyRecoveryStageIfOnlyReceipt` 在强制回迁后若暂存目录仅剩 `recovery.plist`（无被替换的真实应用）一并移除空壳。
  - 总览 `.retainedBackups`（「历史旧副本 · 当前未使用」）扩展为统一汇聚：本机主动保留的数据旧副本（`cleanupDisposition == .keep`）、历史数据保留材料（`preservedMaterials`）、磁盘上现存的签名备份快照（`SignatureHistoryStore.materials()`），以及由 `OverviewDashboardModel.discoverOrphanRetainedArtifacts` 以纯只读顶层扫描发现的无主隐藏历史遗留（仅匹配 `/Applications`、在线外置目标目录与 `AppPorts.noindex` 顶层的 `.appports-force-restore-*`、`.appports-entry-*`、`.appports-transfer-*`、`.appports-shipit-backup-*`、`.appports-migration-backup-*`、`.appports-restore-*`、`.appports-deleting-*`、`.appports-cleanup-*`、`.appports-link-backup-*` 及 `.appports-app-backups` 非符号链接非空目录/应用包，严格排除所有已被账本或 `.updateBackups` 认领的路径，并绝不触碰 `.appports-tmp-*` Tauri 运行时目录、`.appports-exclusion-*` 恢复日志/暂存与 `.appports-recovery-archive` 等活跃运行时元数据；测试环境默认隔离，拔盘退让时完全跳过）。总览异步测算总占用体积与逐项体积并按从大到小排序；当 `.retainedBackups` 不含可由数据恢复弹窗处理的记录时（`hasManageableDataRetainedCopies == false`），右侧主按钮自动切换为内联「查看详情 / 收起」，并提供「一键移到废纸篓」及逐项「删除」（移到废纸篓）与 `AppTransferFinderReveal` 一键直达 Finder 入口。所有用户触发的清理统一经 `MigrationTaskCenter` 串行化：签名快照复用 `CodeSigner().deleteSignatureMaterial(id:moveToTrash: true)`，无主遗留经 `OverviewDashboardModel.trashOrphanRetainedArtifact` 在持 `OperationLock` 与 `recheckWriterAdmission()`、严格校验父目录白名单、目录名前缀白名单、`lstat` 真实非符号链接目录、fail-closed 实时账本未认领以及无运行中应用后调用 `FileManager.default.trashItem`（可还原，绝不永久递归删或提权删），从 Finder 或界面删除后即时自动刷新列表。

## Existing-note audit

- [迁移以持久化切换和可重试清理为完成依据](../architecture/2026-10-10-verified-transfer-lifecycle.md)：部分重叠，继续作为应用事务生命周期权威，已在 `## Related decisions` 中双向互链。
- [卷盘点与清理退避适配后台任务和加密卷](../architecture/2026-10-22-volume-state-adaptation.md)：部分重叠，本次将相同的 `CleanupRetryBackoff` 调度与普通单链接 `.DS_Store` 窄边界延伸至应用转移记录与暂存目录清理。
- [区分系统管理的标签与可移植应用元数据](2026-10-13-system-managed-metadata.md)：部分重叠，沿用“只豁免已证明归属的窄名单，不扩大为任意隐藏文件”的原则。

## Alternatives considered

- **对任意父目录仅凭同 `volumeUUID` 或子对象 inode 匹配放行父目录变化**：实现最统一，无需维护系统路径白名单，且能覆盖用户自建子目录被重建后的继续清理。但仓库既有红线（`testSuccessorReceiptRejectsReplacedParent` 明确断言「Matching the root alone cannot admit a replaced parent」，以及同卷临时目录下的 `testCommittedStageWarningDoesNotDisappearWithReplacedParent`、`testOfflineVolumeDoesNotRetireMissingCandidate`）禁止仅凭子对象或同卷接受被替换的普通父目录，因此将父目录轮换放行严格限定在 macOS 系统更新实际重建的 `/Applications` 与 `/Applications/Utilities`，其余目录仅在未切换记录已证实不可推进时归档账本而不执行删除。
- **对仅剩 `unclaimedPaths` 的已提交记录自动归档收束（方案 B）**：能彻底消除界面待办与后续后台检查，但会在用户尚未察觉的情况下把误放入隐藏 `.appports-transfer-*` 目录的真实个人文件从界面上隐去。最终按维护者确认采用方案 A：后台退避至每日一次以消除刷屏，同时在总览与恢复弹窗提供一键直达目录内部的 Finder 入口，让用户在 Finder 中移走文件或显式结束任务。
- **清理前无条件递归删除暂存目录，或继续使用 `activateFileViewerSelecting` 定位隐藏目录**：直接递归删目录虽然代码最短，但违背“未知材料绝不删除”的安全红线；而 `activateFileViewerSelecting` 选中点号开头的隐藏目录时，Finder 默认不展示隐藏项，用户只能看到空泛的上级目录，因此改为区分非包目录（`open` 进目录）与文件/`.app` 包（`activateFileViewerSelecting`）。
- **后台自动清理无主非空 `.appports-*` 历史遗留而非只读曝光**：历史旧版本或早年中断的迁移会在 `/Applications` 或外置盘留下未被任何现存 plist 账本引用的非空隐藏备份/暂存目录（例如 `.appports-force-restore-*`、`.appports-entry-*`、`.appports-app-backups` 或失去回执的 `.appports-shipit-backup-*.app`）。因无账本证明其内部是否还混有用户需要保留的旧版应用，故绝不在后台自动删除，仅做纯只读顶层扫描并汇总至总览 `.retainedBackups`，由用户确认后主动触发清理。
- **对无主历史遗留直接做永久递归删除（`rm -rf`）或管理员提权删除**：虽可一次清空磁盘空间，但一旦目录中残留用户自己放入的个人文件即不可恢复，且会引入新的提权删除攻击面；最终改为统一走可还原的 `FileManager.default.trashItem`（移到废纸篓）并保持 fail-closed 六重安全校验，若个别目录因系统/root 权限拒绝移动则报错并引导用户点击旁边的 Finder 按钮按系统权限删除。

## Consequences

- **收益**：
  - 修复 Issue #138：已有 2.7.1 残留的已提交记录（外盘暂存目录仅含 `.DS_Store` 且 `/Applications` inode 已因 macOS 更新轮换）升级后可自动清理完成并移除账本；
  - 跨 macOS 系统更新的未切换记录可正常续跑，源已丢失/被替换的旧记录自动收束释放路径阻塞；
  - 存在真实未知文件的记录不再每 60 秒刷屏日志，且用户可在总览与恢复页一键打开隐藏暂存目录内部处理文件。
- **代价与重访边界**：
  - `defaultSystemManagedParentPaths` 当前硬编码为 `["/Applications", "/Applications/Utilities"]`；若未来 macOS SSV 更新开始轮换其他受管应用根目录，需要相应扩充并补验证。
  - `AppTransferRecord` 新增 4 个可选字段（`stageRemoved`、`portalStageRemoved`、`retryFailureCount`、`nextAutomaticRetryAt`）；旧版 plist 可无损解码，但降级回旧版 AppPorts 后这些字段会被忽略且退回旧校验行为。

## Verification

- 2026-12-25（macOS 27.3 / 26C62，Xcode 27.0 / 27A266a）：
  - 定向执行 5 个受影响测试套件：`AppTransferTransactionTests`（111 项，含 9 项新增回归）、`AppMigrationServiceTests`（64 项）、`LocalizationAuditTests`（29 项，覆盖全部 22 语言与盲文/火星文校验）、`OverviewAndCompactTests` + `OperationMaintenanceProgressTests`（Swift Testing 共 57 项，含总览一键打开 Finder、保留项体积聚合、无主历史遗留只读扫描及 6 重安全移入废纸篓用例），合计 **261 项全部通过**（0 失败）。
  - 执行带 `Apple Development` 签名的通用架构（`arm64 + x86_64`）Release 洁净构建（`2.7.1 Build 176`）并经 `codesign --verify --deep --strict` 通过，实机验证 Issue #138 `.DS_Store` + 旧 `/Applications` inode 自动自愈、未知文件保留与退避不刷屏以及无主空壳清扫。
  - 三条 Agent Notes 门禁脚本与源码锚点检查全部通过。
- **验证缺口**：系统更新轮换 `/Applications` inode 的回归通过将临时测试目录注入 `AppTransferHooks.systemManagedParentPaths` 及模拟旧 inode 记录验收，未在真实 macOS 27.3 → 27.4 OTA 升级现场重复执行完整应用迁移。
