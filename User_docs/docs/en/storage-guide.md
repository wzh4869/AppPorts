# External drives and daily use

The external drive becomes the real storage location for moved apps or data. Stable connectivity and enough space matter more than advertised speed. An external SSD is usually better for frequent app launches and small-file access.

## Target storage formats and backing engine {#apfs}

AppPorts routes automatically by the target's underlying storage format: APFS external drives create native APFS volumes directly; non-APFS external drives (exFAT, HFS+, NTFS) and SMB / NFS / AFP / WebDAV network shares are automatically carried by a 64 MiB [sparse disk image](/docs/storage-guide#sparse-disk-image), with no reformatting or extra policy switch required.

| Task | Storage requirements |
| --- | --- |
| Mount migration of container data | APFS external drives create native APFS data volumes; non-APFS drives and network shares are automatically carried by a sparse disk image, also preserving the original app signature. |
| Volume Mount chosen for an ordinary directory, tool directory or custom folder | Automatically selected by target format: APFS external drives create native APFS volumes; non-APFS drives and network shares automatically use a sparse disk image. Volumes cannot be created on encrypted disks yet. |
| Symbolic link or direct copy chosen for an ordinary app, tool directory or custom folder | Checked against the selected content, filesystem capabilities and permissions; do not judge them all from container requirements. See [what the destination cannot store about an app](/docs/storage-capabilities). |
| Storing app bundles on a NAS (SMB share) or non-APFS drive | Direct copying is limited by server permissions and filesystem capabilities; you can create an [APFS app library image](/docs/storage-guide#app-library-image) to preserve full signatures and file attributes. |

If you are only moving ordinary apps, you do not need to reformat a whole disk for container features: let a non-APFS drive or network share automatically use a sparse disk image, put app bundles inside an app library image, or keep container data local. For the reasons, see [data migration methods](/docs/datamigrae/baseinfo).

**Migration ledger version note:** Users who rely only on physical APFS drives keep their existing ledger version unchanged; once a sparse disk image migration is recorded, the migration ledger upgrades to version 14. Older AppPorts versions that do not support version 14 refuse to load that ledger read-only to prevent accidental modification; do not force-overwrite the configuration while downgraded.

**Performance note:** A sparse disk image involves double-layer I/O overhead, and its minimum space reclamation granularity is 64 MiB; for large projects or frequently used apps sensitive to read/write performance, prefer a native APFS external drive.

## Overview and multiple external drives {#overview}

AppPorts launches into the **Overview** dashboard by default, bringing the current external drive status, space distribution, on-demand speed test, items that need attention and migrated content together on one screen; you can change the default launch page back to **App Migration**, **App Data**, **Tool Directories** or **Directory Migration** under **Settings → General & Readiness → [Startup](/docs/settings#startup)**.

**Drive status and segmented capacity bar:** see at a glance whether the current drive is **Online**, **Connected · Reconnecting data volumes**, **Offline** or **Network share unreachable**, and see used space on the drive split into **App Migration**, **Data Migration** and **Other Data** segments with a **Moved out %@** total.

**On-demand read/write speed test:** manually start a sequential write and cache-bypassing sequential read test (256 MB on local drives, 64 MB on network shares; temporary files are deleted immediately after the test, failure or cancellation, and at least twice the sample size must be free before testing). Results persist per volume and never run silently in the background.

**Needs Attention and Migrated Content:** **Needs Attention** collects old copies awaiting cleanup, sparse images that need a passphrase to unlock or repair, sparse images disconnected unexpectedly last time or nearing their capacity limit, unmounted or stranded orphan volumes at `/Volumes/AppPorts-*`, leftover data volumes whose original app was uninstalled, a disabled automatic mount agent and abnormal external app signatures, with direct action buttons. Locally retained old copies you previously chose to keep no longer raise repeated reminders; they are quietly listed under **Retained Local Copies** at the bottom of **Migrated Content**, where you can inspect or clean them up again at any time.

**Drop into Overview to migrate out:** select a large `.app` or a local folder inside your home directory in Finder and drag it into the **Overview** window; a dashed focus overlay appears. After dropping, `.app` bundles go through the full app-migration safety checks, while folders show a confirmation panel where you choose the target drive and carrier (Volume Mount or Symbolic Link) on the spot and register them under **Directory Migration** automatically. Symbolic links, single loose files, an already running task or no external storage selected yet will not start a migration.

**Side-by-side switching between multiple external drives:** use **Add Drive** in Overview or **Add External Storage** in the sidebar to connect multiple external drives or network shares, deduplicated by physical volume. With two or more connected, a side-by-side switcher bar appears at the top of Overview and in the sidebar, and the Overview, App Migration, App Data and Directory Migration pages all follow the active drive; if other drives still hold managed content, Overview shows **%d more items on other drives**. Removing a record from the list does not delete data on the drive; a temporarily connected drive with nothing migrated out yet is removed from the list automatically after going offline.

**Automatic target selection with multiple drives online:** when two or more connected external drives are online at the same time, starting a migration from App Migration, App Data, Tool Directories or drag-and-drop into Overview automatically shows **Choose Target Drive** or **Choose Target Drive for Data Migration** and filters encrypted disks that do not support volume mounting (showing **Cannot create volumes on encrypted disks**); the selected drive becomes the active drive. Single-drive users see no extra dialogs.

**No direct drive-to-drive migration yet:** direct external-to-external migration without going through the Mac is planned for a later version; before changing drives, [restore to local](/docs/restore#data) first and then migrate to the new drive.

**Offline app icons:** complete app icons are cached locally when an external drive is online and Overview has been opened; apps that were never cached fall back to a generic app icon when offline.

## Automatic sparse disk image {#sparse-disk-image}

When the target is a non-APFS external drive (exFAT / HFS+ / NTFS) or an SMB / NFS / AFP / WebDAV network share, AppPorts automatically creates a 64 MiB-chunk APFS sparse bundle disk image (`.sparsebundle`) to carry container data volumes and volume-mounted directories, with no need to reformat the drive or create an image manually; APFS external drives and an already opened app library image still use native APFS subvolumes directly, and a new sparse disk image is never nested inside an existing app library image.

- **Shared pools and capacity:** data volumes join a shared pool by default (at most 15 data volumes / 64 GiB per pool, rolling over to the next pool when full); a new image's virtual capacity adapts to free space on the host drive (about 100 GiB to 2 TiB, falling back to 1 TiB when capacity is unknown). When all data volumes inside the image are unmounted, automatic idle expansion and hole reclamation are supported; you can also manually choose **Reclaim Space**, **Expand** or **Finder** for an individual sparse image in Overview.
- **Reclaim Space and Expand:** before starting, AppPorts checks processes using the image and requests a normal quit, then temporarily unmounts data volumes inside the image and remounts them automatically afterwards; the minimum reclaim granularity is 64 MiB. Do not run apps stored inside the image during reclamation or expansion.
- **On-demand encryption:** choose **Migrate with encryption…** in the app migration or data migration confirmation dialog to create an independent AES-256 encrypted sparse disk image; the passphrase is saved in this Mac’s Keychain (or entered manually as prompted) and is never written to migration records or logs.
- **Unexpected disconnect and repair:** after an unclean disconnect or unexpected unplug, AppPorts performs a read-only integrity check first; if the check fails, mounting is blocked and Overview offers a backup reminder and **Repair disk image**. Back up the image file on the external drive before attempting repair.
- **Network shares:** after an SMB share comes back online it reconnects automatically; after **Safe Disconnect**, automatic mounting stays paused until the share is reconnected in a new Finder session.
- **Legacy app library image compatibility:** previously manually created 8 MiB app library images remain 100% compatible and reuse their existing paths and network reconnection logic; new sparse disk images and app library images all use 64 MiB chunks.

## Use an APFS app library image {#app-library-image}

From the `…` menu beside Destination Storage in the sidebar, you can use an APFS sparse bundle disk image (`.sparsebundle`) as your external app library. It grows according to actual written data and works on mounted SMB shares or external drives such as exFAT to fully preserve signatures and file attributes for app bundles placed directly on such storage. Migrating app data no longer requires manually creating an image—non-APFS drives and network shares automatically use a [sparse disk image](/docs/storage-guide#sparse-disk-image); legacy 8 MiB-chunk app library images remain compatible, new images all use 64 MiB chunks, and a sparse disk image is never nested inside an existing app library image:

1. Make sure AppPorts is in Applications and the backing share or drive is mounted in Finder.
2. In the Destination Storage menu, under the “Disk Image (Only for NAS / Non-APFS Drives)” group, choose Create APFS Image (set location, disk name and maximum capacity, then choose Create and Use), or choose Open Existing Image….
3. AppPorts verifies both the backing storage identity (SMB share URL or underlying volume UUID) and the APFS volume UUID inside the image; it never overwrites existing files or guesses targets by volume name.

```mermaid
flowchart TB
    A["NAS share or non-APFS drive"]
    B["The .sparsebundle stored there"]
    C["Open the image to mount the APFS app library"]
    A --> B
    B --> C
```

When Disk maintenance agent is enabled under Settings → Background agents, login, volume events and a one-minute background check attempt to reattach the currently selected app library image, and also reconnect managed data volumes and sparse disk images. Migrated apps whose local entries have been refreshed to format 8 also run a silent windowless preparation step before launch to reattach the required image and any associated data volumes inside it. After upgrading from an earlier build, open AppPorts once while the image is online so a scan can refresh existing local entries.

When you no longer need the image mounted, choose Unmount Image from the eject menu under Destination Storage. **Unmounting an image persistently pauses automatic remounting**: restarting AppPorts, reconnecting the drive or reconnecting to the NAS will not clear the pause until you explicitly choose Mount Image Again (or reopen the image).

Keep these boundaries in mind:

- **Only for non-APFS storage:** a disk image applies only to a NAS (SMB share) or a non-APFS external drive such as exFAT or NTFS. If the external drive itself is already APFS, simply select a folder; no image is needed.
- **An APFS external drive can be used as target storage directly:** when you select an external drive that is already APFS in the Create APFS Image dialog, the dialog reports “The selected location is already on an APFS external drive. You can use this folder directly as target storage without creating a disk image (full drive space, no extra mount step).” and offers a “Use Folder as Target Storage” button; the “Read the full guide” link in that dialog leads to this page.
- **An image is not a backup:** image corruption, NAS failures and network interruptions still require independent backups. Write to one image from only one Mac at a time.
- **Creating an image makes it the current target storage:** apps and app data migrated afterwards are stored in that image by default, and total usage is limited by its maximum capacity.
- **Automatic recovery covers only the currently selected image:** historical images must be remounted manually, and quitting AppPorts does not unmount the image because migrated apps may still be running.
- **Credentials, underlying mounts and volume names:** reconnect in Finder if macOS has no saved SMB credentials, and unlock encrypted volumes as usual. The image mount path depends on its volume name; renaming the volume in Finder causes identity verification to fail until renamed back.
- **Signature originals still require a physical drive:** `AppPorts Backups` excludes disk images, so manual re-signing still requires a suitable local physical external drive.

## Prepare APFS storage {#prepare-apfs}

If the goal is to use native APFS volumes (for example, large, frequently used apps), follow the steps below to prepare APFS storage; non-APFS external drives and network shares do not need to be reformatted for container data, because they automatically use a sparse disk image.

1. Back up existing disk contents and inspect device and volume formats in Disk Utility.
2. If suitable APFS storage already exists, select it in AppPorts and check again.
3. If a format change is necessary, confirm the backup is usable and follow Disk Utility's instructions. **Erasing deletes data on the selected object**; it is not an ordinary settings toggle.

AppPorts creates dedicated data volumes for mount migration. You normally do not need to create one per directory or assign a fixed size yourself.

## Encrypted external drives {#encrypted-drives}

AppPorts can create an independently encrypted data volume on an encrypted APFS destination. After preflight, enter and confirm a new data-volume password before continuing. The volume does not inherit the existing drive password, and existing passwords and files are unchanged. Multiple new volumes in a split WeChat migration share this setup.

[![A new encrypted data volume requires its own password and confirmation. The checkbox controls whether the password is saved in this Mac’s Keychain.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-password-en-4e1a77099d44e674.png?sign=8QcDykY93c82funFhs0IECh9ErKBKFzmJKiGJNEF8d4%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-password-en-4e1a77099d44e674.png?sign=8QcDykY93c82funFhs0IECh9ErKBKFzmJKiGJNEF8d4%3D%3A0)

*A new encrypted data volume requires its own password and confirmation. The checkbox controls whether the password is saved in this Mac’s Keychain.*

The option to save the password in this Mac's Keychain for automatic unlocking is selected by default and can be cleared. Saved passwords remain on this Mac and do not sync. Without a saved password, or when Keychain is unavailable, unlock manually; the background agent does not repeatedly show password dialogs. Passwords are not written to migration records or logs. Unsaved passwords are held temporarily in the process, and may need entering again after quitting. Keep the password safe: forgotten passwords cannot recover encrypted data.

On a non-APFS external drive or network share, choose Migrate with encryption… in the migration confirmation dialog to create an independent AES-256 encrypted sparse disk image; its passphrase can likewise be saved in this Mac’s Keychain, and after switching Macs or deleting the Keychain entry you need to enter the passphrase in Overview as prompted to unlock it.

Ordinary unencrypted APFS destinations also work, but someone finding the disk may be able to read the data. Another encrypted volume on the same disk does not encrypt the new volume. Read preflight prompts and confirm the new volume's protection; do not remove existing encryption just to pass a check.

## Does the external drive remember file owners? {#owners}

Some macOS storage does not record file ownership: exFAT and FAT32 have no such field, and HFS+ mounted with ownership ignored writes new files as a placeholder user. Ordinary reads and writes are unaffected, but a few apps that check ownership as an administrator — clash-verge with its privileged service, for example — refuse to work and suggest a `chown` fix. On such volumes the kernel silently drops that command, so it looks successful while changing nothing.

With Volume Mount or mount migration of container data, non-APFS external drives and network shares are carried by a sparse disk image whose internal filesystem is APFS, so real ownership is still preserved; the limitation below mainly appears when files are copied directly or symlinked to a non-APFS drive (for example, placing an app bundle directly on an exFAT drive). APFS keeps the real owner even when mounted with ownership ignored, so it is out of scope here. When migrating an ordinary data directory or a custom folder, AppPorts explains the target's situation in the confirmation dialog without blocking the operation. Prefer keeping such app data local, or use an APFS disk; for HFS+ you can untick “Ignore ownership on this volume” in Finder's Show Info and migrate again. exFAT has no such switch.

## Everyday connection and disconnection {#daily}

- Connect the drive before use, open AppPorts (which launches into [Overview](/docs/storage-guide#overview) by default) and confirm the data state is Mounted or the link works.
- Save work and quit apps using external data before disconnecting; prefer [Safe Eject](/docs/storage-guide#eject) in Overview, and use Safe Disconnect for network shares.
- After connecting a drive, with Disk maintenance agent enabled the system automatically reconnects data volumes, sparse disk images and app library images after the disk comes online, unlocks and system authorization completes, and reports progress through Volume Reconnect System Notifications; it cannot guarantee completion before every login app starts.
- Open AppPorts once after moving or updating it so background agents can verify its program location.

Migration is not a backup. Check whether your backup tool covers external storage, especially important messages, projects and personal files.

## Space, drive changes and offline storage {#space}

Leave room for updates, copies and recovery rather than filling the disk to the current folder size. APFS volumes and sparse disk images occupy space according to actual written data; available space may take time to update after deletion or restoration and may involve hole reclamation; the sidebar shows only actual capacity usage for Mac Storage and Destination Storage rather than estimating internal space saved from external logical sizes.

The default shared pool for a sparse disk image holds at most 15 items / 64 GiB per pool, creating the next pool automatically when full; when the image approaches its capacity limit (usage reaches 85%), Overview → Needs Attention suggests Expand, and keeping enough free space on the host drive is recommended. Reclaiming space or expanding temporarily unmounts data volumes inside the image and remounts them automatically afterwards.

You can register multiple external drives using **Add Drive** in Overview or **Add External Storage** in the sidebar, deduplicated by physical volume; with two or more connected, use the switcher bar at the top of Overview or in the sidebar to switch the active drive, and the four migration pages follow it. Removing a record from the list does not delete data on the drive. Before changing drives, [restore to local](/docs/restore#data) and then select the new destination to migrate again; direct external-to-external migration without going through the Mac is not supported yet. Dragging managed data directly or changing volume names or directory structure can break existing entries. If a drive cannot be found or data is not reconnected, start with [troubleshooting](/docs/faq#offline).

## Signature originals on external storage {#signature-backups}

After manually re-signing an official app, a visible `AppPorts Backups` folder may appear externally. AppPorts automatically selects a suitable drive for complete official originals. Its `README.txt` explains the purpose and consequences of deletion. This also applies when the installed app remains internal. Connect the drive that holds the original for recovery and keep the folder in place.

Originals do not contain personal data and are not a separate disaster-recovery backup. Re-signing an internal app still needs temporary space; internal originals are removed only after a cross-volume save is verified. See [signature originals](/docs/settings#signature-backups) for selection, inspection and cleanup.

Evidence: [unexpected disconnection](/docs/blog/why-mount-and-apfs#unplug-experiment) and [restart and automatic reconnection](/docs/blog/why-mount-and-apfs#startup-method).

## Eject the entire external disk from AppPorts {#eject}

1. Save your work, quit programs using apps or data on the drive, and wait for active file operations to finish. The **In Use** status in Overview shows desktop apps, system extensions (`.appex`) and background command-line processes accessing the external drive.
2. Click **Safe Eject** on the external storage card in Overview. If something is using the drive, AppPorts lists the processes and requests a normal quit (it never force-kills or loses unsaved work); after confirmation it unmounts volumes, pauses automatic mounting for that drive and hands ejection to Finder. Sending the request does not mean ejection has completed; confirm the system result before unplugging.
3. Use **Safe Disconnect** for network shares (SMB and others): automatic mounting stays paused after disconnecting; if **Share is still connected; automatic mounting is paused** appears, click **Retry Disconnect** or **Resume automatic mounting**; reconnecting the share in a new Finder session resumes automatic mounting.
4. Without elevated privileges, `root` system processes cannot be enumerated; if a system-level service (such as Spotlight indexing) still holds the drive briefly, follow Finder's eject prompt and do not pull the cable.
5. The eject menu under Destination Storage in the sidebar still offers **Eject External Disk**: this targets **the entire physical disk and all its volumes**, including dedicated volumes mounted at local data paths, rather than only the selected app library. AppPorts first waits briefly (up to 5 seconds) for transient background maintenance locks and pauses automatic mounting for that disk, and proactively pauses UI scanning, folder monitoring and 5-second sidebar capacity polling for that volume during unmount so macOS does not report AppPorts as holding the disk busy before asking Finder to eject it. If volumes remain mounted or the system refuses, quit programs using them and choose Retry Eject; do not pull the cable to force ejection. For permission errors, check Finder automation permission and keep the message.

After an explicit physical-disk eject request, automatic mounting stays paused even if Finder's ejection is cancelled or all volumes have unmounted, and automatic refreshing and monitoring for that target stay quiet (manual refresh still works). **Unplug and reconnect the device**; mounting and monitoring resume only after a new connection of the same disk is recognized. Refreshing the list, reopening AppPorts or waiting for a timeout does not replace reconnection, and there is no “cancel eject and resume mounting” button. Note that this differs from Unmount Image or clicking Unmount on an individual data volume: those pauses are not cleared by reconnecting a drive and require explicitly choosing Mount Image Again or Mount / Resume automatic mounting.
