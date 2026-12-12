# Agent Note: 物理 APFS 子卷与原生 APFS 稀疏包双引擎共存架构

Status: implemented

## Problem

AppPorts 原有沙盒容器与数据目录挂载迁移依赖外部存储为原生 APFS 容器（或由用户预先在侧边栏手动创建「APFS 应用库映像」）。该现状存在三类真实痛点：

1. exFAT / HFS+ / NTFS / SMB / NAS 等非 APFS 外置存储用户无法直接点「迁移数据」免格盘挂载，必须先理解并手动创建磁盘映像，或回退经典重签名模式。
2. 新建稀疏磁盘映像默认采用 8 MiB 分片，在较大容量下会导致 `bands/` 文件数量过多；同时缺少面向普通用户的异常拔盘 `fsck_apfs` 脏检、安全推出联动与空间回收闭环。
3. 用户缺乏一个直观入口来查看外置盘在线状态、按需测速、安全拔盘以及已迁移应用/数据卷/映像/链接的概况与手动空间回收。

同时，引入自动稀疏映像必须保持极简心智模型——**APFS 盘直接用 APFS 卷，非 APFS / NAS 盘自动用稀疏磁盘映像**——绝不破坏现网已迁移的物理 APFS 子卷、旧版 8 MiB「应用库映像」（含其内含数据卷与 SMB NetFS 重连）及后台登录代理，更不能在已挂载的旧版应用库映像里再嵌套第二层 `.sparsebundle`。

## Decision

AppPorts 在原有挂载迁移管线下方抽象统一承载卷引擎协议 `BackingVolumeEngine`（[BackingVolumeEngine.swift](../../../../AppPorts/Utils/BackingVolumeEngine.swift)）与共享模型（[BackingEngineModels.swift](../../../../AppPorts/Models/BackingEngineModels.swift)），让上层的目录扫描、进程占用检测、复制校验、原路径挂载、后台重挂与无损迁回共用同一套事务与恢复管线，底层拆分为两个 `struct` 后端：

- `APFSSubvolumeBackend`（[APFSSubvolumeBackend.swift](../../../../AppPorts/Utils/APFSSubvolumeBackend.swift)）：逐字包装既有 `DiskUtility` 物理 APFS 子卷逻辑，对既有纯物理 APFS 用户及已挂载旧版应用库映像保持零行为变更。
- `SparseBundleBackend`（[SparseBundleBackend.swift](../../../../AppPorts/Utils/SparseBundleBackend.swift)）与 `SparseBundleCommandSet`（[SparseBundleCommandSet.swift](../../../../AppPorts/Utils/SparseBundleCommandSet.swift)）：为非 APFS / NAS 目标盘提供免格盘原生 APFS `.sparsebundle` 容器（内部自动管理池滚池与大包隔离，支持单应用按需 AES-256 独立加密）。

### 极简自动路由（无设置页策略开关，无 APFS 卷数阈值）

纯函数决策器 `BackingEngineRouter`（[BackingEngineRouter.swift](../../../../AppPorts/Services/BackingEngineRouter.swift)）直接按目标盘文件系统决定底层引擎，不在设置页暴露策略下拉框、纯净无分区开关或 APFS 卷数阈值（[AppStoreSettingsView.swift](../../../../AppPorts/Views/AppStoreSettingsView.swift)、[MigrationPreferences.swift](../../../../AppPorts/Models/MigrationPreferences.swift)）：

