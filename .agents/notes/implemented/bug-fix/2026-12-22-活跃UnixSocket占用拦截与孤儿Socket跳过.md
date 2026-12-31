# Agent Note: 活跃 Unix Socket 占用拦截、一键退出与孤儿 Socket 安全跳过

Status: implemented

## Problem

WorkBuddy 等 Electron / 多进程工具在数据目录（例如 `~/.workbuddy/.runtime/pac-rpc/workbuddy-pac-<pid>-<hash>.sock`）内创建 Unix domain socket（`S_IFSOCK`，`mode=140600`）用于后台进程通信。在 [WorkBuddy 与 Qoder 目录收敛及更新策略](../feature/2026-12-20-workbuddy-qoder-目录与更新策略.md) 将 WorkBuddy 收敛为 `~/.workbuddy` 整体挂载迁移后，实际迁移暴露了三个叠加缺口（Issue #137）：

1. **进程占用检查对 Unix socket 存在盲区**：macOS 上 `lsof +D` 与 `lsof +f` 仅按常规文件 vnode 匹配，不会列出目录下活跃的 `AF_UNIX` 套接字。若后台守护进程仍在监听 `.sock`，前置占用检测与切换前守卫均返回 `0` 个占用者，无法拦截也无法唤起一键退出界面。
2. **残留孤儿 `.sock` 阻断整目录迁移**：进程退出或崩溃未 `unlink()` 时，磁盘会永久残留 0 字节的 `S_IFSOCK` 空壳（本身不含持久数据、无法 `open()` 复制，应用重启后会重建）。严格复制器 `TreeCopySession` 一律拒绝 `S_IFSOCK`，导致即使应用与后台进程都已彻底退出，整目录迁移仍会在建卷后因 `mode=140600` 失败回滚。
3. **混合占用与中途占用缺少一键收口，且工具目录挂载迁移遗漏应用关联**：当占用进程同时包含顶层 `.app` 与独立后台进程（`ppid == 1`）或包含多个父应用时，`WriterResolutionSheet` 缺少「一键退出全部并继续」；执行中途或重试阶段抛出的 `Failure.writers` / `Failure.volumeHolders` 未在失败弹窗中接入进程处理面板；`DataDirsView.performMountMigrateNow` 在工具目录页未回落读取 `item.associatedBundleIdentifier`，导致底层挂载迁移与落盘 `ContainerMountRecord` 丢失应用标识。

## Decision

按「活跃 socket 必须拦下并支持一键退出、确认无进程监听的残留孤儿 socket 在受控路径下安全跳过并清理」拆分职责，同时保留 `TreeCopySession` 独立调用默认拒绝 `S_IFSOCK` 的严格契约。

### 1. 基于 `lsof -U` 的活跃 Unix socket 占有探测与一键退出

- **`DataOperationSafety` 增加 Unix socket 探测**：`detectWriterProcesses` 与 `requireNoKnownWriters` 在检查目录（或 socket 目标本身）时，除常规 `lsof +D` / `+f` 外，追加执行一次 `/usr/sbin/lsof -nP -U -F pcftan`（超时 30 秒，直接读内核 socket 表而无需遍历目录树）。
- **精确解析与合并**：`DataOperationSafety.unixSocketProcesses(in:ownPID:under:pathLimit:)` 仅采信描述符类型为 `tunix` 且绑定路径匹配 `equivalentFilterRoots(for:)`（兼容 `/tmp`↔`/private/tmp`、`/var`↔`/private/var` 与卷等价前缀）的条目，排除自身 PID，无论 `.writersOnly` 还是 `.anyVolumeReference` 模式均视为活跃占用；再通过 `mergingWriterProcesses` 与常规句柄占用按 PID 去重合并，统一走 `addingParentInfo`（Electron 多进程回溯顶层 `.app`）与 `addingStartTimes`（防 PID 复用误杀）。`lsof -U` 超时、退出码非 `0`/`1` 或出现未豁免 stderr 诊断时保持 fail-closed。
- **`WriterResolutionSheet` 补齐混合场景「一键退出全部并继续」**：当检测到多个顶层父应用，或同时存在顶层 `.app` 父应用与独立后台进程时（`WriterResolutionSheet.needsQuitAllAction`），将「一键退出全部并继续」设为默认按钮——先对全部顶层父应用请求正常退出（`NSRunningApplication.terminate()` 保留未保存文档提示），同时对不归属这些父应用的独立后台进程执行带启动时刻校验的 `DataOperationSafety.terminate`，再轮询复检，全部释放后自动继续迁移。
- **失败弹窗穿透接入进程处理 + 工具目录应用关联补齐**：`DataOperationIssue.occupiedPath(_:)` 穿透 `AutomaticRecoveryError`、`MigrationError` 与 `DataDirError` 提取被占用的目标路径，`DataDirsView.presentAPFSFailure` 据此展示默认按钮「处理占用进程并重试」，点击后拉起 `WriterInterventionPanel` 清空占用再触发原重试闭包；`DataDirsView.performMountMigrateNow` 补上 `?? item.associatedBundleIdentifier`。

