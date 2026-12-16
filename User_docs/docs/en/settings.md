# Settings and permissions

Open Settings in the main window using the gear at the bottom of the sidebar (or press `Command + ,`). Settings is organized into three top tabs — **General & Readiness** (Readiness, Startup, App Icon, Background agents, Task Center, Exclude External Apps from Search), **Migration & Storage** (App Store external install, External Storage Folders, Classic data migration mode), and **Logs & About** (app info & updates, Log Settings) — preserving scroll position and unsaved drafts across tab switches. When permissions are not ready, a red (denied) or orange (unable to confirm) dot appears on the settings gear, the **General & Readiness** tab, and the Check button under Readiness. Check Readiness and follow the permission and storage prompts before migrating; available items can differ between macOS versions.

## Application info and in-app updates {#updates}

The application info card at the top of **Logs & About** displays the running AppPorts version, its actual bundle path (selectable for copying), Check for Updates, Boundaries, Website, Docs and About; click **Boundaries** anytime to reopen the read-only **Boundaries & Shared Understanding of AppPorts** sheet. The bottom of the card also provides a “What’s New” entry, so you can revisit the current version's paged new-feature notes anytime; some pages let you operate the corresponding setting directly.

When Check for Updates finds a new release, you can choose:

- **Update via China mirror:** download the update package from the domestic mirror without depending on GitHub connectivity.
- **Update via GitHub:** download the corresponding GitHub Release asset.

Progress is shown during download and can be cancelled. After verifying file size, SHA-256, code-signing identity, version, architecture and system requirements, click Install and Restart to replace and relaunch AppPorts. If migrations or other operations are still running, AppPorts asks you to finish them first; Application update guardian is safely suspended while AppPorts updates itself and resumed once the update completes or is cancelled. In-app installation requires AppPorts to reside in a writable local folder such as Applications; if an error occurs, a fallback download link opens in your browser.

After manually replacing AppPorts from a DMG or ZIP, open the new version once so it can synchronize the background agents and retire any old update guardian that is still running. If an agent still reports a problem, check **Background Agents** and retry there.

## Readiness and system permissions {#permissions}

Readiness sits at the top of the **General & Readiness** tab. Click Check beside its heading to refresh permissions, external storage and App Store external-installation status. Ready items appear as compact status rows (hover for details) without redundant buttons; items needing attention keep their explanation and Open System Settings button.

| Item | Purpose | What to do |
| --- | --- | --- |
| Full Disk Access | Let AppPorts read and manage protected data locations (needed for migrating app data and sandboxed containers; you can enable it later when moving only app bundles). | Click Open System Settings and reopen AppPorts when prompted. On macOS 27.2 and earlier, drag the guide icon from the floating window into the System Settings list if it is missing; on macOS 27.3 and later, follow the 1:1 step-by-step guide: click **Bypass System Protection** (not the blue Choose Folder button) in the bottom-left of the Full Disk Access prompt and confirm each step, then click the red **Turn On Full Disk Access** in the bottom-left, complete system verification and reopen AppPorts. |
| App Management | When macOS requires it, allow modifying or managing other app bundles; enabling this alone is enough to start when only moving app bundles. | System preflight reports Ready, Permission needed or Unable to confirm. When not ready, Open System Settings opens the App Management page directly. On macOS 27.2 and earlier you can drag the icon to add it; on macOS 27.3 and later click `+` in the bottom-left of the list and choose AppPorts. |
| System Notifications | Remind you when migrations complete or need attention, and about automatic volume reconnection when a drive is connected (optional; AppPorts works normally without it). | Click Allow Notifications when not yet requested; if denied, click Open Notification Settings to go to notification settings; shows off after you turn off both in-app notification switches in Task Center. |
| Removable Volumes | Let the moved app access external data. | The original app may ask separately on first access; this is distinct from AppPorts' permissions. |
| External storage | Check connection, format and encryption. | Choose a suitable destination using the [storage guide](/docs/storage-guide); non-APFS drives and network shares show “Online · Uses a sparse disk image automatically for sandbox mounts without reformatting” and need no reformatting. |

