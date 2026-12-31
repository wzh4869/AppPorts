# AppPorts documentation

This directory contains the standalone Fumadocs documentation site. It maintains Simplified Chinese, Traditional Chinese, and English. It does not depend on the former documentation framework or online translations.

## Develop and preview

Use a supported Node.js LTS release compatible with Next.js (Node 22.13+ or Node 24 recommended).

```sh
npm ci
npm run docs:dev
```

The development site listens on `http://127.0.0.1:4173`. Markdown is generated at startup; after editing source Markdown, run `npm run docs:prepare` to refresh the generated content.

To inspect the production export:

```sh
npm run docs:build
npm run docs:typecheck
npm run docs:check
npm run docs:preview
```

Stop the development server before starting the production preview on the same port. `docs:check` requires a fresh build. It verifies all 96 articles and three homepages, chapter IDs, links, metadata, portable Markdown, the navigation contract, registered WebP images, removed routes, and public assets.

## Content and routes

| Language | Source | Homepage | Articles |
| --- | --- | --- | --- |
| Simplified Chinese | `docs/*.md` and topic subdirectories | `/` | `/docs/<slug>` |
| Traditional Chinese | `docs/zh-Hant/` | `/zh-Hant` | `/zh-Hant/docs/<slug>` |
| English | `docs/en/` | `/en` | `/en/docs/<slug>` |

Each language contains the same 32 articles, all listed in the sidebar, grouped into 开始, 指南, 深入了解, 博客, 帮助与支持, 项目, and 历史功能归档. `config/docs-navigation.json` defines their shared order. `config/locales.json` contains navigation, interface text, and descriptions. Simplified Chinese is the content baseline; update both translations alongside it.

Guide pages lead with actions: one sentence on what the page helps you do, a short checklist, then a `::: steps` block whose `::: step 标题` entries each describe a single action with one screenshot. Background and limits belong in `::: details 深入了解` blocks or in the 深入了解 pages. Wrap a screenshot in `::: figure 图注 | markers x,y;x,y` (markers optional, percentages 0–100) with exactly one image inside; `::: tip`, `::: info`, `::: warning`, `::: danger`, and `::: details` stay available. Screenshots are captured from the real app in each language, compressed to WebP, served from the Dogecloud CDN, and registered in `config/images.json` (`url`, `width`, `height`, `bytes`, `locale`, `scene`, optional `variant`); `docs:check` rejects unregistered images, non-WebP images, and legacy cloud-drive links.

Keep explicit `{#chapter-id}` markers identical and in the same order across translations. Author language-neutral `/docs/<slug>#chapter-id` links in Markdown; preparation localizes them for each language. Keep experimental dates, app/build versions, measurements, failed cases, and evidence limitations. Do not publish private conversations, account identifiers, or personal paths. Translate visible diagram labels while preserving syntax, paths, and identifiers.

The generator rejects missing pages and mismatched chapters. Generated `.content/`, `public/`, `.next/`, and `out/` must not be edited or committed. Portable article Markdown is exported to `/docs-md/<locale>/<slug>.md`. Language switching stays on the corresponding local article and chapter; search uses the current language.

## Deploy the static export

Publish the complete, freshly built `out/` directory as the documentation site's root. No Node server or old site is needed at runtime. Serve extensionless canonical paths from their generated `.html` files, and return `404.html` with HTTP status 404 for missing paths. For example, an nginx static location can use:

```nginx
location / {
    try_files $uri $uri.html $uri/ =404;
}
error_page 404 /404.html;
```

Do not configure a single-page-app fallback to `index.html`, old `.html` aliases, language fallback redirects, or redirects for merged articles. Japanese, Korean, German, French, and Spanish are retired. Their routes and former site entry points intentionally return 404. Existing app versions containing those old help links need a future app update to use canonical paths.

Replace the previous deployment's file set rather than overlaying new files while retaining old pages. Invalidate the hosting cache as appropriate. Keep these public root endpoints available: `/sponsors.json`, `/latest.json`, and `/logo.png`. Sponsor data comes from the repository-root `sponsors.json`; other static resources come from `docs/public/`.

Before publishing, check all three languages on desktop and mobile, search, language switching with a chapter hash, theme switching, and Markdown actions. Confirm an old path such as `/core.html`, a retired language path, and `/docs/research/unplug-test` return a real 404. GitHub source links target `main`, so new source files must be present there when the site is published.

The static build is deployable; running these commands does not publish it automatically.