### 2. 受控跳过源端单链接孤儿 `S_IFSOCK` 与防 TOCTOU 安全清理

- **显式授权、默认仍严格拒绝**：`TreeCopySession.copy` 与 `TreeCopySession.snapshot` 新增默认值为 `false` 的 `skipsOrphanUnixSockets: Bool`。仅在已由 `DataOperationSafety`（含 `lsof -U`）确认无活跃占用的数据迁移与还原入口（`ContainerVolumeMigrator.copyPreparation`、`DataDirMover.copy` 与 `DataDirMover.createLink`）显式传入 `true`；独立调用继续拒绝 `S_IFSOCK`，并在报错详情中以可读中文提示指出其为应用运行时通信文件（Unix socket）而非仅输出 `mode=140600`。
- **跳过条件严格收窄**：`TreeCopySession.isOrphanUnixSocket(parent:name:expectedDevice:)` 仅允许跳过**非根目录、同设备（不跨挂载边界）、单链接（`st_nlink == 1`）的 `S_IFSOCK` 子节点**；硬链接 socket、根目录本身是 socket、符号链接与字符/块设备仍一律拒绝。扫描实际跳过至少一个孤儿 socket 时记录单次 `DIAG` 日志（脱敏路径样本与数量），并在 `TreeCopySnapshot.skipsOrphanUnixSockets` 中写入 `true`；若源目录不含任何 socket，该字段保持 `nil`（与旧清单字节一致，且后续若突然新出现 socket 仍会被 `verifyUnchanged` 拒绝）。
- **目标端不放宽，源端清理防 TOCTOU**：
  - `verifyCopy` 核验目标端时始终保持 `skipsOrphanUnixSockets: false`（目标端从未写入 socket，若出现即校验失败）。
  - `verifyUnchanged` 与 `removeVerifiedCopy`（仅当 `ownershipRole == .source && snapshot.skipsOrphanUnixSockets == true`）沿用该授权跳过源端孤儿 socket；若原 socket 位置被替换为普通文件或目录，扫描会立即检出额外正式条目并阻断切换或删除。
  - `removeNode` 在删除全部已核验子项后调用 `removeResidualOrphanSockets`：先 `fstatat(..., AT_SYMLINK_NOFOLLOW)` 核验同设备单链接 `S_IFSOCK`，再用 `renameExclusivelyAt` 改名至独占隔离名并二次 `fstatat` 复核节点身份与 `S_IFSOCK` 属性，最后 `unlinkat`，消除改名与删除之间的 TOCTOU 窗口，绝不误删真实数据文件。

## Existing note audit

按 `DataOperationSafety`、`WriterResolutionSheet`、`TreeCopySession`、`socket`、`fifo`、`lsof` 检索活跃笔记（跳过 `archived/`）：

