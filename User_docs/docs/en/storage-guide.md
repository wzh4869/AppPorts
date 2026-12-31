# External Drives and Daily Use

The external drive becomes the real home of the apps and data you move. A stable connection and enough space matter more than the speed on the box; if you launch apps or read and write small files often, an external SSD is usually the better choice.

## Target storage formats and carriers {#apfs}

AppPorts routes automatically by the format of the target storage: an APFS external drive gets a native APFS volume; a non-APFS drive (exFAT, HFS+, NTFS) or an SMB / NFS / AFP / WebDAV network share is carried automatically by a 64 MiB [sparse disk image](#sparse-disk-image), with no reformatting and no extra policy switches.

| What you want to do | Storage requirement |
| --- | --- |
| Mount migration of container data | An APFS external drive gets a native APFS data volume; non-APFS drives and network shares are carried automatically by a sparse disk image, and the app keeps its original signature either way. |
| Volume Mount for an ordinary directory, tool directory, or custom folder | Chosen automatically by the target format: an APFS external drive gets a native APFS volume; non-APFS drives and network shares use a sparse disk image automatically. Volumes cannot be created on encrypted disks yet. |
| Symbolic Link or direct copy for an ordinary app, tool directory, or custom folder | Checked against the selected content, file system capabilities, and permissions; it cannot be judged by the container rules alone. See [what the target drive cannot store](/docs/storage-capabilities). |
| Put app bundles on a NAS (SMB share) or a non-APFS drive | Direct copies are limited by server permissions and file system capabilities; create an [APFS app library image](#app-library-image) to keep the app signature and file attributes intact. |

If you only move ordinary apps, you do not need to reformat the whole drive for container features: let the non-APFS drive or network share use a sparse disk image automatically, put the app bundles in an app library image, or leave the container data on the Mac. The reasons are in [Data migration methods](/docs/datamigrae/baseinfo).

::: details Learn more: ledger versions and performance
**Migration ledger version**: recording a sparse disk image migration upgrades the ledger to version 14, and starting in 2.7.2, saving large-directory baselines over 1 MiB (stored separately under `container-mounts.plist.baselines/`) upgrades it to version 15. Older AppPorts versions that do not support the upgraded version refuse to load that ledger in read-only mode to protect your data; do not force an overwrite while downgraded.

**Performance**: a sparse disk image adds a second layer of I/O and reclaims space in 64 MiB chunks at the smallest; for large projects or frequently used apps that are sensitive to read and write performance, a native APFS external drive is still the better choice.
:::

## Overview and multiple drives {#overview}

AppPorts opens on the Overview dashboard by default. It gathers the current drive status, the space breakdown, on-demand speed tests, pending items, and migrated content in one screen; under [Settings → General & Readiness → Startup](/docs/settings#startup) you can change the default startup page to App Migration, App Data, Tool Directories, or Directory Migration.

::: figure The Overview page: the external storage card, capacity segments, speed test, Needs Attention, and Migrated Content.
![Overview page](image:interface-overview)
:::

- **Drive status and the segmented capacity bar**: see at a glance whether the current drive is Online, Connected · Reconnecting data volumes, Offline, or Network share unreachable, and see the used space split into App Migration, Data Migration, and Other Data, with a total moved out.
- **On-demand speed test**: click Test Speed to run a sequential write test and a cache-bypassing sequential read test yourself; the result is saved per volume, and the drive is never tested silently in the background.
- **Needs Attention and Migrated Content**: Needs Attention gathers old copies waiting for cleanup, encrypted APFS data volumes waiting for unlock (allowing one passphrase entry to batch-unlock all matching online volumes and refresh Keychain access), sparse images that need a password to unlock or repair, sparse images that were not disconnected cleanly last time or are close to their capacity limit, orphan volumes that are unmounted or stranded under `/Volumes/AppPorts-*`, leftover data volumes whose app was uninstalled, a disabled automatic mount agent, and abnormal external app signatures, each with a direct action button. Previously kept old copies, preserved recovery items, code-signature backups, and unreferenced hidden `.appports-*` leftover folders are no longer raised repeatedly; they sit together under **Unused Old Copies · Not in use** at the bottom of Migrated Content, where you can expand **Details**, open them in Finder, or click **Move to Trash** after safety checks (restorable from Trash, refreshing immediately when switching back).
- **Drag into Overview to move out**: select a large `.app` or a local folder in your home folder in Finder and drag it into the Overview window; a dotted focus overlay appears. After you drop it, a `.app` goes through the full app migration safety checks; a folder opens a confirmation panel where you choose the target drive and the carrier (Volume Mount or Symbolic Link) on the spot, and it is registered under Directory Migration automatically. Symbolic links, single loose files, items that already have a running task, or a state where no external storage has been chosen do not start a migration.
- **Several drives side by side**: use + Add Drive in Overview or + Add External Storage in the sidebar to connect several drives or network shares, deduplicated by physical volume. With two or more connected, a side-by-side switcher appears at the top of Overview and in the sidebar, and Overview, App Migration, App Data, and Directory Migration all follow the active drive; if other drives still hold managed content, Overview shows how many more items are on other drives. Removing a drive from the list does not delete data on it; a drive that was connected temporarily but has nothing moved onto it is removed from the list automatically after it goes offline.
- **Choosing a drive automatically when several are online**: when two or more connected drives are online at the same time, starting a move from App Migration, App Data, Tool Directories, or a drag onto Overview opens Choose Target Drive or Choose Target Drive for Data Migration automatically and filters out encrypted disks that do not support volume mounting (they show "Cannot create volumes on encrypted disks"); the drive you pick becomes the active drive. With a single drive you see no extra prompt.

::: details Learn more: not supported yet, offline icons, and speed test details
**No direct drive-to-drive migration yet**: moving directly between external drives without going through the Mac is planned for a later version; before you switch drives, [restore to the Mac](/docs/restore#data) first and then move to the new drive.

**Offline app icons**: full app icons are cached locally when the drive is online and Overview has been opened; apps never cached before fall back to a generic app icon while offline.

**Speed test details**: local drives use a 256 MB sample and network shares use 64 MB; the temporary file is deleted right after the test, a failure, or a cancel, and the test requires at least twice the sample size in free space before it starts.
:::

## Automatic sparse disk images {#sparse-disk-image}

When the target is a non-APFS drive (exFAT / HFS+ / NTFS) or an SMB / NFS / AFP / WebDAV network share, AppPorts creates a 64 MiB-chunk APFS sparse bundle image (`.sparsebundle`) automatically to carry the container data volumes and volume-mounted directories; you do not need to reformat the drive or create an image yourself. An APFS external drive, or an app library image that is already open, still uses native APFS sub-volumes directly, and a new sparse disk image is never nested inside an existing app library image.

- **Shared pools and capacity**: data volumes go into a shared pool by default (each pool holds at most 15 data volumes / 64 GiB, and the next pool is created automatically when it is full); the virtual capacity of a new image adapts to the free space on the host drive (about 100 GiB to 2 TiB, falling back to 1 TiB when the capacity is unknown). When all data volumes inside an image are unmounted, idle automatic expansion and space reclamation are supported; you can also choose Reclaim Space, Expand, or Finder for a single sparse image in Overview.
- **Reclaiming space and expanding**: before it runs, AppPorts checks for processes using the image and asks them to quit normally, then temporarily unmounts the data volumes inside the image and mounts them again when finished; the smallest chunk reclaimed is 64 MiB. Do not run apps inside the image while space is being reclaimed or the image is being expanded.
- **Encryption on demand**: choose Migrate with encryption… in the app or data migration confirmation to create an independent AES-256 encrypted sparse disk image; the passphrase is stored in this Mac's keychain (or entered manually as prompted) and never written to migration records or logs.
- **Unexpected disconnection and repair**: after an unclean disconnection or an unexpected unplug, AppPorts runs a read-only integrity check first; if it fails, mounting is blocked and Overview offers a backup reminder and Repair disk image. Back up the image file on the external drive before you try to repair it.
- **Network shares**: an SMB share reconnects automatically after the network comes back; after Safe Disconnect, automatic mounting stays paused until you reconnect the share in a new Finder session.
- **Compatibility with older app library images**: the 8 MiB-chunk app library images you created by hand earlier remain 100% compatible and reuse their original paths and network reconnection logic; new sparse disk images and app library images both use 64 MiB chunks.

## Using an APFS app library image {#app-library-image}

In the menu to the right of Destination Storage in the sidebar (`…`), you can use an APFS sparse bundle image (`.sparsebundle`) as the external app library. It takes space only for what is actually written, which suits a mounted SMB share or an exFAT drive, and it keeps the signature and file attributes of app bundles placed directly on that kind of storage. You no longer need to create an image by hand to migrate app data: non-APFS drives and network shares use a [sparse disk image](#sparse-disk-image) automatically; older 8 MiB-chunk app library images remain compatible, new images use 64 MiB chunks, and a sparse disk image is never nested inside an existing app library image.

::: steps

::: step Confirm where AppPorts and the host storage are
Make sure AppPorts is in the Applications folder and the share or external drive that will hold the image is mounted in Finder.
:::

::: step Create or open an image
In the Destination Storage menu, under Disk Image (Only for NAS / Non-APFS Drives), choose Create APFS Image (fill in the location, disk name, and maximum size, then click Create and Use), or choose Open Existing Image….

::: figure The Destination Storage menu: Create APFS Image and Open Existing Image… sit in the Disk Image group.
![Destination Storage menu](image:storage-image-menu)
:::

:::

::: step Wait for verification
AppPorts checks the identity of the host storage (the SMB share address or the underlying volume UUID) against the APFS volume UUID inside the image; it never overwrites existing files and never guesses the target from a volume name.
:::

:::

```mermaid
flowchart TB
    A["NAS share or non-APFS external drive"]
    B["The .sparsebundle image stored on it"]
    C["Open the image and mount the APFS app library"]
    A --> B
    B --> C
```

After you turn on Disk maintenance agent under Settings → Background agents, every login, volume change, and once-a-minute background check tries to restore the currently selected app library image and reconnects managed data volumes and sparse disk images at the same time; apps with a refreshed local entry (version 8) also reconnect the image they need and the related data volumes inside it without a window before they launch on a double-click. If you upgraded from an earlier version, open AppPorts once while the image is online so the scan refreshes the local entries.

When you no longer need the image mounted, choose Unmount Image from the Destination Storage menu. **Unmounting an image on purpose keeps automatic mounting paused**: restarting AppPorts, unplugging and replugging the drive, or reconnecting the NAS does not clear it; only choosing Mount Image Again (or opening that image again) resumes it.

::: details Learn more: the limits of images
- **Only for non-APFS storage**: disk images are only for a NAS (SMB share) or a non-APFS external disk such as exFAT or NTFS. If the drive itself is already APFS, simply choose a folder; no image is needed.
- **An APFS drive can be set as the target storage directly**: if you select a drive that is already APFS in the Create APFS Image sheet, the sheet says the selected location is already an APFS drive and can be used as the target storage directly, with no extra disk image (the whole drive's space is available and no extra mounting step is needed), and offers Use Folder as Target Storage; the Read the full guide link in the sheet is this page.
- **An image is not an independent backup**: image corruption, NAS failure, or a network outage still needs an independent backup; only one Mac writes to the same image at a time.
- **After creation it becomes the current target storage**: apps and app data migrated afterwards are stored in that image by default, and the total is limited by the maximum size.
- **Only the currently selected image is restored automatically**: historical images must be mounted again by hand; quitting AppPorts does not unmount an image, because apps moved out may still be running.
- **Credentials, underlying mounts, and volume names**: if SMB credentials were not saved in the system, reconnect in Finder first, and an encrypted volume still has to be unlocked; the image mount path depends on the volume name, so renaming it in Finder makes verification fail, and renaming it back restores it.
- **Signing originals still need a physical drive**: `AppPorts Backups` does not use disk images, and re-signing an app by hand still needs a suitable physical drive connected.
:::

## Preparing APFS storage {#prepare-apfs}

If the goal is to use native APFS volumes (for example, large apps with frequent read and write), prepare APFS storage with these steps; non-APFS drives and network shares need no reformatting for container data, because they use a sparse disk image automatically.

::: steps

::: step Back up and check the format
Back up what is already on the drive, then check the format of the device and its volumes in Disk Utility.
:::

::: step Choose existing APFS storage
If a suitable APFS storage already exists, go back to AppPorts, select that location, and check again.
:::

::: step Erase only if the format really has to change
Confirm the backup works first, then follow the Disk Utility instructions.
:::

:::

::: danger Erasing a disk deletes the data on the selected target
It is not an ordinary settings switch.
:::

AppPorts creates a dedicated data volume for each mount migration; you usually do not need to pre-create a volume or fix a size for each data directory yourself.

## Encrypted external drives {#encrypted-drives}

AppPorts can create an independent encrypted data volume on an encrypted APFS target. After the migration checks, enter and confirm the password under Set Data Volume Password, then continue; it does not inherit the drive's existing password and does not change the drive's password or files. The several new volumes of a split WeChat migration share the password set that time.

::: figure A new encrypted data volume asks you to enter and confirm its own password; the checkbox controls whether the password is saved in this Mac's keychain.
![Set a data volume password](image:storage-encrypted)
:::

"Save to this Mac's keychain and unlock automatically when the drive is connected" is checked by default and can be turned off. Saving is only for this Mac and does not sync the password; when it is not saved or the keychain is unavailable, you need to unlock manually and the background does not keep asking for the password. The password is never written to migration records or logs; an unsaved password is held in memory and may need to be entered again after the process quits. Keep the password safe: encrypted data cannot be recovered if the password is lost.

On a non-APFS drive or network share, choose Migrate with encryption… in the migration confirmation to create an independent AES-256 encrypted sparse disk image; that passphrase can also be saved in this Mac's keychain, and after you switch Macs or delete the keychain item you need to enter it in Overview as prompted to unlock.

::: warning Unencrypted targets
An ordinary unencrypted APFS target can be migrated to as well, but whoever finds a lost drive may be able to read the data; a password on another volume of the same drive does not mean the new volume is encrypted too. Read the prompt before migrating and confirm how the new volume is protected, and do not remove existing encryption just to pass a check.
:::

## Does the drive remember who owns a file? {#owners}

Some macOS storage does not keep file ownership: exFAT and FAT32 have no such field, and on HFS+ mounted with ownership ignored, new files are recorded under a placeholder user. Ordinary reading and writing are not affected, but a few apps that check ownership with administrator rights (for example clash-verge with its privileged background service) refuse to work and suggest a `chown` fix, a command the kernel silently drops on that kind of volume, so it looks successful but does nothing.

::: details Learn more: which situations are affected
With volume mounts or container data mounts, non-APFS drives and network shares are carried by a sparse disk image whose inside is APFS and still records real ownership; the limitation below mainly appears when files are copied or symlinked directly onto a non-APFS drive (for example, putting an app bundle directly on an exFAT drive). APFS keeps real ownership even when mounted with ownership ignored, so it is outside this notice. When you migrate an ordinary data directory or a custom folder, AppPorts explains the drive's situation in the confirmation and does not block you from continuing. Keep that kind of app data on the Mac, or use an APFS drive; for HFS+, turn off "Ignore ownership on this volume" in Finder's Get Info and migrate again. exFAT has no such switch.
:::

## Connecting and disconnecting every day {#daily}

::: steps

::: step Connect the drive before use
Open AppPorts (it starts in [Overview](#overview)) and confirm the data shows Mounted or that the link is normal.
:::

::: step Quit apps before disconnecting
Save your work and quit the apps using data on the drive; prefer [Safe Eject](#eject) in Overview, and use Safe Disconnect for network shares.
:::

::: step Let the background agent reconnect automatically
After you plug in the drive, a Mac with Disk maintenance agent on reconnects data volumes, sparse disk images, and the app library image automatically once the drive is online, unlocked, and authorized by the system, and reports progress through Volume Reconnect System Notifications; it cannot guarantee this happens before every app that launches at login.
:::

::: step Open AppPorts once after moving or updating it
Let the background agents check where the program is.
:::

:::

::: warning Migration is not a backup
Check whether your backup tool covers the external drive, especially important chat history, projects, and personal files.
:::

## Space, switching drives, and going offline {#space}

Leave extra space for updates, copies, and restores, and do not fill the drive to the current folder size. APFS volumes and sparse disk images take space only for what is actually written, the available capacity after a delete or restore may update a little later and may involve space reclamation, and the sidebar only shows the real capacity used on the Mac's disk and the target storage instead of estimating saved space from the logical size of external files.

::: details Learn more: sparse image capacity and switching drives
The default shared pool of a sparse disk image holds at most 15 items / 64 GiB each, and the next pool is created automatically when it is full; when an image approaches its capacity limit (85% used), Needs Attention in Overview suggests expanding, so keep enough headroom on the host drive. Reclaiming space and expanding temporarily unmount the data volumes inside the image and mount them again when finished.

You can register several drives with + Add Drive in Overview or + Add External Storage in the sidebar, deduplicated by physical volume; with two or more connected, use the side-by-side switcher at the top of Overview or in the sidebar to switch the active drive, and the four migration pages follow along. Removing a drive from the list does not delete data on it. Before switching drives, [restore to the Mac](/docs/restore#data) first, then choose the new target and migrate again; moving directly between external drives without going through the Mac is not supported yet. Dragging managed data around or changing volume names or directory structures by hand can break existing entries. If the drive cannot be found or the data has not been reconnected, start with [troubleshooting](/docs/faq#offline).
:::

## Signed originals on the drive {#signature-backups}

After you re-sign an official app by hand, a visible `AppPorts Backups` folder may appear on the drive. AppPorts picks a suitable drive automatically to keep the complete official original, and the `README.txt` inside explains its purpose and the effect of deleting it; the same applies when the app is still on the internal drive. To restore, reconnect the drive that holds the original and keep the folder where it is.

The original contains no personal data and is not a separate disaster recovery copy either. Re-signing an app on the internal drive still needs temporary space, and the internal original is cleaned up only after the cross-volume copy has been verified. For how to choose the drive and how to inspect or clean up the copies, see [signed originals](/docs/settings#signature-backups).

Experiment background: [the effect of unplugging a drive unexpectedly](/docs/blog/why-mount-and-apfs#unplug-experiment) · [restart and automatic reconnection](/docs/blog/why-mount-and-apfs#startup-method)

## Eject the whole external drive from AppPorts {#eject}

::: steps

::: step Save your work and quit the programs using the drive
Wait for file operations in progress to finish. The In Use state in Overview shows the desktop apps, system extensions (`.appex`), and background command-line processes that are accessing the drive.
:::

::: step Click Safe Eject
Click Safe Eject on the external storage card in Overview. If something is using the drive, AppPorts lists the processes and asks them to quit normally (it never force-kills, so no unsaved work is lost); after you confirm, it unmounts the volumes, pauses automatic mounting for that drive, and then hands the drive to Finder to eject. A request having been sent does not mean the drive has been ejected; confirm the system result before you unplug.
:::

::: step Use Safe Disconnect for network shares
After disconnecting, automatic mounting stays paused; if it says "Share is still connected; automatic mounting is paused", click Retry Disconnect or Resume automatic mounting; mounting resumes automatically after you reconnect the share in a new Finder session.
:::

:::

::: figure The external storage card in Overview: Safe Eject asks the processes using the drive to quit first, then hands the drive to Finder to eject.
![Safe Eject](image:storage-eject)
:::

::: details Learn more: when ejecting fails
Without elevated privileges, `root` system processes cannot be listed; if the drive is still in use briefly by a system service (such as Spotlight indexing), follow Finder's eject prompt and do not unplug by force.

The pop-up menu in the Destination Storage area of the sidebar still offers Eject External Disk: that action targets **the whole physical disk and all of its volumes**, including the dedicated volumes attached to local data directories, not just the currently selected app library. AppPorts first waits briefly for the background maintenance lock (up to 5 seconds) and pauses automatic mounting for that drive, and while unmounting it also pauses the interface scans, directory monitoring, and the sidebar's 5-second capacity polling for that drive so the system does not say "AppPorts is using it", then asks Finder to eject. If volumes are still mounted or the system refuses, quit the programs using them and use Retry Eject; do not unplug by force. If a permission error appears, check the Finder automation permission and keep the prompt.

After you eject a physical drive on purpose, automatic mounting stays paused even if you cancel the Finder eject or all volumes have been unmounted, and the automatic refresh and monitoring of that drive stay silent (manual refresh still works). **Unplug and reinsert the device**; it resumes only after the same drive is recognized on a new connection. Refreshing the list, reopening AppPorts, or waiting for a timeout does not replace reinserting, and there is no "cancel eject and resume mounting" button. Note that this differs from Unmount Image or the Unmount of a single data volume in a data directory: those two are not resumed by reinserting the drive either, and need Mount Image Again or Mount / Resume automatic mounting by hand.
:::
