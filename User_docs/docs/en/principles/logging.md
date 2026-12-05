# Logs, Diagnostic Packages, and Privacy

**Local logs stay on your Mac by default and are never uploaded automatically.** When sharing troubleshooting details with developers or the community, use **Export Diagnostics Package** to generate a redacted `.zip` archive instead of sending raw local log files.

AppPorts separates troubleshooting data into three layers: **raw local logs** (plaintext for your own inspection), **exported diagnostic packages** (redacted by default for sharing), and **local token lookup maps** (stored privately with `0600` permissions on your Mac and never packed into the export).

## How AppPorts records logs {#how-logging-works}

AppPorts uses **dual-file `6:4` disk quota isolation** and **O(1) atomic rotation** so high-frequency scanning or directory-watcher noise never pushes days-old migration history and error context out of the log:

- **Main log (`AppPorts_Log.txt` plus rollover `AppPorts_Log.1.txt`)**: receives 60% of the total log limit (30% per file) for `INFO`, `WARN`, `ERROR`, `DIAG`, `DISK`, and `PERF` events, migration timings, and failure context.
- **Trace log (`AppPorts_Trace.txt` plus rollover `AppPorts_Trace.1.txt`)**: receives 40% of the total log limit (20% per file) for high-frequency `TRACE` diagnostics.

Quota management and concurrent writes follow these rules:

- **Size limits and Unlimited mode**: the default combined limit is `10 MB` (you can choose `1 / 2 / 5 / 10 / 20 / 50 / 100 MB` or **Unlimited** in Settings). When a volume reaches its limit, POSIX `rename` atomically rotates it to `.1.txt` without blocking the main thread. **Unlimited** skips all rotation and truncation on local log files.
- **Multi-process safety and system log mirroring**: the main app, disk maintenance agent, and application update guardian coordinate writes through `.AppPorts_Log.lock` (`flock`) and `O_APPEND` so background agents and the UI never overwrite each other. Events also mirror to macOS `os.Logger` (where Release builds mark free-form text `.private`).
- **Location and synchronized cleanup**: logs live in `~/Library/Application Support/AppPorts/` by default and can be moved or reset in **Settings → Logs & About → Log Settings** or the menu bar **Logs** menu. **Clear Log** asks for confirmation, moves files to the Trash where supported (falling back to direct deletion only when Trash is unavailable), and clears local token lookup maps together.

## What local logs and diagnostic packages record {#what-is-recorded}

| Category | Recorded | Never recorded |
| --- | --- | --- |
| Environment & state | AppPorts version and build, macOS version, chip model, memory capacity, UI language | Hardware serial numbers, hardware UUID, IDFA/IDFV, or tracking identifiers |
| Migration & mount steps | Key migration, mount, restore, and signing steps, phase timings, volume I/O metrics, diagnostic and system error codes | Administrator passwords (handled directly by the macOS dialog) or encrypted APFS volume passwords (stored only in login Keychain) |
| Per-file health summary on failure | Collected only on failing/blocked paths: `owner_role` (`current_user`, `root`, or `other_user`—never a username), BSD flags, ACL status, `is_dataless` (iCloud placeholder), and UTF-8 byte lengths of path and filename | Chat histories, database rows, or document contents |
| Cross-restart operation summaries | Up to 100 recent operation summaries persisted in `.AppPorts_Log.operations.json`, preserving failure context across restarts and background runs | Full local app inventory unless explicitly checked |

A standard exported diagnostic package (`.zip`) contains:

| File | Purpose | Privacy treatment |
| --- | --- | --- |
| `diagnostic-summary.json` / `diagnostic-summary.txt` | Export timestamp, OS and app summary, `export_id`, active `redaction_mode`, and inventory flag | Summary metadata only; no personal paths |
| `AppPorts_Log.share-safe.txt` | Chronological merge of `AppPorts_Log.1.txt` and `AppPorts_Log.txt` | Processed by the two-layer redaction pipeline |
| `AppPorts_Trace.share-safe.txt` | Chronological merge of `AppPorts_Trace.1.txt` and `AppPorts_Trace.txt` | Processed by the two-layer redaction pipeline |
| `recent-operations.json` | Up to 100 merged recent operation summaries | Structured path redaction applied |
| `recent-failures.json` | Up to 20 recent failure contexts | Structured path redaction applied |
| `app-inventory.json` | Local installed-app snapshot (**excluded by default**; included only if you check **Allow Including This Mac’s App List**) | Path segments redacted under the same export session |