1. 目标不可用或为系统根卷时返回 `.unavailable`；显式开启经典模式时返回 `.classicModeActive`，不静默劫持既有经典模式。
2. **原生 APFS 目标（含已挂载的旧版应用库映像 `/Volumes/<映像名>`）**：除非用户显式点击「加密后迁移…」请求单应用 AES-256 独立加密，否则**一律使用 APFS 卷**（`.apfsSubvolume`），不设 15 卷上限阈值，从根源杜绝“应用库映像内嵌套第二层 `.sparsebundle`”。
3. **非 APFS 盘（exFAT / HFS+ / NTFS）与网络共享（SMB / NFS / AFP / WebDAV / 远程挂载）**：自动路由至 `.sparsebundle`（免格盘支持沙盒原路径挂载、硬链接与 `clonefile`），单池达到内部安全上限（默认 15 项 / 64 GiB）时由 `SparseBundlePoolCoordinator` 自动滚建下一池，对普通用户无感。
4. **单应用按需加密**：仅在迁移确认框显式点「加密后迁移…」时创建独立 AES-256 `.sparsebundle`，口令由 [SparseBundleEncryptionService.swift](../../../../AppPorts/Services/SparseBundleEncryptionService.swift) 托管于独立钥匙串服务 `com.appports.encrypted-sparse-image`（账户为大写子卷 UUID），不混入共享池。

### 旧版「应用库映像」兼容、统一 64 MiB 新建与 SMB 断网重连

- **存量 8 MiB 不动、新建统一 64 MiB**：[AppLibraryImageService.swift](../../../../AppPorts/Services/AppLibraryImageService.swift) 新建应用库映像与 `SparseBundleCommandSet` 统一显式传 `-imagekey sparse-band-size=131072`（64 MiB 分片），避免大映像 8 MiB 分片爆炸；对用户已创建的旧版 8 MiB 映像保持 100% 兼容（绝不校验拒绝，也不提供高风险的双倍空间一键整包转换）。
- **纯数据 `.sparsebundle` 打通 SMB NetFS 断网重连**：`ContainerMountRecord`、`ProvisionedBackingVolume` 与 `BackingPoolRecord` 持久化可选 `networkShareURL`（经 [AppLibraryImageRecovery.swift](../../../../AppPorts/Services/AppLibraryImageRecovery.swift) `sanitizedShareURL` 脱敏，绝不存密码）及共享内相对路径；`SparseBundleBackend.attach` 在映像离线且存在合法网络共享记录时，先通过 `AppLibraryImageRecovery.connectShare` 走 NetFS 主动重连 SMB 共享，再解析最新挂载路径并执行 `attach + fsck_apfs -n + mount`。

### `.sparsebundle` 安全红线与总览面板

- **挂载粒度红线**：`BackingMountRedLines`（[BackingMountRedLines.swift](../../../../AppPorts/Services/BackingMountRedLines.swift)）复用 `DataPathPolicy.evaluate(_:)` 执行精确路径拒绝，同时禁止挂载家目录/系统根、任何 `.app` 包或其内部路径、与现有受管记录重叠的路径及本地符号链接镜像。
- **一键安全拔盘**：`DiskEjectionService`（[DiskEjectionService.swift](../../../../AppPorts/Services/DiskEjectionService.swift)）按「进程占用检测 → 持久化暂停 → 逐个非强制卸载子卷 → `.sparseBundle` 空挂载点加 `0o500 + UF_IMMUTABLE`（物理 APFS 保持 `0o500`）→ 非强制 `hdiutil detach` → 标记 `.clean` → Finder 弹出」执行。
- **自动与手动空间回收**：空闲态满足 `> 2 GiB 且 > 20%` 时由 `OperationMaintenance.runIdleSparseBundleCompactIfNeeded` 持锁回收；前台由总览面板经 [ManualSparseCompactService.swift](../../../../AppPorts/Services/ManualSparseCompactService.swift) 发起（同时支持自动数据稀疏映像与旧版应用库映像），动手前先检测运行中的关联应用并弹窗提示用户正常退出（`NSRunningApplication.terminate()`，绝不强杀），再走 `MigrationTaskCenter` + `OperationLock` 执行卸载 → `hdiutil compact` → 自动挂回。
- **异常拔盘自检与恢复**：挂载前标记 `.dirty`，干净卸载并 `detach` 后标记 `.clean`；重挂发现 `.dirty` 时以 `-nomount` 附加并执行只读 `/sbin/fsck_apfs -n /dev/diskXsY`（兜底 `diskutil verifyVolume`），异常则拒绝静默挂载，经 [SparseBundleRecoveryAdvisor.swift](../../../../AppPorts/Services/SparseBundleRecoveryAdvisor.swift) 呈现本地化恢复指引（后台代理永不自动修复）。
- **总览看板（可配置默认启动页）**：[OverviewDashboardView.swift](../../../../AppPorts/Views/Overview/OverviewDashboardView.swift)、[OverviewDashboardModel.swift](../../../../AppPorts/Services/OverviewDashboardModel.swift) 与 [ExternalDriveSpeedBenchmark.swift](../../../../AppPorts/Services/ExternalDriveSpeedBenchmark.swift) 展示外置盘在线状态、容量、按需顺序读写测速（本地 256 MiB / 网络 64 MiB，`F_NOCACHE` 绕缓存，测完或取消即删临时文件并按卷 UUID 与路径持久化结果至 `UserDefaults`，绝不后台静默跑盘）、一键安全拔盘，以及按 0 项自动隐藏规则呈现的已迁移分类明细与对应快捷入口（外置应用、磁盘工具、回收空间/Finder、打开目录）。总览页同时接入 `DiskEjectionController` 退让协议（订阅 `yieldRevision` 与 `willUnmountNotification`，在 `suppressesVolumeAccess` 为真时停止访问目标卷并同步「正在推出… / 重试弹出 / 自动挂载已暂停 / 重新挂载映像」状态），在 `PermissionReadiness` 缺失或待核对时展示克制的权限提醒卡片并一键跳转设置页，且支持在设置页「启动设置」中自由选择 5 个默认启动页（总览、应用迁移、应用数据、工具目录、目录迁移）。

