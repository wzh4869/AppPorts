# Agent Note: pnpm 包仓库只读展示与缓存分层收录

Status: implemented

## Problem

用户在 Issue #131 反馈 macOS 下 `~/Library/pnpm/store` 体积过大，希望将其加入「工具目录」迁移到外置存储。但 pnpm 的内容寻址仓库并非普通可重建缓存：

1. 在 macOS APFS 上，pnpm 默认通过 `clonefile`（CoW）或硬链接将 `~/Library/pnpm/store` 中的文件共享到各项目 `node_modules/.pnpm`。一旦把仓库迁移到外置卷，内盘项目仍在引用的文件块或 inode 不会释放，且后续在内盘项目执行 `pnpm install` 会因跨文件系统（`EXDEV`）退化为完整文件拷贝，既拖慢安装又让内盘多项目失去去重共享，反而增加内盘占用。
2. 若仓库内存在指向本地项目 `node_modules` 的硬链接，`TreeCopySession` 默认拒绝跨选区硬链接（`hardlinkOutsideSelection`）。
3. `~/Library/pnpm` 根目录同时包含 `global`、`.tools` 与加入 `$PATH` 的全局命令入口，不能作为单一缓存目录整体迁出；而真正的纯缓存位于 `~/Library/Caches/pnpm`（索引元数据与 `pnpm dlx` 临时缓存）。

## Decision

在工具目录清单（`AppPorts/Utils/DataDirScanner/DataDirScanner+DotFolderCatalog.swift`）对 pnpm 目录按风险分层收录：

- **`Library/pnpm/store` 归入 `restrictedToolFolders`（`.restricted`，`.optional`）**：在工具目录列表中展示占用体积但不开放迁移，排除在「可释放空间」统计之外；列表描述与锁定原因均明确说明跨卷退化风险，并引导用户优先运行 `pnpm store prune` 清理已无项目引用的旧包。
- **`Library/Caches/pnpm` 归入 `packageAndToolchainFolders`（`.migratable`，`.optional`）**：与 `Library/Caches/pip`、`Library/Caches/Homebrew`、`Library/Caches/Yarn` 一致，作为可安全迁移的纯缓存目录开放迁移。
- **收紧 `pendingRelink` 准入条件**（`AppPorts/Utils/DataDirScanner/DataDirScanner.swift`）：缺失本地目录时的外置槽位同名接回探测要求 `entry.isMigratable == true`，避免 `Library/pnpm/store`（末段名 `store` 较为泛化）在本地不存在时被外置槽位中的无关同名目录误判为「待接回」；本地已有软链或挂载记录的既有恢复路径保持不变。

Xcode 目录额外禁止从既有链接进入接管流程，详见[使用时间排序与只读工具目录](2026-12-29-使用时间排序与只读工具目录.md)。

## Alternatives considered

- **为 `Library/pnpm/store` 开放迁移并接入跨界硬链接分离**：复用[恢复微信文件与视频迁移](../bug-fix/2026-11-23-恢复微信文件与视频迁移.md)已验证的 `separatesExternalFileHardlinks` 机制，可以让含硬链接的 pnpm 仓库顺利迁出而不破坏本地 `node_modules`。但即便搬迁成功，仍无法改变跨卷后内盘 `pnpm install` 退化为完整拷贝、且在用包无法释放内盘空间的物理约束，容易给普通用户造成“越迁越占内盘、越装越慢”的反向体验，因此不作为默认开放能力。
- **整体收录 `Library/pnpm` 目录**：能以 `pnpm` 避免末段名 `store` 过于泛化，但会连带把 `global`、`.tools` 与 `$PATH` 中的全局命令行脚本迁到外置盘，外置盘离线即导致终端全局命令失效，影响面过大，予以否决。
- **完全不收录 `Library/pnpm/store`，仅在 Issue 中说明**：改动最小，但用户在 AppPorts 工具目录页仍看不到该目录的体积占比，也得不到 `pnpm store prune` 的就地引导；改为只读展示既安全又能在产品内直接闭环。

## Consequences

- **收益**：用户可在工具目录中直接看到 `~/Library/pnpm/store` 的真实占用并获得 `pnpm store prune` 清理指引；`~/Library/Caches/pnpm` 获得与其他包管理器缓存一致的可迁移支持；受限工具目录不会因外置槽位同名子目录触发错误的「待接回」状态。
- **代价**：确实希望强行把 `~/Library/pnpm/store` 迁往外置盘的少数高级用户仍需在工具目录之外自行管理（例如将项目与自定义 `store-dir` 同置于外置盘，或直接利用 pnpm 在外置盘自动创建的 `.pnpm-store`）。

## Verification

- `DataDirScannerTests.testPnpmStoreIsReadOnlyWithCleanupGuidanceAndPnpmCacheIsMigratable`、`testKnownDotFolderExternalNamesAreUnique`、`testKnownDotFoldersAreNotNested` 覆盖目录注册、只读属性、清理引导文案、可释放空间排除与 `pendingRelink` 拦截。
- `LocalizationAuditTests` 覆盖 5 条新增文案在全部 22 种支持语言下的完整性。
- Release `xcodebuild clean build` 验证完整应用构建通过。
