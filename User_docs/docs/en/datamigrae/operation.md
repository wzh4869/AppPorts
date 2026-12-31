# Move data

Data migration moves the data an app produces, tool directories, or your own folders. It is independent of moving the app bundle: the app can stay on your Mac while eligible data moves out.

Before you start:

- Important data is backed up, the destination drive is connected, and the sidebar shows enough free space.
- The apps, tools, and background jobs that use this data have saved their work and quit completely.
- Permissions are ready under Readiness, and AppPorts runs from the Applications folder.

## Find the content to move {#choose}

| Content | Where to start |
| --- | --- |
| Chat history, caches, and other data linked to an app | App Data in the sidebar; select an app, then expand its directories. |
| Package manager caches, models, and other tool data | Tool Directories in the sidebar; look through the detected items. |
| Your own projects, assets, or other folders | Directory Migration in the sidebar; click + in the local folder area, choose the source folder, then choose the carrier (Symbolic Link or Volume Mount) and the external destination. |
| A local folder in your home folder (drag and drop) | Drag it from Finder into the [Overview](/docs/storage-guide#overview) window; after you drop it, choose the target drive and carrier (Volume Mount or Symbolic Link) in the confirmation panel. It is registered under Directory Migration automatically. |

::: figure The App Data page: select an app on the left, click the arrow beside a directory to expand it, and the full path appears at the bottom of the list.
![Browse app data directories](image:data-browse)
:::

::: details Learn more: how the list filters and measures
Every main page has a search field at the top (`⌘F` to focus, `Esc` to clear). The dedicated root folders AppPorts creates on the external drive are named `AppPorts_Tools`, `AppPorts_Shortcuts`, and `AppPorts_Custom` by default (each with a bilingual `README.md`); you can rename them or tidy old folders safely under [Settings → Migration & Storage → External Storage Folders](/docs/settings#external-folders).

App Data reuses a complete scan within the current page session, so switching between apps does not rescan every time. Changes to permissions, the target drive, migration records, or mount state trigger a fresh check automatically; Refresh Cache at the bottom of the sidebar measures again. Without Full Disk Access, the page says the permission is not ready and offers a check entry instead of showing restricted reads as missing data.

The app list on the left shows the total data detected for each app; apps with migrated data also show Migrated and Local amounts and appear first. The menu beside the search field sorts by By Size (the default), Default, or Alphabetical for the migrated group and the other apps. Sizes may be incomplete while the external drive is offline, a data volume is locked, or automatic mounting is paused; reconnect the original drive, restore the mount, and click Refresh Cache to measure again. App Data matching strictly checks the app identity, bundle ID, and release channel (isolating Beta/Dev channels and unrelated software); to move a folder that carries no trace of an app name, add it manually under Directory Migration.

The App Data list shows only migratable, mountable, and needs-attention items by default. Click Display in the toolbar at the top (active options appear as pills beside it) to open Directory display options, where you can turn on Zero-byte folders, Locked directory structure, or Non-migratable folders, or click Reset to restore the defaults. Locked directory structure adds the locked ancestors above actionable items to explain the hierarchy (locked directories with nothing actionable inside stay hidden); Non-migratable folders shows every non-migratable directory at once; Zero-byte folders controls whether empty 0 B directories appear. **An available migration action does not guarantee the execution checks will pass**: space, permissions, processes using the data, and parent/child relationships with existing migrations are still checked.

Click a status total such as Linked, Mount migration, or Existing Symlink to show only matching items; the list keeps the necessary parent paths. The status numbers do not shrink with that selection, but they still follow the other search and filter conditions. Click again or clear the filter to return; switching app or tab also resets the filter.

Shortcuts to Desktop, Downloads, Pictures, and so on are marked User folder shortcut. They are not data owned by that app alone: the target size is not counted, and migration and restore are not offered. Size on this volume and Target size next to a size describe the measurement scope; parent and child rows cannot simply be added, and the displayed size is not the space you are guaranteed to free.
:::

## Prepare before migrating {#prepare}

::: steps

::: step Check the directory name and location
Do not guess which app owns a directory from its size alone.
:::

::: step Quit the related app
When a related app is still running, AppPorts can offer Quit app and continue and ask the app to quit normally. If the app is still waiting for a save or quit confirmation, handle its prompt first, then return to AppPorts and click Continue.
:::

::: step Handle the "folder still in use" prompt
Before migrating, restoring, or unmounting mounted app data, tool directories, or custom folders, AppPorts checks for processes using that directory or volume. When it finds one, it shows the "These processes are using this folder right now" window and lists each process on its own row, with "Launched by `<app>`" where known.

::: figure The folder-in-use window lists the processes on each row; use Select All or Select none, then End selected and continue, or Cancel this operation.
![Folder still in use](image:alert-writer)
:::

:::

:::

::: details Learn more: what the in-use check covers
Ordinary local migrations and symlink restores only block writing processes; Unmount and Restore, which unmount a data volume, also check read-only handles, working directories, running executables, and every other handle. Use Select All or Select none, then End selected and continue, or Cancel the operation. When the processes belong to a `.app` bundle (including multi-process apps such as Electron, traced back to the top-level main process), the first prompt offers Quit `<app>` and continue directly for a normal quit.

AppPorts then checks again and continues only when the directory is free; if a process restarted or was taken over by a new one, it says the folder may have just restarted or been taken over, and you still need to quit the related programs first. If the check cannot complete, AppPorts stops the operation and says it could not check whether the folder is in use. **Moving the app bundle itself does not go through this check**, and choosing Mount again for an already mounted directory is not blocked either.
:::

## Ordinary directories: symbolic link or volume mount {#linked}

For an ordinary directory with a Migrate button, click it, check the target location, then confirm. Ordinary directories have two carriers:

- **Symbolic Link**: AppPorts copies and verifies the data, then creates a [symbolic link](/docs/glossary#symlink) at the original location. The result is normally shown as Linked.
- **Volume Mount**: AppPorts creates a data volume with no capacity limit on the external drive and mounts it at the original directory, so the path stays unique. An APFS external drive gets a native APFS volume; non-APFS drives and network shares are carried automatically by a [sparse disk image](/docs/storage-guide#sparse-disk-image). The result is shown as Mounted.

::: steps

::: step Choose the carrier
On the Directory Migration page, clicking Migrate first shows Choose How to Migrate, where you pick Symbolic Link or Volume Mount. The Tool Directories and App Data pages use a split button: the main button is chosen from the target storage, and the other method sits behind the drop-down arrow on the right.

::: figure The split button: when the target storage is APFS, the main button is Mount migration and the drop-down offers Symlink Migration.
![Choose how to migrate](image:data-method)
:::

:::

::: step Choose the target drive and confirm
When the target storage is APFS, the main button is Mount migration and the drop-down is Symlink Migration; when the target is not APFS or is not connected, the main button is Migrate and the drop-down is Mount migration. Choosing Mount migration on a non-APFS drive or network share creates a sparse disk image automatically, with no reformatting; with two or more external drives online, Choose Target Drive for Data Migration appears before you start.

::: figure The migration confirmation: check the directories, the target drive, and the check results, then continue.
![Data migration confirmation](image:data-confirm)
:::

:::

::: step Wait for completion and check the state
When it finishes, the state is Linked or Mounted. Open the original app, check that the existing content can be read, and save once to verify.
:::

:::

::: details Learn more: how volume-mounted directories are managed
Volume Mount creates a native APFS volume on an APFS external drive and automatically uses a sparse disk image on non-APFS drives and network shares. The drive list shows each physical disk with its model, whole-disk capacity, and the space a new volume can use; disk images and virtual devices are not offered. Encrypted disks cannot be selected and show "Cannot create volumes on encrypted disks". When the system refuses to create or mount a volume, AppPorts asks for administrator authorization. One directory maps to one volume, and a directory that contains or is contained by a managed directory cannot be added again.

A volume-mounted directory has no external folder path such as `/Volumes/drive/folder`, so it appears in the External folders/volumes column on the Directory Migration page. While mounted, the row offers Unmount Volume (the data stays on the external drive) or Restore locally (unmount and move the data back to this Mac); when the volume is online but not mounted, use Mount Volume, and when an encrypted volume is not unlocked yet, use Unlock volume. Remove Record is unavailable while a mount record remains. See [Restore, reconnect, and unlink](/docs/restore#data) and [Badges and status](/docs/badges#data).

If an old link points to an external drive that is disconnected and you only want the app to regenerate a local directory instead of bringing the old content back, choose Force Unlink in Link Details. After you confirm, AppPorts removes the local link and creates an empty directory; the drive does not need to be connected and the external original is not deleted. See [Unlink](/docs/restore#unlink).
:::

::: details Learn more: the tool directory catalog and custom folder limits
The built-in tool directory catalog covers 56 common developer and AI tool directories (53 migratable and 3 read-only), including Rust (`~/.rustup`, `~/.cargo/registry`), Go (`~/go/pkg/mod`), uv, npm, Gradle, pip / Homebrew / Yarn / pnpm caches (`~/Library/Caches/pnpm`), Hugging Face / ModelScope / LM Studio / Ollama local models, and runtime data for Antigravity, Qoder / Qoder CN, WorkBuddy, and others. Use the **All / Migrated / Not Migrated** segmented filter along the top; the list sorts by size in descending order by default (switch to Alphabetical or Default from the menu beside the stats bar). Starting in 2.7.1, `~/.workbuddy` uses mount migration only (keeping restore entries for legacy `.workbuddy/binaries` and `.workbuddy/plugins` subfolders), and `~/Library/pnpm/store` is displayed read-only with a nudge to run `pnpm store prune` without counting toward reclaimable space. `~/.local`, which used to be non-migratable as a whole, is now split into five migratable subdirectories (`~/.local/bin`, `~/.local/pipx`, `~/.local/share/fnm`, `~/.local/share/opencode/storage`, `~/.local/share/opencode/snapshot`), leaving only the tightly coupled `~/.local/lib` non-migratable. If `~/.local/bin` contains relative symlinks that point outside the directory, the interface offers Mount migration only so the links do not break after the move. Quit the tool's own jobs too; a directory that is downloading, building, or being written to should not be moved at the same time.

A custom folder must be a real folder inside your home folder, not the whole home folder, and it must not contain or be contained by a managed directory. The target location is shown when you add it; confirm before migrating. The top-level folders protected by macOS (Desktop, Documents, Downloads, Library, Movies, Music, Pictures, Public) and folders marked as not deletable or not renamable cannot be migrated as a whole; choose a regular subfolder inside instead. Primary folder sizes match Finder's logical size, and when sparse or system-compressed files cause physical disk usage to differ by both ≥ 64 MiB and ≥ 20%, rows show an extra **On disk X GB** subtitle below. If moving a large folder out via a native APFS volume or symbolic link is interrupted mid-copy, manually clicking retry resumes from where copying left off while still running full verification.
:::

## Mount migration for container data {#mount}

Container data uses mount migration by default: in the default mode, eligible container data offers the Migrate button and runs a mount migration after the checks pass; in classic mode it appears separately as Mount migration. When the target storage is APFS, AppPorts creates a native APFS data volume directly; exFAT / HFS+ / NTFS drives and SMB / NFS / AFP / WebDAV network shares are carried automatically by a 64 MiB [sparse disk image](/docs/storage-guide#sparse-disk-image) with no reformatting, and the app keeps its original signature.

::: steps

::: step Click Migrate and read the check results
In the default mode, click Migrate (in classic mode, Mount migration) and read the storage and permission check results. Non-APFS drives and network shares need no reformatting; with two or more external drives online, Choose Target Drive appears first.
:::

::: step Set a password if needed
For an encrypted target, set a password for the new data volume as prompted and choose whether to save it in this Mac's keychain; see [Encrypted external drives](/docs/storage-guide#encrypted-drives). On a non-APFS drive or network share, choose Migrate with encryption… in the confirmation to create an independent AES-256 encrypted sparse disk image; that passphrase can also be saved in the keychain.

::: figure A new encrypted data volume asks you to enter and confirm its own password; the checkbox controls whether it is saved in the keychain.
![Set a data volume password](image:storage-encrypted)
:::

:::

::: step Confirm the migration
If the conditions are not met, choose another location or keep the data on the Mac; you do not have to erase an existing drive to continue. If you want the data on a frequently used native APFS drive, switch the target storage. When the operation finishes, the state should be Mounted.
:::

::: step Open the original app and verify
If macOS asks whether to allow access to removable volumes, allow it according to your preference. Check that the existing content can be read, and save once to verify.
:::

:::

::: details Learn more: what else to know when using a sparse disk image
- The default shared pool holds at most 15 data volumes / 64 GiB each; when it is full, the next pool is created automatically. The image's virtual capacity adapts to the free space on the host drive; when usage approaches the limit (85%), Needs Attention in Overview suggests Expand, and you can also choose Reclaim Space, Expand, or Finder for a single image in Overview. Reclaiming space or expanding temporarily unmounts the data volumes inside the image and mounts them again afterwards, so quit the programs using them first.
- After an unexpected unplug, a read-only integrity check runs first; if it fails, mounting is blocked and Overview shows a backup reminder and Repair disk image.
- An SMB share reconnects automatically after the network comes back; automatic mounting also resumes after you reconnect the share in a new Finder session, and stays paused after Safe Disconnect. See [Eject the whole external drive from AppPorts](/docs/storage-guide#eject).
- Legacy 8 MiB app library images remain compatible; new sparse disk images and app library images both use 64 MiB chunks, and a sparse disk image is never nested inside an existing app library image. Once a sparse disk image migration is recorded, the migration ledger upgrades to version 14, and older AppPorts versions refuse to load it.

Clicking Unmount on the row of a single Mounted data volume unmounts that volume and **keeps automatic remounting paused** without affecting other volumes on the same drive; restarting AppPorts or reconnecting the drive does not clear the pause. Click Mount to resume (or Resume automatic mounting if unmounting failed while the volume stayed online).

Mount migration does not replace the app's signature, but the app is still subject to system authorization and its own compatibility. If the original data is not visible, stop writing first and follow [missing data checks](/docs/faq#missing-data).
:::

## WeChat accounts: whole or split migration {#wechat}

After you choose migration for a recognized WeChat account directory, pick a scope in WeChat account migration:

- Migrate everything moves the whole directory of the selected account.
- Split migration (`msg + business`) moves the `msg` and `business` media directories out while the database (`db_storage`) and settings stay local; the confirmation lists the media size and the locally retained size separately.
- Large files & videos only (`msg/file + msg/video`) moves only those two directories, leaving chat image attachments (`msg/attach`) and the database on the internal drive. If the same file is hard-linked across directories, the external drive gets an independent copy while the shared file on the internal drive still uses its original space.

::: figure The WeChat account migration dialog: each of the three scopes lists the migration size and the locally retained size.
![WeChat account migration](image:data-wechat)
:::

```mermaid
flowchart TB
    A["One WeChat account"]
    B["Migrate everything"]
    C["Split migration (msg + business)"]
    D["Large files & videos only (msg/file + msg/video)"]
    E["The whole account directory moves to the external drive"]
    F["msg and business move out, the database stays local"]
    G["Only large files and videos move out, attachments and the database stay local"]
    A --> B
    A --> C
    A --> D
    B --> E
    C --> F
    D --> G
```

Wait for the directory sizes to finish loading before you click Start migration. Fully restore the account's migrated data before switching scopes. Encrypted targets also need a [data volume password](/docs/storage-guide#encrypted-drives).

::: details Learn more: offline behavior and restoring a split migration
After a split migration, when the drive is offline, the media or files/videos entries stay read-only and traversable and refuse new writes, just like other managed offline directories, so WeChat does not crash on a path permission error at login; whether you can still read messages or history depends on the WeChat version, and not everything is guaranteed to be available while the drive is disconnected.

When restoring a Large files & videos only migration, AppPorts moves the external version back and leaves the files in the other local directories as they are. After a split migration has been restored to the Mac, if an old copy still remains on another external drive, click View Old Copy on the account row to check or clean it item by item.
:::

## How to read migration progress {#progress}

Overall progress (estimated) covers preparation, scanning, copying, disk writes, each verification round, switching, and cleanup; several directories are combined into one overall percentage for the task. The current directory also shows a stage: Prepare → Scan → Copy → Verify → Switch → Finish.

::: figure The copy stage: the overall estimate at the top and the copy progress of the current directory below describe different scopes.
![Migration progress](image:data-progress)
:::

**The overall percentage, the current-directory stage, and the copied bytes describe different scopes and cannot replace each other.** A copy at 100% does not mean the task is complete, and space is freed only after cleanup finishes.

::: details Learn more: when progress seems stuck
Scanning and verification show the number of processed items, bytes read, or the current file. When nothing has changed for a long time, the window shows the time since the last activity; judge by the stage and the message, and do not unplug the drive or force quit just because the percentage is unchanged for a while.
:::

## After completion and when something goes wrong {#after}

Connect the external drive and confirm the data has been reconnected before opening the app. If the app or its data lives in the selected [APFS app library image](/docs/storage-guide#app-library-image) or is carried by a [sparse disk image](/docs/storage-guide#sparse-disk-image), the Disk maintenance agent reconnects it automatically after you plug in the drive (launching from a refreshed local entry also tries to reconnect the image and its data volumes without a window first). Follow the prompt to mount when you see Awaiting mount.

::: details Learn more: offline, needs attention, and notifications
While the external drive is offline or a data volume is unmounted, the managed local directory appears as a read-only empty folder to protect the mount point; "Drive Not Connected" or a readable empty directory does not mean the data was deleted or restored to the Mac. See [Badges and status](/docs/badges#data) for other states.

Needs Attention in Overview lists old copies waiting for cleanup, sparse images that need a password or repair, unmounted or stranded orphan volumes, leftover data volumes whose app was uninstalled, a disabled automatic mount agent, and abnormal external app signatures, each with an action entry. Old copies you chose to keep earlier no longer raise warnings; they appear under Retained Local Copies at the bottom of Migrated Content in Overview and can be cleaned up again at any time.

To put data back on the Mac or rebuild an entry, read [Restore, reconnect, and unlink](/docs/restore); for permanent deletion of leftover data volumes and adoption of orphan volumes, see [Leftover data volumes and orphan volumes](/docs/restore#leftover). After an interruption, or when only cleanup remains, keep the copies AppPorts identifies and do not start new migrations repeatedly.

When a migration task completes or needs attention, AppPorts sends a macOS notification banner (Migration task completed or Migration task needs attention); click the notification to open that task's details directly. When you plug in the external drive and AppPorts starts reconnecting data volumes, sparse images, or the app library image, and when reconnection finishes or runs into a problem, it also sends Volume Reconnect System Notifications; when the background update guardian finishes a takeover, rolls back an update, hits an issue, or spots a newer local copy waiting to move out, it sends Update Guardian System Notifications (the latter two can also be delivered by the background agents while the main app is closed). All three kinds of notifications can be turned off separately under [Settings → General & Readiness → Task Center](/docs/settings#notifications).
:::

To learn why locked directories and parent/child limits exist, read [Data migration boundaries](/docs/blog/data-migration-boundaries); for the difference between the two migration methods, see [Data migration methods](/docs/datamigrae/baseinfo).

## Manage migrations in Task Center {#task-center}

::: steps

::: step Open Task Center
Open Task Center in the sidebar (it shows the count and an attention mark when tasks are unfinished or something is wrong) to see app, app data, tool directory, and directory migration tasks.

::: figure Task Center: each task shows its state and overall progress; tasks that need you are marked Needs Attention.
![Task Center](image:interface-tasks)
:::

:::

::: step Open the details or run in the background
Click a task name to open its details; Run in Background in the details only collapses the window, and the task keeps running inside AppPorts, so you can switch pages and come back later. It does not mean the migration continues after you quit AppPorts.
:::

::: step Pause, resume, or cancel
Select one or more migration tasks and use Pause, Continue, or Cancel Task. If cancelling shows "Cancelling, waiting for a safe stop", keep the drive connected and wait.
:::

::: step Handle Needs Attention
Open Resolve Issues in the task details (or enter from Needs Attention in Overview; update tasks also offer Roll Back Update) and follow the current records; see [Handle unfinished operations and retained copies](/docs/restore#recovery).

::: figure Task details: the Resolve Issues panel lists the current data and the retained old copy separately.
![Resolve issues](image:restore-recovery)
:::

:::

:::

::: details Learn more: Task Center rules
- Pausing waits for a safe point; critical steps such as switching the entry may finish first.
- Cancelling does not undo completed migration steps and does not guarantee that space is freed immediately.
- Tasks that do not conflict can run in parallel; tasks that conflict on paths or resources queue up. Queued does not mean stuck.
- With Application update guardian on, ShipIt updates handled in the background also appear in Task Center with their stage and result; these observed records offer no pause or cancel, and when they fail or stop you can click Roll Back Update in the details.
- Clear Completed and the remove button at the end of a row only delete the task record; they do not delete files or finish pending recovery or cleanup.
- After you reopen AppPorts, tasks that were unfinished last time need their migration records checked first; they are never re-migrated automatically from the task history alone.
:::

## Launch protection during migration {#launch-protection}

While app data is being migrated or restored, opening the related app through an updated AppPorts native macOS launcher asks you to wait until it finishes; the protection also stays during a copy pause, and a queued task that has not started does not block launching.

It cannot intercept every launch: opening the real app on the external drive directly, an app bundle still on the Mac, an old launcher, and iOS wrapper apps may all bypass it. Still quit the app and background writers completely, and wait for the task and the safe cleanup to finish before opening it.
