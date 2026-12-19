# Agent Note: 文档站重写：任务层与原理分层、步骤/图注容器与多吉云配图流水线

Status: implemented

## Problem

重写前的 `User_docs` 有 31 篇 × 3 语言正文，按"把所有事实写进一页"的方式组织：指南页单段 300–500 字，一个步骤里混入异常、版本差异和设计背景，读者要通读全文才能开始操作；配图只有约 20 张，多张标注"旧版 AppPorts"，且以"可点击的图片链接 + 斜体图注"的裸 Markdown 写法嵌入，没有图框、放大和区域标注；侧栏把 31 篇平铺在一个列表里，"原理"组混着徽章、经典模式、macOS 27 与日志；首页没有一张真实产品画面。

用户提出两个目标：清晰易用，以及让想深入了解的读者能看到更多。这两个目标在单一正文里互相拉扯——为"易用"删减会让"想了解更多"的读者失去实验条件、失败案例和限制说明，而这些内容是仓库规则要求不能删除的。

## Decision

### 分层而非删减

- 每篇指南页只保留"开始前清单 → 步骤 → 会改变用户操作的提示 → 下一步"。每步一个动作、配一张当前语言的截图。
- 背景与限制不删除，移入 `::: details 深入了解` 折叠块并链接"深入了解"分组中的原理页；原理页保留全部实验条件、失败、限制与版本事实。
- 侧栏固定为七组：开始 · 指南 · 深入了解 · 博客 · 帮助与支持 · 项目 · 历史功能归档，顺序由 `config/docs-navigation.json` 定义。新增 `interface`（认识界面）页，用整窗截图介绍各区域。所有既有 slug 保留，App 内置帮助链接依赖的页面与锚点（`faststart#install`、`settings#classic-data-migration-mode`、`storage-guide#app-library-image`、`storage-guide#prepare-apfs`、`principles/logging#token-lookup`、`storage-capabilities#summary`、`storage-capabilities#degraded`、`blog/how-updates-work#migration`）不变。
- 三种语言各 32 篇，章节 ID 与顺序一致；`check-docs.mjs` 断言文章数、分组顺序与最后一篇（`archive/mount-experiments`）。

### Markdown 容器与图片引用

`scripts/prepare-fumadocs.mjs` 在既有 `::: tip/info/warning/danger/details` 之上支持两种容器，正文仍是 Markdown，不直接写 HTML：

- `::: steps` / `::: step 标题` / `:::` → `<Steps><Step title>`，渲染为竖向步骤时间线。
- `::: figure 图注 | markers x,y;x,y` / 图片 / `:::` → `<Figure caption markers>`，渲染为带图框、编号角标、点击放大与图注的图片；编号从 1 起，坐标为 0–100 的百分比，图注后的普通列表充当图例。一个 figure 只能含一张图片，markers 越界或多图都会让构建失败。

`portableMarkdown()` 为每种容器提供可移植降级（步骤 → 有序列表，图注 → 图片加斜体图注），保证 `/docs-md/<locale>/<slug>.md` 导出不丢内容。

正文不直接写图片 URL，图片地址写成 `image:场景名`（暗色图为 `image:场景名@dark`），而不是外部链接。`resolveImage()` 按场景名、语言与可选的 variant 从 `config/images.json` 解析出 URL；任一语言缺少对应场景时 `docs:build` 失败，不会发布破图。`DocsImage` 从同一份登记表读取宽高以避免布局抖动，加载失败时显示"暂时无法加载"。`check-docs.mjs` 要求正文图片 URL 的文件名是登记表中的 `.webp` 键，并禁止旧的 `/d/openlist/` 链接。

首页的 Hero、三步上手与指南卡片复用正文场景（`interface-overview`、`install-drag`、`permissions-readiness`、`apps-confirm`、`interface-folders` 等），不为首页单独拍摄。缺图时首页回退到 CSS 插画、序号与图标，因此首页本身不会让构建失败。

### 侧栏默认展开

`DocsLayout` 设置 `sidebar={{ defaultOpenLevel: 1 }}`，七个分组默认全部展开，读者仍可手动折叠。Fumadocs 折叠的文件夹在静态 HTML 中不渲染子链接，而 `check-docs.mjs` 对侧栏链接（如 AppPorts → 边界与共识、赞助 → 贡献者指南）的断言读取的是静态导出结果。

### 配图流水线

- 配图全部是本机实机渲染的静态截图，三语各一套，不使用录屏、GIF 或 MP4。
- 截图工具 `appports-doc-media` 位于独立项目，通过 `webp` 命令裁切、按百分比遮挡账号与私人路径并转为 WebP（最大宽度 1600，cwebp `-q 80 -m 6 -sharp_yuv`，超过 150 KB 时逐级降质），再通过 `upload-doge` 以多吉云 REST 简单上传接口（`/oss/upload/put.json`，单文件上限 10 MB）写入对象存储；账号内只有基础型存储空间，没有 S3 兼容接口，因此不依赖 boto3。对象键为 `appports/<场景>-<语言>[-<variant>]-<sha256前16位>.webp`，上传前按对象键查询远端是否已有同体积文件，上传后经 CDN 域名回读核对字节数与 SHA-256，并把 URL、宽高、体积、语言与场景写入 `config/images.json`；相同内容重复上传是幂等的。
- 多吉云密钥只保存在 `appports-doc-media/.local/dogecloud.json`（已 gitignore），不进入仓库、笔记或正文。
- 旧的移动云盘命令仅为兼容历史素材保留，新素材不再使用。

