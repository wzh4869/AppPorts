# Restore, reconnect, and unlink

First decide whether you want to change **where content lives** or **how you reach it**. Before you start, connect the original external drive, save your work, and quit the related apps; restoring to the Mac also needs enough local space.

## Choose the right action {#choose}

| Goal | Action | Where the data ends up |
| --- | --- | --- |
| Move an app from the external drive back to the Mac | Move Back to Local | The real app returns to the Mac. |
| Move migrated data back to its original directory | Restore | The data returns to its original location on the Mac. |
| The app is on the drive but the launch entry is missing | Link Back to Local | The real app stays on the drive. |
| The data is on the drive but the local link is gone | Relink | The data stays on the drive; a local access entry is rebuilt. |
| A data volume is online but not attached to its original directory | Mount / Resume automatic mounting | The data stays on the drive; access through the original path and automatic mounting resume. |
| Temporarily detach one mounted data volume | Unmount | The data stays on the drive; a read-only empty directory remains locally and automatic mounting stays paused. |
| Move a volume-mounted directory back to its original location | Restore locally | The volume is unmounted first, then the data is copied back to its original location on the Mac. |
| Temporarily detach the volume of a volume-mounted directory | Unmount Volume | The data stays on the external drive; the original local path no longer attaches the volume. |
| The drive is away; remove a data symlink and recreate an empty directory | Link Details → Force Unlink | The local directory becomes empty; the external original is left untouched. |
| Remove only the local entry of an app | `…` (More Actions) on the right of the local row or the context menu → Delete Local Entry | The real app on the drive is kept. |
| The drive is online but the original app was uninstalled, and the leftover data volume is no longer needed | Needs Attention in Overview → Select to Delete → tick the confirmation in the red warning sheet → Delete Permanently | The data is destroyed permanently and no longer takes space on the drive. |
| The migration ledger was lost and an unregistered AppPorts volume appears on the disk | Needs Attention in Overview → Adopt & Remount (use Reveal Conflict first when the original path has local files) | The ledger is restored after the volume root marker is checked and the volume is reconnected to its original location; local new files are not overwritten. |
| An encrypted sparse disk image needs unlocking | Needs Attention in Overview → enter the passphrase | The data stays on the drive; after unlocking and saving to the keychain it mounts again automatically. |
| A sparse disk image failed its integrity check | Overview → Repair disk image (back up the image file first) | It stays offline during the repair and reconnects afterwards. |
| A sparse disk image is close to its capacity limit | Overview → Expand or Reclaim Space | The data stays on the drive and mounts again automatically when finished. |

```mermaid
flowchart TB
    A["What do you want to restore?"]
    B["Content needs to come back to the Mac"]
    C["External content still exists, the entry is missing"]
    D["Choose move back or restore"]
    E["Check the target, then reconnect the entry"]
    A --> B
    A --> C
    B --> D
    C --> E
```

## Move an app back to the Mac {#apps}

::: steps

::: step Select the external app and click Move Back to Local
Select the app under External Drive and click Move Back to Local.
:::

::: step Check the local target
If the external drive itself lacks some file attribute capabilities, AppPorts checks outside the app bundle and warns that the copy may be degraded; if a real app with the same name or another conflict exists, handle the prompt first and do not overwrite on your own.
:::

::: step Wait for the copy, verification, and cleanup
Moving back also clears the protection locks on the related updater caches.
:::

::: step Open the app and check
Open the app from Finder or the Dock and check the local copy it now uses.
:::

:::

::: tip Moving the app back does not move separately managed data back
If that data also has to be restored, continue with the data directories below.
:::

## Restore data to its original location {#data}

::: steps

::: step Find the managed item and click Restore
Find the managed item under App Data, Tool Directories, or Directory Migration and click Restore. Eligible old container symlinks can also move back to the Mac directly through the restore flow; the app is not re-signed automatically.
:::

::: step Confirm the prerequisites
Confirm the app has quit, the original external drive is online, and the Mac has enough space.
:::

::: step Wait for the copy and the switch
Wait for AppPorts to copy the data back to its original location and finish switching.
:::

::: step Open the app and check
Check the content and the save function, and confirm the final state.
:::

:::

After the restore finishes, AppPorts handles the external copy or dedicated volume that can be cleaned up safely. If it says content is still retained or cleanup is unfinished, keep it and follow the prompt; do not treat "the app opens" as proof that all cleanup is done.

