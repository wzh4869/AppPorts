# Settings and permissions

Click the settings gear at the bottom of the sidebar (or press `Command + ,`) to open Settings in the main window. Settings has three tabs at the top: **General & Readiness** (Readiness, Startup, App Icon, Background agents, Task Center, Exclude External Apps from Search), **Migration & Storage** (App Store external installation, External Storage Folders, Classic data migration mode), and **Logs & About** (app info & updates, Log Settings); switching tabs keeps the scroll position and unsaved drafts.

When permissions are not ready, the settings gear, the **General & Readiness** tab, and the Check button under Readiness show a red (denied) or orange (unable to confirm) dot. Before migrating, open Readiness and follow the prompts for the permissions and external storage checks; the items shown can differ between macOS versions.

::: figure The General & Readiness tab: Readiness, Startup, App Icon, Background agents, and Task Center.
![General & Readiness](image:settings-general)
:::

## Readiness and system permissions {#permissions}

Readiness sits at the top of the **General & Readiness** tab. Click Check beside its heading to refresh the system permissions, external storage, and App Store external-installation status. Ready items appear as compact status rows (hover for details) without extra buttons; items that need attention keep their explanation and an Open System Settings button.

::: steps

::: step Click Check to refresh the status
Click Check to the right of the Readiness heading to see which items need attention.
:::

::: step Open System Settings for each item
Items that need attention keep an Open System Settings button; handle them with the table below.
:::

::: step Reopen AppPorts and check again
After granting access, reopen AppPorts as prompted and return to Readiness to confirm the status.
:::

:::