### 台账与向后兼容契约

- `ContainerMountRecord.currentSchemaVersion` 保持 `1`，新增字段（`backingEngine`、`imagePath`、`imageRelativePath`、`backingVolumeUUID`、`networkShareURL`、`poolID`、`imageHealth`、`lastKnownLogicalUsedBytes`）全部为 `Optional`，旧记录解码 `backingEngine == nil` 一律视为 `.apfsSubvolume`。
- `ContainerMountStore` 文档 `schemaVersion` 解码范围扩展至 `2...14`，新增 `pools: [BackingPoolRecord]`；仅当文档包含非空 `pools` 或 `.sparseBundle` 挂载记录/事务时才写入版本 `14`，纯物理 APFS 用户维持 ≤ 13。
- `UF_IMMUTABLE`（`uchg`）仅对 `.sparseBundle` 离线挂载点施加，物理 APFS 子卷继续使用 `0o500`；`MountPointLease.clearImmutableFlag(at:)` 在租约初始化、空挂载点清理与 `ContainerVolumeMigrator.moveTree` 两侧做 `lstat` 身份校验后自动清标。
- `BackingEngineWiring.registerRuntimeDefaults()` 在主应用启动（[Appports.swift](../../../../AppPorts/Appports.swift)）与后台代理入口（[ContainerMountAgentInstaller.swift](../../../../AppPorts/Services/ContainerMountAgentInstaller.swift)）同时注册。

## Existing-note audit