## How diagnostic packages protect privacy {#privacy-protection}

The **Export Diagnostics Package** dialog offers **two export modes** and **two opt-in checkboxes** (both unchecked by default), and lets you confirm the save location before writing:

- **Default mode (personal paths and filenames hidden)**: `redaction_mode` is `share_safe_redacted_paths`, recommended for public GitHub Issues, group chats, or forums.
- **Opt-in full-path mode (check “Allow Including Full File Names and Subfolder Paths”)**: `redaction_mode` becomes `share_safe_full_paths`. Even when checked, AppPorts still forces redaction of your macOS username, external drive names, network share URLs, and hostnames.
- **Independent toggle “Allow Including This Mac’s App List”**: off by default; when unchecked, `app-inventory.json` is omitted.

Default redaction separates **what gets hidden** from **what stays visible for debugging** across every individual category:

**Privacy fields hidden by default** (these 12 categories are replaced automatically in default exports):

| Category | Coverage & redaction rule |
| --- | --- |
| macOS username | `/Users/<username>` in absolute paths becomes `/Users/<redacted-user>`; home prefixes normalize to `~/` |
| External drive name | `/Volumes/<volume>` becomes `/Volumes/<redacted-volume>`, and `drive_name` fields are redacted consistently |
| Custom `AppPorts-*` APFS volume names | Keeps the `AppPorts-` prefix, known safe words, and 6-hex hash suffix while mapping personal/custom segments to `<item_xxxx>` |
| Personal subfolders & document names | Non-standard subfolder and file names map to `<item_xxxx>` while preserving safe file extensions |
| Messaging account directories | WeChat `wxid_...`, QQ/WeCom numeric accounts, and legacy 32-hex account directories map to `<account_xxxx>` |
| Relative paths & bare filenames in errors | `relative_path`, `error_file_path`, and trailing paths inside copy, permission, or verification errors are redacted segment by segment |
| Task titles & item names | `task_title` (keeping category prefixes such as `Group Containers: `) and `item_name` reuse the matching `<item_xxxx>` token |
| Network share URLs | `smb://`, `afp://`, `cifs://`, and `nfs://` addresses become `<protocol>://<redacted-share>` |
| Local & LAN hostnames | `*.local` names and detected local hostnames become `<redacted-host>` |
| `file://` URLs | Percent-encoded paths are decoded first and then redacted segment by segment as `file:///Users/<redacted-user>/...` |
| Embedded escaped JSON paths | Escaped JSON paths such as `\/Users\/...` and `\/Volumes\/...` inside command output or logs are redacted segment by segment |
| `diskutil` plist & custom log names | `VolumeName`, `IORegistryEntryName`, and `Name` entries in `diskutil` XML output plus non-standard log filenames in custom folders |

**Debugging clues intentionally kept** (non-identifying context that helps pinpoint root causes):

| Retained item | Purpose & examples |
| --- | --- |
| Standard directory skeletons | `/Applications`, `~/Documents`, `~/Library/Containers/.../Data/...`, and common tool roots (`.npm`, `.gradle`, `.cargo`, `.ollama`, etc.) to show which layer failed |
| App names & container Bundle IDs | `.app` bundle names (with standard internal structure such as `Contents/MacOS/...`) and container IDs (such as `com.tencent.xinWeChat`) |
| File extensions | Safe extensions such as `.xlsx`, `.pdf`, or `.db-wal` to identify lock files or large media types |
| System special filenames | Fixed system files such as `.DS_Store`, `._*`, `.icloud`, `Info.plist`, `PkgInfo`, and `CodeResources` |
| Technical naming trait tags | Appends trait-only markers to `<item_xxxx>` when a hidden name exceeds 180 UTF-8 bytes or contains NFD normalization, control chars, special symbols, or leading/trailing spaces |

Each export creates an ephemeral random salt in memory (never written to disk) so every occurrence of the same directory, file, or account within one archive maps consistently to the same `<item_xxxx>` or `<account_xxxx>` token across logs, operation summaries, and failure records—while two separate exports can never be correlated with each other.

