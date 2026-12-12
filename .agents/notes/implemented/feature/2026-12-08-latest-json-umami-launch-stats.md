# Agent Note: 通过 EdgeOne 边缘函数与自托管 Umami 统计 latest.json 启动活跃度

Status: implemented

## Problem

AppPorts 客户端在每次启动时都会静默请求 `https://docs-appports.shimoko.com/latest.json` 进行版本检查，且遵循无账号、无设备标识符、无客户端统计 SDK 的隐私承诺。当前 `latest.json` 由 EdgeOne Pages 作为纯静态文件直接分发，维护者无法获知每日活跃启动规模、累计触达用户数及国家/地区分布，且不能通过向 AppPorts 客户端植入统计 SDK 来解决（既违背隐私原则，也无法覆盖已发布的旧版本）。

## Decision

在 `User_docs` 的 EdgeOne Pages 部署层增加边缘函数 `User_docs/edge-functions/latest.json.js`，直接按文件路由接管 `/latest.json`，在不改动 AppPorts 客户端的前提下完成匿名汇总统计，并将事件异步上报至维护者自托管的 Umami 实例（NAS Docker 经既有 frp + 1Panel HTTPS 反代暴露 `/api/send`）。

历史审计中，[三语文档站替代旧站](../architecture/2026-10-15-three-language-docs-replacement.md)确立了 `docs/public/latest.json` 根路径静态输出的契约，本次保留 `out/latest.json` 原样输出以确保纯静态托管和 `docs:check` 不受影响；[恢复文档站 Umami 页面统计](../bug-fix/2026-11-20-restore-docs-umami.md)覆盖的是文档站浏览器页面 PV（上报至 Umami Cloud），本次启动统计独立上报至自托管 Umami，避免两类指标混淆。其余活跃笔记未涉及 `/latest.json` 统计架构，无过时或需归档提案。

## Contract and runtime invariants

- **单一真源与无循环回源**：`User_docs/docs/public/latest.json` 仍是发版唯一真源。`User_docs/scripts/prepare-fumadocs.mjs` 在构建时同时输出 `public/latest.json` 与完全一致的 `public/latest-feed.json`。边缘函数位于 `User_docs/edge-functions/latest.json.js`（直接匹配 `/latest.json`，不使用 `edgeone.json` 重写，因为 EdgeOne Pages 的 `rewrites` 只面向静态资源、重定向至边缘函数会返回 404），内部通过标准 Fetch 读取同源静态缓存资源 `/latest-feed.json`，避免死循环，也避免依赖特定打包器的 JSON 模块加载器或构建顺序。
- **防缓存旁路与零阻塞交付**：`/latest.json` 边缘函数响应必须返回 `Cache-Control: no-store`，防止 CDN 边缘缓存直接命中并跳过边缘函数；内部静态文件 `/latest-feed.json` 仍可由边缘节点缓存，保证响应延迟维持在毫秒级。所有统计上报必须通过 `context.waitUntil` 异步执行，附带 4 秒超时并吞掉全部异常，确保 NAS 或隧道不可用时 `latest.json` 仍正常返回 HTTP 200（满足客户端 3 秒更新检查超时边界）。
- **客户端识别与防误杀**：仅当请求方法为 `GET`、上游静态响应成功且 `User-Agent` 匹配 `/^AppPorts(?:$|[-\s/])/` 时才上报，排除普通浏览器、爬虫及 `HEAD` 探测。向 Umami `/api/send` 发送请求时使用固定通用 macOS Safari User-Agent，防止 Umami 内置 bot 过滤丢弃 `AppPorts-UpdateChecker`。
- **真实国家解析与入口防刷**：边缘函数提取客户端真实 IP（依次检查 `context.clientIp`、`request.eo?.clientIp`、`eo-connecting-ip`、`x-real-ip`、`x-forwarded-for`）并放入 Umami v2.17+ 原生支持的 `payload.ip`，使自托管 Umami 在本地解析国家/地区与访客去重，无需改动 frp 透传链路。上报地址 `UMAMI_INGEST_URL`、站点标识 `UMAMI_WEBSITE_ID` 与请求头校验密钥 `UMAMI_INGEST_SECRET` 均通过 EdgeOne Pages 环境变量注入，不硬编码进仓库；1Panel 反代层对 `POST /api/send` 强制校验 `X-Ingest-Secret`。
- **隐私披露同步**：根目录 [PRIVACY.md](../../../../PRIVACY.md) 与文档站三语隐私政策（`User_docs/docs/privacy.md`、`User_docs/docs/zh-Hant/privacy.md`、`User_docs/docs/en/privacy.md`）同步更新日期并在第四、六、十条披露 `/latest.json` 的自托管 Umami 匿名汇总统计（无 Cookie、不存储原始 IP、仅保留汇总数据）。