- [SMB 上的 APFS 应用库映像](../feature/2026-10-29-SMB上的APFS应用库映像.md)：部分重叠，已互链。旧版应用库映像继续复用 `/Volumes/<映像名>` 与 NetFS 主动重连；本决策将其新建分片统一升级为 64 MiB、纳入总览面板与手动空间回收，同时通过「APFS 盘一律走 APFS 卷」彻底避免在旧映像内嵌套第二层 `.sparsebundle`。
- [离线挂载点允许路径查找并保持禁止本地写入](../bug-fix/2026-10-30-readable-offline-mount-guards.md)：部分重叠，已互链。继续保留物理 APFS 离线挂载点 `0o500` 可读防写规则，仅在 `.sparseBundle` 离线挂载点叠加 `UF_IMMUTABLE` 并在重挂/清理前按 `st_dev`/`st_ino` 解锁。
- [非应用数据目录可选卷挂载](../feature/2026-12-03-非应用数据目录可选卷挂载.md) 与 [卷挂载目录还原](../feature/2026-12-03-卷挂载目录还原.md)：部分重叠，继续复用其挂载与还原事务，底层透明接入双引擎。
- [显式外盘弹出](../feature/2026-10-23-explicit-disk-ejection.md)、[应用库映像主动卸载](../bug-fix/2026-11-08-应用库映像主动卸载.md) 与 [外盘弹出时界面主动退让避免自占卷](../bug-fix/2026-11-26-外盘弹出时界面主动退让避免自占卷.md)：部分重叠，沿用“先落持久化暂停、再卸载、失败绝不误弹”的顺序契约与界面主动退让机制，扩展覆盖目标盘上的数据稀疏映像与新增总览页。

## Alternatives considered

- **在 APFS 物理盘上设置 15 卷阈值自动切共享池，并在设置页暴露多档迁移策略与纯净无分区开关**：曾实现初版，但实际使用中物理 APFS 卷超过 15 个并无故障实据，而引入共享池反而为 APFS 盘叠加虚拟磁盘层开销、空间不自动回收、schema 14 降级约束以及旧版应用库映像内嵌套稀疏包的风险，且大幅增加用户理解成本；因此砍掉设置页策略项与 APFS 卷数阈值，回归「APFS 盘 = APFS 卷，非 APFS / NAS = 稀疏磁盘映像」。
- **提供一键将旧版 8 MiB 映像转换为 64 MiB 分片**：`hdiutil convert` 不能原地转换，需要额外一倍剩余空间并在卸载全部应用的情况下整包重写（NAS 上动辄传输数百 GB、耗时逾一小时），而存量 8 MiB 映像本身可正常工作；因此采取「存量不动、新建统一 64 MiB」。
- **使用 `diskutil image create blank` 统一建包**：macOS 27 上 `diskutil image create blank` 不支持指定 `sparse-band-size`，固定产出 8 MiB 分片；因此统一使用 `hdiutil create ... -imagekey sparse-band-size=131072`。
- **对所有引擎（含物理 APFS 子卷）统一加 `UF_IMMUTABLE`**：会导致纯物理 APFS 用户降级回旧版后 `MountPointLease.init` 的 `fchmod` 与 `rmdir` 报 `EPERM`；因此限定仅 `.sparseBundle` 离线挂载点施加 `UF_IMMUTABLE`。

## Consequences

- **收益**：用户零心智负担（无复杂策略开关）；APFS 物理盘与旧版应用库映像零嵌套、零性能倒退；exFAT / NTFS / HFS+ / SMB NAS 免格盘自动可用且支持断网 NetFS 重连；新建映像统一 64 MiB 分片且 100% 兼容存量 8 MiB 映像；总览看板集中提供外置盘体检、按需测速、安全拔盘与带退出应用提示的手动空间回收。
- **代价与约束**：
  - 首次写入数据稀疏映像记录后，台账文档版本升至 `14`；旧版 AppPorts 降级读取时会按既有 fail-closed 机制只读拒绝加载（纯物理 APFS 用户仍停留在 schema ≤ 13，不受影响）。
  - 64 MiB 分片减少了文件数与压缩开销，但单个小稀疏包的最小回收粒度与尾部空隙上限也放大到 64 MiB。
  - 双层文件系统（宿主管盘 + `.sparsebundle` 内 APFS）存在 `diskimagesiod` 额外 I/O 层，大户在非 APFS 盘上运行会收到性能提示。
  - `hdiutil` 在 macOS 27 上会在 stderr 输出 deprecation 警告；命令封装只解析 stdout plist 并以退出码与 `Info.plist` 校验为准，若未来 macOS 移除 `hdiutil` 的 `sparse-band-size` 支持，需迁移至新版 `diskutil image` 参数。
