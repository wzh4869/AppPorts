# Agent Note: 纯文档变更跳过 Xcode CI 并接入文档与同步检查

Status: implemented

## Problem

在仓库根目录修改 `README*.md`、`PRIVACY.md`、`SECURITY.md`、`.agents/notes/` 或 `User_docs/` 等纯文档资源时，PR 与合入 `main` 仍会拉起全套 macOS runner 执行 Xcode Release 编译与完整回归测试（耗时十余分钟），浪费计算资源并拉长文档合入反馈周期。同时，CI 缺少对 `User_docs` 构建检查、Agent Notes 门禁以及跨文件 Markdown 一致性的自动校验，导致 `PRIVACY.md`、`SECURITY.md`、`User_docs/AGENTS.md` 出现事实漂移。

## Decision

1. **在 Xcode 工作流内通过前置路径门控跳过纯文档运行**：
   - `.github/workflows/build.yml` 与 `.github/workflows/post-merge-validation.yml` 在最前方增加运行于 `ubuntu-latest` 的 `changes` 作业，调用共用脚本 `.github/scripts/detect-app-changes.sh` 检查本次变更文件。
   - `.github/scripts/detect-app-changes.sh` 采用显式非应用路径白名单（`*.md`、`User_docs/*`、`.agents/*`、`.claude/*`、`.workbuddy/*`、`.github/ISSUE_TEMPLATE/*`、`.github/PULL_REQUEST_TEMPLATE.md`、`.github/workflows/docs-check.yml`、`.github/scripts/check-markdown-sync.mjs`、`assets/*`、`sponsors.json`），并用 `git -c core.quotePath=false diff -z --name-only` 处理含中文字符的文件名（如中文笔记）。只有全部变更文件都命中白名单时才输出 `run_app=false`，其余未知文件、应用源码、测试或工作流本身改动一律回退 `run_app=true`；`workflow_dispatch` 手动触发恒定运行完整 Xcode 检查。
   - 当 `run_app=false` 时，`PR Smoke Check`、`Tests (Advisory)`、`Post-merge Tests`、`Post-merge Release Build` 与 `Post-merge Validation` 均以 `skipped` 结束，不启动 `macos-latest` runner。
2. **新增独立文档、笔记与跨文件同步工作流**：
   - 新增运行于 `ubuntu-latest` 的 `.github/workflows/docs-check.yml`，在文档、笔记、工作流脚本或资源路径变更时触发，执行：
     - Agent Notes 三项校验（`verify-agent-note-tree.ts`、`verify-agent-note-format.ts`、`verify-archived-agent-notes.ts`，由 Node 24 原生执行 TypeScript）。
     - 跨文件一致性脚本 `.github/scripts/check-markdown-sync.mjs`（校验 `SECURITY.md` 支持版本系列与 `User_docs/docs/public/latest.json` 对齐、`PRIVACY.md` 与 `User_docs/docs/*/privacy.md` 日期及条款一致性、`User_docs/AGENTS.md` 与 `User_docs/README.md` 文章计数与 `User_docs/config/docs-navigation.json` 一致、根目录 Markdown 相对链接与单 H1 结构规范）。
     - `User_docs` 下的 `npm run docs:build`、`npm run docs:typecheck` 与 `npm run docs:check`。
3. **同步既有的根目录文档漂移**：
   - 补齐 `PRIVACY.md` 中英文第 8、9 条关于诊断包脱敏对照表（`DiagnosticMaps/`）、`<item_xxxx>`/`<account_xxxx>` 及通知权限的说明，更新 `SECURITY.md` 当前支持版本为 `2.6.x`，修正 `User_docs/AGENTS.md` 文章数为 `31`，并统一根目录文档的单 H1 标题层级与 `README_CN.md` 图标提示。

## Existing note audit

