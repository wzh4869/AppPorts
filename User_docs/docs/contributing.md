---
outline: deep
---

# 贡献者指南

感谢你关注 AppPorts！我们欢迎社区成员参与贡献，无论是修复 Bug、改进文档，还是添加新功能。

## 开始之前 {#section-1}

1. 搜索现有的 [Issues](https://github.com/wzh4869/AppPorts/issues)，确认没有相关的重复议题。
   重要功能的变更请先通过 [Issue](https://github.com/wzh4869/AppPorts/issues) 讨论，或者加入 [QQ群 (384270587)](https://qm.qq.com/q/BhhRJ2rDz4) 向群主讨论；群内讨论后，由群主在 Issue 公示讨论结论。
2. Fork 项目并克隆到本地。
3. 基于 `main` 分支创建功能分支（`feat/your-feature`）或修复分支（`fix/your-fix`）。

- 应用运行支持 macOS 12 及以上；这不是开发环境的最低版本。开发需要完整 Xcode（仅安装 Command Line Tools 不够），测试工具链还须支持 Swift Testing。优先使用与当前 CI 一致的 Xcode；具体版本可从 Actions 的 Build environment 日志查看，仓库尚未声明经过验证的最低 Xcode 版本。
- 在 Xcode 中打开 `AppPorts.xcodeproj`，选择共享的 `AppPorts` scheme 和 My Mac。应用不使用 Swift Package Manager，也没有第三方 Swift 依赖。命令行验证使用下文的无签名参数，无需配置发布证书；本机运行时按实际操作授予所需权限。
- 先用 `xcodebuild -version` 检查当前工具链。Xcode 不在默认位置时，在当前终端设置 `DEVELOPER_DIR`，例如：

```bash
export DEVELOPER_DIR="/Volumes/<external-volume>/Applications/Xcode.app/Contents/Developer"
```

## 开发方式 {#section-2}

### 关于 Vibe Coding {#section-3}

AppPorts 项目接受使用 AI 辅助工具（如 Cursor、GitHub Copilot、Claude 等）进行 Vibe Coding 开发。AI 工具可以显著提高开发效率，**但提交代码的质量和正确性仍由贡献者本人负责**。

使用 Vibe Coding 时请注意：

- **AI 助手必须遵循项目根目录的 `CLAUDE.md`**。该文件定义了编码准则、安全边界、构建命令和开发流程。如 AI 助手未自动读取该文件，请在提示词中明确要求模型先阅读 `CLAUDE.md`。
- AI 生成的代码可能不符合项目既有风格，提交前请进行人工审查。
- AI 无法替代对 macOS 系统行为的理解。涉及文件系统操作、代码签名、权限管理等逻辑时，请务必手动验证。
- **核心功能**（如迁移策略、数据目录迁移、代码签名等）的变更同样遵循上述讨论流程，获得确认后再执行开发。

### 代码规范 {#section-4}

- 遵循 Swift 代码规范和项目既有风格。
- 为复杂逻辑编写清晰的 Swift 文档注释。
- SwiftUI 字面量使用 `LocalizedStringKey` API；AppKit/API 字符串使用 `.localized`。

## 测试要求 {#section-5}

::: warning PR 必须通过 Release 编译
CI 强制编译烟雾检查；专项测试提供 Advisory 反馈，不作为 PR 的自动合并门槛。
:::

**区分合并门槛与验证责任：** PR 的自动合并门槛仍是 Release 编译；外部贡献者建议运行受影响模块的测试，并在 PR 中如实记录通过、失败、跳过或未运行及原因。AI 助手还必须遵循 `CLAUDE.md`：修改已有测试覆盖的模块时运行对应测试。Advisory 表示 CI 不阻塞合并，不表示失败可以忽略；需要说明失败是否与本次改动有关。

完整测试在可弃置的 macOS runner 上执行；部分集成测试会注册临时应用到 Launch Services。不要用 `sudo` 运行测试，也不要在 CI 中设置 `APPPORTS_TEST_EXTERNAL_ROOT` 或 `APPPORTS_RENDER_UI_OUTPUT`。真实外置盘实验应使用专用测试数据，并与默认自动测试区分。

### 必须通过：编译烟雾检查 {#section-6}

所有 PR 必须通过 Xcode Release 编译，这是合并的硬性门槛：

```bash
xcodebuild clean build \
  -scheme "AppPorts" \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_ENTITLEMENTS="" \
  CODE_SIGNING_ALLOWED=NO
```

### 按需运行：相关模块测试 {#section-7}

测试套件会随版本与功能持续演进，这里不再列举固定的测试类名清单。当 PR 涉及具体模块时，建议到 `AppPortsTests/` 下查找对应模块及受影响调用方的 `*Tests` 套件按需运行（例如涉及用户可见文案时可运行 `LocalizationAuditTests`，涉及子进程超时逻辑时建议单独运行对应计时测试）：

```bash
xcodebuild test \
  -scheme "AppPorts" \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build \
  -only-testing:"AppPortsTests/<TestSuiteName>" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_ENTITLEMENTS="" \
  CODE_SIGNING_ALLOWED=NO
```

### CI 与完整验证 {#section-12}

CI 会在独立的 macOS runner 上分步运行完整 `AppPortsTests`（包含应用回归、独立计时检查与本地化审计）。PR 中这些测试为 Advisory，不阻塞合并，但绿色任务不代表所有 Advisory 用例通过，请结合 `Tests (Advisory)` 步骤摘要与 `.xcresult` 诊断产物（保存 5 天）确认结果；同一 PR 的新提交会取消旧检查。合并到 `main` 后，应用回归与计时测试必须通过，本地化审计仍为 Advisory，随后编译并校验未签名 Release 包。

CI 的完整命令编排以[共用脚本](https://github.com/wzh4869/AppPorts/blob/main/.github/scripts/run-xcode-check.sh)为唯一来源。修改共享复制、扫描或传输基础逻辑后，推进 `main` 前仍须按 `CLAUDE.md` 完成隔离 runner 的完整验证。

## 本地化 {#section-13}

- **补齐全部语言是非必须的**：外部贡献者在 PR 中无需补全所有受支持语言的翻译，但代码仍须正确接入本地化——新增 key 进入 `AppPorts/Localizable.xcstrings`，AppKit/API 文案使用 `.localized`，动态文案使用格式化 key，语言列表来自 `AppLanguageCatalog`。
- 未补齐全部语言时，在 PR 中简述受影响文案、回退显示和后续计划即可；不要用复制英文充当完成翻译、删除审计断言或扩大豁免名单来掩盖缺译。AI 助手按 `CLAUDE.md` 与维护者确认本次翻译范围。
- **如需补齐或修改翻译，不能破坏原始键顺序**：只对本次涉及的 key 和译文做增量修改，**严禁重排整份 `AppPorts/Localizable.xcstrings` 的既有键顺序**，以免引入大面积无关 diff 和合并冲突。文案变更后建议检查 `zh-Hans` 与 `en` 的实际显示。

更多规则见：[LOCALIZATION.md](https://github.com/wzh4869/AppPorts/blob/main/LOCALIZATION.md)

## Commit 规范 {#section-14}

- 重要功能的变更请先通过 [Issue](https://github.com/wzh4869/AppPorts/issues) 讨论，或者加入 [QQ群 (384270587)](https://qm.qq.com/q/BhhRJ2rDz4) 向群主讨论；群内讨论后，由群主在 Issue 公示讨论结论。
- **保持原子化**：每个 PR 尽量只解决一个问题或添加一个功能
- **Commit 信息建议**：
  - `feat: ...` — 新功能
  - `fix: ...` — 修复 Bug
  - `docs: ...` — 文档更新
  - `refactor: ...` — 重构
  - `test: ...` — 测试相关

**决策笔记：** 非平凡改动（行为、架构、跨文件契约、流程工具、测试策略或存储格式）须随代码在同一 commit / PR 中提交决策笔记。先搜索 `.agents/notes/` 的现有决定；已有归属的事实更新原笔记，新的取舍按[仓库内技能](https://github.com/wzh4869/AppPorts/blob/main/.claude/skills/write-notes-like-deepseek/SKILL.md)处理。纯机械改动免写。笔记只放 `.agents/notes/`，不放 `User_docs`；格式、生命周期和三项校验命令以该技能为准。PR 中附笔记链接，或说明不适用原因。

## 提交 PR {#section-15}

1. 确保分支基于最新的 `main` 分支。
2. 推送到你的 Fork 仓库。
3. 向 AppPorts 的 `main` 分支提交 Pull Request。
4. 填写 PR 模板中的必填项。
5. 等待 CI 检查通过和 Code Review。

```mermaid
flowchart TB
    A["从 main 创建工作分支"]
    B["完成改动与对应验证"]
    C["向 main 提交 PR 并说明验证结果"]
    D["检查 CI 结果并回应审查"]
    A --> B
    B --> C
    C --> D
```

::: tip 提高合并效率
- 保持每个 PR 聚焦于单一问题或功能。
- 如实填写 PR 模板中的测试情况。
- 涉及 UI 变更时附上截图。
:::

根目录 [CONTRIBUTING.md](https://github.com/wzh4869/AppPorts/blob/main/CONTRIBUTING.md) 是贡献流程入口；修改共享规则时同步根目录中英文、文档站简中/繁中/英文指南和受影响的 PR 模板。AI 执行规则以 `AGENTS.md` / `CLAUDE.md` 为准，文档站操作细节以 `User_docs/README.md` 为准，笔记规范以仓库内技能为准。

## 欢迎的贡献方向 {#section-16}

- 针对 `AppScanner` 等核心逻辑的稳定性和性能改进。
- UI/UX 优化，特别是符合 macOS 系统原生体验的改进。
- 简体中文、繁体中文和英文文档的同步与完善。

仅修改文档站时，先阅读 [User_docs/README.md](https://github.com/wzh4869/AppPorts/blob/main/User_docs/README.md) 和 [User_docs/AGENTS.md](https://github.com/wzh4869/AppPorts/blob/main/User_docs/AGENTS.md)。在 `User_docs` 下使用兼容的 Node.js LTS，执行 `npm ci`、`npm run docs:dev`；编辑 Markdown 后运行 `npm run docs:prepare` 刷新。提交前依次执行 `npm run docs:build`、`npm run docs:typecheck`、`npm run docs:check`。

简中源文与繁中、英文译文须同步，共用章节 ID 及其顺序。不要编辑或提交 `.content/`、`public/`、`.next/`、`out/` 生成产物。检查修改页面的三语桌面及手机显示；涉及站点功能时，另查搜索、主题、语言切换和 Markdown 导出。纯文档贡献按文档检查验证；应用源码改动按应用构建和相关测试验证；应用翻译改动按本地化审计和显示检查验证。构建不会自动发布站点。
