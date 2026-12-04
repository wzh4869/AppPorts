# Contributor guide

Thank you for your interest in AppPorts. Contributions are welcome, whether fixing bugs, improving documentation, or adding features.

## Before you start {#section-1}

1. Search existing [Issues](https://github.com/wzh4869/AppPorts/issues) for duplicates.
   Discuss significant feature changes in an [Issue](https://github.com/wzh4869/AppPorts/issues) first, or join the [QQ group (384270587)](https://qm.qq.com/q/BhhRJ2rDz4) to discuss them with the group owner. After a group discussion, the group owner publishes the conclusions in an Issue.
2. Fork and clone the project.
3. Create a feature (`feat/your-feature`) or fix (`fix/your-fix`) branch from `main`.

- The app runs on macOS 12 or later; this is not the minimum development environment. Development needs full Xcode, not just Command Line Tools, and the test toolchain must support Swift Testing. Prefer the Xcode used by current CI; find its exact version in the Actions Build environment log. The repository does not yet declare a verified minimum Xcode version.
- Open `AppPorts.xcodeproj`, select the shared `AppPorts` scheme and My Mac. The app does not use Swift Package Manager or third-party Swift dependencies. The unsigned command-line checks below need no release certificate; grant permissions for the operations you exercise when running locally.
- Check the active toolchain with `xcodebuild -version`. If Xcode is outside the default location, set `DEVELOPER_DIR` in your terminal, for example:

```bash
export DEVELOPER_DIR="/Volumes/<external-volume>/Applications/Xcode.app/Contents/Developer"
```

## Development approach {#section-2}

### Vibe coding {#section-3}

AppPorts accepts AI-assisted development with tools such as Cursor, GitHub Copilot, and Claude. These tools can improve productivity, but **the contributor remains responsible for code quality and correctness**.

- **AI assistants must follow the root `CLAUDE.md`**, which defines coding guidelines, safety boundaries, build commands, and workflow. Explicitly ask the assistant to read it first if it does not do so automatically.
- Review generated code yourself for consistency with the project style.
- AI does not replace understanding macOS behavior. Manually validate filesystem, signing, and permission logic.
- **Core-feature changes**, including migration strategies, data migration, and code signing, follow the same discussion process and require confirmation before development.

### Code style {#section-4}

- Follow Swift conventions and the existing project style.
- Write clear Swift documentation comments for complex logic.
- Use `LocalizedStringKey` APIs for SwiftUI literals and `.localized` for AppKit/API strings.

## Testing requirements {#section-5}

::: warning PRs must pass the Release build
CI requires the compilation smoke check. Focused tests provide advisory feedback and are not automated PR merge gates.
:::

**Separate merge gates from verification responsibilities:** the automated PR merge gate remains the Release build. External contributors are encouraged to run tests for affected modules and report passed, failed, skipped, or not-run checks and reasons in the PR. AI assistants must also follow `CLAUDE.md`: run the relevant tests when changing a module with existing coverage. Advisory means CI does not block merging; investigate and explain whether failures relate to the change.

Run the full suite on a disposable macOS runner; some integration tests register temporary apps with Launch Services. Do not run tests with `sudo` or set `APPPORTS_TEST_EXTERNAL_ROOT` or `APPPORTS_RENDER_UI_OUTPUT` in CI. Use dedicated test data for real external-drive experiments and distinguish them from default automated checks.

### Required: compilation smoke check {#section-6}

Every PR must pass a Release build in Xcode. This is a hard merge requirement:

```bash
xcodebuild clean build \
  -scheme "AppPorts" \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_ENTITLEMENTS="" \
  CODE_SIGNING_ALLOWED=NO
```

### As applicable: relevant module tests {#section-7}

Test suites expand as features evolve, so this guide intentionally avoids maintaining a hardcoded list of suite names. When a PR modifies a module, find the matching `*Tests` suites under `AppPortsTests/` for that module and affected callers and run them as needed (for example, `LocalizationAuditTests` for user-facing copy changes, or running timing checks separately when changing subprocess deadlines):

```bash
xcodebuild test \
  -scheme "AppPorts" \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath build \
  -only-testing:"AppPortsTests/<TestSuiteName>" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_ENTITLEMENTS="" \
  CODE_SIGNING_ALLOWED=NO
```

### CI and full validation {#section-12}

CI runs the full `AppPortsTests` target on a disposable macOS runner in separate app-regression, process-timing, and localization steps. All remain advisory on PRs; a green advisory job does not guarantee every test passed, so inspect the `Tests (Advisory)` step summary and `.xcresult` artifacts (retained for five days). New commits cancel older checks for the same PR. After merging to `main`, app regression and process timing must pass, localization remains advisory, and CI builds and validates the unsigned Release app.

The [shared CI script](https://github.com/wzh4869/AppPorts/blob/main/.github/scripts/run-xcode-check.sh) is the single source of truth for full CI commands. Before advancing `main` after changes to shared copy, scan, or transfer primitives, complete the full isolated-runner validation required by `CLAUDE.md`.

## Localization {#section-13}

- **Completing all languages is optional**: external contributors do not have to translate every supported language in a PR, as long as code integrates properly with the localization system (add new keys to `AppPorts/Localizable.xcstrings`, use `.localized` for AppKit/API copy, use format keys for dynamic text, and keep the language list in `AppLanguageCatalog`).
- If translations are left incomplete, briefly note the affected copy, fallback display, and follow-up plan in the PR. Do not hide missing translations by copying English, deleting audit assertions, or broadening exemptions. AI assistants confirm the translation scope with the maintainer as required by `CLAUDE.md`.
- **If you choose to add or update translations, never break the original key order**: edit only the relevant keys and translations incrementally in `AppPorts/Localizable.xcstrings`, and **do not reorder or re-sort existing keys**, which creates noisy diffs and merge conflicts. After copy changes, inspect the rendered `zh-Hans` and `en` UI where possible.

See [LOCALIZATION.md](https://github.com/wzh4869/AppPorts/blob/main/LOCALIZATION.md)

## Commit conventions {#section-14}

- Discuss significant feature changes in an [Issue](https://github.com/wzh4869/AppPorts/issues) first, or join the [QQ group (384270587)](https://qm.qq.com/q/BhhRJ2rDz4) to discuss them with the group owner. After a group discussion, the group owner publishes the conclusions in an Issue.
- Keep each PR focused on one problem or feature.
- Recommended commit prefixes: `feat:` for features, `fix:` for bugs, `docs:` for documentation, `refactor:` for restructuring, and `test:` for testing.

**Decision notes:** Non-trivial changes (behavior, architecture, cross-file contracts, process/tooling, test strategy, or storage formats) require a decision note in the same commit / PR as the code. Search existing decisions in `.agents/notes/` first; update facts in their owning note and follow the [vendored skill](https://github.com/wzh4869/AppPorts/blob/main/.claude/skills/write-notes-like-deepseek/SKILL.md) for new tradeoffs. Mechanical edits are exempt. Keep notes only in `.agents/notes/`, not `User_docs`; the skill owns format, lifecycle, and the three validation commands. Link the note in the PR or explain why it is not applicable.

## Submit a PR {#section-15}

1. Base your branch on the latest `main`.
2. Push to your fork.
3. Open a Pull Request targeting AppPorts' `main` branch.
4. Complete required fields in the PR template.
5. Wait for CI and code review.

```mermaid
flowchart TB
    A["Branch from main"]
    B["Make and verify the change"]
    C["Open a PR to main with test results"]
    D["Check CI and respond to review"]
    A --> B
    B --> C
    C --> D
```

::: tip Help review move smoothly
- Keep each PR focused on one issue or feature.
- Report testing accurately in the template.
- Include screenshots for UI changes.
:::

The root [CONTRIBUTING.md](https://github.com/wzh4869/AppPorts/blob/main/CONTRIBUTING.md) is the contribution-workflow entry point. When changing shared rules, synchronize its Chinese and English sections, the site's Simplified Chinese / Traditional Chinese / English guides, and affected PR-template fields. `AGENTS.md` / `CLAUDE.md` govern AI execution, `User_docs/README.md` owns site-operation details, and the vendored skill owns note conventions.

## Welcome contribution areas {#section-16}

- Stability and performance of core logic such as `AppScanner`.
- UI/UX improvements, especially native macOS behavior.
- Keeping Simplified Chinese, Traditional Chinese, and English documentation complete and synchronized.

For documentation-site changes, first read [User_docs/README.md](https://github.com/wzh4869/AppPorts/blob/main/User_docs/README.md) and [User_docs/AGENTS.md](https://github.com/wzh4869/AppPorts/blob/main/User_docs/AGENTS.md). In `User_docs`, use a compatible Node.js LTS and run `npm ci` and `npm run docs:dev`; refresh edited Markdown with `npm run docs:prepare`. Before submitting, run `npm run docs:build`, `npm run docs:typecheck`, and `npm run docs:check` in that order.

Keep Simplified Chinese source, Traditional Chinese, and English translations synchronized, including chapter IDs and their order. Do not edit or commit generated `.content/`, `public/`, `.next/`, or `out/`. Inspect changed pages in all three languages on desktop and mobile; for site-function changes also check search, themes, language switching, and Markdown export. Validate documentation-only contributions with documentation checks, app-source changes with the app build and relevant tests, and app translations with localization auditing and display checks. Building does not publish the site.