## Alternatives considered

### Why not Umami Cloud?

Umami Cloud 可实现零自建运维，且文档站页面浏览已接入该服务，支持新建独立网站隔离数据。但其 Hobby 免费计划存在 10 万次/月的事件配额上限，且数据经由第三方云服务处理；维护者已有 24 小时在线的家庭 NAS 与既有的北京云服务器 `frps`（`vhost_http_port = 8081`）+ 1Panel 基础设施，自托管 Umami 可在零额外云费用的前提下解除月度配额限制并完全自主掌控数据。

### Why not self-hosted Shynet?

Shynet（Python/Django）内存占用平稳，支持无 JS 的 `pixel.gif` 追踪且支持 SQLite 单容器部署。但 Shynet 通过反代链路接收服务端转发请求时必须由反代校验密钥并改写 `X-Forwarded-For`（且需配置信任代理层数），上游维护活跃度也低于 Umami；而 Umami v2.17+ 原生支持在 `/api/send` JSON 载荷中直接指定 `payload.ip`，与 frp 隧道组合的集成与排障成本更低，且看板体验与文档站一致。

### Why not EdgeOne KV + custom dashboard?

在 EdgeOne 边缘函数中直接读 `request.eo.geo` 并写入 EdgeOne KV 无需依赖家庭 NAS 在线。但 EdgeOne KV 属于最终一致性键值存储，直接累加计数器在高并发下存在读-改-写覆盖丢失风险，跨天累计独立访客去重还需额外维护 HyperLogLog/集合结构与前端看板鉴权页面，开发与维护成本明显高于复用成熟的 Umami 看板。

### Why not client-side telemetry in AppPorts?

在 AppPorts 客户端内置统计请求或生成匿名安装 ID 可以更精确地统计去重设备数与版本号分布。但该做法直接违背 `PRIVACY.md` 第四条「不集成统计 SDK、不生成设备标识符」的核心承诺，且无法覆盖已经发布的全部存量旧版本。

## Consequences

- **收益**：无需发布新版 AppPorts 即可覆盖全部存量与新版本用户的启动统计；统计链路与 `latest.json` 主响应完全解耦，NAS 离线或 frp 抖动不会影响任何用户的更新检查；无第三方事件配额限制，数据完全留在维护者自有存储中。
- **代价与限制**：
  - 独立用户去重基于 IP 匿名估算，同一企业/校园 NAT 出口下的多台 Mac 会合并计数，移动网络切换公网 IP 会产生少量重复计数；这是无设备 ID 方案的固有口径边界。
  - 若家庭 NAS 停电、重启或 frp 隧道中断，中断窗口内的启动计数会静默丢弃且无法事后补录。若后续因家庭宽带稳定性导致漏报率明显影响判断，可无改代码直接将 EdgeOne 环境变量 `UMAMI_INGEST_URL` 切换至云服务器本机或托管 Umami 实例。
  - 每次 `latest.json` 访问都会触发一次 EdgeOne Edge Function 执行（不再由静态 CDN 直接命中返回）；若未来请求量触及 EdgeOne Pages 免费边缘函数调用配额，需要评估升级套餐或改为按比例抽样/迁移边缘节点。

## Verification

- `User_docs/scripts/check-docs.mjs` 校验 `out/latest-feed.json` 与 `docs/public/latest.json` 字节一致，并直接调用 `edge-functions/latest.json.js` 验证 4 个核心路径：① `AppPorts-UpdateChecker` GET 触发带 `X-Ingest-Secret` 与 `payload.ip` 的 Umami 上报且响应带 `Cache-Control: no-store`；② 浏览器 UA 不触发上报；③ `HEAD` 请求不触发上报；④ 上报抛出异常时主响应仍返回 HTTP 200 与完整 `latest.json`。
- 运行 `npm run docs:build`、`npm run docs:typecheck`、`npm run docs:check`（于 `User_docs/`）、`node .github/scripts/check-markdown-sync.mjs` 与 Agent Note 树/格式/归档校验脚本全部通过。
- 线上部署后验收项：在 EdgeOne Pages 控制台配置 `UMAMI_INGEST_URL`、`UMAMI_WEBSITE_ID`、`UMAMI_INGEST_SECRET` 并完成 DNSPod 解析、NAS Umami 与 1Panel HTTPS 反代后，用浏览器与 `curl -A "AppPorts-UpdateChecker"` 实测 `/latest.json` 响应与 NAS Umami 国家/访客记录。