- [贡献流程入口](2026-10-25-contributor-workflow-entrypoints.md)：部分重叠；该篇确立了“纯文档改动不需要应用构建、共用脚本作为 Xcode 检查唯一入口”的原则，本篇将“纯文档不跑 Xcode CI、改跑文档检查”落地到 GitHub Actions 并同步更新 `CONTRIBUTING.md` 与 `CLAUDE.md`，互相引用。
- [合并后验证并行执行测试和构建](../../archived/process/2026-11-19-post-merge-parallel-validation.md)：部分重叠；该篇保留 `Post-merge Tests`、`Post-merge Release Build` 与 `Post-merge Validation` 的并行结构与产物门禁，本篇仅为其前置添加 `changes` 路径门控，不改动各 macOS 验证步骤与产物名称。
- [决策笔记集中维护](2026-10-14-agent-notes-adoption.md)：部分重叠；该篇约定笔记检验命令，本篇将其正式接入 CI 的 `docs-check.yml`，笔记存放位置与格式规则不变。
- [升级 Agent Notes 门槛、目录护栏、源码锚点与 CI 防删门禁](2026-12-13-升级AgentNotes门槛与防删锚点门禁.md)：部分重叠；该篇在 `docs-check.yml` 的 `Verify Agent Notes` 步骤继续补强目录防删检查与源码 `// Note:` 锚点无死链检查。
- 检索 `proposed/` 与 `rejected/` 中关于 CI、workflow 与 docs check 的记录，未命中同题提案或已否决记录。

## Alternatives considered

- **在 `build.yml` 顶层 `on.pull_request` 直接使用 `paths-ignore`**：配置最简，但如果仓库分支保护将 `PR Smoke Check` 设为必过状态检查，顶层忽略路径会导致工作流根本不触发，使检查长期卡在 `Expected` 而阻塞纯文档 PR 合并。改为前置 `changes` 作业条件跳过 `pr-smoke`，可让 GitHub 收到明确 `skipped` 状态。
- **使用黑名单列举源码路径（只监听 `AppPorts/**`）或引入第三方 `dorny/paths-filter`**：黑名单容易遗漏根目录工程配置或构建脚本的修改；引入第三方 Action 会增加外部依赖面。采用基于仓库自带 `git diff` 的白名单脚本，新增未知文件时默认安全回退到运行完整 Xcode CI。
- **在 GitHub Actions 中通过 `npx tsx` 下载运行笔记校验**：需要额外在线拉取 `tsx` 包且在无根 `package.json` 时依赖远程解析；实测 Node 24 可直接原生执行这组校验脚本，无需额外安装步骤。

## Consequences

- **收益**：纯 Markdown、文档站、决策笔记或图片资源的 PR 与 `main` 提交不再拉起 macOS runner，改为约 1 分钟内可在 Ubuntu 完成的三语文档构建、笔记规范与跨文件同步检查；同时消除了 `PRIVACY.md`、`SECURITY.md`、`User_docs/AGENTS.md` 的现存漂移并建立自动防线。
- **代价与已知上限**：若未来新增位于仓库根目录且不影响 Xcode 构建的新目录（如新的静态资源目录），需将其补充到 `.github/scripts/detect-app-changes.sh` 的白名单和 `.github/workflows/docs-check.yml` 的路径触发器中；若修改的中文文件名未关闭 `core.quotePath`，容易被误判，目前已通过 `-c core.quotePath=false -z` 规避。

## Verification

- `node .github/scripts/check-markdown-sync.mjs` 通过，覆盖 `2.6.x` 版本对齐、隐私政策日期与条款同步、`31` 篇文档计数与 10 份根文档/PR 模板的链接与标题校验。
- `node .claude/skills/write-notes-like-deepseek/scripts/verify-agent-note-tree.ts`、`verify-agent-note-format.ts` 与 `verify-archived-agent-notes.ts` 全部通过。
- `bash .github/scripts/detect-app-changes.sh` 在既有纯文档提交（`d7627417`、`4079e022`、`73c550b7`，含中文路径笔记）下返回 `run_app=false`，在 Swift 源码提交（`a9062cf2`）下返回 `run_app=true`。
- `User_docs` 下的 `npm run docs:build`、`npm run docs:typecheck` 与 `npm run docs:check` 通过。
- Ruby `YAML.load_file` 解析 `.github/workflows/build.yml`、`post-merge-validation.yml` 与 `docs-check.yml` 均无语法错误；`git diff --check` 无空白或冲突标记错误。