Examples using fictional log entries:

| Raw log entry | Default diagnostic output |
| --- | --- |
| `/Volumes/WorkDrive` | `/Volumes/<redacted-volume>` |
| `AppPorts-ClientDocs-3f9a2c` | `AppPorts-<item_7b3e>-3f9a2c` |
| `/Users/alex/Library/Containers/com.tencent.xinWeChat` | `/Users/<redacted-user>/Library/Containers/com.tencent.xinWeChat` |
| `~/Documents/2026-review.xlsx` | `~/Documents/<item_9c12>.xlsx` |
| `xwechat_files/wxid_8f2k3m9x1q` | `xwechat_files/<account_4f7a>` |
| `smb://192.168.1.8/share` / `MacBook-Pro.local` | `smb://<redacted-share>` / `<redacted-host>` |
| `file:///Users/alex/tax.pdf` | `file:///Users/<redacted-user>/<item_c41d>.pdf` |
| `{"src":"\/Users\/alex\/Photos"}` | `{"src":"\/Users\/<redacted-user>\/<item_2a9f>"}` |

## Looking up redacted tokens locally {#token-lookup}

If a maintainer replies that a problem occurred at `~/Documents/<item_9c12>.xlsx`, you do not need to dig through raw logs to figure out which file that token represents:

- **Where the map lives**: each default-redacted export saves its private lookup map to `~/Library/Application Support/AppPorts/DiagnosticMaps/<export_id>.json` (`0700` directory, `0600` file). It is **never written to your chosen export destination or `.zip` package**.
- **Retention**: AppPorts keeps up to the 10 most recent default-redacted maps and trims older ones automatically; running **Clear Log** clears all stored maps at the same time.
- **How to use it**: open **Logs → Look Up Redacted Token…** from the menu bar, paste a single token (such as `<item_9c12>`) or a full redacted line, and AppPorts resolves the real local path (checking the newest export first) with one-click **Show in Finder**, copy, and manual clear controls. Hidden directories, dangling symlinks, and permission-blocked folders are distinguished cleanly, falling back to the nearest accessible parent folder when needed.

## Capabilities and boundaries {#capabilities-and-boundaries}

This design lets you share migration stalls, permission/flag blocks, iCloud placeholders, APFS mount errors, and background agent failures without exposing personal document names or account IDs, with five explicit boundaries:

1. **Raw local logs are not redacted**: `AppPorts_Log.txt` and `AppPorts_Trace.txt` stay in plaintext on your Mac for direct local inspection. Always share an exported diagnostic package, not raw logs.
2. **Rule-based redaction cannot guarantee 100% coverage of arbitrary third-party free text**: AppPorts combines schema-aware key redaction with full-text pattern sweeps, yet an unexpected non-standard message from an external tool could still slip through—do a quick scan before posting publicly.
3. **Export tail limits**: even when local logging is set to **Unlimited**, exported packages copy only the latest `16 MB` of the main log and `8 MB` of the trace log to keep archives practical without modifying or truncating your local files.
4. **No automatic upload and no retroactive logs**: if logging was turned off, past actions cannot be recovered retroactively; once local maps rotate past 10 exports or get cleared, tokens from older archives can no longer be resolved locally.
5. **App names and Bundle IDs remain visible by default**: keeping `.app` names and container Bundle IDs lets maintainers see which app failed; if even the list of apps involved is sensitive, inspect the package or share it privately.

## Practical workflow and related reading {#next-steps}

When troubleshooting a migration or mount issue:

1. Note your macOS version, AppPorts version, the action you took, and any on-screen error message.
2. Choose **Logs → Export Diagnostics Package...** from the menu bar (or **Export Diagnostics Package** in Settings → Logs & About) with the default redaction options.
3. Skim the exported archive quickly to confirm it meets your privacy expectations before posting.
4. If a maintainer points to an `<item_xxxx>` or `<account_xxxx>` token, open **Logs → Look Up Redacted Token…** to jump straight to that file on your Mac.

Related pages: [Settings & Permissions · Log Settings](/docs/settings#logs), [Privacy Policy · Diagnostic Packages](/docs/privacy#section-8), [Questions & Troubleshooting · Reporting a Problem](/docs/faq#feedback).
