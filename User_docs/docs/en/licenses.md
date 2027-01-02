# Licenses

AppPorts and its documentation use the following projects. Follow each project's license when using or distributing it.

## AppPorts {#section-1}

AppPorts is licensed under the [GNU General Public License v3.0 or later](https://github.com/wzh4869/AppPorts/blob/main/LICENSE) (`GPL-3.0-or-later`). Copyright © 2025–2027 AppPorts Contributors; the app icon was created by this project. The full GNU GPLv3 license text ships with the app; its source copy is `LICENSE` at the repository root. The "GNU General Public License v3.0" link in the app's About window points to the same text in the repository.

::: figure In Copyright and License under About AppPorts, you can open GNU General Public License v3.0, the third-party license notices, and the privacy policy.
![Copyright and License in About](image:about-licenses)
:::

## Referenced third-party projects {#section-2}

Design ideas such as directory-size scanning and event-triggered update checks reference [Pearcleaner](https://github.com/alienator88/Pearcleaner) (for example, skipping Spotlight for directory size estimation and triggering update-log checks on file events). Pearcleaner is distributed under **Apache 2.0 with Commons Clause**, a source-available fair-code license rather than an OSI-approved open-source license.

AppPorts **does not include, copy, or reuse any Pearcleaner source code**; directory size traversal is independently implemented in Swift using `getattrlistbulk`. This entry serves solely as attribution and design-idea acknowledgement.

Leftover discovery boundaries and tiered default-selection safety ideas in external-app cleanup (such as preselecting rebuildable caches and app-identifier data while holding back browser profiles, game saves, and virtual machines, protecting independent CLI dotdirs, and keeping system-level paths read-only for review) reference [Mole](https://github.com/tw93/Mole). Mole's open-source CLI is released under the **GNU General Public License v3.0** (`GPL-3.0`).

AppPorts **does not include, copy, or reuse any Mole source code**; leftover scanning, surviving-copy guards, managed-data coordination, and Trash disposal are independently implemented in Swift on AppPorts' existing architecture. This entry serves solely as attribution and design-idea acknowledgement.

## Third-party code in the app {#third-party-code}

The icon dragging and panel placement in the Full Disk Access guide are adapted from [DogSC](https://github.com/laogou717/dogsc), at commit `567fd6ed3bf113227dcf3e815f87ce60f0b69497`. DogSC is released under the MIT License, copyright 2026 神烦老狗.

The complete MIT text ships with AppPorts and is kept in the repository at [AppPorts/Resources/DogSC-LICENSE.txt](https://github.com/wzh4869/AppPorts/blob/main/AppPorts/Resources/DogSC-LICENSE.txt). The "Open Source Licenses" link in the app's About window points to this page.

## Documentation site {#section-3}

| Project | Purpose | License |
| --- | --- | --- |
| [Fumadocs](https://github.com/fuma-nama/fumadocs) | Documentation interface, MDX, and search | MIT |
| [Next.js](https://github.com/vercel/next.js) | Routing and static export | MIT |
| [React](https://github.com/facebook/react) | UI components | MIT |
| [Tailwind CSS](https://github.com/tailwindlabs/tailwindcss) | Styling | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) | Documentation icons | ISC |
| [Mermaid](https://github.com/mermaid-js/mermaid) | Diagrams | MIT |
| [ZBSearch](https://github.com/micheleriva/zbsearch) | Local search | Apache-2.0 |

## In-app icons {#section-4}

AppPorts uses SF Symbols provided by macOS under Apple's SF Symbols terms.
