# 开源许可

AppPorts 的实现与文档使用了以下项目。使用或分发时，请遵守各项目的许可证。

## AppPorts {#section-1}

AppPorts 使用 [GNU General Public License v3.0 or later](https://github.com/wzh4869/AppPorts/blob/main/LICENSE)（`GPL-3.0-or-later`）。版权声明为 Copyright © 2025–2027 AppPorts Contributors，应用图标由本项目制作。完整的 GNU GPLv3 许可全文随应用一起分发，源码副本位于仓库根目录的 `LICENSE`；应用「关于」窗口中的「GNU General Public License v3.0」链接指向仓库中的同一份文本。

::: figure 在「关于 AppPorts」的「版权与许可」中，可分别打开 GNU General Public License v3.0、第三方许可证说明和隐私政策。
![关于窗口的版权与许可](image:about-licenses)
:::

## 参考的第三方项目 {#section-2}

目录体积扫描与更新事件触发等设计思路参考了 [Pearcleaner](https://github.com/alienator88/Pearcleaner)（例如不对目录使用 Spotlight 估算体积、通过事件触发检查更新日志）。Pearcleaner 以 **Apache 2.0 with Commons Clause** 发布（源码可见的 fair-code 许可，并非 OSI 认可的开源许可）。

AppPorts **未包含、复制或复用任何 Pearcleaner 源代码**；当前目录体积遍历由本项目使用原生 `getattrlistbulk` 独立实现。此处仅作设计思路致谢与来源说明。

外部应用清理中的本机残留发现边界与分层默认勾选安全思路（例如缓存与自身标识数据默认勾选、浏览器资料/游戏存档/虚拟机默认保留、区分独立命令行工具与系统公共目录只读复核）参考了 [Mole](https://github.com/tw93/Mole)。Mole 开源命令行版以 **GNU General Public License v3.0**（`GPL-3.0`）发布。

AppPorts **未包含、复制或复用任何 Mole 源代码**；残留识别、存活副本守卫、受管数据协同与废纸篓清理均基于 AppPorts 现有架构用 Swift 独立实现。此处仅作设计思路致谢与来源说明。

## 应用内的第三方代码 {#third-party-code}

完全磁盘访问引导中的图标拖拽与浮窗定位改编自 [DogSC](https://github.com/laogou717/dogsc)，对应提交 `567fd6ed3bf113227dcf3e815f87ce60f0b69497`。DogSC 以 MIT 许可发布，版权归 2026 神烦老狗所有。

完整的 MIT 许可文本随 AppPorts 一起分发，源码副本位于 [AppPorts/Resources/DogSC-LICENSE.txt](https://github.com/wzh4869/AppPorts/blob/main/AppPorts/Resources/DogSC-LICENSE.txt)。应用「关于」窗口中的「开放源代码许可证」链接指向本页。

## 文档站 {#section-3}

| 项目 | 用途 | 许可证 |
| --- | --- | --- |
| [Fumadocs](https://github.com/fuma-nama/fumadocs) | 文档界面、MDX 与搜索 | MIT |
| [Next.js](https://github.com/vercel/next.js) | 页面路由与静态导出 | MIT |
| [React](https://github.com/facebook/react) | 界面组件 | MIT |
| [Tailwind CSS](https://github.com/tailwindlabs/tailwindcss) | 页面样式 | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) | 文档站图标 | ISC |
| [Mermaid](https://github.com/mermaid-js/mermaid) | 流程图 | MIT |
| [ZBSearch](https://github.com/micheleriva/zbsearch) | 本地搜索 | Apache-2.0 |

## 应用内图标 {#section-4}

AppPorts 的应用内图标使用 macOS 提供的 SF Symbols，遵循 Apple 的 SF Symbols 使用条款。
