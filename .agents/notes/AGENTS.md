# AGENTS.md — AppPorts Agent Notes

本目录保存 AppPorts 随仓库维护的长期决策记录（为什么选当前方案、放弃了哪些备选、安全/兼容性边界与验证缺口）。改动本目录或执行非平凡修改前，先加载 [write-notes-like-deepseek](../../.claude/skills/write-notes-like-deepseek/SKILL.md) 并遵循 [README.md](README.md)。

## 硬性约定

1. **禁止删除目录或绕过门禁**：`.agents/notes/` 是本仓库的长期架构契约，任何 PR 不得删除本目录或擅自取消维护；新增/修改笔记必须运行全部三条校验脚本并通过。
2. **先测试、后笔记**：若某项边界或防回归规则可以直接写成单元测试或静态审计测试（如 `WriterAdmissionTests`、`WarningSheetDismissalAuditTests`、`LocalizationAuditTests`），**优先用测试锁死**；笔记只记录代码、测试与用户文档表达不了的“为什么”、否决方案与取舍边界。
3. **写新笔记前必须当场审计活跃树**：按模块名或机制关键词搜索 `implemented/`、`proposed/` 与 `rejected/`（跳过 `archived/`），当场判定无关 / 部分重叠（互链）/ 完全吸收（删或归档）/ 过时提案（转 `rejected` 或删）。
4. **局部机械与小 UI 调整免写**：只改单页样式/间距/配色、换图、补翻译、调模板字段或纯机械改动直接免写，避免稀释活跃区信噪比；已落地的同类旧笔记按清理标准直接物理删除（修复入站链接），不进 `archived/`。
5. **`archived/` 永久只读**：进入 [`archived/`](archived/AGENTS.md) 的笔记是封印的历史快照，严禁编辑、重排、删除或当作当前行为权威。
