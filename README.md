<div align="center">

<img src="assets/appports-icon.webp" alt="AppPorts" width="116" />

<h1>AppPorts</h1>

**Move big apps out. Make room for what matters.**

Move apps and data to an external drive. Open them as usual.

[English](README.md)｜[简体中文](README_CN.md)｜[Official Website](https://appports.shimoko.com/)｜[Documentation](https://docs-appports.shimoko.com/en)｜[DeepWiki](https://deepwiki.com/wzh4869/AppPorts)

<a href="https://github.com/wzh4869/AppPorts/releases"><img src="https://img.shields.io/github/v/release/wzh4869/AppPorts?style=flat-square&label=release&color=blue" height="20" alt="Release"></a>
<a href="https://github.com/wzh4869/AppPorts/stargazers"><img src="https://img.shields.io/github/stars/wzh4869/AppPorts?style=flat-square&color=yellow" height="20" alt="Stars"></a>
<a href="https://github.com/wzh4869/AppPorts/network/members"><img src="https://img.shields.io/github/forks/wzh4869/AppPorts?style=flat-square" height="20" alt="Forks"></a>
<a href="https://github.com/wzh4869/AppPorts/issues"><img src="https://img.shields.io/github/issues/wzh4869/AppPorts?style=flat-square" height="20" alt="Issues"></a>
<a href="https://github.com/wzh4869/AppPorts/blob/main/LICENSE"><img src="https://img.shields.io/github/license/wzh4869/AppPorts?style=flat-square" height="20" alt="License"></a>
<img src="https://img.shields.io/badge/platform-macOS-black?style=flat-square&logo=apple&logoColor=white" height="20" alt="Platform">
<img src="https://img.shields.io/badge/Swift-F05138?style=flat-square&logo=swift&logoColor=white" height="20" alt="Swift">
<a href="https://linux.do"><img src="https://img.shields.io/badge/linux.do-Community-1f7aec?style=flat-square&logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMjAgMTIwIj48Y2xpcFBhdGggaWQ9ImEiPjxjaXJjbGUgY3g9IjYwIiBjeT0iNjAiIHI9IjQ3Ii8%2BPC9jbGlwUGF0aD48cGF0aCBmaWxsPSIjZmZmZmZmIiBjbGlwLXBhdGg9InVybCgjYSkiIGQ9Ik0xMCAxMGgxMDB2MzBIMTB6TTEwIDgwaDEwMHYzMEgxMHoiLz48L3N2Zz4%3D&logoColor=white" height="20" alt="linux.do"></a>
<a href="https://docs-appports.shimoko.com/en/docs/sponsor"><img src="https://img.shields.io/badge/Sponsor-ff69b4?style=flat-square&logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCI%2BPHBhdGggZmlsbD0iI2ZmZmZmZiIgZD0iTTEyIDIxLjM1bC0xLjQ1LTEuMzJDNS40IDE1LjM2IDIgMTIuMjggMiA4LjUgMiA1LjQyIDQuNDIgMyA3LjUgM2MxLjc0IDAgMy40MS44MSA0LjUgMi4wOUMxMy4wOSAzLjgxIDE0Ljc2IDMgMTYuNSAzIDE5LjU4IDMgMjIgNS40MiAyMiA4LjVjMCAzLjc4LTMuNCA2Ljg2LTguNTUgMTEuNTRMMTIgMjEuMzV6Ii8%2BPC9zdmc%2B&logoColor=white" height="20" alt="Sponsor"></a>

<p align="center">
  <a href="https://www.producthunt.com/products/appports/launches/appports?embed=true&utm_source=badge-featured&utm_medium=badge&utm_campaign=badge-appports" target="_blank" rel="noopener noreferrer">
    <img alt="AppPorts - An application migration designed specifically for macOS. | Product Hunt" width="240" height="52" src="https://api.producthunt.com/widgets/embed-image/v1/featured.svg?post_id=1078207&theme=light&t=1772851420450">
  </a>
  <a href="https://hellogithub.com/repository/wzh4869/AppPorts" target="_blank">
    <img src="https://abroad.hellogithub.com/v1/widgets/recommend.svg?rid=9bc7259839c740faa2246ee5f10bc786&claim_uid=SjNchy8nMfGgUlx&theme=neutral" alt="Featured｜HelloGitHub" width="240" height="52">
  </a>
</p>

</div>

> **Notice:** Starting with AppPorts 2.6.0, the default icon has been refreshed to **Liquid Glass**. If you prefer another style, you can switch globally anytime between **Liquid Glass / Azure / Frost / Classic** in **Settings → General & Readiness → App Icon** (applied across Finder, the Dock, and in-app views, and preserved after quitting or updating).

---

<div align="center">
  <img src="assets/screenshots/appports-showcase.webp" alt="AppPorts" width="100%" />
</div>

## ✨ Introduction

Keep your Mac's internal storage free for what you are working on. **AppPorts** is a free, open-source macOS app that moves large applications, app data, and tool directories to external storage.

After migration, the full application lives on the external drive while a lightweight **Stub Portal** stays on your Mac—preserving the familiar icon without a shortcut arrow. With the drive connected, you can keep opening apps from Finder, the Dock, or Launchpad as usual.

Apps are only part of the picture. WeChat chat history, photos, videos, and other app container data can move through **APFS mount migration**: the app continues reading from its original path while keeping its original code signature intact. Ordinary data folders, developer tool directories, and custom folders use symbolic links where suitable.

## 🚀 Key Features

### App Migration
* **Arrow-Free Stub Portals & APFS Images**: Move large apps to an external drive (or an **APFS App Library Image** on a NAS/SMB share) while keeping lightweight local launchers, synced Dock shortcuts, and duplicate Spotlight exclusion (`AppPorts.noindex`).
* **macOS 15.1+ App Store Support**: Work alongside macOS native external installation to migrate App Store apps of **any size** (including under 1 GB).

### Data Migration
* **Container & Encrypted APFS Mounts**: Migrate Containers / Group Containers onto dedicated **APFS volumes (including encrypted APFS)** with optional Keychain password storage, keeping original paths and signatures intact.
* **Tool Directories & WeChat Split Migration**: Manage developer directories (`~/.npm`, `~/.gradle`, etc.) and custom folders via symbolic links, or choose **Whole** / **Split (`msg + business`)** migration for WeChat accounts.

### Update Protection & Recovery
* **Unlocked Updates, Guardian & Homebrew Support**: Detect Sparkle, Electron, and other self-updaters—defaulting to **Unlocked Migration** with an optional **Application update guardian** and rollback (or **Locked Migration** when needed)—while preserving **Homebrew Cask** upgrade routing for migrated apps.
* **Code Signature Safety**: Inspect signature status, back up complete original apps in `AppPorts Backups`, and restore original signatures when supported. Default mode refuses to re-sign sandboxed apps.
* **Task Center & Offline Recovery**: Queue, pause, resume, or cancel migrations in **Task Center** with resource locking; recover cleanly from interrupted tasks, flag orphaned links when drives disconnect, or **Force Unlink** data symlinks offline without deleting external originals.

### Clarity, Updates & Accessibility
* **Accurate Space Totals & Readiness Checks**: Distinguish local vs. migrated sizes without double-counting nested folders, and run pre-flight checks for Full Disk Access, app management, and external storage.
* **In-App Updates**: Check release notes and download verified updates from GitHub Releases or the official China mirror with SHA-256 and signature verification.
* **Native SwiftUI & Global Ready**: Resizable sidebar navigation, Dark Mode, VoiceOver labels, keyboard shortcuts, Reduced Motion support, and **22 language options** (including English, Simplified/Traditional Chinese, 17 AI-translated languages, Braille, and 👽 Martian).

## 🏆 Why AppPorts?

**Move the storage. Keep the familiar experience.** AppPorts keeps migration status, update protection, signature checks, and restoration in one interface, letting you manage apps and their data separately.

| Feature | AppPorts (Stub Portal) | Traditional Symlink |
| :--- | :--- | :--- |
| **Finder Icon** | ✅ Familiar icon, no shortcut arrow | Usually displays a shortcut arrow |
| **Launchpad** | Keeps a local app entry the system can index | Depends on system indexing |
| **App Menu (macOS 26)** | Uses a local `.app` launcher | Depends on how the system recognizes links |
| **Auto-Update Protection** | Lock option & update guardian for suitable apps | Requires manual maintenance |
| **Signature Management** | Built-in checks, backup, and recovery | Requires separate handling |
| **Orphaned Link Detection** | Automatically flags unavailable targets | Requires manual path checks |

Background components, permissions, and update mechanisms can affect compatibility. See [limitations](https://docs-appports.shimoko.com/en/docs/faq#compatibility).

## 🔍 Closer Look

### App Migration

![AppPorts App Migration](assets/screenshots/appports-showcase.webp)

### App Data

![AppPorts App Data](assets/screenshots/appports-app-data-showcase.webp)

### Tool Directories

![AppPorts Tool Directories](assets/screenshots/appports-tool-dirs-showcase.webp)

### Directory Migration

![AppPorts Directory Migration](assets/screenshots/appports-dir-migration-showcase.webp)

## 🛠️ Installation

### System Requirements

* **macOS 12.0 (Monterey)** or newer, on Apple Silicon or Intel Macs.
* A stable external SSD with enough free space is recommended, or a mounted SMB share / drive hosting an **APFS App Library Image (`.sparsebundle`)**.
* Container mount migration requires **APFS external storage (unencrypted or encrypted APFS supported)**; encrypted volumes support optional login Keychain password storage or manual unlocking. Older systems may require administrator authorization for mount tasks.

### Download and Installation

Download the latest `AppPorts.dmg` from the [official website](https://appports.shimoko.com/) or [Releases](https://github.com/wzh4869/AppPorts/releases) and move AppPorts into **Applications**. Or install with Homebrew:

```sh
brew install --cask wzh4869/tap/appports
```

For Homebrew upgrade and uninstall commands, see the [AppPorts tap](https://github.com/wzh4869/homebrew-tap#readme).

Open AppPorts, follow the readiness checks, choose an external app library, and quit the app you intend to move before starting migration. Do not run AppPorts directly from a DMG or temporary location. Keep the drive connected while using migrated apps, and quit related apps before ejecting. See the [quick start guide](https://docs-appports.shimoko.com/en/docs/faststart).

<details>
<summary>⚠️ "AppPorts" is damaged and can't be opened?</summary>

If an official download shows a “damaged” warning on first launch, Gatekeeper may be blocking an unsigned or unnotarized build. After confirming the source is trustworthy and moving AppPorts into **Applications**, remove its quarantine attribute and try again:

```bash
xattr -rd com.apple.quarantine /Applications/AppPorts.app
```

If a **different app stops opening after migration**, check the drive connection, data mount status, and signature first. For issues caused by older re-signing methods, follow the [macOS 27 upgrade and repair guide](https://docs-appports.shimoko.com/en/docs/macos-27).

</details>

### ⚠️ Permissions

Use the in-app readiness checks to configure **Full Disk Access** for protected app data:

1. Open **System Settings** → **Privacy & Security** → **Full Disk Access**.
2. Click `+`, add the copy of **AppPorts** you are currently running, and enable it.
3. Quit and reopen AppPorts.

*(macOS may also prompt for app management, Finder automation, or administrator authorization depending on the operation.)*

## 🧑‍💻 Development

```bash
git clone https://github.com/wzh4869/AppPorts.git
```

Open `AppPorts.xcodeproj` with full **Xcode** (no third-party Swift package dependencies; Command Line Tools alone are not sufficient) and build the `AppPorts` scheme. See [CONTRIBUTING.md](CONTRIBUTING.md) for CLI build and test commands.

## 👥 Community

* [QQ Group (384270587)](https://qm.qq.com/q/BhhRJ2rDz4)
* *If you're outside mainland China and would like an English community channel (Discord/Matrix/Telegram), feel free to open an issue!*

## 🤝 Contributing

We welcome Issues and Pull Requests! Before submitting changes, please review [CONTRIBUTING.md](CONTRIBUTING.md) and our [Code of Conduct](CODE_OF_CONDUCT.md).

## AppPorts Heroes 💗

<a href="https://github.com/wzh4869/AppPorts/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=wzh4869/AppPorts" />
</a>

## 💗 Sponsor

AppPorts is completely free, open source, and free of ads. It is maintained by a single developer in his spare time and generates no revenue. If it has freed up tens of gigabytes on your disk, you are welcome to scan the QR code and buy the author a coffee — **any amount is welcome, and even the smallest one means a lot**.

<img src="assets/thanks.webp" alt="Sponsor QR code" width="220" />

- When sponsoring, please leave your **nickname** and, optionally, a **link** (GitHub profile, blog, social account, etc.) in the message. They will be shown on the **About AppPorts** page in the app and on the [sponsor page](https://docs-appports.shimoko.com/en/docs/sponsor) of the documentation site.
- There is **no minimum amount** — give whatever feels right. Sponsors are ordered by amount (highest first) and, for equal amounts, by sponsorship date (earliest first); the amount is only shown on the [sponsor page](https://docs-appports.shimoko.com/en/docs/sponsor).

Thanks to the following named sponsors (kept in sync with `sponsors.json`; anonymous sponsors are also thanked on the [sponsor page](https://docs-appports.shimoko.com/en/docs/sponsor)):

- **师杀** · [space.bilibili.com/396481888](https://space.bilibili.com/396481888)
- **zed**
- **VC**
- **ฅฅฅฅ**
- **南极风🔒🔐（唐山锁之家）**
- **符华**

## 🔗 Advanced Storage Management

* [LazyMount-Mac](https://github.com/yuanweize/LazyMount-Mac): Easily expand Mac storage space — Automatically mount SMB shares and cloud storage at startup, no manual operation required.

  > The perfect companion for AppPorts. LazyMount connects the storage, AppPorts handles the applications.
  > * 🎮 Game Libraries — Store Steam/Epic games on a NAS, play them like local installs
  > * 💾 Time Machine Backups — Back up to a remote server automatically
  > * 🎬 Media Libraries — Access your movie/music collection stored on a home server
  > * 📁 Project Archives — Keep large files on cheaper storage, access them on-demand
  > * ☁️ Cloud Storage — Mount Google Drive, Dropbox, or any rclone-supported service as a local folder

## Star History

[![Star History Chart](https://star-history.dera.page/svg?repos=wzh4869/AppPorts&type=date&legend=top-left)](https://star-history.dera.page/#wzh4869/AppPorts&type=date&legend=top-left)

## 📄 License & Policies

This project is open-source under the [GNU General Public License v3.0 or later](LICENSE) (`GPL-3.0-or-later`).

See also: [Privacy Policy](PRIVACY.md) · [Security Policy](SECURITY.md) · [Code of Conduct](CODE_OF_CONDUCT.md)

<br>
<div align="center">

[Personal Website](https://www.shimoko.com) • [GitHub](https://github.com/wzh4869/AppPorts)

</div>
