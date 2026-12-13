# Agent Note: 升级 Agent Notes 门槛、目录护栏、源码锚点与 CI 防删门禁

Status: implemented

## Problem

1. **活跃笔记持续膨胀、信噪比下降**：2026 年 10 月入库的旧版 `write-notes-like-deepseek` 判定门槛偏宽，将局部 UI 调整、文档配图与小幅流程调整也纳入立篇范围，导致 `.agents/notes/implemented/` 累积到 167 篇且 `archived/` 为 0 篇，既增加外部贡献者心智负担，也降低 AI 检索高价值边界时的命中率。
2. **缺少代码侧提醒，打开核心源码的 AI 容易漏读既有约束**：当外部 PR 或会话未先加载 skill、直接打开 `WriterAdmission.swift`、`AppSearchRecordStore.swift` 等安全核心文件修改时，源码顶部没有指向对应决策笔记的物理锚点，容易顺手删改关键并发重检或注释。
3. **CI 存在“整目录删除仍绿灯”漏洞**：`agent-note-tree.ts` 在 `.agents/notes/` 不存在时直接返回 `0` 个错误，导致 PR 若整目录删除 `.agents/notes/`，`verify-agent-note-tree.ts` 反而退出码为 0。
4. **本地与上游同步落后**：vendored skill 停留在 `0e8200c0`，缺少上游 `72573a5b` 的脚本与看板修复，且 `CLAUDE.md` 仍只列出单条 `npx tsx` 命令，与 `docs-check.yml` 使用 Node 24 原生执行三条校验脚本不一致。

## Decision

1. **同步上游补丁并引入 DeepSeek Harness 最新校准标准（保持通用 Skill 与本土规则分层）**：
   - 将 `.claude/skills/write-notes-like-deepseek/` 同步至上游 `72573a5b`（更新 `.vendored-from.txt`、`verify-agent-note-tree.ts` 尖括号链接支持、`verify-agent-note-format.ts` 新增 `## 后果与边界` / `## 其他做法` 标题识别、`verify-archived-agent-notes.ts` 跳过 `archived/AGENTS.md` 与 `manifest.json`、`build-board.ts` 与 `agent-notes-board.html` 修复，以及 `SKILL.md` 的简体中文正文、无真实备选写「无」、写后必跑校验规则）。
   - 对齐 `deepseek-ai/deepseek-harness` 最新规则收紧判定：仅为「代码、测试与既有文档说不清的长期决策理由」写或改 Note，明确豁免机械改动与局部 UI 展示/交互调整；能用自动化测试或静态审计锁死的边界优先写成测试；仅描述小型 UI 调整或纯机械改动的已实现笔记直接物理删除（并修复入站链接），不进 `archived/`；补充功能彻底下线时的完全吸收合并规则。
2. **在 `.agents/notes/` 落地目录级 `AGENTS.md` 与 AppPorts 本土校准**：
   - 新增 `.agents/notes/AGENTS.md`、`.agents/notes/implemented/AGENTS.md` 与 `.agents/notes/archived/AGENTS.md`，将“禁止删除目录、先测试后笔记、写新篇前当场审计、事实原地同步、归档永久只读”固化为目录级护栏。
   - 更新 `.agents/notes/README.md`，给出 AppPorts 专属的必写/免写场景对照与 `node` 校验命令，避免把 AppPorts 特有规则硬编码进上游通用 skill 目录。
3. **为核心安全文件添加 `// Note:` 反向注释锚点**：
   - 在 7 个高风险核心源码入口文件顶部添加指向权威笔记的 `// Note: ... 见 .agents/notes/...` 锚点：`AppPorts/Utils/WriterAdmission.swift`、`AppPorts/Services/AppSearchRecordStore.swift`、`AppPorts/Utils/ContainerVolumeMigrator.swift`、`AppPorts/Services/CodeSigner.swift`、`AppPorts/Services/AppTransferTransaction.swift`、`AppPorts/Services/DataOperationSafety.swift` 与 `AppPorts/Services/BackingEngineRouter.swift`。
