# Restore, reconnect and unlink

Decide whether you want to change the **storage location** or the **access entry**. Connect the original external drive, save your work and quit related apps. Restoring locally also requires enough internal space.

## Choose the right action {#choose}

| Goal | Action | Where content ends up |
| --- | --- | --- |
| Move an app from the external drive back to the Mac | Move Back to Local | The real app is local. |
| Return moved data to its original directory | Restore | Data returns to the original local location. |
| App is external but its launch entry is missing | Link Back to Local | The real app stays external. |
| Data is external but its local link is missing | Relink | Data stays external; a local entry is rebuilt. |
| A data volume is online but not attached at the original directory | Mount / Resume automatic mounting | Data stays external; access at the original path and automatic remounting resume. |
| Temporarily detach a single mounted data volume | Unmount | Data stays external; a read-only empty directory remains locally and automatic mounting stays paused. |
| Move a volume-mounted directory back to its original location | Restore locally | Unmount the volume first, then copy the data back to its original local location. |
| Temporarily detach the volume of a volume-mounted directory | Unmount Volume | Data stays on the external drive; the original local path no longer attaches that volume. |
| Drive is unavailable; remove only a data symlink and start with an empty folder | Link Details → Force Unlink | An empty folder is created locally while external originals remain untouched. |
| Remove only an app's local entry | Row `…` (More Actions) or context menu in Local Apps → Delete Local Entry | The real external app is retained. |
| The external drive is online but the original app was uninstalled, and the leftover data volume is no longer needed | Overview → Needs Attention → Select to Delete → tick the confirmation in the red warning sheet and choose Delete Permanently | The data is permanently destroyed and no longer occupies space on the external drive. |
| After the migration ledger is lost, an unregistered AppPorts volume appears on the disk | Overview → Needs Attention → Adopt & Remount (if local files exist at the original path, first use Reveal Conflict) | After verifying the volume root marker, the ledger record is restored and the volume is remounted at its original location without overwriting new local files. |
| An encrypted sparse disk image needs unlocking | Overview → Needs Attention → enter passphrase | Data stays on the external drive; after unlocking and saving to this Mac’s Keychain, the image is remounted automatically. |
| A sparse disk image failed its integrity check | Overview → Repair disk image (back up the image file first) | It stays offline during repair and reconnects afterwards. |
| A sparse disk image is nearing its capacity limit | Overview → Expand or Reclaim Space | Data stays on the external drive; the image is remounted automatically afterwards. |

```mermaid
flowchart TB
    A["What do you need back?"]
    B["Content back on the Mac"]
    C["External content present, entry missing"]
    D["Move back or restore"]
    E["Verify the target, then reconnect"]
    A --> B
    A --> C
    B --> D
    C --> E
```

## Move an app back locally {#apps}

1. Select it in the external library and choose Move Back to Local.
2. Check the local destination. If the external drive lacks certain filesystem capabilities, AppPorts probes outside the app bundle and warns if the copy may already be degraded; if a real app with the same name or another conflict exists, follow the prompt rather than overwriting it yourself.
3. Wait for copying, verification and cleanup. Moving back also clears protection locks from associated updater caches.
4. Open the app from Finder or the Dock and check that it uses the local copy.

Moving the app back does not automatically restore separately managed data. Continue below if that data must return too.

## Restore data to its original location {#data}

1. Find the managed item under App Data, Tool Directories or Directory Migration and choose Restore. Eligible legacy container symbolic links can also be restored locally through the recovery flow without automatically re-signing the app.
2. Confirm that the related app is closed, the original drive is online and local space is sufficient.
3. Wait for AppPorts to copy data back and switch the entry.
4. Open the app, check existing content and saving, and confirm the final state.

AppPorts then handles external copies or dedicated volumes that can safely be cleaned up. If retained content or unfinished cleanup is reported, keep it and follow the prompt. An app opening successfully does not prove all cleanup is finished.

