# Quick Start

This page walks you through installing AppPorts, granting system permissions, and moving your first app to the external drive. If you only want to move chat history, caches, or model files, you can jump to [Migrate data](/docs/datamigrae/operation) once [permissions and the external drive are ready](#permissions).

Before you begin:

- A Mac running macOS 12 or later.
- An external drive with a stable connection and enough free space.
- The app you want to move, with work saved and fully quit.

## Download and install {#install}

::: steps

::: step Download and drag into Applications
Get the installer from the [AppPorts download page](https://file.shimoko.com/AppPorts) or [GitHub Releases](https://github.com/wzh4869/AppPorts/releases), open the DMG, and drag AppPorts into the Applications folder. You can also install it with Homebrew:

```sh
brew install --cask wzh4869/tap/appports
```

For Homebrew upgrade and uninstall commands, see the [Homebrew tap instructions](https://github.com/wzh4869/homebrew-tap#readme).

::: figure Open the DMG and drag AppPorts on the left onto the Applications folder on the right. | markers 28,52;74,52
![Drag AppPorts into the Applications folder](image:install-drag)
:::

:::

::: step Finish the onboarding
Open AppPorts from Applications. New users see five steps in order: Welcome to AppPorts → Choose an app icon → Boundaries and consensus → Choose external storage → Readiness. Pick an icon style in step two (you can change it later in Settings), and select an external drive in step four (the `AppPorts` folder on the drive is used by default; you can change the subfolder or skip it).
:::

::: step Keep AppPorts in the Applications folder
Before starting a new migration, working with disk images, or opening the permission guide, AppPorts checks that it lives in the Applications folder. Do not run it long-term from a mounted installer or a temporary folder.
:::

:::

::: details What upgrading users see
If you are upgrading from an earlier version, the new release opens with a five-page What's New that introduces one feature per page: page 1 lets you change the default startup page, some pages operate their switches directly (such as the data volume reconnect notification), and a Boundaries and consensus confirmation may follow. None of this resets your permissions, migrated apps, or records. You can revisit it later from the app info card in Settings → Logs & About by clicking What's New or Boundaries and consensus.
:::

## Prepare permissions and the external drive {#permissions}

::: steps

::: step Connect the external drive
Connect the drive to your Mac. AppPorts opens on the [Overview](/docs/storage-guide#overview) by default, where you can check the drive status and free space; you can also pick an external storage folder under Target Storage in the sidebar.

If the target is a NAS share or a non-APFS drive, data migration is carried by a [sparse disk image](/docs/storage-guide#sparse-disk-image) automatically, with no reformatting; to put app bundles on that kind of storage, create or open an [APFS app library image](/docs/storage-guide#app-library-image) from the same menu.
:::

::: step Grant system permissions
Click the settings gear at the bottom of the sidebar (or press `Command + ,`) and look at the Readiness card. Click Open System Settings as prompted and enable:

- App Management only, if you only move app bundles.
- Full Disk Access as well, to read or migrate app data and sandbox containers.

On macOS 27.3 and later, a step-by-step illustration is shown: click Bypass System Protection in the lower-left corner of the pop-up and confirm each item. On macOS 27.2 and earlier, you can drag the guide icon from the screen into the System Settings list. System notifications are optional; click Allow Notifications in Readiness to enable them.

::: figure The Readiness card: items that are not ready keep their reason and an Open System Settings button; ready items collapse into status rows.
![Readiness](image:permissions-readiness)
:::

:::

::: step Reopen and check
Reopen AppPorts as prompted, then click Check to the right of the Readiness title to verify the status.
:::

:::

::: tip You do not need to erase an existing drive for your first migration
Non-APFS drives (exFAT, HFS+, NTFS) and NAS shares need no reformatting; sandbox containers and volume mounts are carried by a 64 MiB sparse disk image automatically. Large apps in frequent use still work best on a native APFS drive. See [Target storage formats and carriers](/docs/storage-guide#apfs).
:::

## Complete your first migration {#first-move}

::: steps

::: step Select an app and click Move to External
Open App Migration in the sidebar, select an app in the Mac Local Apps list, and click Move to External.

::: figure Select an app in the Mac Local Apps list and click Move to External.
![Select an app and click Move to External](image:apps-select)
:::

:::

::: step Check the target location
Read the target location, update method, or conflict prompt, and continue only if it is the content you want to move. If you are asked to choose between same-name targets or versions, compare both sides first; never delete a copy you cannot identify as junk.

::: figure Apps with a self-updater show Self-Updating App Migration so you can compare Unlocked Migration and Locked Migration before continuing.
![Migration confirmation](image:apps-confirm)
:::

:::

::: step Wait for completion
Wait for the copy, verification, and cleanup to finish. Keep the drive connected and do not reopen the app during the migration. You can follow progress in Task Center in the sidebar.
:::

::: step Open the app and check
Open the migrated app from Finder or the Dock and check common functions such as opening files.

The real app now lives on the external storage, a [launch portal](/docs/glossary#local-portal) stays on your Mac, and the list shows the matching [status badge](/docs/badges).
:::

:::

::: warning Do not delete data on either side when a prompt appears
If you hit a same-name target, insufficient permissions, or an interruption, follow the prompt first, then look up the symptom in [FAQ and troubleshooting](/docs/faq).
:::

## Next steps {#next}

- The app opens normally: learn [how to update it after migration](/docs/core#updates).
- You want to move the data an app produces: read [Migrate data](/docs/datamigrae/operation).
- You want everything back on your Mac: read [Restore, reconnect, and unlink](/docs/restore).
- You want drive status, multiple drives, or safe ejection: read [Overview and multiple drives](/docs/storage-guide#overview).
- You are new to the pages: start with [Meet the interface](/docs/interface).

::: warning Migration changes where data lives; it is not a backup
Connect the external drive before use, and quit the apps that use it and eject the drive before unplugging. Time Machine only backs up your Mac's internal disk by default, so keep a separate backup of important data you move to the external drive.
:::