## 落地状态与验证

- 站点源码、容器、导航与三种语言的 32 篇正文已完成。正文引用 32 个场景，三语合计需要 96 张截图（首页 Hero 可选再拍 3 张暗色变体）。
- 截图尚未拍摄，`config/images.json` 目前为空。站点改动已用临时占位登记表验证：`docs:build`、`docs:typecheck` 与 `docs:check` 通过，静态导出的侧栏、步骤、图注与可移植 Markdown 均已检查。占位登记表不进入仓库。
- 仍待完成：按场景拍摄三语截图并上传、为认识界面的整窗截图补 markers、在真实图片上复核浏览器三语的搜索、语言切换、图片放大与手机导航。部分场景（签名修复、目标盘能力、权限引导、离线与写入失败提示）可能无法稳定复现，拍摄时按实际情况调整或移除对应图注。

## 相关笔记审计

- [纯文档变更跳过 Xcode CI 并接入文档与同步检查](2026-12-06-docs-ci-and-path-gating.md)：部分重叠；该篇确立纯文档改动只跑文档检查与笔记校验，本篇的站点源码改动位于同一白名单内。文章计数由 `check-markdown-sync.mjs` 从 `config/docs-navigation.json` 推导，本篇新增 `interface` 后自动变为 32。
- [贡献流程入口](2026-10-25-contributor-workflow-entrypoints.md)：部分重叠；该篇确立"纯文档改动不需要应用构建"的原则，本篇沿用。
- [匿名赞助留言](../feature/2026-11-27-anonymous-sponsor-messages.md)：无关；该篇只约定 `sponsors.json` 的消费方，本篇不改动赞助数据与组件。
- 检索 `proposed/` 与 `rejected/` 中关于文档站结构、Fumadocs 与配图的记录，未命中同题提案或已否决记录。

## Alternatives considered

- **把图片以 WebP 存入仓库 `docs/public/images/`**：同源加载、可被 CI 直接校验、无外部依赖；但约 100 张截图会让仓库增加 10–20 MB，且每次补图都产生二进制提交。用户选择继续使用外部存储，本次改为多吉云。
- **沿用移动云盘 OpenList 外链**：现有 `appports-doc-media` 已支持且无需新接入；但外链依赖签名参数、上传要走无头浏览器会话，且无法稳定控制内容类型与缓存策略。用户决定改用多吉云 OSS 与 CDN。
- **保留 GIF 录屏演示连续操作**：能表达"点击 → 结果"的动态；但体积大、无法被搜索与翻译、且部分页面加载慢。用户决定全部改为逐步静态截图。
- **拆分长页面为更多短页面**：每页更聚焦；但会改变 App 内置帮助链接与外部已分享链接的目标，且 `check-docs.mjs` 与 App 共同依赖现有 slug。选择保留 slug、用容器在页内分层，仅新增 `interface` 一页。
- **切换到 VitePress 或 GitBook 重做站点**：模板更丰富；但 `User_docs/AGENTS.md` 已明确不重新引入旧框架，且搜索、三语、Mermaid 与 Markdown 导出在 Fumadocs 上已可用。
- **侧栏分组默认折叠**：目录更紧凑，与多数文档站的默认行为一致；但折叠的文件夹在静态 HTML 中没有子链接，`check-docs.mjs` 的侧栏断言无法成立，读者也要逐组展开才能看到入口。选择默认展开一级分组。
- **首页单独拍摄 Hero、三步上手与指南卡片图**：首页构图可以独立优化；但会新增 10 个场景、三语共 30 张截图，而首页缩略图只显示整窗截图的顶部裁切。选择复用正文场景。
- **缺少截图时回退为占位图并继续构建**：正文可以先行合并，截图随后补齐；但用户的主要不满之一就是配图少，占位图会让"每一步都有图"的约束失去强制性。选择缺图即构建失败。

## Consequences

- **收益**：指南页可以直接照着操作，想深入了解的读者通过折叠块与原理页获得完整背景；每一步都有与界面语言一致的截图，并且可以点击放大、按编号对照图例；正文只引用场景名，替换或重拍截图时只需更新登记表，不必改动三种语言的正文。
- **代价**：本分支必须先完成截图拍摄与登记才能通过 `docs:build`，无法先合并文字、后补图片。三语各拍一套意味着 96 张截图的工作量；App 界面改动后需要重拍对应场景，内容哈希命名的对象键让替换不影响其他图片。
- **风险**：多吉云密钥若被写入受版本控制的文件会直接泄露，因此密钥只允许保存在已忽略的本地配置中。"深入了解"折叠块可能被读者忽略，指南页末尾保留指向原理页的"下一步"链接作为兜底。
