# Tour the interface

Everything in AppPorts happens in one main window. This page walks through the five screens and the Task Center with real screenshots, so you know what each area is called and what it does. If you would rather start right away, go to [Quick start](/docs/faststart).

## Window layout {#layout}

The main window has a sidebar on the left and a content area on the right.

- The top of the sidebar holds the five screen entries: Overview, App Migration, App Data, Tool Directories, and Directory Migration.
- Below them is Task Center. The number of unfinished tasks appears as a badge, and the entry is highlighted when a task needs your attention.
- The middle of the sidebar shows the current external storage: choose a drive or network share, see its capacity, and switch between drives when more than one is connected.
- At the bottom, the Settings button on the left reflects permission readiness, and the appearance button on the right cycles between System, Light, and Dark.
- The content area changes with the selected screen. You can also drag an app or a local folder from Finder into the content area to start a migration.

## Overview {#overview}

Overview is the default screen at launch. It shows the state of the external drive and your migrations at a glance.

::: figure The Overview page: the external storage card, the capacity breakdown, items that need attention, and migrated content.
![Overview page](image:interface-overview)
:::

- The storage card shows capacity, read and write speed, and a breakdown of migrated content. Click Test Speed to measure again, or click a row to expand it.
- Below the card, AppPorts lists online data volumes, background processes, and active apps, so you know what is currently using content on the drive.
- When the drive needs attention, a Needs Attention notice appears here with the matching action.
- Drives that use an APFS app library image or a sparse disk image get Disk Utility with Reclaim Space, Expand, Repair disk image, and a shortcut to Finder.

For disk formats, connection, and ejection rules, see [External drives and daily use](/docs/storage-guide).

## App Migration {#apps}

App Migration lists every app in your Applications folder. This is where you move the app bundle itself to the external drive.

::: figure The App Migration page: Local Apps on the left and External Drive on the right; each row shows the icon, name, size, and status badge.
![App Migration page](image:interface-apps)
:::

- Each row shows the app icon, name, size, and status badge. Use the filter and sort controls above the list to find large apps or apps in a particular state.
- Select an app and click Move to External. The confirmation lists the migration method and any apps that must be closed.
- For apps already on the external drive, the more menu offers Move Back to Local, Link Back to Local, and Delete Local Entry.

See [Badges and states](/docs/badges) for what each badge means, and [Move applications](/docs/core) for the full walkthrough.

## App Data {#app-data}

App Data lists data directories per app, such as chat history, caches, and models. These directories are often larger than the app itself.

::: figure The App Data page: select an app on the left and its migratable data directories and sizes expand on the right.
![App Data page](image:interface-app-data)
:::

- The list sorts by size by default; you can switch to alphabetical or default order.
- Expand an app to see its data directories and their sizes. Each directory offers Mount migration, Symlink Migration, or both.
- Choose a directory and click its migration button; the confirmation lets you migrate with encryption.

For choosing a method per directory type, see [Move data](/docs/datamigrae/operation).

## Tool Directories {#tools}

Tool Directories covers the directories used by developer and command-line tools, such as package manager caches, language runtimes, and model folders.

::: figure The Tool Directories page: the built-in list is sorted by size, and each row offers a migration button.
![Tool Directories page](image:interface-tools)
:::

- Like App Data, it sorts by size with the largest directory first.
- Each directory has a migration button. On an APFS drive the default is Mount migration, with a menu to switch to Symlink Migration.
- After migration, tools keep reading from the same path, so you do not need to change environment variables.

## Directory Migration {#folders}

Directory Migration manages the local folders you add yourself.

::: figure The Directory Migration page: click Add Directory Migration to add folders such as projects and assets; the list lets you restore or unmount them.
![Directory Migration page](image:interface-folders)
:::

- Click Add Directory Migration or drop a folder into the content area, confirm the target drive and method, and the migration starts.
- The list shows the size of each folder, with options to restore or unmount.

## Task Center {#tasks}

Migrations, restores, and background maintenance all appear in Task Center.

::: figure Task Center: each task shows its status and overall progress, and tasks that need you are marked Needs Attention.
![Task Center](image:interface-tasks)
:::

- The list shows the status and overall progress of each task; running tasks can be paused, resumed, or cancelled.
- Click a task to see details, including the current stage, start time, and log.
- Clear Completed only removes finished task records; it does not delete any files.

## Next steps {#next}

- New to AppPorts? Follow [Quick start](/docs/faststart) to install, grant access, and finish your first migration.
- Want to know what each badge means? Read [Badges and states](/docs/badges).
- Curious why some directories use mount migration? Read [Data migration](/docs/datamigrae/baseinfo).