4. **加固 CI 防删门禁与统一本地校验命令**：
   - `.github/workflows/docs-check.yml` 的 `Verify Agent Notes` 步骤在运行三条校验脚本前，先强制断言 `.agents/notes/AGENTS.md`、`.agents/notes/README.md` 与 `.agents/notes/implemented/` 存在且至少包含 1 篇活跃笔记；随后运行 `check-note-anchors.ts` 并断言输出 `[dangling anchors] none`，防止删除或移动被锚定笔记后留下源码死链。
   - 同步更新 `CLAUDE.md` 的 Agent Notes 校验入口，统一改为直接通过 `node` 运行全部三条校验与锚点检查脚本。

## Existing-note audit

- [决策笔记集中维护](2026-10-14-agent-notes-adoption.md)：部分重叠；保留 `.agents/notes/` 唯一存储位置、`.claude/skills/` 单一入库来源与 `.agents/skills/` 软链接方案，本篇升级其上游版本、目录级 `AGENTS.md` 护栏、收紧写入/删除门槛并新增源码锚点，双向互链。
- [纯文档变更跳过 Xcode CI 并接入文档与同步检查](2026-12-06-docs-ci-and-path-gating.md)：部分重叠；保留 `docs-check.yml` 的路径门控与 Node 24 执行三条脚本方案，本篇在其 `Verify Agent Notes` 步骤补强目录存在性防删检查与源码锚点无死链检查，双向互链。
- [AI 入口保留约束并从源码读取架构](2026-10-25-concise-ai-guide.md)：不冲突；`CLAUDE.md` 继续保持精简入口，仅更新校验命令与指向 `.agents/notes/AGENTS.md` 的链接，未引入架构镜像。
- 检索 `proposed/` 与 `rejected/` 中关于 Agent Notes、skill 与门禁的记录，未命中同题提案或已否决记录。

## Alternatives considered

- **直接替换为其他社区 ADR/复盘 Skill（如 `ce-compound` 或 `documentation-and-adrs`）**：`ce-compound` 的“优先写成测试、最后才写笔记”理念极具价值，但推倒迁移现有 167 篇 `.agents/notes/` 与现行 CI 门禁成本过高且易丢失链接；选择保留 `write-notes-like-deepseek` 骨架并吸收 DeepSeek 最新清理标准与测试优先原则。
- **将所有 AppPorts 本土规则直接写进 `.claude/skills/write-notes-like-deepseek/SKILL.md`**：阅读入口更集中，但会让 vendored skill 与上游高度耦合，日后同步上游补丁易冲突；改用宿主目录 `.agents/notes/AGENTS.md` + `README.md` 承接本土规则，利用 skill 既定的“宿主 `AGENTS.md` 优先级高于 skill”契约实现分层。
- **直接修改 `agent-note-tree.ts` 拒绝空 `.agents/notes/` 目录**：改动仅一行，但会偏离上游脚本在全新仓库可空跑的便携假设；改为在 AppPorts 专属的 `.github/workflows/docs-check.yml` 强制校验目录存在与非空，既封堵整删漏洞又保持 vendored 脚本兼容上游。

## Consequences

- **收益**：阻断“删除 `.agents/notes/` 仍绿灯”与“移动/删除笔记导致源码锚点悬空”两类 CI 盲区；高风险安全文件在源码首行即暴露既有约束，降低未读指南时的误改风险；写入门槛收紧与直接删除小 UI 笔记规则为后续清理 167 篇活跃笔记、恢复高信噪比提供明确依据。
- **代价与后续约束**：核心安全文件新增的 `// Note:` 锚点在对应笔记发生完全取代/归档/删除时必须同步更新，否则 `docs-check.yml` 会阻断；`docs-check.yml` 仅在命中文档/笔记/工作流路径时触发，若仅改动 Swift 源码里的 `// Note:` 路径而不动笔记目录，仍需靠本地运行 `check-note-anchors.ts` 或下次笔记变更时检出。

## Verification

- 本地执行与 `.github/workflows/docs-check.yml` 等价的全套检查：`test -f` 目录防删断言、`verify-agent-note-tree.ts`、`verify-agent-note-format.ts`、`verify-archived-agent-notes.ts`、`check-note-anchors.ts`（确认 `[dangling anchors] none`）及 `node .github/scripts/check-markdown-sync.mjs` 全部通过。
- 因新增 7 个 Swift 文件的顶部注释锚点，按 `CLAUDE.md` 要求执行完整 `xcodebuild clean build -scheme "AppPorts" -configuration Release` 验证无编译回退；同时校验 `.github/workflows/docs-check.yml` YAML 语法与 `git diff --check`。