| Item | Purpose | What to do |
| --- | --- | --- |
| Full Disk Access | Lets AppPorts read and manage protected data locations (needed when migrating app data and sandboxed containers; you can enable it later when moving only app bundles). | Click Open System Settings, then reopen AppPorts as prompted. On macOS 27.2 and earlier, if the icon is missing, drag the guide icon from the floating window into the System Settings list; on macOS 27.3 and later, follow the 1:1 step-by-step guide: click **Bypass System Protection** (not the blue Choose Folders button) in the bottom-left of the Full Disk Access prompt and confirm each step, then click the red **Turn On Full Disk Access** in the bottom-left, complete the system verification, and reopen AppPorts. |
| App Management | When macOS requires it, allows modifying or managing other app bundles; enabling this alone is enough to start when moving only app bundles. | The system preflight reports Ready, Permission needed, or Unable to confirm; when not ready, Open System Settings opens the App Management page directly. On macOS 27.2 and earlier you can drag the icon to add it; on macOS 27.3 and later click `+` in the bottom-left of the list and choose AppPorts. |
| System Notifications | Reminds you when a migration completes or needs attention, about automatic volume reconnection, and about background update guardian results or pending move-outs (optional; AppPorts works normally without it). | Click Allow Notifications when not yet requested; if denied, click Open System Settings to go to the notification settings; it shows as off after you turn off all three in-app notification switches in Task Center. |
| Removable Volumes | Lets the moved app access data on the external drive. | The original app may ask separately on first access; this is separate from AppPorts' own permissions. |
| External storage | Checks the connection, format, and encryption state. | Choose a suitable destination with [Prepare APFS storage](/docs/storage-guide#prepare-apfs); non-APFS drives and network shares show “Online · Uses a sparse disk image automatically for sandbox mounts without reformatting” and need no reformatting. |

::: figure The Readiness card: items that are not ready keep their explanation and an Open System Settings button.
![Readiness](image:permissions-readiness)
:::

::: details Learn more: what to do when permissions are still reported missing after an upgrade
If App Management or Full Disk Access is already enabled in System Settings after an upgrade but AppPorts still reports it missing, macOS may be using a permission record tied to the previous signing certificate. If you see System Permissions Need to Be Granted Again, follow the prompt to open the relevant settings, add the new AppPorts, and turn on its switch. If the old entry still does not work, click Clear Legacy Permission Records in Readiness, then return to System Settings to add AppPorts and switch it on again. Clearing Full Disk Access may require administrator confirmation; if clearing fails, select the old entry in System Settings, remove it with `-`, and add AppPorts again. Reopen AppPorts as prompted and check the status in Readiness.

Before starting new migrations, creating, opening, or remounting an app library image, or opening a permission guide, AppPorts checks that it is located in the Applications folder; browsing lists, scanning apps, and restoring existing data back to the Mac are not blocked by this check. Granting access to AppPorts does not authorize other apps; if data cannot be read, first check [mount state and the original app's permissions](/docs/faq#missing-data).
:::

## Startup {#startup}

Startup sits below Readiness and selects the **Default Launch Page**: the page AppPorts opens each time, choosing from **Overview** (default), **App Migration**, **App Data**, **Tool Directories**, or **Directory Migration**. After upgrading you can also change it directly on page 1 of What’s New; you can switch it here at any time later.

## App Icon {#app-icon}

The App Icon card in the **General & Readiness** tab switches between four icons: **Liquid Glass** (default), **Azure**, **Frost**, and **Classic**. Clicking an option updates the Dock, Finder, and in-app icon right away; restarting AppPorts is not required.

Your selection persists in the Dock and Finder after quitting or updating AppPorts; choosing **Liquid Glass** restores the native dynamic bundle icon. When AppPorts runs from a read-only disk image or another non-writable location, the switch applies for the current session only.

## App Store and non-native apps {#app-store}

On macOS 15.1 and later, the App Store App External Installation card checks read-only whether the App Store's preferred external disk matches the external drive selected in AppPorts:

- When matched, it shows Configured along with the actual `Applications` folder; when not configured or set to a different disk, it provides Open App Store Settings.
- The App Store itself uses that setting only for newly downloaded apps larger than 1 GB and manages their updates; **AppPorts is not limited by the 1 GB threshold and can migrate App Store apps of any size, including apps under 1 GB, into that folder**.
- If external installation is not yet configured when you select or restore external storage, the main window displays a prompt. Choosing Don’t remind me again (or pressing Esc) remembers your choice permanently, and you can still check the status and open the App Store settings here at any time. I've Set It Up only re-reads the real system state; it never fakes completion by creating an empty folder.

Earlier systems show Allow Mac App Store App Migration and Allow Non-Native App Migration. Read the prompts before enabling them: system support, app updates, and device requirements still apply. See [Update after migrating](/docs/core#updates).

## External Storage Folders {#external-folders}

Under **Migration & Storage → External Storage Folders**, you can rename the three AppPorts-managed folders created at the root of an external drive:

- **Tool Directories**: defaults to `AppPorts_Tools` (compatible with the legacy `工具目录`), holding dot-prefixed command-line tool folders such as `~/.npm` and `~/.gradle`.
- **App Data Shortcuts**: defaults to `AppPorts_Shortcuts` (compatible with the legacy `应用数据目录`), holding Finder alias shortcuts to container data volumes such as WeChat and QQ.
- **Other App Data**: defaults to `AppPorts_Custom` (compatible with the legacy `自定义`), holding special app data outside `~/Library` such as Conda.

::: figure The Migration & Storage tab: App Store external installation, External Storage Folders, and Classic data migration mode.
![Migration & Storage](image:settings-migration)
:::

Once a new name is saved, subsequent migrations and consolidations write to the new folder immediately; existing data under the legacy Chinese folder names or previously used names remains recognized in place, with no manual moving, and Awaiting Relink still works after the drive is reconnected. Whenever AppPorts creates or uses a top-level folder on the external drive (these three folders, `AppPorts.noindex`, and existing `~/Library` counterpart folders), it writes or upgrades a bilingual Chinese/English `README.md` explaining the purpose of the folder and how to reveal dot-prefixed folders with `Command + Shift + .`.

::: details Learn more: consolidating legacy folders
If legacy folders with managed items remain on the drive, Settings shows how many data directories and shortcuts can be consolidated; click Consolidate Legacy Folders… to review the preflight summary and hand the plan to Task Center, which moves items safely one by one and updates the local symlinks (skipping any item whose app or command-line tool is running), then removes the empty legacy folders. `AppPorts.noindex`, the native English `~/Library` folders, and the external folders you chose under Directory Migration in the sidebar stay as they are and are not affected by renaming or consolidation.
:::

## Classic data migration mode {#classic-data-migration-mode}

Classic data migration mode (not recommended) is off by default and kept for users who still need the legacy container-link approach. Enabling it requires confirming the risks; disabling it does not restore existing data or restore modified signatures.

Migration and re-signing are separate now. This switch does not bring back the automatic re-signing flow of older versions. See [Classic mode](/docs/classic-mode) for the scope and how to switch back, and the [feature archive](/docs/archive/data-signing) for the old behavior.

## Manual signing and repair {#manual-signing}

Signing changes application identity; it does not move files to another location. Use manual re-signing only when you know exactly what it is for. Sandboxed apps are restricted by default, and classic mode still asks you to confirm the risk for the current operation.

Once the app list confirms that an app is re-signed, its context menu keeps Restore Original Signature and hides Resign This App. Eligible apps show the re-sign action again after returning to an official state. If the inspection result is unclear, use Check Signature first; do not judge whether an app is healthy only from what the menu shows.

Restore Original Signature requires a suitable, verified original of the app; do not force a different version into place. For a Signature replaced prompt, start with the repair panel. Without a usable backup, follow the instructions to use the official original. Full steps are in [Repair in order](/docs/macos-27#repair).

### Where originals are saved {#signature-backups}

Starting with 1.9.1 build 31, when you manually re-sign an officially signed app, AppPorts saves the verified complete original in a **visible `AppPorts Backups` folder at the root of the external drive**, with a bilingual `README.txt`. No extra backup location to choose and no separate backup-management page; you can inspect it directly in Finder.

AppPorts tries the app's own external volume first, then the volume of the current external app library, then other suitable external volumes, preferring the one with more free space. The destination must be a connected, writable, local physical external drive with enough capacity; internal drives, network volumes, and disk images are excluded. Without a suitable drive, AppPorts stops before changing the installed app.

**Even an app installed on the Mac needs an external drive to save its original.** The internal drive keeps only small indexes and operation records long-term; re-signing still needs temporary workspace. On the same volume, the original moves directly into the backup folder; across volumes, AppPorts copies it first and confirms the external original is complete before removing the internal temporary copy.

These originals restore app contents and the official signature. **They do not contain messages, documents, or other app data.** They do not replace an independent backup either: if the same drive fails, the app and its original on it may become unavailable together.

### Restore and clean up originals {#signature-backup-cleanup}

Connect the drive that holds the original, then choose Restore Original Signature for the installed app in AppPorts. It checks the version, content, developer identity, and related data dependencies; re-signing the same version again keeps the first official original and never replaces it with a re-signed copy.

AppPorts keeps originals that still have recovery value. It removes redundant originals only after confirming that the app has returned to its official state, or that a verified newer official version from the same developer is installed, and after ruling out unfinished operations and data dependencies. Useful complete originals saved on the Mac by older versions move to the external drive when conditions are met, and the internal copy is removed after a successful verification.

If you are sure you no longer need this recovery material, delete the original in Finder. Deleting does not remove the installed app or your personal data, but you lose the offline recovery that this original provided; you may need to reinstall from the official source afterwards. Moving it to the Trash still takes space, and shared APFS blocks mean the displayed size is not the amount you actually free.

Keep the backup folder where it is, do not modify the originals, and do not launch them as everyday apps. A temporarily offline drive does not invalidate the originals; when operations are still unfinished, follow the AppPorts prompts first. For legacy identity-only records, see [Historical signature backups](/docs/archive/data-signing#backups).

### Old login tasks {#login-signing}

Automatic signing at login is disabled on every macOS version, and build 31 also removes its settings card. Open AppPorts once after updating so it can handle the old login tasks; only when the cleanup fails does Settings show “The old login re-signing task has not been fully disabled. Please retry.” Use Retry then and keep the error details.

## Background agents {#mount-agent}

The Background agents card contains two login items that are enabled by default and can be turned off independently:

- **Disk maintenance agent**: at login, when an external drive reconnects, or during the scheduled check of the selected image, it reconnects the online managed container data volumes, [sparse disk images](/docs/storage-guide#sparse-disk-image), and the selected [APFS app library image](/docs/storage-guide#app-library-image) to their original locations, and keeps the dedicated APFS data volumes managed by AppPorts hidden. When the main app is not open, it can also deliver Volume Reconnect System Notifications, and after the migration ledger is lost it adopts online orphan volumes automatically by their root markers (if local files appeared at the original path while offline, it does not overwrite them and reports this in Overview). Turning it off unloads its automatic configuration while keeping existing mounts, data, and recovery records; manual mounting and recovery in the foreground are not affected.
- **Application update guardian**: keeps watching migrated apps after AppPorts quits—when an eligible ShipIt update fails, it verifies the cached new version and tries to finish the installation (syncing results to Task Center, with Roll Back Update on failed items); quietly refreshes local portals after standalone or `brew upgrade --cask` upgrades and clears leftover portals after `brew uninstall --cask`; sends deduplicated **Pending Move Out** reminders when a newer copy is installed locally (never auto-moving); and yields immediately during **Safe Eject**. A live status line beneath the toggle shows monitored app counts plus Homebrew, pending rollback, and pending move-out counts. Turning it off safely stops the guardian while keeping existing receipts and copies.

::: details Learn more: how the agents run
Both agents run windowless modes of the AppPorts bundle installed in the Applications folder; they do not block the main window from reopening normally, but they also do not guarantee that reconnection finishes before every login app starts. Open AppPorts once after moving or updating it so the agent configurations are verified and synchronized; if a background item was disabled in the system or synchronization reports an error, use Retry on the card. Before removing AppPorts, [restore the managed container data](/docs/restore#data) first.
:::

## App info and in-app updates {#updates}

The app info card at the top of the **Logs & About** tab shows the running AppPorts version, its actual path (selectable for copying), and the Check for Updates, Boundaries, Website, Documentation, and About entries; click Boundaries to reopen the read-only Boundaries & Shared Understanding of AppPorts panel at any time. The bottom of the card also provides a What’s New entry, so you can revisit the paged new-feature notes of the current version at any time; some pages let you operate the corresponding setting directly.

::: figure The Logs & About tab: the app info card, Check for Updates, and Log Settings.
![Logs & About](image:settings-about)
:::

::: steps

::: step Click Check for Updates
When a new version is found, choose the update source in the update panel.
:::

::: step Choose Update via China mirror or Update via GitHub
**Update via China mirror** downloads the update package from a source inside China without depending on GitHub connectivity; **Update via GitHub** downloads the GitHub Release asset of that version. Progress is shown during the download and it can be cancelled.
:::

::: step Click Install and Restart
After the file size, SHA-256, signing identity, version, architecture, and system requirements are verified, click Install and Restart to replace and relaunch AppPorts.
:::

:::

::: details Learn more: when an update fails or you replace the app manually
If migrations or other tasks are still running, AppPorts asks you to finish them first; the Application update guardian is suspended while AppPorts updates itself and resumes after the update completes or is cancelled. In-app installation requires AppPorts to be in a writable local folder such as Applications; if it fails, click China Download to update manually in a browser.

If you replace AppPorts manually from a DMG or ZIP, open the new AppPorts once so it synchronizes the background agents and retires the old update guardian that may still be running. If an agent still reports a problem, check Background agents and retry there.
:::

## Log settings {#logs}

Use the Log Settings card to turn logging on or off and to set the maximum log size (`1 / 2 / 5 / 10 / 20 / 50 / 100 MB` or Unlimited; the default is `10 MB`; limits below `10 MB` from earlier versions are raised once to `10 MB` on upgrade, while higher limits and Unlimited stay as they are). Settings also shows the current total log size and the log folder, and you can change the folder with Change Location or return to the default with Reset (the Logs menu in the menu bar also offers Reset and Unlimited).

::: steps

::: step View the logs
Click View in Finder to open the current log folder.
:::

::: step Export a diagnostics package
Click Export Diagnostics Package (also available as Logs → Export Diagnostics Package in the menu bar). It pre-fills a Desktop save path and bundles the redacted `AppPorts_Log.share-safe.txt`, `AppPorts_Trace.share-safe.txt`, and a summary of recent operations. By default it hides the macOS username, external drive names, custom `AppPorts-*` volume names, messaging account folders, personal folders and file names, network share addresses such as `smb://` and `afp://`, and host names, keeping only debugging clues such as `.app` names, container IDs, and file extensions. If you really need full paths or the local app list, tick them in the dialog; the export is not sent anywhere automatically.

::: figure The diagnostics export window: Allow Including This Mac’s App List is unticked by default, and you choose where to save.
![Diagnostics export](image:settings-diagnostics)
:::

:::

::: step Clear the logs (optional)
Click Clear Log, confirm in the second prompt, and the log files are moved to the Trash (deleted directly only on paths without Trash support); the locally saved redacted-token lookup table is cleared at the same time to avoid losing the mapping of old records by mistake.
:::

:::

::: tip Use Export Diagnostics Package when reporting issues
Avoid sending raw local logs directly. Check the contents before submitting, and include the macOS version, the AppPorts version, what you did, and the message shown. When a maintainer points to a token such as `<item_xxxx>`, use Logs → Look Up Redacted Token… in the menu bar to resolve the real file on your Mac. See [Logs, diagnostic packages, and privacy](/docs/principles/logging), [Report a problem](/docs/faq#feedback), and the [Privacy policy](/docs/privacy).
:::

::: details Learn more: how the logs roll
The main log (`AppPorts_Log.txt`) and the high-frequency trace log (`AppPorts_Trace.txt`) roll independently in a `6:4` split (each with a `.1.txt` previous volume), and their total size never exceeds the chosen limit; with Unlimited, local logs are not rotated or truncated.
:::

## System notifications for migration results, volume reconnection, and update guardian {#notifications}

The Task Center card in the **General & Readiness** tab provides three independent switches that are on by default:

- **System notifications for migration results**: when a migration task completes you receive a “Migration task completed” notification, and when attention is needed you receive a “Migration task needs attention” notification (the body is the task title, with a summary of the reason when attention is needed); clicking the notification activates AppPorts and opens the task details.
- **Volume Reconnect System Notifications**: when a drive is connected and AppPorts starts reconnecting APFS data volumes, sparse images, or the app library image, and when the reconnection completes or runs into a problem, macOS system notifications keep you informed (the background agent can send them even when the main app is not open). Each reconnection sends only one silent start notification and updates the result when the whole batch finishes or enters a pending state; it does not send a notification per volume.
- **Update Guardian System Notifications**: sends macOS notifications when the background update guardian finishes a takeover, rolls an update back, hits an attention item, or detects a newer local copy waiting to move out (also delivered by the background agent while the main app is closed—only if notification permission is already granted, never prompting for permission; clicking opens the task details or the **Apps** tab).

After you turn a switch off, those notifications are no longer sent, and the task results remain available in Task Center. macOS asks whether AppPorts may send notifications the first time a notification is sent or when you click Allow Notifications in Readiness. If you have denied it, Settings shows “System notification permission is disabled. Allow AppPorts to send notifications in System Settings.” and offers an Open Notification Settings button; after granting access, return to this page and it works normally again.

## Task history {#task-history}

Clear the completed task list on quit in the Task Center card is on by default; turn it off to keep the display history of successful tasks (including completed background update-guardian records). Clear Completed and the remove button at the end of a row in Task Center likewise affect the display only: they do not delete apps or data, and they do not delete the migration or update receipts needed for recovery.

Migration tasks that run in the background still need the main AppPorts app to stay running. When you reopen it, the unfinished migration tasks from last time need their records checked; they are not redone automatically from the history. See [Task Center](/docs/datamigrae/operation#task-center) and [Handle unfinished operations and retained copies](/docs/restore#recovery) for pausing, cancelling, and issue handling.
