# 0012 服务端内置 Web 阅读客户端

状态：已采纳

## 决定

- `eddy-server` 在根路径 `/` 内置 Web 阅读客户端（静态资源在 `/assets/{file}`，接口在 `/api/*`，实时通知在 `/api/ws`）；原有的 `/v1/*` 同步协议和 `/admin` 管理页保持不变。
- **设备配对会话**：Web 浏览器作为一台标准配对设备接入。首次打开输入一次性配对码（由命令行 `eddy-server pairing-code` 或 `/admin` 生成），调用 `POST /api/pair` 在 `devices` 表登记设备并下发 `HttpOnly; SameSite=Strict` Cookie（`eddy_web`；HTTPS 反向代理下附带 `Secure`）。所有修改状态的请求必须携带 `x-eddy-web` 头防跨站伪造；配对接口带有连续错误指数退避限流。在 `/admin` 或命令行吊销该设备后，Cookie 立即失效，已建立的 `/api/ws` 实时连接立即关闭。
- **内核复用与轻量边界**：服务端直接通过 `AppState.engine` 和 `eddy-control` 提供订阅、Collection（书、网页系列、保存网页、PDF）、块级文档、全文抓取、保存网页与笔记、增删订阅、标签、系列、全文搜索和阅读进度 `Locator` 读写；任何使服务端游标前进的操作都调用 `AppState::announce()`，通过 WebSocket 实时推给所有原生设备和已打开的浏览器标签页。`POST /api/rpc` 显式拒绝服务端本地文件路径相关指令（`add.file`、`export.epub`）。
- 保持 [0002](0002-local-first-optional-server.md) 与 [0005](0005-client-side-ai.md) 确立的服务端轻量边界：不在 `eddy-server` 中静态链接 `pdfium`，也不在服务端引入客户端 AI 密钥；Web 端直接展示其他设备已同步的 AI 摘要与段落译文（`cached_summary` / `cached_translation`），PDF 通过同源内嵌文件流（`/api/items/{id}/file`）查看原文件，并可切换到其他设备已同步的重排文本视图。
- **零外部构建交付**：沿用 `/admin` 的原生 ES Modules（`.mjs`）+ CSS（对齐 Apple 端的平面双色调三栏视觉语言），通过 `include_str!` / `include_bytes!` 编译进 `eddy-server` 单二进制；数学公式在前端转成浏览器原生 MathML Core；`deploy/Dockerfile` 维持纯 Rust 构建，不引入 Node 构建阶段或额外的第三方 Cargo 依赖。

## 理由

- 浏览器受同源策略（CORS）与禁止修改 `User-Agent`/`Cookie`/`Referer` 等受限请求头的约束，无法在纯前端 WASM 里独立跑通 `eddy-fetch`、`eddy-media` 或无 CORS 的 FreshRSS；把 Web 客户端直接挂在用户自托管的 `eddy-server` 上，可近乎完整地复用现有 Rust 内核。
- [0003](0003-document-model-and-locator.md) 规定的扁平文档块模型（已含 `syntect` 语法高亮区间）与 UTF-16 文本偏移和 JavaScript 字符串编码完全一致，阅读进度、重锚定与代码高亮在浏览器端无需编码换算。
- 复用标准 `devices` 表与一次性配对码，不需要额外发明账号密码体系，也能在现有设备管理视图里统一观察和吊销 Web 会话。

## 后果

- 部署了 `eddy-server` 的用户在任意桌面或平板浏览器上开箱即可阅读和管理自己的内容库；不使用服务端的单机客户端完全不受影响。
- 受外部网站的 `X-Frame-Options` 与 CSP `frame-ancestors` 限制，Web 端不提供页内 `<iframe>` 嵌入原网页视图，改为新标签页打开原链接；图片与站点图标通过服务端代理接口输出并附带沙盒 CSP，避免外链防盗链与 SVG 脚本执行风险；原始 HTML 内容不作为同源文档内联返回，防止跨站脚本执行。