- [复制持久 FIFO 节点，不读取瞬时管道消息](2026-10-14-fifo-copy.md)：**部分取代**。该篇确立 FIFO 节点复制并保持「socket 仍拒绝」；本次维持独立 `TreeCopySession` 默认拒绝 `S_IFSOCK`，但在数据迁移路径补充 `lsof -U` 活占有拦截后，允许跳过并安全清理无监听的源端单链接孤儿 `S_IFSOCK`。已在两篇间建立双向相对链接。
- [卷卸载与还原检测全句柄占用](2026-12-06-卷卸载与还原检测全句柄占用.md)：**部分重叠**。延续其 `ProcessInspectionMode`、顶层 `.app` 祖先回溯与首次退出按钮策略，新增 `lsof -U` 活跃 Unix socket 探测与混合占用一键退出。
- [迁移前的进程占用拦截](../feature/2026-12-03-迁移前进程占用拦截.md)：**部分重叠**。延续 `WriterResolutionSheet` 复检闭环与重试拆分设计，补齐失败弹窗穿透拉起面板与混合占用「一键退出全部并继续」。
- [WorkBuddy 与 Qoder 目录收敛及更新策略](../feature/2026-12-20-workbuddy-qoder-目录与更新策略.md)：**部分重叠**。本次解决 `.workbuddy` 整目录迁移遇到 `.runtime/pac-rpc/*.sock` 及工具目录漏传 `associatedBundleIdentifier` 的实机缺陷。
- [目录显示、执行权限与严格数据复制分开约束](../architecture/2026-10-01-data-path-copy-safety.md)：**部分重叠**。严格数据复制的内容/元数据/拓扑校验契约保持不变，孤儿 socket 例外限定在单链接同设备 `S_IFSOCK` 且目标端绝不放宽。
- 其余命中笔记（大目录超时预算、挂载卷系统产物过滤、双引擎架构等）均与本次改动无决策冲突。

## Alternatives considered

### 为什么不继续一律拒绝所有 `S_IFSOCK`、仅改报错文案让用户手动删除？

该方案最保守、不触碰 `TreeCopySession` 任何代码与快照格式，也不会引入任何跳过节点逻辑。但在 WorkBuddy、Docker、Electron 等工具中，进程异常退出或被 `SIGKILL` 结束时极易在隐藏目录（如 `~/.workbuddy/.runtime/pac-rpc/`）残留僵尸 `.sock`；即便用户先通过「一键结束进程」杀掉后台 daemon，被强杀的进程仍会在磁盘留下 `.sock` 空壳，导致刚点完「结束并继续」迁移立刻再次失败，形成糟糕闭环。因此在 `lsof -U` 证明无活跃进程占用后跳过并安全清理孤儿 `.sock` 才能形成完整可用闭环。

### 为什么不在 `TreeCopySession` 中直接用 `connect(AF_UNIX)` 探测 socket 存活，而是由 `DataOperationSafety` 用 `lsof -U` 拦截？

直接对 `.sock` 执行非阻塞 `connect()` 不需要调用外部命令，且可直接放在复制器内判断单个节点。但它有两个硬伤：第一，对仍在监听的真实服务端发起 `connect()` 会产生真实连接/断连副作用，可能触发业务日志或状态变更，且对未 `listen()` 的 `SOCK_DGRAM` 或仅 `bind()` 套接字会误返 `ECONNREFUSED`；第二，`connect()` 拿不到持有进程的 PID、进程名与父 `.app`，无法驱动 `WriterResolutionSheet` 展示和一键退出。`lsof -nP -U -F pcftan` 为纯只读内核查询、耗时约 50 ms 且直接返回 PID 与绑定路径，因此将存活判定收口在 `DataOperationSafety`。

### 为什么不在检测到目标目录含 `.sock` 时才按需调用 `lsof -U`？

按需调用可以省去无 `.sock` 目录上的一次 `lsof -U`。但要知道目录树里有没有 `.sock` 必须先全树遍历一遍，对微信等数十万文件的大目录开销远高于一次约 50 ms 的 `lsof -U`（且与 `lsof +f` 整卷探测跳过目录遍历的设计相悖）。此外，按 `lsof -U` 直接过滤可覆盖进程刚创建或未扫描路径下的活跃 socket，因此对目录检查直接追加轻量 `lsof -U`。

## Consequences