::: details Learn more: volume-mounted directories
Volume-mounted directories use Restore locally on the row: AppPorts unmounts the volume first, then copies the data back to the original location; to detach it only temporarily, use Unmount Volume, and the data stays on the external drive. When the volume is online but not mounted, use Mount Volume, and when an encrypted volume is not unlocked, use Unlock volume. Remove Record is unavailable while a mount record remains. Before a restore, AppPorts also checks for processes still reading or writing that directory; if any are found, end the selected processes or cancel the operation as prompted. See [Prepare before migrating](/docs/datamigrae/operation#prepare).
:::

## Restore the entry only {#reconnect}

- When an app shows Not Linked or only an external copy exists, select it and use Link Back to Local.
- When data shows Awaiting Relink, check the external target and use Relink; an existing link that points to the expected managed location can also complete the management record after confirmation.
- A container volume marked Awaiting Mount uses Mount; if you clicked Unmount on an individual data volume earlier, automatic mounting stays paused until you explicitly click Mount or Resume automatic mounting.

::: warning These actions do not move data back to the internal drive
If new content has already been created at the original local location, confirm the purpose of both copies first; never force an entry back by overwriting.
:::

::: details Learn more: normalized management of existing symlinks
Before you use Normalize Management on an Existing Symlink, the target must be a directory that actually exists. The button is unavailable when the target is missing, is a regular file, or is itself a symlink. If the external drive is offline and you want the data back, reconnect the original drive and check the target first. macOS system shortcuts inside the WeChat container that point to `~/Library` are filtered out during scanning, and AppPorts also blocks restoring or unlinking those shortcuts.
:::

## Unlink an app and force-unlink data {#unlink}

In the local app list, find the linked app, click the `…` (More Actions) button on the right of the row or open the context menu, and choose Delete Local Entry; an orphaned link can also be removed with Delete Orphaned Link in the row actions or context menu. This removes the local entry managed by AppPorts while the real app on the external drive is kept. **It is not a restore of a data directory.** You can use Link Back to Local again afterwards.

::: figure The more menu on an app row: Delete Local Entry only removes the local entry; the real app on the drive is kept.
![App more menu](image:apps-menu)
:::

For a tool directory or an ordinary data directory, if the external drive is not with you and you do not need the old content back, only want the app to generate local files again, choose Force Unlink in Link Details. After you confirm, AppPorts removes the local symlink, clears the old link record, and creates an empty directory at the original path; the drive does not need to be connected and the external original is not deleted. Newly generated local data will not merge automatically with the old external data.

::: warning Before deleting AppPorts
Restore the container data it still manages first; otherwise the automatic mounting job may lose the program it needs. See [FAQ and troubleshooting](/docs/faq) for interruptions, offline drives, and conflicts.
:::

## Handle unfinished operations and retained copies {#recovery}

::: steps

::: step Open the task that needs attention
Needs Attention in Overview gathers old copies waiting for cleanup, orphan volumes, leftover data volumes, and sparse image problems in one place, with an action button for each; you can also open a task that needs attention in Task Center and click Resolve Issues.
:::

::: step Compare Current data with Retained old copy
The panel lists the two paths separately to help you tell which one is in use. Quit the related app, connect and unlock the original drive; if permissions are insufficient, use Check Permissions and then retry.

::: figure The Resolve Issues panel: compare the Current data and Retained old copy paths first, then decide whether to retry, open the old copy, or handle it later.
![Resolve issues](image:restore-recovery)
:::

:::

::: step Choose what to do
A single task shows only records that can be confirmed as its own. To inspect other tasks or old records that cannot be matched, click View all pending items. Retry All Pending Items in the global panel handles several items at once.
:::

:::

| Choice in the data recovery panel | What it does |
| --- | --- |
| Retry / Try Cleanup Again | Checks again and continues the operation; differing old files are not deleted by force. |
| Authorize Old-Copy Cleanup | Shown when the data has switched and the retained old copy belongs to the administrator (root); authorize the cleanup in the system password prompt, or cancel to keep the copy without repeated background prompts. |
| Decide Later | Pauses automatic handling and keeps the files; you can retry later. |
| Open Old Copy | Inspect the retained content when the data has switched and the location is verified. |
| Keep Copy and End Cleanup | Offered only after the data has switched; stops automatic cleanup and warnings. The old copy still takes space and can be opened or cleaned up individually later. |

::: details Learn more: old copies, orphan volumes, and app errors
A task can still show Needs Attention when the main migration has finished but the old copy has not been cleaned up. A background cleanup of the old attempt does not prove the original migration succeeded; check the actual directory state. Removing task history does not resolve these records. After you choose Keep Copy and End Cleanup, the old copy no longer appears repeatedly in warnings; it stays in the Retained Local Copies list at the bottom of Migrated Content in Overview, where you can still inspect it or retry cleanup individually.

If the migration ledger was deleted by an external cleanup tool by mistake, the main app and the background Disk maintenance agent try to adopt online orphan volumes automatically and restore the ledger and the mounts, based on the volume root marker, the real volume UUID, same-container relationships, non-overlapping paths, and empty mount points. If new local files appeared at the original path while it was offline, AppPorts does not overwrite them; it shows Reveal Conflict under Needs Attention in Overview, and you check again after cleaning up or moving the local files.

The app recovery panel also offers Retry, Ignore Errors and End Task, and Ignore Errors and Move Back. Prefer a normal retry. Ignore Errors and End Task only archives the original record as unfinished and keeps the files; **Ignore Errors and Move Back skips content verification**. After a successful copy it replaces the local entry, keeps the external original and any existing local copy, and archives the original record as unfinished. Use it only when you understand the confirmation and are willing to check the result yourself; it cannot be treated as a successful restore.

If the task that needs attention in Task Center is a ShipIt update record synced by the background Application update guardian, the details offer Roll Back Update: when a complete, validly signed pre-update version exists, it is restored to the original path on the external drive, the local entry is refreshed, and the download cache and temporary copies of that update are cleaned up directly without creating an extra archive directory. If a complete old version cannot be confirmed, the current files are kept and the reason is shown.
:::

## Leftover data volumes and orphan volumes {#leftover}

### Leftover data volumes {#leftover-volume}

When the external drive is online and not in the middle of reconnecting, a migrated data volume is recognized as a leftover data volume if the original `.app` or the explicitly linked desktop tool app it belongs to (such as Antigravity, Trae, MarsCode, CodeBuddy, or WorkBuddy; pure command-line cache directories such as `.npm` or `.gradle` are not included) is no longer on the Mac or the external drive, including when it has been moved to the Trash. Volumes with an unfinished switch, a pending cleanup transaction, or unmet automatic unmount conditions are not listed.

::: steps

::: step Click Select to Delete under Needs Attention in Overview
See the number of leftover data volumes and the space each one actually uses.
:::

::: step Check and select
In the Manage Leftover Data Volumes sheet, check the app, original mount path, and size of each volume, and tick the volumes you no longer need.
:::

::: step Confirm again and delete permanently
Check once more in the separate red warning sheet, tick "I understand the data will be permanently deleted and cannot be recovered", and click Delete Permanently. AppPorts destroys the matching APFS sub-volume or sparse disk image directly, and clears the migration ledger, the Finder alias, and the background mount agent.
:::

:::

::: danger Deletion cannot be undone
Deletion does not move the data back to the Mac first, and it cannot be recovered afterwards; as long as you might still need the data in it, do not delete. Also do not erase these volumes directly in Disk Utility.
:::

### Orphan volumes {#orphan-volume}

An orphan volume is an AppPorts data volume that is not registered in the migration ledger but is still online or stranded under `/Volumes/AppPorts-*`. This can happen when the migration ledger was deleted by an external cleanup tool, or after the drive is plugged in again and the volume has not been mounted back yet. The `.appports-mount-metadata.plist` marker at the volume root can be used to verify its identity.

- The main app and the background Disk maintenance agent try to adopt online orphan volumes automatically based on the volume root marker, the real volume UUID, same-container relationships, non-overlapping paths, and empty mount points, then restore the ledger and the mounts; if local files were created at the original path while it was offline, they are never overwritten, and Needs Attention in Overview shows Reveal Conflict instead.
- Under Needs Attention in Overview, click Adopt & Remount; if it says the original path already has local files, clean up or move those files first, then check again.
- **Do not delete or erase these volumes in Disk Utility**, or data that could still be adopted will be lost; to permanently delete a leftover data volume whose original app was uninstalled, use only the Select to Delete flow in Overview.
