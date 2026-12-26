# Changelog

These entries describe changes at the time of each release. **Historical features may have been retired and should not be treated as current instructions.** Current guides describe the latest interface and behavior. Older behavior, versions, and alternatives remain in the [historical feature archive](/docs/archive/overview).

## v2.7.2 {#v2-7-2}

- Encrypted volume Keychain improvements and one-click unlock in **Overview**: disables legacy login Keychain user-interaction prompts in the background mount agent and silent lookups to help prevent repeated startup macOS password dialogs after updates or signature changes; refreshes Keychain access by deleting and re-adding entries when re-saving passwords for encrypted APFS volumes or encrypted sparse images; automatically hands background mount agent registrations back to `/Applications/AppPorts.app`; and adds a batch **Unlock** card under **Overview → Needs Attention** to unlock every online encrypted volume sharing the same passphrase in one go.
- Huge-folder migration writes, manual resume, and faster occupancy checks (#139, thanks to @x22x22): splits large ledger writes into 1 MiB chunks to avoid macOS single-write limits; stores inventories over 1 MiB outside the main ledger under `container-mounts.plist.baselines/` with deduplication (upgrading the migration ledger to version 15, which older AppPorts versions cannot read or write directly); supports manual resume after an interrupted APFS volume or symlink move-out; and switches ordinary-folder occupancy checks to a fast volume-wide snapshot while creating tasks and showing progress immediately.
- Unified **Unused Old Copies** cleanup in **Overview** and **On disk** size subtitles: gathers intentionally kept old copies, preserved recovery items, code-signature backups, and unreferenced hidden `.appports-*` leftover folders in **Overview** with **Details**, **Show in Finder**, and verified **Move to Trash** (restorable, refreshing immediately when switching back); keeps Finder-consistent logical sizes as the primary number in **App Data**, **Tool Directories**, and **Directory Migration**, adding an **On disk X GB** subtitle whenever physical usage differs by both ≥ 64 MiB and ≥ 20% (backfilling cached folders ≥ 64 MiB once in the background after upgrading).
- Slow/HDD drive protection, background socket locks, in-app updates, and staging-folder recovery: fixes exit deadlocks, false "Another app is working with the disk. Try again later." errors, and background-lock stalls when clicking **Install and Restart** after downloading a `.dmg` update (ignoring temporary update mounts and decoupling quit scheduling from background agent sync); adds bounded transient-interruption retries and full-path diagnostics across low-level file I/O; fixes disk hardware detection, adds non-blocking pre-migration heads-ups for spinning HDDs or slow benchmarked drives, and automatically switches HDDs to sequential small-file copies; detects active local socket locks (such as WorkBuddy), adds **Quit all and continue** for mixed locks and **Resolve blocking processes and retry** on failure alerts, and safely skips leftover 0-byte empty socket placeholders (#137); cleans harmless `.DS_Store` files inside app staging folders, handles `/Applications` folder ID changes across macOS updates, backs off retries on unknown files with direct Finder reveal (#138); cleans up stale app library image records when removing missing external drives (#140, thanks to @x22x22); fixes cancellation handling in busy-process sheets, Overview tool-directory localization and right-column alignment, and plural/list formatting across all 22 languages; Privacy Policy updated on December 26, 2026.

[View the v2.7.2 release](https://github.com/wzh4869/AppPorts/releases/tag/2.7.2) · Guides: [Overview and multiple drives](/docs/storage-guide#overview) · [Tool Directories & data migration](/docs/datamigrae/operation#linked) · [Privacy policy](/docs/privacy)

## v2.7.1 {#v2-7-1}

- Upgraded background **Application update guardian**: adds an independent **Update Guardian System Notifications** toggle (on by default under Settings → General & Readiness → Task Center) delivering headless alerts for completed takeovers, rollbacks, attention items, and **Pending Move Out** detections only when notification permission is already granted (never prompts while closed); quietly refreshes local portals after standalone or `brew upgrade --cask` upgrades and removes leftover portals after `brew uninstall --cask`; reminds once per version when a newer copy lands on your Mac without ever auto-moving it; shows live monitored/Homebrew/pending counts beneath the toggle in Settings; yields immediately during **Safe Eject**; checks ShipIt process ownership accurately; and handles compact prerelease version tags.
- **Overview** cleanup and status enhancements: **Needs Attention** aggregates update guardian issues and **Pending Move Out** apps, unfinished old copies gain **Clean Up** and batch recovery actions, and **Migrated Content** adds an **Update Rollback Backups · Retained** row (verified strictly from completed receipts) with one-click and per-item cleanup; adds the `~XX freed on Mac` headline, inline task progress bar, relative speed-test timestamp, and a `ⓘ` drive details popover.
- **Tool Directories** filtering, new entries, and WorkBuddy policy updates: adds the **All / Migrated / Not Migrated** segmented filter alongside unified semantic colors and rounded controls; adds `~/.qoder` (**Qoder Data**) and `~/.qoder-cn` (**Qoder CN Data**); splits **pnpm** into migratable `~/Library/Caches/pnpm` (**pnpm Cache**) and read-only `~/Library/pnpm/store` (**pnpm Package Store**) with `pnpm store prune` guidance; moves WorkBuddy to whole-folder mount-only `.workbuddy` migration (keeping restore entries for legacy subfolders), updates its badge to orange **Move back**, and adds a pre-migration note.
- License and docs refresh: updates the open-source license to **GNU GPL v3.0 or later** (rewriting earlier retained data-directory code), unifies the blue brand visuals, rebuilds the trilingual documentation site with fresh screenshots, and updates the Privacy Policy on December 22, 2026.
- Stability fixes: rolls in 72 fixes across seven full-repository review batches plus earlier targeted fixes, covering sparse-image restore deadlocks and bad-passphrase re-entry, shared-pool isolation and SMB reconnect/retirement, multi-drive recognition and Overview scoping, zero disk I/O while offline or ejecting, pause/cancel and WeChat split strategy forwarding, hard-link signature cleanup and legacy lock adoption, single-file drops onto migrated apps, scanning and Task Center scheduling, sharp 512×512 default icons, PID-reuse protection, diagnostic log redaction, and clearing 29 Swift 6 concurrency warnings.

[View the v2.7.1 release](https://github.com/wzh4869/AppPorts/releases/tag/2.7.1) · Guides: [Settings and permissions](/docs/settings#notifications) · [Tool Directories & data migration](/docs/datamigrae/operation#linked) · [Privacy policy](/docs/privacy)

## v2.7.0 {#v2-7-0}

- All-new **Overview** dashboard becomes the default launch page: shows external drive status across four states—Online, Connected · Reconnecting data volumes, Offline and Network share unreachable—and splits used space into **App Migration**, **Data Migration** and **Other Data** segments in a capacity bar; supports on-demand sequential write and cache-bypassing read speed tests (256 MB on local drives, 64 MB on network shares, temporary files deleted immediately on completion or cancellation, results persisted per volume, never run silently in the background); **Needs Attention** aggregates old copies awaiting cleanup, sparse images needing unlock or repair, orphan volumes, leftover data volumes, a disabled automatic mount agent and abnormal external app signatures, while old copies marked **Retained Copy** no longer raise repeated reminders and stay under **Retained Local Copies** at the bottom of **Migrated Content**.
- Zero-reformat automatic migration for non-APFS external drives and network shares (dual engine): APFS drives continue creating native APFS volumes directly; exFAT, HFS+, NTFS drives and SMB, NFS, AFP, WebDAV network shares automatically use 64 MiB-chunk APFS sparse disk images to carry container mount migration and Volume Mount, preserving original app signatures and upgrading the migration ledger to version 14 (older AppPorts versions refuse to load it read-only). Supports **Migrate with encryption…** in the confirmation dialog to create an independent AES-256 encrypted image, adaptive virtual capacity from 100 GiB to 2 TiB, idle hole reclamation and expansion, manual **Reclaim Space / Expand / Finder** in Overview, read-only integrity checks and **Repair disk image** after unexpected unplugs, and SMB auto-reconnect with **Safe Disconnect**; existing 8 MiB app library images remain compatible, new images all use 64 MiB chunks, and sparse disk images are not nested inside an existing app library image.
- Multiple external drives and drag-and-drop migration: connect multiple external drives via **+ Add Drive** in Overview or in the sidebar, deduplicated by physical volume; with two or more, a side-by-side switcher appears and Overview, App Migration, App Data and Directory Migration follow the active drive; with multiple drives online, migration automatically shows a target drive picker and filters encrypted disks; drag a `.app` or a local folder inside your home directory from Finder straight into Overview, where apps go through full safety checks and folders open a confirmation panel to choose the target drive and carrier (Volume Mount or Symbolic Link) and register under **Directory Migration** automatically; direct drive-to-drive migration is not supported yet.
- Active usage and safe eject: **In Use** in Overview shows desktop apps, system extensions (`.appex`) and background command-line processes accessing the external drive; before **Safe Eject**, **Reclaim Space** or **Expand**, AppPorts lists occupying processes and sends only normal quit requests, then unmounts and hands ejection to Finder; SMB shares support **Safe Disconnect** and keep automatic mounting paused until Finder reconnects a new session. A two-stage **Volume Reconnect System Notifications** flow fires when a drive is connected to reconnect data volumes, delivered by the background disk maintenance agent even when the main app is not open, and both notification switches can be toggled separately in Settings → Task Center.
- Leftover data volumes and orphan volumes: data volumes whose original app was uninstalled are listed as leftover data volumes; Overview → Needs Attention shows the count and each volume's actual usage, and after **Select to Delete** and ticking the confirmation in a standalone red warning sheet, the corresponding APFS subvolume or sparse disk image can be permanently destroyed; after the migration ledger is lost, the main app and background disk maintenance agent automatically adopt online orphan volumes and remount them based on volume root markers, real volume UUIDs, same-container relationships, non-overlapping paths and empty mount points; if local files already exist at the original path, AppPorts never overwrites them and prompts **Reveal Conflict** instead.
- macOS 27.3 step-by-step permission guide, 5-step welcome drive setup and Startup settings: on macOS 27.3 and later, Full Disk Access and App Management guides switch to 1:1 step-by-step visuals and path-copy popovers (including **Bypass System Protection**), while 27.2 and earlier keep the drag-and-drop popover; the new-user welcome flow adds **Choose External Storage** and **Allow Notifications** in Readiness; Settings adds **Startup → Default Launch Page**, removes deprecated Finder deletion code, and narrows the Apple Events automation permission description to ejecting external disks only.
- Fixes: dramatically faster initial loading in **Directory Migration** (#133, thanks to @admintertar); automatic adoption of online orphan volumes from volume root markers after ledger loss; fixed missing app data directory matches for apps with packaging suffixes; fixed Readiness not refreshing automatically after changing the external storage path.

[View the v2.7.0 release](https://github.com/wzh4869/AppPorts/releases/tag/2.7.0) · Guides: [Overview and multiple external drives](/docs/storage-guide#overview) · [Automatic sparse disk image](/docs/storage-guide#sparse-disk-image) · [Leftover data volumes and orphan volumes](/docs/restore#leftover) · [Settings and permissions](/docs/settings) · [Privacy policy](/docs/privacy)

## v2.6.2 {#v2-6-2}

- Persistent global app icons and upgraded Liquid Glass refraction (#129, thanks to @trah01): enables native negative-curvature meniscus edge refraction and symmetric centering on the default **Liquid Glass** icon alongside re-centered **Azure** and **Frost** assets; selecting a non-default icon updates the `.app` bundle icon and persists in Finder and the Dock even after quitting or completing future in-app updates via a lightweight `DockTilePlugin`, automatically clears overrides when switching back to **Liquid Glass** to restore dynamic system compositing, and gracefully falls back to runtime-only behavior on read-only paths.
- Size-based sorting in **Tool Directories**, defaulting to largest first (#127, thanks to @x22x22): adds a **By Size / Alphabetical / Default** sort menu to the stats bar (sharing a unified sorter with **App Data**), placing the largest tool caches at the top by default and persisting the selected mode.
- Faster bulk directory scanning and stricter app-data matching (#129, thanks to @trah01): switches directory traversal to pure Swift `getattrlistbulk` batch metadata reads offloaded onto a bounded disk scheduler with 200ms throttled state updates and identity-token debouncing; tightens `Group Containers`, reverse-DNS, and word-boundary rules to eliminate cross-app and cross-channel mismatches while keeping restore entries for legacy AppPorts-managed symlinks under matched parents and isolating offline mount records.
- Privacy Policy updated on December 8, 2026 to document anonymous launch update-check counts sent to self-hosted open-source Umami when fetching `latest.json` (no cookies, no raw IP addresses stored, zero client tracking SDKs, and blockable locally without affecting core migration features).

[View v2.6.2](https://github.com/wzh4869/AppPorts/releases/tag/2.6.2) · Guides: [App Icon](/docs/settings#app-icon) · [Tool Directories & data migration](/docs/datamigrae/operation#linked) · [Privacy Policy](/docs/privacy)

## v2.6.1 {#v2-6-1}

- Urgent hotfix immediately following v2.6.0: unify standalone modal dialogs onto asynchronous post-action presentation to fix an issue where opening **Export Diagnostics Package** from **Settings** or other views left buttons and `Esc` unresponsive and prevented the window from closing, while also eliminating the same modal-hang risk in the **Clear Log** confirmation dialog, the non-Applications folder launch warning, and the **Look Up Redacted Token…** panel.

[View v2.6.1](https://github.com/wzh4869/AppPorts/releases/tag/2.6.1) · Guides: [Logging and privacy](/docs/principles/logging) · [Settings and permissions](/docs/settings)

## v2.6.0 {#v2-6-0}

- Upgrade the default app icon to a layered native Liquid Glass design and add instant runtime switching across four styles (**Liquid Glass**, **Azure**, **Frost**, **Classic**) during onboarding step 2, **What’s New**, and **Settings → General & Readiness → App Icon** (without modifying the `.app` bundle or code signature); introduce a reusable paged **What’s New** animated walkthrough for upgrading users, revisit anytime under **Settings → Logs & About → What’s New**.
- Enable unlimited-size APFS volume mount migration, unmount, and restore for custom folders and tool directories (#122), with an adaptive split button that defaults to **Mount migration** on APFS drives (with **Symlink Migration** in the dropdown) and falls back to **Migrate** on non-APFS drives; expand the built-in tool directory catalog from 33 to 53 items and subdivide `~/.local` (#125, adding Rust, Go, uv, Hugging Face, ModelScope, fnm, Antigravity, and WorkBuddy, splitting out 5 safely migratable subfolders while leaving only `~/.local/lib` non-migratable, and routing `~/.local/bin` to **Mount migration** when escaping relative symlinks are detected).
- Intercept active processes before migrating, restoring, or unmounting app data, tool directories, and custom folders with multi-select termination and re-checks (#122); volume unmount and restore now inspect full handles (including read-only handles, `cwd`/`rtd`, and running `txt` binaries), trace multi-process `.app` bundles up to their outermost app process, and offer **Quit `<App>` and continue** on the first prompt.
- Add macOS system notifications for completed and attention-needed migration tasks (clicking banners opens task details, configurable in Settings); redact usernames, external drive names, custom APFS volume names, personal folder/file names, social account IDs, network shares, and `.local` hostnames in exported diagnostic packages by default, attach non-privacy file health details on errors, and add **Logs → Look Up Redacted Token…** to resolve tokens locally.
- Clarify APFS disk image boundaries (prompting **Use Folder as Target Storage** when a native APFS drive is chosen) and unify five modal dialog layouts; fix administrator authorization hangs, misreported stages, and foreground retries for protected App Store and Xcode migrations (#123, #124), plus `diskutil -69464` permission guidance, hidden-tab tooltip bleed, first-drag focus interception on the permission guide panel, and directory row badge stacking.

[View v2.6.0](https://github.com/wzh4869/AppPorts/releases/tag/2.6.0) · Guides: [App Icon](/docs/settings#app-icon) · [Volume mount for ordinary directories](/docs/datamigrae/operation#linked) · [Process occupation guard](/docs/faq#writer-guard) · [System notifications](/docs/settings#notifications) · [Logging and privacy](/docs/principles/logging)

## v2.5.0 {#v2-5-0}

- Standardize dedicated external folders as `AppPorts_Tools`, `AppPorts_Shortcuts`, and `AppPorts_Custom` (#120), customizable under **Settings → Migration & Storage → External Storage Folders** with one-click reset; new migrations write to the updated folder immediately while legacy Chinese folders and historical names remain recognized in place (including **Awaiting Relink**); generate bilingual Chinese/English `README.md` guides on demand and offer item-by-item safe consolidation (**Consolidate Legacy Folders…**), skipping running items and cleaning empty legacy folders without touching `AppPorts.noindex`, native `~/Library` folders, or **Directory Migration**.
- Support direct `brew upgrade` updates on external drives for standard single-`.app` Homebrew casks moved with **Unlocked Migration** and their local launcher kept, failing safely when the drive is disconnected and restoring Homebrew installation records when moved back locally or uninstalled (refreshing the app list once with the original drive connected backfills existing unlocked migrations).
- Reorder primary navigation to **App Migration → App Data → Tool Directories → Directory Migration** with a unified two-layer canvas, rounded white cards, and a `⌘F` capsule search bar; rebuild **Settings** into a single-column three-tab layout (**General & Readiness**, **Migration & Storage**, **Logs & About**) with **Exclude External Apps from Search** moved into Settings; enable process-scoped overlay scrollbars when an external mouse is connected under the system Automatic setting.
- Fix skipped full-list size scans and pinned-migrated sorting when returning to **App Data**, eliminate tab-switching lag and idle main-thread path resolution, replace bordered SwiftUI popovers with controlled native `NSPopover` wrappers to fix **Filter / Display** click lockups, hide `0 B` progress labels before byte transfer begins, and block root-escaping category symlinks or case-alias misidentification; add three-language **Boundaries & Shared Understanding of AppPorts** docs, bilingual Code of Conduct and Security Policy, and anonymous sponsor messages on the docs site.

[View v2.5.0](https://github.com/wzh4869/AppPorts/releases/tag/2.5.0) · Guides: [External Storage Folders](/docs/settings#external-folders) · [Homebrew updates](/docs/core#updates) · [Settings and permissions](/docs/settings) · [Move data](/docs/datamigrae/operation)

## v2.4.0 {#v2-4-0}

- Evaluate post-migration update capability from real app bundles alongside live **Application update guardian** readiness: show leading **Available / Checking / Unknown / Pending Move Out** badges with a 0.25-second hover preview, recommend **Unlocked Migration** by default only when every eligible app in the batch is confirmed available, add **QQ**, **QQ Music**, and automatic same-volume temporary directory support for legacy Tauri (2.10.0–2.13.1) updaters, and automatically roll back Electron/ShipIt updates to a verifiable previous version after two consecutive signature-verification failures while revoking stale install requests.
- Restore both app lists, sort order, and read-only status badges immediately upon reopening AppPorts, speed up app-bundle sizing with native directory traversal and progressive batch scanning, fix text-input drag conflicts and window-resizing layout performance (#114), adopt native sidebar material, and prevent hidden-page hover bleed.
- Introduce a redesigned 3-step Welcome flow and a one-time **Boundaries & Shared Understanding of AppPorts** confirmation for existing users (without resetting permissions or records, and reviewable anytime from **Boundaries** in Settings); block migrating **AppPorts** itself (**Custom** badge) and require per-move confirmation before moving Clash Verge, Visual Studio Code (including Insiders), Xcode, or Claude desktop out of the Mac.
- Re-enable WeChat **Large files & videos only (`msg/file + msg/video`)** migration with clean hard-link separation and post-restore **View Old Copy** cleanup (#113); wait briefly for transient locks and proactively yield UI scans, folder monitors, and 5-second sidebar polling during **Eject External Disk** / **Retry Eject**; skip volume-root system artifacts (`.TemporaryItems`, `.Trashes`, `.Spotlight-V100`) on mounted APFS volumes to prevent false missing-permission errors.
- Upgrade default log quota to `10 MB` (raising existing limits below `10 MB` once, plus **Unlimited** mode) with a `6:4` split between `AppPorts_Log.txt` and `AppPorts_Trace.txt`; add total log size, log directory display, and **Change Location / Reset** in Settings; add Trash-backed confirmation before **Clear Log**; pre-fill a Desktop path for diagnostic export with redacted `AppPorts_Trace.share-safe.txt`, persistent latest 100 operation summaries, `smb://` / `afp://` redaction, and macOS 26 Tahoe / M4 detection; complete runtime localization, Arabic RTL layout, Braille digits, and plurals across all 22 languages.

[View v2.4.0](https://github.com/wzh4869/AppPorts/releases/tag/2.4.0) · Guides: [badges and updates](/docs/badges#apps) · [WeChat account migration](/docs/datamigrae/operation#wechat) · [logs and diagnostics](/docs/settings#logs) · [ejecting an external drive](/docs/storage-guide#eject)

## v2.3.1 {#v2-3-1}

- If macOS still shows permissions enabled after a signing certificate change but AppPorts reports that they are missing, follow the prompt to grant them again. **Readiness** also offers **Clear Legacy Permission Records**. After manually replacing AppPorts, open the new version once to retire the old update guardian.
- Retire new WeChat migrations in **Large files & videos only** mode (re-enabled in v2.4.0). Existing migrations still support mounting, unlocking, and restoring. AppPorts filters out macOS system symlinks in the WeChat container and runtime pseudo-symlinks from Chromium and Electron apps. **Normalize Management** requires an existing symlink that points directly to a real directory.
- **App Data** displays per-app totals, migrated and local sizes, and three sort options. The **External Drive** header shows the combined size of the app bundles in the current list.
- Fix switching appearance back to **System** and keep the appearance consistent across the main and secondary windows.

::: figure To match your installation to a release, read the version and build number in the app info card under Settings → Logs & About; Check for Updates is on the right.
![App info card](image:settings-about)
:::

[View v2.3.1](https://github.com/wzh4869/AppPorts/releases/tag/2.3.1) · [Grant permissions again](/docs/settings#permissions) · [Manual updates](/docs/settings#updates) · [WeChat account migration](/docs/datamigrae/operation#wechat) · [Manage existing symlinks](/docs/restore#reconnect)

## v2.3.0 {#v2-3-0}

- Add the Large files & videos only (`msg/file + msg/video`) mode for WeChat accounts: mutually exclusive with Whole migration and Split migration (`msg + business`), allowing databases and `msg/attach` chat thumbnails to stay local while cold files and videos move externally, measured in a single filesystem pass. **Version note**: v2.3.1 temporarily disabled new migrations in this mode; v2.4.0 re-enabled it. See [WeChat account migration](/docs/datamigrae/operation#wechat).
- Make Unlocked Migration the default for self-updating apps and add the optional Application update guardian background agent to handle failed ShipIt updates, sync status into Task Center, and offer verified Roll Back Update recovery.
- Verify macOS 15.1+ Mac App Store external-install settings read-only instead of checking for an empty folder marker, add persistent Don’t remind me again guidance, and clarify in Settings how the App Store's >1 GB auto-download rule differs from AppPorts migrating App Store apps of any size.
- Harden runtime status, task locking and disk operations: lock active-task row and batch actions in place, fix whole-disk ejection volume resolution across multi-partition disks, detect running migrated external apps accurately, prune hidden filter selections, cache writable storage capability probes, deduplicate per-scan volume status queries, and eliminate redundant snapshot cleanup hashing.

[View v2.3.0](https://github.com/wzh4869/AppPorts/releases/tag/2.3.0) · Guides: [WeChat split migration](/docs/datamigrae/operation#wechat) · [update protection and guardian](/docs/migration-strategy/portal#updates) · [App Store settings](/docs/settings#app-store) · [Task Center](/docs/datamigrae/operation#task-center)

## v2.2.0 {#v2-2-0}

- Add APFS app library disk images (`.sparsebundle`): create, open and remount an image inside a mounted SMB share or external drive to store migrated apps while preserving signatures and filesystem attributes, verified by backing storage identity and the image's APFS volume UUID.
- Add background recovery and launch preparation for app library images: login, volume events and scheduled background checks reattach the selected image, and refreshed local entries (format 8) run a silent windowless step to reattach the image and its data volumes before launching an app.
- Support explicit Unmount Image from the sidebar with persistent pause of automatic recovery across NAS reconnections and AppPorts restarts until manually remounted.
- Redesign the resizable sidebar navigation and capacity overview: consolidate Apps, Tool Directories, App Data, Directory Migration, Task Center and Destination Storage, and remove the misleading internal “space saved” estimate.
- Add a floating drag-and-drop icon guide for Full Disk Access, and verify that AppPorts runs from Applications before starting new migrations, image operations or permission guides.
- Improve background mount-agent registration and attribution in System Settings, unify all managed offline entries (including split-migrated WeChat media paths) under read-only traversable protection, fix migration failures on macOS 27 caused by download quarantine markers, and optimize directory-size scanning and content-verification scheduling.

[View v2.2.0](https://github.com/wzh4869/AppPorts/releases/tag/2.2.0) · Guides: [app library images](/docs/storage-guide#app-library-image) · [permissions and readiness](/docs/settings#permissions)

## v2.1.0 {#v2-1-0}

- Redesign the application migration view, adding All / Linked / Unlinked filtering, independent name and size sorting on local and external lists, and a unified refresh control.
- Add in-app updates for AppPorts with China-mirror and GitHub download options, SHA-256 and signature/architecture verification, and Install and Restart.
- Add Force Unlink inside Link Details so disconnected links can be removed locally and replaced with an empty directory while preserving external originals.
- Persist automatic-remount pauses after manually clicking Unmount on an individual data volume until Mount or Resume automatic mounting is explicitly chosen; allow read-only traversal on offline placeholder directories while continuing to block writes.
- Reuse complete App Data scan results within the current session, distinguish missing Full Disk Access from missing data, display Current data separately from Retained old copy in recovery panels, and support administrator-authorized cleanup for root-owned retained copies.

[View v2.1.0](https://github.com/wzh4869/AppPorts/releases/tag/2.1.0) · Guides: [in-app updates](/docs/settings#updates) · [Force Unlink](/docs/restore#unlink) · [recovery](/docs/restore#recovery)

## v2.0.0 {#v2-0-0}

- Support whole-account or media-only split migration for WeChat, keeping databases and configuration local in split mode. Restore fully before changing modes.
- Support encrypted APFS destinations with an independent password for new data volumes and optional local Keychain storage. Unlock manually without saved credentials.
- Add external-app indexing exclusion and size-cache refresh controls to reduce duplicate search entries and check cache timestamps.
- Add Task Center for apps, app data, tools and custom directories, with background execution inside AppPorts, pause, continue, cancel and history controls. Tasks with conflicting resources wait in the queue.
- Show estimated overall progress across stages and separate preparation, scan, copy, verification, switch and cleanup steps for the current directory. Multi-directory totals no longer stand in for the current stage.
- Distinguish retry, deciding later and keeping old copies. App recovery also offers explicit confirmation for ending an incomplete task or moving back without content verification.
- Add whole-disk ejection: pause automatic mounting before asking Finder to eject, and resume after the device is reconnected.
- Updated native macOS launchers ask users to wait during app-data migration or restoration. Other routes, including directly launching the real app, are outside this protection.
- Destination capability warnings explain app file attributes that cannot be preserved and link to the relevant help page. Ordinary app migration and container mount migration have distinct storage requirements.
- Adjust concurrent reads for data scans and small-file copying while retaining content verification, pre-switch checks and safe cleanup. No fixed speedup is promised across storage devices.
- Continue to separate migration from manual signing, store official originals externally and disable automatic login re-signing on all systems. Complete multilingual prompts for the new interface.

[View v2.0.0](https://github.com/wzh4869/AppPorts/releases/tag/2.0.0) · Guides: [Task Center](/docs/datamigrae/operation#task-center), [recovery](/docs/restore#recovery), [disk ejection](/docs/storage-guide#eject) and [launch protection](/docs/datamigrae/operation#launch-protection).

## v1.9.1 (development history) {#v1-9-1}

The following preserves the earlier **1.9.1 build 31** development record. These behaviors continue in 2.0.0:

- App data hides locked, non-migratable structures by default. “Show locked directory structure” reveals their reasons. Status summaries support filtering. Personal-folder shortcuts are identified separately, excluded from app-data sizes, and unavailable for migration.
- Progress distinguishes preparation, copying, verification, and finalization. Reaching 100% copying still requires waiting for the whole operation to finish. Extended inactivity displays the last activity.
- Data migration and manual re-signing are separate; migration no longer automatically signs apps.
- Complete official originals saved before manual signing go automatically to the visible external `AppPorts Backups` folder, with Chinese and English instructions. No new location selection is needed. Without a suitable external drive, signing stops before changing the live app. Internal apps still require temporary internal space.
- Useful older internal originals move externally when conditions permit. Redundant originals and invalid old records are cleaned up according to verification results. Material with recovery value or unclear provenance remains; an offline drive does not mean its backup is lost.
- Signature menus follow status: confirmed re-signed apps retain “Restore Original Signature” and hide duplicate re-signing. Eligible signing actions return after official state is restored.
- Automatic login re-signing is disabled on every macOS version, and its permanent settings card is removed. AppPorts handles the old login task when opened, showing a retry only if cleanup fails.
- Stronger copy validation and container-structure protection recheck data before switching or cleanup.
- Verified originals remain available for recovery. “Signature replaced” and “Signature check pending” are distinguished, with a repair panel for older migrations.
- Fixed re-signing continuing after official-original signature verification failed. Failure or timeout now stops it. Interrupted-signing recovery avoids committing withdrawn operations in the background or re-signing an already completed operation.

Related: [migrate data](/docs/datamigrae/operation) · [signature originals](/docs/settings#signature-backups) · [upgrade and repair](/docs/macos-27) · [automatic-signing archive](/docs/archive/data-signing)

## v1.9.0 {#v1-9-0}

- Container data defaults to mount migration: eligible data enters a dedicated unencrypted APFS volume attached at its original directory, preserving the app signature.
- Sandboxed app re-signing is restricted by default. Classic mode requires risk confirmation; older-signature checks, complete backups, and repair entries are provided.
- Added readiness and pre-migration checks explaining permissions, installation location, external format, encryption, and free space.
- Improved remounting after login and drive connection, including actual mount-location checks. Waiting still depends on the drive and system authorization.
- Improved handling of restoration, backup, and cleanup failures, plus the data tree, inline actions, dialogs, localization, and project-support entries.
- Login re-signing was disabled on macOS 27 at that time. 1.9.1 development builds extend this to every system version.

[View v1.9.0](https://github.com/wzh4869/AppPorts/releases/tag/v1.9.0). Its transitional post-migration signing and earlier login tasks are now documented in the [archive](/docs/archive/data-signing#versions).

## v1.8.0 {#v1-8-0}

### New features {#v1-8-0-features}

- Custom local scan directories: a “+” beside “Local Apps” adds app locations outside `/Applications`, such as JetBrains Toolbox or Steam installations. Paths persist and file changes are monitored (#48).
- Automatic Stub Portal version synchronization: after an external app updates through the App Store, local portal metadata and the Launch Services cache refresh so “Open With” no longer shows an old version (#50).
- Tool-directory support for Gradle (`~/.gradle`), Android development data (`~/.android`), and Flutter/Dart Pub cache (`~/.pub-cache`) (#49).
- Custom folder migration for projects, models, asset libraries, and tool caches, with relink and restore (#54).
- Protected-app warnings before moving App Store or root-owned apps. They explain possible automatic deletion/replacement permission failures and suggest moving through Finder before creating a link (#55).

### Improvements {#v1-8-0-improvements}

- In-memory caching reduces each app's Info.plist reads from seven to one, improving scan speed.
- A 10-second timeout for codesign subprocesses prevents large signature checks from stalling scans.
- Recursive size calculation stops at 500,000 files to bound traversal of very large bundles such as Electron apps.
- Per-app TRACE logging helps identify scan stalls.
- More precise bundle-ID suffix matching filters generic terms such as app, com, and org, avoiding unrelated system-container scans.
- Tool directories show “Awaiting Relink” when the local path is missing but a managed external directory remains at the standard location. Changing external storage refreshes their state.
- App, data, and custom-folder states, sort/filter labels, switches, and badges follow the selected language more consistently, with clearer accessibility labels.
- Session-level app-size caching reduces repeated “Calculating” states and disappearing sizes after refresh (#55).
- Safer data rollback renames the local source to a hidden backup before linking. Link creation or cleanup failures try to preserve both that backup and the external copy (#54).

### Fixes {#v1-8-0-fixes}

- Fixed extremely slow scans for apps such as Trae, caused by the generic bundle-ID suffix `app` matching many unrelated `~/Library/Containers/` directories.
- Fixed stale Stub Portal versions and “Open With” entries after external App Store updates.
- Fixed refresh not triggering portal-version synchronization.
- Fixed relink/normalization treating an external ordinary file as a directory. Such files are now rejected and preserved.
- Fixed multiline dialogs falling back to Chinese in some languages and completed Russian UI translations. The portal's disconnected-storage dialog also follows the system language (#55).

## v1.7.0 {#v1-7-0}

### New features {#v1-7-0-features}

- “Pending Move Out” identifies a real local app newer than the same-named external app, offering migration of the newer version to replace the older copy.
- Container-data migration confirmation offered optional automatic ad-hoc signing afterward, intended to reduce recognition, storage, and startup issues (#44). **This historical automatic-signing flow is now retired; see the [archive](/docs/archive/data-signing).**

### Interface improvements {#v1-7-0-ui}

- More compact icon-and-text toolbar switches for apps and data directories.
- Tool/app-data switching, post-migration signing, original-signature restoration, and refresh were grouped in the top toolbar. **The automatic-signing portion is historical and retired; see the [archive](/docs/archive/data-signing).**
- Added the “Pending Move Out” badge to distinguish newer local versions from older external copies.
- Localized migration-signing confirmation titles, text, and buttons. **This automatic-signing flow is retired; see the [archive](/docs/archive/data-signing).**

### Improvements {#v1-7-0-improvements}

- Existing external targets are automatically cleaned only when recognized as managed old entries, migration remnants, or when the app is “Pending Move Out.”
- Data recovery no longer relies on similar directory sizes. Automatic relink/recovery requires a full AppPorts metadata match.
- Old scan results no longer replace the selected app's data after rapid app switching.
- Safer administrator-command and AppleScript escaping for quotes, backslashes, spaces, and Chinese characters in Finder deletion and permission repair.
- Completed supported-language translations for help, dialogs, and migration confirmations that previously remained Chinese or incomplete after switching language (#43).

### Fixes {#v1-7-0-fixes}

- Fixed mistaking real external directories for recoverable migration targets.
- Fixed potential deletion of a same-named real external app during migration.
- Fixed unreliable recognition and cleanup of old external portals and migration remnants.
- Fixed malformed AppleScript or administrator commands with special-character paths.
- Fixed background migration or post-migration signing reading the newly selected app after a selection change. **Automatic signing is now retired; see the [archive](/docs/archive/data-signing).**
- Fixed the missing “Pending Move Out” badge in app lists.

## v1.6.2 {#v1-6-2}

- Added automatic ad-hoc re-signing of migrated apps with invalid signatures at each login, enabled by default with a settings switch. **This historical feature is now retired; see the [archive](/docs/archive/data-signing).**
- Replaced the old bash Stub Portal launcher with a native Mach-O executable to fix opening associated documents by double-clicking in Finder (#42).
- Made About content scrollable to prevent clipping in small windows.
- Fixed native portals being mistaken for ordinary local apps.
- Fixed cleanup of native portals when moving back locally.
- Fixed treating a launcher as a complete app when linking back locally.
- Fixed AutoResignInstaller silently reporting success after installation failure.

## v1.6.1 {#v1-6-1}

- Post-migration signing now targeted the real external app rather than the local Stub Portal. **This automatic-signing flow is now retired; see the [archive](/docs/archive/data-signing).**
- Signing and signature restoration correctly resolved linked apps' real paths.
- Re-signed status detection checked the real external app's signature.
- Added structured error codes and associated paths to logs.

## v1.6.0 {#v1-6-0}

- Migrated apps no longer displayed shortcut-arrow badges.
- Self-updating apps no longer broke external copies during updates.
- Added signature management to address post-migration “damaged” warnings.
- Disconnected storage produced a red “Orphaned Link” state.
- macOS 15.1+ users could install App Store apps directly to external storage.
- Safer data migration protected system directories and supported recovery after interruption.
- Faster scanning and size calculation reduced list movement.
- More stable external copying handled interruptions better.
- Redesigned clickable app-state badges with more information.
- Refresh retained selection; data directories gained a tree view.
- Refined search, sorting, grouped cards, and icon loading.
- Added a Martian-language option.
- Updated automated tests.

## v1.5.5 {#v1-5-5}

- Support for macOS 12 and later.
- Added the Martian-language option.

## v1.5.0 {#v1-5-0}

- External App Store installation support on macOS 15.1+.
- Automatic signing after data migration. **Now retired; see the [archive](/docs/archive/data-signing).**
- Added `LocalizationAuditTests`.
- Improved Stub Portal Info.plist generation.
- Fixed missing Launchpad icons after migrating some apps.

## v1.4.0 {#v1-4-0}

- Data-directory tree view.
- Recognition of more than 30 development-tool directories.
- Diagnostic-package export.
- Improved custom updater detection, including Chrome and Edge.
- Fixed automatic recovery after migration interruption.

## v1.3.0 {#v1-3-0}

- Data-directory migration.
- Code-signature management with original-signature backup/restore.
- Automatic Sparkle and Electron detection.
- Improved locked migration (`chflags uchg`).
- Fixed Finder badge display.

## v1.2.0 {#v1-2-0}

- Stub Portal replaced Deep Contents Wrapper as a migration strategy.
- Support for iOS apps running on Mac.
- Improved batch-migration performance.
- Fixed some apps failing to launch after restoration.

## v1.1.0 {#v1-1-0}

- More than 20 interface languages.
- App-suite folder migration, such as Microsoft Office.
- Improved offline external-storage detection.
- Fixed symlink traversal in Deep Contents Wrapper.

## v1.0.0 {#v1-0-0}

- First official release.
- External app migration through Deep Contents Wrapper / Whole App Symlink.
- App restoration and link management.
- Live filesystem monitoring through FolderMonitor.
