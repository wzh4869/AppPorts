# Move apps

App migration moves the app bundle itself. Chat history, projects, models, and caches may still live on your Mac and need a separate [data migration](/docs/datamigrae/operation).

## Before you move {#prepare}

Confirm the following before you start:

- The external drive is connected and has enough free space. You can check in the default [Overview](/docs/storage-guide#overview) page or under Mac Storage / Destination Storage in the sidebar.
- The app you want to move has saved its work and quit completely; important content is backed up.
- AppPorts is running from the Applications folder.

::: details Learn more: which apps ask for an extra confirmation
The app bundles of Clash Verge, Visual Studio Code (including Insiders), Xcode, and Claude desktop stay on the Mac by default. When you select them to move out, click Cancel to keep them in place; in a mixed selection you can also click Migrate other apps only. Migrate despite risk applies to this one move only. When a folder migration includes one of these apps, the whole folder stays. Moving an app back needs no such confirmation.

System apps and protected locations are not suitable for direct moves; follow the restrictions AppPorts shows. On macOS 27, the quarantine marker of a downloaded app does not interrupt migration; whether it can be opened the first time is still decided by the system security policy.

When the target is an SMB network share or a non-APFS drive, data migration uses a [sparse disk image](/docs/storage-guide#sparse-disk-image) automatically; to put app bundles on that kind of storage, create or open an [APFS app library image](/docs/storage-guide#app-library-image) from the Destination Storage menu so that full app metadata is preserved.
:::

## Move to an external drive {#move}

::: steps

::: step Select the app to move
Select App Migration in the sidebar, then select an app in the Local Apps list. To select several, hold Command and pick them one by one; you can also drag a `.app` from Finder into the [Overview](/docs/storage-guide#overview), which runs the same full safety checks.

::: figure Select an app in the Local Apps list and click Move to External.
![Select an app and click Move to External](image:apps-select)
:::

:::

::: step Click Move to External and check the target
When two or more external drives are online at the same time, Choose Target Drive appears first and filters out encrypted disks that do not support volume mounting. If the app has a self-updater that needs a decision, choose Unlocked Migration or Locked Migration according to how you use the app.

::: figure Apps with a self-updater first see the Self-Updating App Migration note, where they compare Unlocked Migration and Locked Migration before choosing.
![Migration confirmation](image:apps-confirm)
:::

:::

::: step Handle a same-name target or version choice
Compare both sides first. Never delete a copy you cannot identify as junk.
:::

::: step Wait for the copy, verification, and local entry creation
Follow progress in Task Center in the sidebar; open the details and click Run in Background to check again later. Near the end, verification or cleanup may still be running; go by the final result.
:::

::: step Launch the app from Finder or the Dock
Check everyday actions such as opening files. When the move finishes, the real app appears in External Drive and a [launch entry](/docs/glossary#local-portal) stays on your Mac.

::: figure After the migration, the app appears under External Drive on the right and the local list on the left shows it as linked.
![External Drive](image:apps-library)
:::

:::

:::

::: tip The app is not in a default scan location
Click + in the Local Apps title bar to add a scan directory, such as an installation folder managed by another tool.
:::

::: warning Pause, cancel, and closing the window
Pause and cancel both wait for a safe point; closing the details does not cancel the task, and quitting AppPorts does not keep an active migration running. See [Task Center](/docs/datamigrae/operation#task-center).
:::

::: warning The target drive cannot store file attributes
If this prompt appears before a migration, read [what the target drive cannot store](/docs/storage-capabilities) before you continue. Being allowed to continue does not guarantee the app will work.
:::

## Updating after migration {#updates}

The update badge shows the update method confirmed after migration. When you have to choose a mode, Unlocked Migration is recommended only for apps that show Available; in a mixed batch, every app that needs a choice must be available. NetEase Cloud Music migrates directly; starting in 2.7.1, WorkBuddy shows **Move back** and displays a heads-up before migration explaining that it runs normally and only needs to be moved back to update.

| Situation | Suggested action |
| --- | --- |
| In-app update fails under Unlocked Migration | Keep Application update guardian on under Settings → General & Readiness → Background agents: when an eligible ShipIt update fails, the guardian verifies the cached new build and tries to finish the installation, and reports the result in Task Center; for a failed item, click Roll Back Update in the task details to restore the verified previous build, or move the app back to update. |
| Locked Migration blocks the in-app update | Quit the app, move it back to the Mac through AppPorts to update, then move it out again. Switching to Unlocked Migration or moving back also clears the protection locks on the app's updater caches. |
| The updater installs the new version on the Mac | Refresh the list; when Pending Move Out appears, check the version and move the new local copy out. |
| App Store manages the external app (macOS 15.1+) | Use it together with the App Store external install setting; AppPorts migrates App Store apps of any size, including those under 1 GB. |
| App Store app on an older system | Confirm in Settings whether migration is allowed; after an update you may need to move the new local copy out again. |

::: details Learn more: App Store external installs and Homebrew
On macOS 15.1 and later, App Store settings can turn on "Download and install large apps to a separate disk" and select the same external drive as AppPorts. The App Store applies this setting only to newly downloaded apps larger than 1 GB and manages their updates itself; **AppPorts migration is not limited by 1 GB, and App Store apps under 1 GB can also move into that drive's `Applications` folder**. The main-window setup prompt can be dismissed with Don't remind me again; you can still see the status and open App Store settings in [Settings and permissions](/docs/settings#app-store).

**Updating with Homebrew.** If the app is managed by Homebrew in its default location and the cask installs a single standard `.app`, use Unlocked Migration and keep the local launcher; then connect the original drive and run `brew upgrade` as usual. The new version installs directly on the external drive, the local entry opens it, and AppPorts can be quit during the upgrade. For apps moved earlier, open AppPorts with the original drive connected and refresh the app list to register them. After you move an app back, Homebrew keeps upgrading it in its original local folder.

While the drive is disconnected, upgrading that app fails; reconnect the original drive and run the same command again. Exclude the volume's top-level `.appports-brew` directory from file-level backups. If a backup drive with the same name has complete copies of both this hidden directory and the app, Homebrew may update the backup drive and record the old version on the original drive as upgraded.
:::

::: details Learn more: the limits of Application update guardian
Application update guardian only takes over ShipIt updates that failed explicitly and whose cached build passes signature verification; it does not cover every updater framework or every ShipIt variant. See [Update protection and the guardian](/docs/migration-strategy/portal#updates).
:::

## Move back or repair an entry {#restore-links}

- To move the real app back to the internal drive: use Move Back to Local.
- If the app is still on the external drive and only the local entry is missing: use Link Back to Local.
- To remove only the local entry: click the `…` (More Actions) button on the right of the row in the local list or open the context menu, then choose Delete Local Entry.

::: figure The more menu on an app row offers Show in Finder, Repair Dock Icon, Resign This App, and Delete Local Entry.
![App more menu](image:apps-menu)
:::

See [Restore, reconnect, and unlink](/docs/restore) for the differences and the full steps. If an app will not open, check the external drive and the [status badges](/docs/badges) first, then follow [troubleshooting](/docs/faq#launch).

## Lists, size caches, and duplicate search results {#search-cache}

The All / Linked / Not Linked filter at the top of the app page only filters the list; it never restores or deletes apps, and hidden selections stop taking part in batch actions after you switch filters. Both the local and the external list can be sorted by name or size.

When you reopen AppPorts, both lists immediately restore the app list, sort order, and read-only status badges from the last completed scan, then verify and refresh silently in the background; apps removed while AppPorts was closed disappear when the current scan finishes, and switching the target drive or scan directories shows results batch by batch from the new scan.

::: details Learn more: cached sizes and the External Drive total
Apps and tool directories can show the cache time; when the drive contents have changed or a size looks stale, click Refresh Cache at the bottom of the sidebar to recalculate. Do not treat an old cache as exact current usage.

The size next to the External Drive heading is the total app bundle size in the current search and filter results. For example, after switching from All to Linked, the total covers only the linked apps shown, and it updates when the background measurement finishes. It uses the logical file size of the app bundles, which is good for comparing apps in the list; for actual free space on the external drive, look at Destination Storage in the sidebar.
:::

::: details Learn more: Spotlight shows both the local entry and the external app
Open Exclude External Apps from Search under Settings → General & Readiness to see the check results, then handle the unfinished items. Eligible standalone apps move into the `AppPorts.noindex` app library on the external drive, and the local entry keeps working; this changes the real app location rather than just hiding a search result. Suite folders, App Store apps, and iOS apps are not handled automatically, and conflicts and failures are listed separately. The whole drive is not excluded, so documents and photos on the external drive remain searchable; the system index may still take time to refresh.
:::
