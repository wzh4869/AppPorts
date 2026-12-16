# 快速开始

准备一块连接稳定、空间足够的外置盘，以及运行 macOS 12 或更高版本的 Mac。本页带你完成安装和第一次应用迁移；如果你只想移动聊天记录、缓存或模型等数据，可以在准备完成后转到[迁移数据](/docs/datamigrae/operation)。

## 下载并安装 {#install}

1. 从[AppPorts 下载页](https://file.shimoko.com/AppPorts)或 [GitHub Releases](https://github.com/wzh4869/AppPorts/releases) 获取安装包，把 AppPorts 拖入 Mac 的“应用程序”文件夹；也可以使用 Homebrew 安装：

```sh
brew install --cask wzh4869/tap/appports
```

通过 Homebrew 升级或卸载的命令见 [AppPorts 的 Homebrew 安装说明](https://github.com/wzh4869/homebrew-tap#readme)。

2. 从“应用程序”打开 AppPorts，按引导完成上手：全新用户会依次看到“欢迎使用 AppPorts → 选择应用图标 → 边界与共识 → 选择外部存储 → 准备情况”5 步引导，在第二步挑一款图标风格（之后可随时在“设置”中更换）；第四步可选中一块外置盘（默认使用盘内的 `AppPorts` 文件夹，也可更改子目录或直接跳过）。从旧版本升级的老用户会看到 5 页分页的“更新说明”，每页介绍一个当前版本的新功能，第 1 页可以直接更改“启动时默认页面”，部分页面可以直接操作对应开关（如“数据卷接回系统通知”），其后可能追加一次“关于 AppPorts 的边界与共识”确认；这些都不会重置已有权限、已迁移应用和记录，之后也可随时在“设置 → 日志与关于”的应用信息卡片点击“更新说明”或“边界与共识”重看。发起新迁移、操作磁盘映像和打开权限引导前，AppPorts 会检查自身是否位于“应用程序”文件夹；不要从安装镜像或临时目录长期运行。

[![打开 DMG，把左侧的 AppPorts 图标拖到右侧的 Applications 文件夹上，然后松开。](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-install-drag-5d967c0d07f9edcb.gif?sign=2fap3x95UNN19dzzLIznjNIjszdqpbwLfVZIy8H99A8%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-install-drag-5d967c0d07f9edcb.gif?sign=2fap3x95UNN19dzzLIznjNIjszdqpbwLfVZIy8H99A8%3D%3A0)

*打开 DMG，把左侧的 AppPorts 图标拖到右侧的 Applications 文件夹上，然后松开。*

## 准备权限与外置盘 {#permissions}

1. 连接外置盘，AppPorts 默认打开[总览](/docs/storage-guide#overview)，可直接查看当前外置盘状态与空间；也可以在左侧边栏“目标存储”选择外部存储文件夹。若目标是 NAS 共享或非 APFS 外盘，迁移数据时会自动通过[稀疏磁盘映像](/docs/storage-guide#sparse-disk-image)承载，无需格式化或手动创建映像；需要把应用本体放到这类存储时，仍可从同一菜单创建或打开 [APFS 应用库映像](/docs/storage-guide#app-library-image)。
2. 点击侧栏底部的设置齿轮（或按 `Command + ,`），查看“准备情况”卡片。按提示点击“打开系统设置”，为 AppPorts 开启权限：只迁移应用本体时开启“App 管理”即可；读取或迁移应用数据与沙盒容器时再开启“完全磁盘访问权限”。macOS 27.3 及以上会显示分步图示，按提示在弹窗点左下角“绕过系统保护”并逐项确认；macOS 27.2 及以下仍可把屏幕上的引导图标拖入系统设置列表。系统通知是可选项，可在准备情况中点击“允许通知”。
3. 按提示重新打开 AppPorts，可在“准备情况”标题右侧点击“检查”核对状态。

[![从侧栏底部进入设置，点击「检查」刷新准备情况。](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-readiness-pointer-4e6a0bbfbc33714f.gif?sign=QeBq7i0li3XCK2-rJQ89siGLCGWWhMHhGhMYNX8Apyo%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-readiness-pointer-4e6a0bbfbc33714f.gif?sign=QeBq7i0li3XCK2-rJQ89siGLCGWWhMHhGhMYNX8Apyo%3D%3A0)

*从侧栏底部进入设置，点击「检查」刷新准备情况。*

**普通应用和普通文件夹按各自条件检查，不必为了第一次应用迁移就抹掉现有磁盘。** 非 APFS 外置盘（如 exFAT、HFS+、NTFS）与 NAS 网络共享无需格式化，沙盒容器与卷挂载会自动通过 64 MiB 稀疏磁盘映像承载；高频大体积应用仍建议优先使用原生 APFS 盘。更多格式说明见[外置盘准备方法](/docs/storage-guide#apfs)。

## 完成第一次迁移 {#first-move}

1. 选择一个你熟悉的应用，保存工作并完全退出它。
2. 在侧栏打开“应用迁移”，在“Mac 本地应用”列表中选中应用，点击“迁移到外部”。
3. 阅读目标位置、更新方式或冲突提示，确认是你要移动的内容后继续。
4. 等待复制、检查和收尾全部完成。过程中保持外置盘连接，不要重新打开该应用。
5. 从 Finder 或 Dock 打开迁移后的应用，检查主要功能是否正常。

完成后，真实应用存放在外置存储，本地保留启动入口；列表会显示相应的[状态徽章](/docs/badges)。遇到同名目标、权限不足或中断时，先按提示处理，不要自行删除两边的数据。

## 下一步 {#next}

- 应用能正常打开：继续了解[迁移后的更新方式](/docs/core#updates)。
- 想移动应用产生的数据：阅读[迁移数据](/docs/datamigrae/operation)。
- 想恢复本地存放：阅读[还原与接回](/docs/restore)。
- 想查看外置盘状态、切换多块外置盘或安全拔盘：阅读[总览与外置盘日常](/docs/storage-guide#overview)。
- 操作没完成或应用打不开：从[常见问题与排查](/docs/faq)查找对应现象。

迁移会改变数据的存放位置，不会替代备份。日常使用前先连接外置盘，断开前退出使用它的应用并正常弹出磁盘。
