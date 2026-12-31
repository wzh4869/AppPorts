# Introduction

AppPorts is a free, open-source macOS tool for moving apps and data. It helps you put space-hungry apps, app data, and your own folders on external storage, while managing the local entries, reconnection, and restoration. You keep what you need and free up space on your Mac's internal drive.

::: figure The Overview page of AppPorts: drive status, migrated content, and items that need attention, all on one screen.
![AppPorts Overview](image:interface-overview)
:::

Apps and data can move independently. For example, you can move only one large app, or keep the app on the Mac and move only the data directories it supports. Different content has different limits, and AppPorts offers the actions that fit the selected items.

Before you use AppPorts, read [Boundaries & Consensus](/docs/consensus) to learn what it can and cannot do, and why you should keep backups first.

## How to use these docs {#reading}

These docs are for people who use AppPorts day to day: preparing, migrating, restoring, and handling problems. The sidebar has seven groups:

| What you want to do | Where to go |
| --- | --- |
| Use AppPorts for the first time, from installing to the first migration | Start: [Quick start](/docs/faststart) |
| Learn what each page and button does, or finish one specific task | Guides: [Tour the interface](/docs/interface), [Move applications](/docs/core), [Move data](/docs/datamigrae/operation), [Restore, reconnect and unlink](/docs/restore), [External drives and daily use](/docs/storage-guide), [Settings and permissions](/docs/settings) |
| Understand the reasons and limits behind the buttons | Learn more: [Application migration](/docs/migration-strategy/portal), [Data migration](/docs/datamigrae/baseinfo), [Badges and states](/docs/badges) |
| Read about the experiments and the tradeoffs behind the methods | Blog: [Articles](/docs/blog/overview) |
| Handle a warning or look up an unfamiliar term | Help and support: [Questions and troubleshooting](/docs/faq), [What the destination cannot store](/docs/storage-capabilities), [Glossary](/docs/glossary) |
| See what changed in each version, sponsor, or contribute | Project: [Changelog](/docs/changelog), [Sponsor](/docs/sponsor), [Contributing](/docs/contributing) |
| Look up an approach that has been retired | Historical features: [Archive index](/docs/archive/overview) |

These docs follow the latest interface and behavior, including development changes that have not shipped in a public release yet. See the [Changelog](/docs/changelog) for released versions, and pay attention to the version notes in the text when you use an older build.

You can also read [AppPorts on DeepWiki](https://deepwiki.com/wzh4869/AppPorts) to learn more about the project. For where AppPorts came from, see the [author's blog post](https://www.shimoko.com/p/appports/).

## AppPorts' product philosophy {#philosophy}

| Principle | What it means for you |
| --- | --- |
| Familiar experience | Keep the ways of opening apps you already know, so an app on the external drive still launches from its local entry. |
| Stable strategies | Prefer methods that have been verified; when data, permissions, or a destination conflict cannot be confirmed, explain the problem first. |
| Low system overhead | Avoid unnecessary background work; disk maintenance and the application update guardian run on events and actual state, and both can be turned off in Settings. |
| International access | Make AppPorts usable in more languages and keep improving the translations. |
| Accessibility | Support interface controls, status information, and assistive technologies. |

These principles also mean keeping the choice with you: someone who only moves apps does not need to study container data first, and when mount conditions are not met, the data can simply stay on the Mac. Moved content still depends on the external drive, and important data still needs a backup.

## Before you start {#before-start}

Decide whether you are moving the app itself or the app's data, then check the external drive and the permissions. AppPorts does not turn unsupported directories into migratable ones, and it cannot promise that every app works as usual on every storage device.

::: figure The App Migration page: Local Apps on the left and External Drive on the right; the sidebar groups content into six pages.
![App Migration page](image:interface-apps)
:::

Continue with [Boundaries & Consensus](/docs/consensus) · [Quick start](/docs/faststart) · [External drives and daily use](/docs/storage-guide) · [Privacy policy](/docs/privacy) · [Licenses](/docs/licenses)
