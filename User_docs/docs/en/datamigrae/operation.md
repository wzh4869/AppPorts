# Move data

Data migration moves application data, tool directories or your own folders. It is independent of moving the app itself: eligible data can move while the app stays local.

## Find the content to move {#choose}

| Content | Where to start |
| --- | --- |
| Messages, caches and other app-related data | App Data in the sidebar; select an app and expand its directories. |
| Package-manager caches, models and tool data | Tool Directories in the sidebar; inspect detected items. |
| Your projects, media or other folders | Directory Migration in the sidebar; use + in the local folder area, choose the source folder, then choose the carrier (Symbolic Link or Volume Mount) and the external destination. |
| A local folder inside your home directory (drag and drop) | Drag it directly from Finder into the [Overview](/docs/storage-guide#overview) window; after dropping, choose the target drive and carrier (Volume Mount or Symbolic Link) in the confirmation panel, and it is registered under Directory Migration automatically. |

Every main page includes a top search field (`⌘F` to focus, `Esc` to clear). Dedicated external root folders created by AppPorts default to `AppPorts_Tools`, `AppPorts_Shortcuts`, and `AppPorts_Custom` (with bilingual `README.md` guides), and can be customized or safely consolidated under [Settings → Migration & Storage → External Storage Folders](/docs/settings#external-folders).

[![Click the arrow beside Caches, then select com.microsoft.VSCode to see its full path below the list. Click the arrow again to collapse the group.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-browse-data-folders-en-114dc0bc5c1b704d.gif?sign=hUfZf2BuweFtgbe5dq3_fhHMsmoSfTxQViJycBWBGZ0%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-browse-data-folders-en-114dc0bc5c1b704d.gif?sign=hUfZf2BuweFtgbe5dq3_fhHMsmoSfTxQViJycBWBGZ0%3D%3A0)

*Click the arrow beside Caches, then select com.microsoft.VSCode to see its full path below the list. Click the arrow again to collapse the group.*

App Data reuses complete scan results within the current page session so revisiting an app does not rescan every time. Changes to permissions, the destination drive, migration records or mount state trigger fresh checks automatically, and Refresh Cache at the bottom of the sidebar forces remeasurement. When Full Disk Access is not ready, the page displays the permission state and a check entry rather than treating restricted reads as missing data.

The app list on the left shows the total size of the data detected for each app. Apps with migrated data appear first and show separate **Migrated** and **Local** sizes. Use the menu beside search to sort each group by **By Size** (the initial setting), **Default**, or **Alphabetical**. Sizes may be incomplete while the external drive is offline, a data volume is locked, or automatic mounting is paused. Reconnect the original drive, restore the mount, and choose **Refresh Cache** to measure again. App Data matching strictly checks app identity, Bundle ID, and release channel (isolating Beta/Dev builds and unrelated apps); to move a non-standard folder carrying no matching app identifier, add it manually under **Directory Migration**.

App Data shows eligible items and those needing attention by default. Click **Display** in the header toolbar (with active filter pills shown beside it) to open **Directory display options**, where you can toggle **Zero-byte folders**, **Locked directory structure**, or **Non-migratable folders**, or click **Reset**. Enabling **Locked directory structure** adds locked ancestors of actionable items to explain the hierarchy (locked directories with no actionable descendants stay hidden); **Non-migratable folders** reveals all ineligible directories; and **Zero-byte folders** controls whether empty 0 B directories appear. **An available migration action does not guarantee execution checks will pass.** Space, permissions, processes using data and parent/child relationships with existing migrations still need checking.

Click status totals such as Linked, Mount Migration or Existing Symlink to show matching items. Necessary parent paths remain visible. Selecting a total does not shrink the other status totals, but other search and filter conditions still affect them. Click again or clear the filter to return; changing app or tab also resets this selection.

A User folder shortcut to Desktop, Downloads or Pictures is not data owned exclusively by the app. Its target size is not counted, and migration and restore are unavailable. Size on this volume and Target size identify measurement scope. Parent and child rows cannot simply be added, and displayed size is not guaranteed freed space.

## Prepare before migration {#prepare}

1. Back up important data, connect the destination drive and check space in the sidebar (the default [Overview](/docs/storage-guide#overview) also shows the current external drive status).
2. Save work and quit apps, tools and background jobs using the data completely.
3. Click the settings gear at the bottom of the sidebar and check permissions under Readiness. AppPorts must run from Applications when moving data out.
4. Check directory name and location rather than guessing ownership from size.

If a related app is running, AppPorts may offer Quit app and continue to request a normal quit. If the app still needs a save or exit confirmation, handle that prompt, then return to AppPorts and choose Continue.

Before migrating, restoring, or unmounting a mounted app data folder, tool directory, or custom folder, AppPorts detects processes using that folder or volume (ordinary local migrations and symlink restores check writers only; **Unmount** and **Restore** involving unmounting a data volume also inspect read-only handles, working directories, and running executables). When it finds one, it shows a Folder still in use window titled These processes are using this folder right now, listing each process and, when known, the app that launched it on its own row. You can use Select All or Select none and then End selected and continue, or Cancel this operation; if processes belong to a `.app` bundle (including multi-process Electron apps, traced up to the outermost app process), the first prompt directly offers Quit `<App>` and continue for a clean quit. Afterwards AppPorts detects again and continues only after confirming that the directory is free; if a process restarted or was taken over by a new one, it reports Still in use — the process may have restarted or been replaced by another one. You still need to quit the related programs first. If the check cannot be completed, AppPorts stops this operation and reports Could not check whether the folder is in use; operation stopped: followed by the reason. **Migrating the app itself does not go through this check**, and simply choosing Mount again for an already mounted directory is not blocked either.

## Ordinary directories: symbolic link or volume mount {#linked}

For an ordinary directory offering Migrate, click it, check the destination and confirm. Ordinary directories have two carriers:

- **Symbolic Link**: AppPorts copies and verifies data, then creates a [symbolic link](/docs/glossary#symlink) at the original location. The resulting state is normally Linked.
- **Volume Mount**: AppPorts creates an APFS volume without a capacity limit on the external drive and mounts it at the original directory, so the path stays unique. An APFS external drive creates a native APFS volume directly; non-APFS external drives and network shares are automatically carried by a [sparse disk image](/docs/storage-guide#sparse-disk-image). The resulting state is Mounted.

On the Directory Migration page, clicking Migrate first shows Choose How to Migrate, where you can pick Symbolic Link or Volume Mount. The Tool Directories and App Data pages use a split button: the main button is chosen automatically from the target storage, and the other method sits behind the drop-down arrow on the right. When the target storage is APFS, the main button is Mount migration and the drop-down is Symlink Migration; when the target is not APFS or is not connected yet, the main button is Migrate and the drop-down is Mount migration. When you choose Mount migration on a non-APFS drive or network share, AppPorts automatically creates a sparse disk image without reformatting; when two or more external drives are connected and online, **Choose Target Drive for Data Migration** also appears before starting.

Volume Mount creates a native APFS volume on an APFS external drive and automatically uses a sparse disk image on non-APFS external drives and network shares. The drive list shows each physical disk with its model, whole-disk capacity and New volume can use space; disk images and virtual devices are not offered. Encrypted disks are disabled for the whole row and show Cannot create volumes on encrypted disks. When the system refuses to create or mount a volume, AppPorts requests administrator authorization. One directory maps to only one volume, and a directory that overlaps an already managed directory cannot be added again.

A volume-mounted directory has no external folder path such as `/Volumes/drive/folder`, so it appears in the External folders/volumes column on the Directory Migration page. When it is mounted, the row offers Unmount Volume (data stays on the external drive) or Restore locally (unmount and move the data back to this Mac); when the volume is online but not mounted, use Mount Volume, and when an encrypted volume is not yet unlocked, use Unlock volume. Remove Record is unavailable while a mount record remains. See [Restore, reconnect and unlink](/docs/restore#data) and [Badges and status](/docs/badges#data).

The built-in tool directory catalog covers 53 common developer and AI folders, including Rust (`~/.rustup`, `~/.cargo/registry`), Go (`~/go/pkg/mod`), uv, npm, Gradle, pip / Homebrew / Yarn caches, Hugging Face / ModelScope / LM Studio / Ollama local models, and Antigravity / WorkBuddy runtime data; the list sorts **By Size** descending by default (switchable to **Alphabetical** or **Default** from the stats bar). Previously blocked as a whole, `~/.local` is split into five safely migratable subfolders (`~/.local/bin`, `~/.local/pipx`, `~/.local/share/fnm`, `~/.local/share/opencode/storage`, `~/.local/share/opencode/snapshot`), leaving only tightly coupled `~/.local/lib` non-migratable. If `~/.local/bin` contains relative symlinks pointing outside the folder, the UI routes it to **Mount migration** so links do not break. Quit the tool's jobs too; do not move directories while downloads, builds or writes are running.

A custom folder must be a real directory inside your home, not the entire home folder, and must not overlap managed directories. Check the destination shown when adding it before migration. macOS-protected top-level folders (Desktop, Documents, Downloads, Library, Movies, Music, Pictures, Public), and directories marked as not deletable or renamable, cannot be migrated as a whole; choose a regular subfolder inside one instead.

If an existing link points to a disconnected external drive and you want the app to start fresh locally rather than bringing old contents back, choose Force Unlink inside Link Details. After confirmation, AppPorts removes the local link and creates an empty directory without requiring the external drive online or deleting external originals; see [Restore, reconnect and unlink](/docs/restore#unlink).

## Mount migration for container data {#mount}

Container data still uses mount migration by default: in default mode, eligible container data uses the Migrate button and follows mount migration after checks. In classic mode, the separate action is Mount migration. When the target is an APFS external drive, AppPorts creates a native APFS data volume directly; exFAT / HFS+ / NTFS external drives and SMB / NFS / AFP / WebDAV network shares are automatically carried by a 64 MiB [sparse disk image](/docs/storage-guide#sparse-disk-image) without reformatting, also preserving the original app signature. Ordinary directories and tool directories can also choose Volume Mount explicitly; see [Ordinary directories: symbolic link or volume mount](/docs/datamigrae/operation#linked).

1. In default mode choose Migrate (in classic mode Mount Migration) and read the storage and permission checks. Non-APFS drives and network shares need no formatting; when two or more external drives are connected and online, **Choose Target Drive** appears first.
2. If requirements are unmet, choose another location or keep the data local. You do not have to erase an existing disk to continue. If you want the data on a frequently accessed native APFS drive, switch the target storage.
3. For an encrypted destination, set a password for the new data volume and choose whether to save it in this Mac’s Keychain; see [encrypted drives](/docs/storage-guide#encrypted-drives). On a non-APFS drive or network share, choose Migrate with encryption… in the confirmation dialog to create an independent AES-256 encrypted sparse disk image; the passphrase can also be saved in this Mac’s Keychain.
4. Confirm the data and destination. After completion, its state should be Mounted.
5. Open the original app. If macOS requests Removable Volumes access, authorize according to your preference.
6. Check existing content and perform a normal save.

When using a sparse disk image, also note:

- The default shared pool holds at most 15 data volumes / 64 GiB each; when full, the next pool is created automatically. The image's virtual capacity adapts to free space on the host drive; when usage reaches 85% and approaches the capacity limit, Overview → Needs Attention suggests Expand, and you can also choose Reclaim Space, Expand or Finder for an individual image in Overview. Reclaiming space or expanding temporarily unmounts data volumes inside the image and remounts them automatically afterwards, so quit processes using them first.
- After an unexpected unplug, a read-only integrity check runs first; if it fails, mounting is blocked and Overview shows a backup reminder and Repair disk image.
- After an SMB share comes back online it reconnects automatically; reconnecting the share in a new Finder session also resumes automatic mounting; Safe Disconnect keeps automatic mounting paused, see [external drives and daily use](/docs/storage-guide#eject).
- Legacy 8 MiB app library images remain compatible; new sparse disk images and app library images all use 64 MiB chunks, and a sparse disk image is never nested inside an existing app library image. Once a sparse disk image migration is recorded, the migration ledger upgrades to version 14, and older AppPorts versions refuse to load it read-only.

Clicking Unmount on an individual Mounted data volume unmounts that volume and **persistently pauses automatic remounting** for it without affecting other volumes on the same drive. Restarting AppPorts or reconnecting the drive does not clear this pause; choose Mount explicitly to resume (or Resume automatic mounting if unmounting failed while the volume stayed online).

Mount migration does not replace the app's signature. System authorization and compatibility still apply. If original data is not visible, stop further writes and follow [missing-data checks](/docs/faq#missing-data).

## WeChat accounts: whole or split migration {#wechat}

Choose migration for a recognized WeChat account directory, then select a mode in the account migration panel:

- **Whole migration** moves the selected account's entire directory.
- **Split migration (`msg + business`)** moves media directories while keeping databases (`db_storage`) and configuration local. The confirmation displays moved media size and locally retained size separately.
- **Large files & videos only (`msg/file + msg/video`)** moves only those two directories while keeping chat attachments (`msg/attach`) and databases on this Mac; files hard-linked across directories get an independent copy externally while the local copy keeps using internal space.

```mermaid
flowchart TB
    A["One WeChat account"]
    B["Whole account"]
    C["Split migration (msg + business)"]
    D["Large files & videos only (msg/file + msg/video)"]
    E["Entire account moves to the external drive"]
    F["Media moves out, database stays local"]
    G["Large files & videos move out, attachments and database stay local"]
    A --> B
    A --> C
    A --> D
    B --> E
    C --> F
    D --> G
```

Wait for a complete size calculation before starting. Fully restore the account’s migrated data before switching modes. When the drive is offline after split migration, moved `msg`, `msg/file` or `msg/video` entries use the same read-only, traversable protection as other managed offline directories so WeChat does not crash from a path-permission error at login; whether existing messages remain readable depends on the WeChat version, and full offline functionality is not guaranteed. Encrypted destinations also need a [data-volume password](/docs/storage-guide#encrypted-drives).

When restoring a **Large files & videos only** migration, AppPorts copies the external version back and leaves files in other local folders intact. After restoring a split migration back to your Mac, if an older copy remains on another external drive, click **View Old Copy** on the account row to inspect or clean it up.

[![An existing split migration. The account row shows the combined scope of msg/file and msg/video, its mounted status and the Restore button. WMPF on the next row remains local.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-wechat-en-010342b00f838012.png?sign=5kmRssjw9AkI76Ew-8M2v-URb-NkS4LJvccVrz5Y7y4%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-wechat-en-010342b00f838012.png?sign=5kmRssjw9AkI76Ew-8M2v-URb-NkS4LJvccVrz5Y7y4%3D%3A0)

*An existing split migration. The account row shows the combined scope of msg/file and msg/video, its mounted status and the Restore button. WMPF on the next row remains local.*

## Read migration progress {#progress}

Overall progress (estimated) includes preparation, scanning, copying, disk writes, verification rounds, entry switching and cleanup. For multiple directories, the percentage combines their work into one task. Separate steps identify the current directory's preparation, scan, copy, verification, switch and cleanup. **Overall percentage, current-directory steps and copied bytes describe different scopes.** Copying at 100% does not mean the task is complete; freeing space also depends on cleanup.

[![Copy-stage example. The 19% at the top estimates the whole operation. The 50% below measures copying for the current directory.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-copy-wechat-en-1cfb35ca54bda938.png?sign=N1BT3s_8PgdGmL8pBwoT7PkBgDVn4Fa5s5Y3VQc8pW8%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-copy-wechat-en-1cfb35ca54bda938.png?sign=N1BT3s_8PgdGmL8pBwoT7PkBgDVn4Fa5s5Y3VQc8pW8%3D%3A0)

*Copy-stage example. The 19% at the top estimates the whole operation. The 50% below measures copying for the current directory.*

Scanning and verification show processed items, bytes read or the current file. If activity stops for a while, the window shows time since the last activity. Consider the stage and message before acting; do not disconnect the drive or force quit merely because the percentage is unchanged.

## After completion and when things go wrong {#after}

Connect the drive and confirm reconnection before opening the app; if an app or its data lives inside the selected [APFS app library image](/docs/storage-guide#app-library-image) or is carried by a [sparse disk image](/docs/storage-guide#sparse-disk-image), the disk maintenance agent reconnects it automatically after the drive is connected (launching from a refreshed local entry also attempts a windowless reattachment of the image and its data volumes first). Overview → Needs Attention brings together old copies awaiting cleanup, sparse images that need a passphrase or repair, unmounted or stranded orphan volumes, leftover data volumes whose apps were uninstalled, a disabled automatic mount agent, and abnormal external app signatures, each with an action entry; previously retained old copies no longer raise warnings and instead appear under Retained Local Copies at the bottom of Overview's Migrated Content, where you can clean them up again at any time. For Awaiting Mount, follow the mount prompt. While an external drive is offline or unmounted, managed local directories appear as read-only empty folders to protect mount points; External Drive Disconnected or a readable empty directory does not mean data was deleted or restored locally. See [data states](/docs/badges#data) for other labels.

Read [restoration and reconnection](/docs/restore) to return data locally or rebuild an entry; permanent deletion of leftover data volumes and orphan volume adoption are described in [leftover data volumes and orphan volumes](/docs/restore#leftover). After interruption, or when only cleanup remains, preserve the copies AppPorts identifies and do not repeatedly start new migrations.

When a migration task completes or needs attention, AppPorts reminds you with a macOS system notification banner (Migration task completed or Migration task needs attention); clicking the notification opens the corresponding task details directly. When a drive is connected and AppPorts starts reconnecting data volumes, sparse images or an app library image, and when reconnection completes or encounters a problem, it also sends Volume Reconnect System Notifications (the background agent can send them even when the main app is not open). Both notification types can be turned off separately under [Settings → General & Readiness → Task Center](/docs/settings#notifications).

Related: [two data migration methods](/docs/datamigrae/baseinfo), [external storage](/docs/storage-guide#apfs) and [classic mode](/docs/classic-mode).

For the reasons behind protected directories and parent/child limits, read [data migration boundaries](/docs/blog/data-migration-boundaries).

## Manage migrations in Task Center {#task-center}

Open Task Center in the sidebar (which displays active task counts and attention indicators) to see app, app-data, tool-directory and custom-folder tasks. Select a task name to open its details. Run in Background dismisses the detail window while work continues inside AppPorts, so you can visit other pages and return later. It does not let an active migration continue after quitting AppPorts.

[![Click the completed IINA example in Task Center to view its details, then choose Task List to return.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-task-history-tour-en-5c3790f33e04d3b1.gif?sign=UKo6uGyTIW7ALiisj2lYsg9n8lKUmpyF7T4lzD1nnwk%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-task-history-tour-en-5c3790f33e04d3b1.gif?sign=UKo6uGyTIW7ALiisj2lYsg9n8lKUmpyF7T4lzD1nnwk%3D%3A0)

*Click the completed IINA example in Task Center to view its details, then choose Task List to return.*

- Select one or more migration tasks and choose Pause, Continue or Cancel Task. Pausing takes effect at a safe checkpoint; critical steps such as switching entries may finish first.
- If cancellation says it is waiting for safe cleanup, keep the drive connected and wait. Cancellation does not undo completed migration steps or guarantee immediate space recovery.
- Tasks with independent resources can run concurrently. Tasks with conflicting paths or resources wait in the queue; waiting does not necessarily mean a stall.
- With Application update guardian enabled, ShipIt update recoveries handled in the background also appear in Task Center with their stage and result. These observed records do not offer pause or cancel controls, and offer Roll Back Update in details when recovery fails or stops.
- Clear Completed and the row removal button remove display history only. They do not delete files or resolve pending recovery or cleanup.

After reopening AppPorts, check migration records for tasks that were unfinished. Display history alone never automatically restarts a migration. For Needs Attention, open the task's details and choose Resolve Issues (or enter from Overview → Needs Attention; observed update tasks also offer Roll Back Update), then follow the current records. See [recovery](/docs/restore#recovery).

[![Task Center example. Open the task marked Needs Attention to see its explanation and available actions.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-tasks-iina-en-1f7d47007ad919fe.png?sign=aehza6cSkSGZt1ydZodIjHBTnMucmCCRWudQgRQnxjY%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-tasks-iina-en-1f7d47007ad919fe.png?sign=aehza6cSkSGZt1ydZodIjHBTnMucmCCRWudQgRQnxjY%3D%3A0)

*Task Center example. Open the task marked Needs Attention to see its explanation and available actions.*

## Launch protection during migration {#launch-protection}

While app data is migrating or being restored, an updated AppPorts native macOS launcher asks you to wait before opening the associated app. Protection remains during a copy pause; queued tasks that have not started do not block launching.

This does not intercept every launch: opening the real external app directly, an app that remains local, an older launcher or an iOS wrapper can bypass it. Still quit the app and background writers completely, and wait for the task and safe cleanup to finish before opening it again.
