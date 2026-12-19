# Data migration

Apps usually look for data at a fixed location. AppPorts must do more than copy files elsewhere: the app still needs to find them after the move.

## Ordinary directories: symbolic link or volume mount {#symlink}

For eligible ordinary directories, AppPorts offers two carriers. **Symlink Migration** moves data to external storage and leaves a symbolic link at the original location; access through that location follows the link to the external data. **Volume Mount** creates an APFS volume on the external drive and mounts it at the original directory, so the path stays unique; access through that location reads the volume's contents directly. An APFS external drive creates a native APFS volume directly; non-APFS external drives and network shares are automatically carried by a [sparse disk image](/docs/storage-guide#sparse-disk-image).

::: figure The main Migrate button picks the carrier automatically from the destination storage; the other method is tucked into the drop-down menu on the right.
![Choose the carrier](image:data-method)
:::

Tool caches, some application-support files and custom folders can choose either method as needed, subject to checks. A symbolic link depends on its target remaining in place, so moving external data manually can break the link. Volume Mount creates a native APFS volume on APFS drives and automatically uses a sparse disk image on non-APFS drives and network shares; volumes cannot be created on encrypted disks yet (Cannot create volumes on encrypted disks), and one directory maps to only one volume. For steps, see [Ordinary directories: symbolic link or volume mount](/docs/datamigrae/operation#linked).

## Container data: mount migration {#mount}

Some apps store data in system-managed containers. Containers have access restrictions; leaving a link at the original path does not necessarily let the app access any target that link names.

```mermaid
flowchart TB
    A["Original folder path"]
    B["Link points to external folder"]
    E["An ordinary directory can also attach an external APFS volume or sparse disk image"]
    C["Original container data path"]
    D["External data volume or sparse disk image mounted here"]
    A --> B
    A --> E
    C --> D
```

For eligible container data directories, AppPorts creates a dedicated APFS data volume on the external drive (a native APFS volume on APFS drives, or an APFS volume inside a sparse disk image on non-APFS drives and network shares), copies the data into it and attaches that volume at the original directory. The app continues to use the same path. This is **mount migration**. Container data uses this method by default; ordinary directories, tool directories and custom folders can choose between a symbolic link and Volume Mount themselves.

| Comparison | Link migration | Mount migration |
| --- | --- | --- |
| What remains at the original location | A link to an external location | A directory where the external data volume is attached |
| Typical use | Tool directories, custom folders and eligible ordinary data | Container data that passes the checks, plus ordinary directories that explicitly choose Volume Mount |
| External storage requirements | Depend on content and filesystem capabilities | APFS drives create native APFS volumes; non-APFS drives and network shares automatically use a sparse disk image; volumes cannot be created on encrypted disks |
| Does it automatically re-sign the app? | Current migration does not automatically re-sign | Replacing the app signature is unnecessary |

## Why the whole container cannot simply move {#structure}

Containers hold both application data and structures macOS requires to remain intact. Changing protected structure can prevent launch even when copying and mounting succeed.

AppPorts may therefore display a directory without offering migration. Visibility does not establish eligibility. Do not bypass protection through a custom-folder selection. See [why some container directories cannot move](/docs/blog/data-migration-boundaries#starting-point).

## What else is needed for success {#access}

Access also depends on the drive being online, system authorization and the app's own behavior. AppPorts having permission to move data does not grant the app permission to read external storage.

After migration, check the state, open the app, and verify existing content and saving. Keep a separate backup of important data. Copy verification cannot guarantee that every background program has stopped changing the source.

Related: [migration steps](/docs/datamigrae/operation), [mount and authorization experiments](/docs/blog/why-mount-and-apfs#mount-experiment), [classic mode](/docs/classic-mode), and the [glossary](/docs/glossary).

Further reading: [why AppPorts uses mounts and APFS](/docs/blog/why-mount-and-apfs), and [data-directory boundaries](/docs/blog/data-migration-boundaries).
