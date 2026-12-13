# Agent Notes

这里保存 AppPorts 的长期决策理由、真实考虑过的备选方案与安全/验证边界，帮助后续维护者与 AI 理解为什么这样实现，以及哪些暗坑不能重踩。

## 阅读入口

- [AGENTS.md](AGENTS.md)：本目录维护铁律与先测试后笔记原则。
- [implemented/](implemented/)：已落地的现行决策记录（见 [implemented/AGENTS.md](implemented/AGENTS.md)）。
- [proposed/](proposed/)：尚未实施的提案。
- [archived/](archived/)：永久冻结的历史快照，检索现行规则时跳过（见 [archived/AGENTS.md](archived/AGENTS.md)）。

进入类别目录或按主题搜索即可查找笔记；本页不维护逐篇索引。

## 写入与维护

动笔前先加载已入库的 [write-notes-like-deepseek skill](../../.claude/skills/write-notes-like-deepseek/SKILL.md)。本页与 [AGENTS.md](AGENTS.md) 仅补充 AppPorts 本地校准标准；模板、分类、状态流转与门禁规则仍以该 skill 为准。

项目入口约定见 [CLAUDE.md](../../CLAUDE.md#agent-notes-decision-records)。决策笔记统一放在本目录；`User_docs/` 用于文档站，不放决策笔记。Codex 从根目录 [AGENTS.md](../../AGENTS.md) 读取项目入口，并通过 `.agents/skills/write-notes-like-deepseek` 相对软链接发现同一份 skill。

## AppPorts 本土校准：什么时候必写、什么时候免写

遵循「**优先用测试锁死，笔记只记代码与测试说不清的长期理由**」原则：

- **必须写或原地更新既有笔记**：
  - 迁移策略与失败回滚机制、门户（Portal）与快捷方式边界；
  - APFS 卷挂载、稀疏映像（SparseBundle）双引擎路由、磁盘卸载与自动恢复；
  - 代码签名、原包签名备份与恢复兼容性；
  - 并发写入安全（`WriterAdmission`）、操作锁、权限/沙盒/路径安全红线；
  - 应用/数据目录发现与归属规则、持久化 JSON/Plist/配置格式变更；
  - 跨页面设计系统架构、全局持久化外观/行为选项、测试策略与 CI 门禁变更。
- **直接免写（不要立 Note）**：
  - 单页局部 UI 展示、配色、间距、图标或交互微调（不涉及跨文件架构或持久化契约）；
  - README 配图替换、纯翻译补齐、错别字与排版整理、Issue 模板小幅文案调整；
  - 单文件内看 diff 与测试即懂的局部修复。
- **核心安全文件反向注释锚点（`// Note:`）**：
  - 对高风险底层入口文件（如 `WriterAdmission.swift`、`ContainerVolumeMigrator.swift`、`CodeSigner.swift`、`AppTransferTransaction.swift`、`DataOperationSafety.swift`、`BackingEngineRouter.swift`、`AppMigrationService.swift`），可在文件顶部维护指向权威笔记的 `// Note: ... 见 .agents/notes/...` 注释，让任何打开源码的贡献者或 AI 第一时间看到既有边界。

## 校验命令

在仓库根目录运行（Node 24+ 原生支持直接执行 `.ts`，与 CI [docs-check.yml](../../.github/workflows/docs-check.yml) 一致）：

```sh
node .claude/skills/write-notes-like-deepseek/scripts/verify-agent-note-tree.ts
node .claude/skills/write-notes-like-deepseek/scripts/verify-agent-note-format.ts
node .claude/skills/write-notes-like-deepseek/scripts/verify-archived-agent-notes.ts
```

可选软体检（检查源码中的 `// Note:` 反向注释是否有死链）：

```sh
node .claude/skills/write-notes-like-deepseek/scripts/check-note-anchors.ts
```