A volume-mounted directory uses Restore locally in its row: AppPorts unmounts the volume first, then copies the data back to the original location. To detach it only temporarily, use Unmount Volume; the data stays on the external drive. When the volume is online but not mounted, use Mount Volume; when an encrypted volume is not yet unlocked, use Unlock volume. Remove Record is unavailable while a mount record remains. Before restoring, AppPorts also detects processes still reading or writing that directory; when it finds one, end the selected processes or cancel this operation as prompted. See [Prepare before migration](/docs/datamigrae/operation#prepare).

## Restore only the entry {#reconnect}

For an Unlinked app or an external copy without an entry, use Link Back to Local. For data marked Awaiting Relink, check the external destination and use Relink; existing links already pointing to the expected managed location can also complete management records after confirmation. A container volume marked Awaiting Mount uses Mount; if you previously clicked Unmount on an individual data volume, automatic mounting stays paused until you explicitly choose Mount or Resume automatic mounting.

These actions do not move data back internally. If new content has appeared at the original local location, establish what each copy contains before proceeding; do not force reconnection by overwriting it.

For an existing symlink, **Normalize Management** requires that its target be a real directory. The action is unavailable if the target is missing, a regular file, or another symlink. If the original drive is offline and you want to recover the data, reconnect it and check the target first. AppPorts filters out macOS system shortcuts that point into `~/Library` from inside the WeChat container and blocks restoring or unlinking them.

## Unlink an application or force-unlink data {#unlink}

In the local app list, open the linked app row's `…` (More Actions) menu or context menu and choose Delete Local Entry; an orphaned link also offers Delete Orphaned Link. This removes the local entry managed by AppPorts while retaining the real external app. **It does not restore a data directory.** You can use Link Back to Local again later.

For a tool directory or ordinary data directory whose external drive is unavailable, if you do not need old contents back and only want the app to generate fresh local data, choose Force Unlink inside Link Details. After confirmation, AppPorts removes the local symlink, clears the old link record and creates an empty directory at the original path without requiring the drive online or deleting external originals. Newly created local files will not merge automatically with old external data later.

Before removing AppPorts, restore container data it still manages. Otherwise the automatic mount task may lose the program it needs. See [troubleshooting](/docs/faq) for interruption, offline drives and conflicts.

## Resolve unfinished work and retained copies {#recovery}

Overview → Needs Attention brings old copies awaiting cleanup, orphan volumes, leftover data volumes and sparse image problems together in one place with direct action buttons; the task-detail recovery flow follows.

Open a task needing attention in Task Center and choose Resolve Issues. Read the current migration records first; the panel displays the Current data location separately from the Retained old copy path so you can tell which copy is active. Quit the associated app and connect and unlock the original drive. Use Check Permissions if needed, then retry. A task shows only records that can be linked to it. Choose View All Pending Items to inspect other tasks or older records that cannot be matched. Retry All Pending Items in that view can affect multiple tasks.

[![Recovery example. Compare the current data path with the retained copy before choosing Retry, Open Old Copy, or Decide Later.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-recovery-code-en-d9a52652047127a6.png?sign=sIwyVu4T51_Do5djyWlhD3XVxLu3ttPNeA4irVW_Qow%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-recovery-code-en-d9a52652047127a6.png?sign=sIwyVu4T51_Do5djyWlhD3XVxLu3ttPNeA4irVW_Qow%3D%3A0)

*Recovery example. Compare the current data path with the retained copy before choosing Retry, Open Old Copy, or Decide Later.*

| Choice in the data recovery panel | Effect |
| --- | --- |
| Retry / Try Cleanup Again | Recheck and continue the relevant operation; differing old files are not forcibly deleted. |
| Authorize Old-Copy Cleanup | Shown when data has switched and the retained old copy is owned by root; prompts for macOS administrator authorization to clean it up, preserving the copy if cancelled without repeated background prompts. |
| Decide Later | Pause automatic handling and keep files; you can retry explicitly later. |
| Open Old Copy | Inspect retained content after data has switched and its location is verified. |
| Keep Copy and End Cleanup | Available only after data has switched. Stop automatic cleanup and warnings; the old copy still occupies space and can be opened or retried individually later. |

A task can still need attention when migration has finished but old-copy cleanup has not. Background cleanup of an old attempt does not prove the original migration succeeded. Check the actual directory state as well. Removing task history does not resolve these records. After you choose Keep Copy and End Cleanup, the old copy no longer appears repeatedly in attention warnings; it stays under Retained Local Copies at the bottom of Overview's Migrated Content, where you can still inspect it or retry cleanup individually.

If the migration ledger was accidentally deleted by an external cleanup tool, the main app and the background disk maintenance agent attempt to automatically adopt online orphan volumes and restore ledger records and mounts based on the volume root marker, real volume UUID, same-container relationship, non-overlapping paths and empty mount point; if new local files appeared at the original path while it was offline, AppPorts does not overwrite them and instead prompts Reveal Conflict in Overview → Needs Attention, asking you to clean up or move the local files before checking again.

The app recovery panel also offers Retry Processing, Ignore Errors and End Task, and Ignore Errors and Move Back. Prefer normal retry. Ignore Errors and End Task archives the original record as incomplete and keeps files. **Ignore Errors and Move Back skips content verification.** After a successful copy, it replaces the local entry, keeps the external original and any existing local copy, and archives the original record as incomplete. Use it only if you understand the confirmation and will check the result yourself; it is not a verified successful restore.

For an observed ShipIt update task reported by Application update guardian in Task Center, task details offer Roll Back Update: when a complete, validly signed pre-update bundle is verified, AppPorts restores it to the original external path, refreshes the local entry, and cleans up that update request's download cache and temporary copies directly without creating an archive directory. If a verified complete old version is unavailable, existing files remain in place with an explanation.

## Leftover data volumes and orphan volumes {#leftover}

### Leftover data volumes {#leftover-volume}

When an external drive is online and not in the reconnection flow, a migrated data volume is identified as a leftover data volume if its original `.app` or explicitly associated desktop tool app (such as Antigravity, Trae, MarsCode, CodeBuddy or WorkBuddy, excluding pure command-line cache directories such as `.npm` and `.gradle`) no longer exists on this Mac or on the external drive (including after being moved to the Trash). Volumes with an unfinished switch, a pending cleanup transaction or unmet automatic unmount conditions are not listed.

1. In Overview → Needs Attention, check the number of leftover data volumes and each volume's actual usage, then click Select to Delete.
2. In the Manage Leftover Data Volumes sheet, verify the app, original mount path and size for each volume, and tick the volumes you no longer need.
3. In the separate red warning sheet, verify again, tick “I understand the data will be permanently deleted and cannot be recovered”, and click Delete Permanently.
4. AppPorts directly and permanently destroys the corresponding APFS subvolume or sparse disk image, and clears the migration ledger, Finder aliases and background mount agent entries.

Deletion does not move the data back to the Mac first, and it cannot be recovered afterwards; do not delete if you may still need historical data inside. Do not erase these volumes directly in Disk Utility either.

### Orphan volumes {#orphan-volume}

An orphan volume is an AppPorts data volume that is not registered in the migration ledger but is still online or stranded at `/Volumes/AppPorts-*`. It may appear after the migration ledger is accidentally deleted by an external cleanup tool or after a drive is reconnected before being remounted; the `.appports-mount-metadata.plist` marker at the volume root can verify its identity.

- The main app and the background disk maintenance agent attempt to automatically adopt online orphan volumes and restore ledger records and mounts based on the volume root marker, real volume UUID, same-container relationship, non-overlapping paths and empty mount point; if local files appeared at the original path while it was offline, AppPorts never overwrites them and prompts Reveal Conflict in Overview → Needs Attention.
- In Overview → Needs Attention, you can click Adopt & Remount; if it reports that local files already exist at the original path, clean up or move those local files first and then check again.
- **Do not delete or erase these volumes in Disk Utility**, or data that can still be adopted may be lost; to permanently delete a leftover data volume whose original app was uninstalled, use only the Select to Delete flow in Overview.