**收益**：
- `~/.workbuddy` 等含运行时 `.sock` 的目录现在具备完整闭环：有后台进程监听 `.sock` 时前置与后端守卫均能精确识别并弹出 `WriterResolutionSheet` 一键退出；进程退出后遗留的 0 字节孤儿 `.sock` 不再阻断迁移或旧副本清理。
- 多应用或「`.app` + 独立后台进程」混合占用时可直接通过「一键退出全部并继续」收口；执行中途撞上占用失败时也可从失败弹窗一键拉起处理面板后重试。
- 工具目录挂载迁移不再丢失 `associatedBundleIdentifier`，底层运行态复查与挂载记录归属完整。

**代价与边界**：
- 每次目录级占用检查（`detectWriterProcesses` / `requireNoKnownWriters`）增加一次 `lsof -nP -U -F pcftan` 子进程调用（约 50 ms），单次检查仍满足既有超时预算。
- 若后台进程在 `DataOperationSafety` 检查通过后、且在 `TreeCopySession` 扫描开始前的极短窗口内新建了一个尚未被主切换复查拦下的新 `.sock`，扫描阶段可能跳过该新 socket，但切换前的第二次 `requireNoKnownWriters`（含 `lsof -U`）仍会将其拦下并拒绝切换。
- 仅跳过同设备、单链接、非根目录的 `S_IFSOCK`；若某个应用将活跃 socket 绑定在相对路径（非 `/` 开头导致 `lsof -U` 未输出绝对路径）且无其他打开句柄，其 `cwd` 仍会被 `anyVolumeReference` 捕获，但在 `writersOnly` 模式下无法通过路径前缀匹配。
- 新增 3 条用户可见文案已补齐全部 22 种支持语言翻译（含 Braille 盲文）。

## Verification

- 定向单元测试（Debug，5 个套件共 287 项执行，0 失败，1 项既有 benchmark 跳过，`** TEST SUCCEEDED **`）：
  - `DataOperationSafetyTests` 与 `ContainerVolumeMigratorTests`（Swift Testing 143/143 通过）：覆盖 `lsof -nP -U -F pcftan` 解析与跨路径别名合并、真实监听 `.sock` 子进程在 `.writersOnly` / `.anyVolumeReference` 下被拦截及 `DataOperationSafety.terminate` 一键结束后残留孤儿 `.sock` 放行、`WriterResolutionSheet` 混合占用「一键退出全部并继续」判定、`DataOperationIssue.occupiedPath` 穿透解包，以及 `ContainerVolumeMigrator.migrateAndComplete` 携带 `.workbuddy/.runtime/pac-rpc/wb.sock` 孤儿 socket 迁移并清空源副本。
  - `TreeCopySessionTests`（61 项执行、60 通过、1 项既有 benchmark 跳过）：覆盖默认调用严格拒绝 `S_IFSOCK` 与可读中文提示、`skipsOrphanUnixSockets: true` 下完整复制/编解码/`verifyCopy`/`verifyUnchanged`/`removeVerifiedCopy` 清理闭环、无 socket 目录基线保持 `nil` 且后续突现 socket 仍被拦截、孤儿 socket 被替换为普通文件阻断清理、硬链接 socket 拒绝以及目标端意外 socket 拒绝。
  - `DataDirMoverTests`（54/54 通过）。
  - `LocalizationAuditTests`（29/29 通过，新增 3 条词条全部 22 语言及盲文规则审计通过）。
- Release 洁净构建（`xcodebuild clean build -scheme "AppPorts" -configuration Release -destination 'platform=macOS'`，关闭签名）：`** BUILD SUCCEEDED **`，全部改动文件 0 新增编译警告。
- Agent Notes 四项门禁脚本（`verify-agent-note-tree.ts`、`verify-agent-note-format.ts`、`verify-archived-agent-notes.ts`、`check-note-anchors.ts`）全部通过。
- 未在本轮执行实机外置 APFS 盘上运行真实 `WorkBuddy.app` 触发 `pac-rpc` 弹窗与端到端迁移验收，待维护者实机确认。
