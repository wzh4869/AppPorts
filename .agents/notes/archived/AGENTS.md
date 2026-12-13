# AGENTS.md — Archived Agent Notes

本目录存放**永久冻结的历史决策快照**，不是当前实现或行为的权威依据。

## 冻结契约

- 严禁编辑、重排版、翻译、修复链接、移动或删除已封印的归档文件。
- 归档动作只允许通过 `.claude/skills/write-notes-like-deepseek/scripts/archive-agent-note.ts` 移动 `implemented/<class>/` 文件、在 `Status: implemented` 下一行插入 `Archived: YYYY-MM-DD`、更新 `archived/manifest.json` 封印并修复活跃区入站链接。
- 检索现行架构与约束时应跳过本目录（`rg --hidden --glob '!.agents/notes/archived/**'`）。