Before starting new migrations, creating/opening/remounting an app library image, or opening permission guides, AppPorts checks that it is located in Applications; browsing lists, scanning apps and restoring existing data back to the Mac are not blocked by this check. Granting access to AppPorts does not authorize other apps; for missing data, first check [mount state and the original app's permissions](/docs/faq#missing-data).

If **App Management** or **Full Disk Access** is already enabled in System Settings after an upgrade but AppPorts still reports it missing, macOS may be using a permission record tied to the previous signing certificate. If you see **System Permissions Need to Be Granted Again**, follow the prompt to open the relevant settings, add the new AppPorts, and turn on its switch. If the old entry still does not work, click **Clear Legacy Permission Records** in **Readiness**, then return to System Settings to add AppPorts and switch it on again. Clearing **Full Disk Access** may require administrator confirmation. If clearing fails, select the old entry in System Settings, remove it with `-`, and add AppPorts again. Reopen AppPorts as prompted and check its status in **Readiness**.


![Open Settings, run the readiness check, and read the permission and storage results (Simplified Chinese interface)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-readiness-pointer-4e6a0bbfbc33714f.gif?sign=QeBq7i0li3XCK2-rJQ89siGLCGWWhMHhGhMYNX8Apyo%3D%3A0)


[View the full recording (MP4)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-readiness-pointer-3174a4492f75ecd4.mp4?sign=cTwbXybA3aUlpQQWk91OQBGuxGLLHAptXRvzyEdIK68%3D%3A0)

## Startup {#startup}

Startup sits below Readiness and selects the **Default Launch Page**: the page AppPorts opens each time, choosing from **Overview** (default), **App Migration**, **App Data**, **Tool Directories** or **Directory Migration**. After upgrading you can also change it directly on page 1 of What’s New; you can switch it here at any time later.

## App Icon {#app-icon}

The “App Icon” card in the **General & Readiness** tab switches between four icons: **Liquid Glass** (default), **Azure**, **Frost** and **Classic**. Clicking an option updates the Dock, Finder and in-app icon globally right away; restarting AppPorts is not required.

Your selection persists in both the Dock and Finder after quitting or updating AppPorts, and choosing **Liquid Glass** restores the native dynamic bundle icon. When AppPorts runs from a read-only disk image or non-writable folder, it falls back to a runtime-only switch.

## App Store and non-native apps {#app-store}

On macOS 15.1 and later, Settings displays App Store App External Installation and checks read-only whether the App Store's preferred external disk matches the external drive selected in AppPorts:

- When matched, it shows Configured along with the destination `Applications` folder; when not configured or set to a different disk, it provides Open App Store Settings.
- The App Store itself uses that setting only for newly downloaded apps larger than 1 GB and manages their updates; **AppPorts is not limited by the 1 GB threshold and can migrate App Store apps of any size, including apps under 1 GB, into that folder**.
- If external installation is not yet configured when you select or restore external storage, the main window displays a prompt. Choosing Don’t remind me again (or pressing Esc) remembers your choice permanently while keeping the configuration entry available here in Settings. I've Set It Up re-reads the real system preference rather than creating an empty folder to fake completion.

Earlier systems show Allow Migration of Mac App Store Apps and Allow Migration of Non-Native Apps. Read the prompts before enabling them: system support, updates and device requirements still apply. See [application migration](/docs/core#updates).

## External Storage Folders {#external-folders}

Under **Migration & Storage → External Storage Folders**, you can customize the three AppPorts-managed folder names created at the root of an external drive:

- **Tool Directories**: defaults to `AppPorts_Tools` (compatible with legacy `工具目录`), holding dot-prefixed CLI tool folders such as `~/.npm` and `~/.gradle`.
- **App Data Shortcuts**: defaults to `AppPorts_Shortcuts` (compatible with legacy `应用数据目录`), holding Finder alias shortcuts to mounted container volumes such as WeChat and QQ.
- **Other App Data**: defaults to `AppPorts_Custom` (compatible with legacy `自定义`), holding special app data outside `~/Library` such as Conda.

Once a new name is saved, subsequent migrations and consolidations write to the new folder immediately, while existing data under legacy Chinese folders or previously used names remains recognized in place (including **Awaiting Relink** after reconnecting a drive). Whenever AppPorts creates or uses a top-level folder on external storage (including these three folders, `AppPorts.noindex`, and existing `~/Library` counterpart folders), it writes or upgrades a concise bilingual Chinese/English `README.md` explaining the folder's purpose and how to reveal dot-prefixed folders with `Command + Shift + .`.

If legacy folders with managed items remain on your external drive, Settings shows how many data directories and shortcuts can be consolidated; click **Consolidate Legacy Folders…** to review the preflight summary and hand the plan to **Task Center** to move items safely and update local symlinks (skipping any item whose app or CLI tool is currently running) before cleaning up empty legacy folders. `AppPorts.noindex`, native English `~/Library` folders, and user-chosen folders under **Directory Migration** remain untouched.

## Classic data migration mode {#classic-data-migration-mode}

Classic data migration mode (not recommended) is off by default and retained for users who still need to handle legacy container links. Enabling it requires risk confirmation. Disabling it does not restore data or changed signatures.

Migration and re-signing are separate. This switch does not reinstate automatic re-signing. See [classic mode](/docs/classic-mode) for scope and transition steps, and the [historical archive](/docs/archive/data-signing) for old behavior.

## Manual signing and repair {#manual-signing}

Signing changes application identity; it does not move files to another location. Use manual re-signing only when you understand its purpose. Sandboxed apps are restricted by default; classic mode still requires confirmation for the current operation.

Once the app list confirms that an app is re-signed, its context menu keeps Restore Original Signature and hides Resign This App. Eligible apps show the re-sign action again after returning to an official state. If inspection is inconclusive, use Check Signature first rather than treating menu visibility as a health check.

Restore Original Signature requires a suitable, verified original app. Do not force a different version into place. For Signature replaced, start with the repair panel. Without a usable backup, follow the instructions for an official original. Full steps are in [upgrades and repair](/docs/macos-27#repair).

### Where originals are saved {#signature-backups}

Starting with 1.9.1 build 31, when you manually re-sign an officially signed app, AppPorts retains its verified complete original in a **visible `AppPorts Backups` folder at an external volume's root**, with a bilingual `README.txt`. No additional location picker or backup-management page is needed; inspect it directly in Finder.

AppPorts tries the app's own external volume first, then the current external library's volume, then other suitable external volumes, preferring more free space. A destination must be a connected, writable, local physical external drive with enough capacity. Internal drives, network volumes and disk images are excluded. Without a suitable drive, the operation stops before changing the installed app.

**Even an app installed internally needs an external drive for its original.** Only small indexes and operation records remain internally long-term; re-signing still needs temporary workspace. On the same volume, the original can move directly into the backup folder. Across volumes, AppPorts copies and verifies durable external storage before removing the internal temporary original.

These originals restore app contents and the official signature. **They do not contain messages, documents or other application data.** They are not an independent disaster-recovery backup: a drive failure can affect both the app and its original if they share that drive.

### Restore and clean up originals {#signature-backup-cleanup}

Connect the drive holding the original, then choose Restore Original Signature for the installed app in AppPorts. It checks version, content, developer identity and related data dependencies. Re-signing the same version again retains the first official original rather than replacing it with a re-signed copy.

AppPorts keeps originals that still have recovery value. It automatically removes redundant originals only after verifying an official restored state or an authenticated newer official version from the same developer, and excluding pending operations and data dependencies. Useful complete originals saved internally by older versions move externally when conditions permit; the internal copy is removed after successful verification.

If you no longer need an original, you can delete that package in Finder. This does not remove the installed app or personal data, but loses the offline recovery capability provided by that copy. An official reinstall may then be needed. Trash still occupies space, and shared APFS blocks mean displayed size is not the amount you will necessarily recover.

Keep the folder in place, do not modify originals, and do not launch them as everyday apps. An offline drive does not mean an original has become invalid. Resolve pending operations through AppPorts before cleanup. For identity-only records, see [historical signature backups](/docs/archive/data-signing#backups).

### Old login tasks {#login-signing}

Automatic re-signing at login is disabled on every macOS version; build 31 also removes its settings card. Open AppPorts once after updating so it can handle old login tasks. Only failed cleanup displays “The old login re-signing task has not been fully disabled. Please retry.” Use Retry and keep the error details.

## Background agents {#mount-agent}

The Background agents card provides two login background services that are enabled by default and can be turned off independently:

- **Disk maintenance agent:** at login, when an external drive reconnects, or during scheduled checks for a selected image, restores online managed container data volumes, [sparse disk images](/docs/storage-guide#sparse-disk-image) and the selected [APFS app library image](/docs/storage-guide#app-library-image) to their original locations, and keeps AppPorts-managed dedicated APFS data volumes hidden. When the main app is not open, it can also deliver **Volume Reconnect System Notifications**, and after the migration ledger is lost it automatically adopts online orphan volumes using root markers (if local files have appeared at the original path while offline, it does not overwrite them and reports this in Overview). Turning it off unloads its automatic configuration while preserving current mounts, data and recovery records; manual foreground mounting and recovery remain available.
- **Application update guardian:** keeps watching migrated apps after AppPorts quits, attempts signature-verified installation from complete cached builds when an eligible ShipIt update fails, and reports results in Task Center (offering Roll Back Update on failure). Turning it off safely stops automatic recovery while preserving existing receipts and copies. It currently covers only eligible ShipIt updates, never re-signs apps, and does not cover every other updater framework.

Both agents run windowless modes of the AppPorts bundle installed in Applications without blocking normal reopening of the main window, and neither guarantees completion before every login app starts. Open AppPorts once after moving or updating it so agent configurations are verified and synchronized; if a background item was disabled or synchronization reports an error, use Retry on the card. [Restore managed container data](/docs/restore#data) before removing AppPorts.

## Log settings {#logs}

Use the Log Settings card to enable or disable logging and adjust the maximum log size (`1 / 2 / 5 / 10 / 20 / 50 / 100 MB` or **Unlimited**; the default is `10 MB`, and limits below `10 MB` from earlier versions are raised once to `10 MB` on upgrade while higher limits and **Unlimited** stay intact).

The main log (`AppPorts_Log.txt`) and high-frequency trace log (`AppPorts_Trace.txt`) roll independently in a `6:4` split (each with a `.1.txt` rollover volume), keeping their combined size within the chosen limit; **Unlimited** skips rotation and truncation completely. Settings also shows the current total log size and folder path with **Change Location** and **Reset** buttons (the menu bar Logs menu offers **Reset** and **Unlimited** as well).

Click **Show in Finder** to open the current log folder. Clicking **Clear Log** asks for confirmation, moves log files to the Trash (falling back to direct deletion only on paths without Trash support), and clears local token lookup maps together to prevent accidental loss. Clicking **Export Diagnostics Package** (Logs → Export Diagnostics Package... in the menu bar also works) pre-fills a Desktop save path, bundles redacted `AppPorts_Log.share-safe.txt`, `AppPorts_Trace.share-safe.txt`, and recent operation summaries, and hides macOS usernames, external drive names, custom `AppPorts-*` volume names, messaging account directories, personal subfolders and filenames, network share URLs such as `smb://` and `afp://`, and hostnames by default (keeping `.app` names, container IDs, and file extensions as debugging clues). You can opt into full file paths or the local app list in the dialog; export does not send anything automatically. When a maintainer refers to a token such as `<item_xxxx>`, use **Logs → Look Up Redacted Token…** in the menu bar to locate the real path on your Mac.

[![Diagnostics export dialog. Including this Mac’s app list is unchecked by default. You choose the save location.](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-diagnostics-en-c1e3fed21079e128.png?sign=3bUYvlhGHcCYG7lsuVQlhVFPtnevKDD_0XHB5rXQZo8%3D%3A0)](https://file.shimoko.com/d/openlist/openlist/%E7%BD%91%E7%AB%99%E5%AA%92%E4%BD%93%E6%96%87%E4%BB%B6/appports-guide-diagnostics-en-c1e3fed21079e128.png?sign=3bUYvlhGHcCYG7lsuVQlhVFPtnevKDD_0XHB5rXQZo8%3D%3A0)

*Diagnostics export dialog. Including this Mac’s app list is unchecked by default. You choose the save location.*

Use **Export Diagnostics Package** when sharing issues externally instead of sending raw local logs. Inspect the contents before sharing, and include macOS and AppPorts versions, the action you took, and the displayed message. See [Logs, Diagnostic Packages, and Privacy](/docs/principles/logging), [reporting a problem](/docs/faq#feedback), and the [privacy policy](/docs/privacy).

## System notifications for migration results and volume reconnection {#notifications}

The Task Center card in the **General & Readiness** tab provides two independent switches, both enabled by default:

- **System notifications for migration results:** when a migration task completes it sends a “Migration task completed” notification, and when attention is needed it sends a “Migration task needs attention” notification (the body is the task title, with a summary of the reason when attention is needed); clicking the notification activates AppPorts and opens the corresponding task details.
- **Volume Reconnect System Notifications:** when a drive is connected and AppPorts starts reconnecting APFS data volumes, sparse images or an app library image, and when reconnection completes or encounters a problem, macOS system notifications keep you informed (the background agent can send them even when the main app is not open). Each reconnection batch sends one silent start notification and then updates the result when the whole batch finishes or enters a pending state, without a flood of per-volume notifications.

After you turn a switch off, those notifications are no longer sent, and task results remain available in Task Center. macOS asks whether AppPorts may send notifications the first time a notification is sent or when you click Allow Notifications in Readiness. If you have denied it, Settings shows “System notification permission is disabled. Allow AppPorts to send notifications in System Settings.” and offers an “Open Notification Settings” button; after granting permission, return to this page and it works normally again.

## Task history {#task-history}

Clear the completed task list on quit under Task Center is enabled by default. Disable it to keep successful tasks (including completed background update-guardian tasks) in display history. Clear Completed and row removal in Task Center likewise affect display only: they do not delete apps, data, migration records or update receipts needed for recovery.

Active migration tasks placed in the background still require the main AppPorts app to remain running. On reopening, inspect records for unfinished migrations; history does not automatically repeat migration. See [Task Center](/docs/datamigrae/operation#task-center) and [recovery](/docs/restore#recovery) for pause, cancellation and issue handling.
