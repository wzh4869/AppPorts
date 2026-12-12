# Agent Note: 仓库 README 图片采用 WebP

Status: implemented

## Problem

中英文 README 共用的四张截图原本合计 14.60 MB。读者首次加载图片需下载完整截图。压缩方案需要保留截图尺寸、保证小字可读，并让赞助二维码继续可扫描。

## Decision

中英文 README 通过仓库内的相对路径加载 `assets/` 中的 WebP。本批四张截图和赞助二维码使用 `cwebp -q 85 -m 6 -sharp_yuv -alpha_q 100 -exact -metadata all`，保留原始尺寸和透明度。AppPorts Logo 使用 `cwebp -z 9 -exact -metadata all` 进行无损编码，维持像素一致。文档站和第三方动态徽章继续使用各自的资源。现有贡献流程记录规定纯文档改动的验证入口，本决定只涉及 README 图片格式。

## Alternatives considered

- 保留 PNG 并重新无损压缩可以沿用原链接，四张截图实测从 14.60 MB 降到 10.69 MB。Q85 样本在 README 阅读宽度下保留了可读性，体积更小。
- 全部使用无损 WebP 可以保留逐像素一致，四张截图合计为 7.79 MB。Q85 减少截图传输体积，Logo 使用无损编码保留渐变和轮廓的像素。

## Consequences

六张图合计从 14.80 MB 降至约 787 KB，图片由 GitHub 按仓库相对路径分发。Q85 截图在放大时可见彩色小字边缘的轻微变化。原始图片可从转换前的 Git 版本取回，新截图由原始素材编码可避免重复有损压缩。

## Verification

- 六张新图均可解码，尺寸、透明通道和原有 ICC 配置一致。Logo 的 RGBA 与原图逐像素相同。试看的主截图和 Logo 与本批产物逐字节一致。
- 赞助二维码在原始宽度 799 像素、README 宽度 220 像素和 2 倍宽度 440 像素下均可解码，读取内容与原图一致。
- 两份 README 的图片引用均解析到实际存在的 WebP，正文只替换文件路径。`docs:build`、`docs:typecheck`、`docs:check` 及决策记录检查通过。
