import assert from 'node:assert/strict';
import { readFile, access, stat } from 'node:fs/promises';
import path from 'node:path';
import { convert, portableMarkdown } from './prepare-fumadocs.mjs';
import { onRequest as latestEdgeHandler } from '../edge-functions/latest.json.js';

const root = path.resolve(import.meta.dirname, '..');
const out = path.join(root, 'out');
const pages = JSON.parse(await readFile(path.join(root, '.content/manifest.json'), 'utf8'));
const navigation = JSON.parse(await readFile(path.join(root, 'config/docs-navigation.json'), 'utf8'));
const catalogs = JSON.parse(await readFile(path.join(root, 'config/locales.json'), 'utf8'));
const locales = ['zh-Hans', 'zh-Hant', 'en'];
const prefix = locale => locale === 'zh-Hans' ? '' : `/${locale}`;
const url = (locale, slug) => `${prefix(locale)}/docs/${slug}`;
const exists = async file => { try { return (await stat(file)).isFile(); } catch { return false; } };
const cache = new Map();
async function html(file) {
  if (!cache.has(file)) cache.set(file, await readFile(path.join(out, file), 'utf8'));
  return cache.get(file);
}
const expected = [...navigation.main.flatMap(entry => entry.children ?? [entry]).map(entry => entry.slug), ...navigation.auxiliary].sort();
const images = JSON.parse(await readFile(path.join(root, 'config/images.json'), 'utf8'));
assert.equal(expected.length, 32);
assert.equal(pages.length, 96);
for (const locale of locales) {
  assert.deepEqual(pages.filter(page => page.locale === locale).map(page => page.slug).sort(), expected);
  for (const group of ['text', 'provider', 'descriptions']) {
    assert.deepEqual(Object.keys(catalogs[locale][group]).sort(), Object.keys(catalogs['zh-Hans'][group]).sort(), `Incomplete ${locale} ${group}`);
    assert.ok(Object.values(catalogs[locale][group]).every(value => typeof value === 'string' && value.trim()), `Empty ${locale} ${group}`);
  }
}
const failures = [];
const routes = [
  ...locales.map(locale => ({ locale, url: prefix(locale) || '/', file: locale === 'zh-Hans' ? 'index.html' : locale + '.html' })),
  ...pages.map(page => ({ ...page, file: page.url.slice(1) + '.html' })),
];
for (const route of routes) {
  const body = await html(route.file);
  assert.ok(body.includes(`<html lang="${route.locale}"`), `Wrong HTML language: ${route.url}`);
  assert.ok(!body.includes(':::'), `Unconverted container: ${route.url}`);
  assert.ok(!body.includes('/d/openlist/'), `Legacy cloud image link: ${route.url}`);
  for (const [, src] of body.matchAll(/<img\b[^>]*\bsrc="([^"]+)"/g)) {
    if (!/^https?:/.test(src)) continue;
    const name = new URL(src.replaceAll('&amp;', '&')).pathname.split('/').pop();
    assert.ok(name.endsWith('.webp') && Object.hasOwn(images, name), `Unregistered image ${src}: ${route.url}`);
  }
  assert.ok(body.includes(`rel="canonical" href="https://docs-appports.shimoko.com${route.url === "/" ? "" : route.url}"`), `Wrong canonical: ${route.url}`);
  for (const locale of locales) {
    const alternate = route.slug ? url(locale, route.slug) : prefix(locale) || '/';
    assert.ok(body.includes(`hrefLang="${locale}" href="https://docs-appports.shimoko.com${alternate === "/" ? "" : alternate}"`), `Wrong hreflang: ${route.url}/${locale}`);
  }
  if (route.slug) {
    const sidebar = body.match(/<aside\b[^>]*id="nd-sidebar"[^>]*>[\s\S]*?<\/aside>/)?.[0];
    assert.ok(sidebar, `Missing sidebar: ${route.url}`);
    const introLink = `href="${url(route.locale, 'AppPorts')}"`;
    const consensusLink = `href="${url(route.locale, 'consensus')}"`;
    assert.ok(sidebar.includes(consensusLink), `Missing consensus sidebar link: ${route.url}`);
    assert.ok(sidebar.indexOf(introLink) >= 0 && sidebar.indexOf(introLink) < sidebar.indexOf(consensusLink), `Consensus must follow AppPorts: ${route.url}`);
    const sponsorLink = `href="${url(route.locale, 'sponsor')}"`;
    const contributorLink = `href="${url(route.locale, 'contributing')}"`;
    assert.ok(sidebar.includes(contributorLink), `Missing contributor sidebar link: ${route.url}`);
    assert.ok(sidebar.indexOf(sponsorLink) >= 0 && sidebar.indexOf(sponsorLink) < sidebar.indexOf(contributorLink), `Contributor must follow sponsor: ${route.url}`);
  } else {
    const footer = body.match(/<footer\b[\s\S]*?<\/footer>/)?.[0];
    assert.ok(footer?.includes(`href="${url(route.locale, 'contributing')}"`), `Missing contributor footer link: ${route.url}`);
  }
  const current = new URL(route.url, 'https://docs.test');
  for (const [, raw] of body.matchAll(/<(?:a|link)\b[^>]*\bhref="([^"]+)"/g)) {
    if (/^(?:mailto:|tel:|data:)/.test(raw)) continue;
    const target = new URL(raw.replaceAll('&amp;', '&'), current);
    if (target.origin !== current.origin) continue;
    const pathname = decodeURIComponent(target.pathname).replace(/^\//, '');
    const candidates = pathname ? [pathname, pathname + '.html', pathname + '/index.html'] : ['index.html'];
    let destination;
    for (const candidate of candidates) if (await exists(path.join(out, candidate))) { destination = candidate; break; }
    if (!destination) { failures.push(`${route.url}: missing ${raw}`); continue; }
    if (target.hash && destination.endsWith('.html')) {
      const id = decodeURIComponent(target.hash.slice(1));
      if (!(await html(destination)).includes(`id="${id}"`)) failures.push(`${route.url}: missing anchor ${raw}`);
    }
    if (target.pathname.includes('/docs/') && !target.pathname.startsWith(`${prefix(route.locale)}/docs/`)) {
      // Language choices are the only links allowed to leave the current locale.
      if (!locales.some(locale => target.pathname === url(locale, route.slug ?? 'AppPorts'))) failures.push(`${route.url}: cross-language link ${raw}`);
    }
  }
}
for (const page of pages) {
  const markdown = await readFile(path.join(out, 'docs-md', page.locale, page.slug + '.md'), 'utf8');
  assert.ok(!/<(?:SponsorList|Mermaid|Callout|Steps|Step|Figure)\b/.test(markdown), `Non-portable Markdown: ${page.url}`);
  assert.ok(!markdown.includes('/d/openlist/'), `Legacy cloud image link: ${page.url}`);
  assert.ok(markdown.startsWith('# ' + page.title), `Wrong exported title: ${page.url}`);
  const rendered = await html(page.url.slice(1) + '.html');
  for (const id of page.headings) assert.ok(rendered.includes(`id="${id}"`), `Missing heading: ${page.url}#${id}`);
  assert.ok(!/<(?:figcaption|p><em)[^>]*>旧版 AppPorts/.test(rendered), `Outdated "旧版 AppPorts" caption: ${page.url}`);
  const canonical = pages.find(item => item.locale === 'zh-Hans' && item.slug === page.slug);
  assert.deepEqual(page.headings, canonical.headings, `Chapter mismatch: ${page.url}`);
  if (page.slug === 'interface') assert.ok(rendered.includes('docs-figure'), `Interface page must use figures: ${page.url}`);
  if (page.slug === 'faststart') assert.ok(rendered.includes('fd-steps'), `Quick start must use steps: ${page.url}`);
  if (page.slug === 'sponsor') {
    for (const value of ['a@shimoko.com', '350', '0.63', 'ฅฅฅฅ', '南极风🔒🔐（唐山锁之家）', '100', '非常好用', '好软件']) {
      assert.ok(markdown.includes(value), `Sponsor export missing ${value}: ${page.url}`);
    }
    for (const value of ['sponsor-card', '非常好用', '好软件']) {
      assert.ok(rendered.includes(value), `Sponsor page missing ${value}: ${page.url}`);
    }
  }
  if (page.slug === 'AppPorts') for (const link of ['https://deepwiki.com/wzh4869/AppPorts', 'https://www.shimoko.com/p/appports/']) assert.ok(markdown.includes(link));
  if (page.slug === 'migration-strategy/portal') assert.ok(markdown.includes('```mermaid'));
}
for (const retired of ['ja', 'ko', 'de', 'fr', 'es']) {
  await assert.rejects(access(path.join(root, 'docs', retired)));
  await assert.rejects(access(path.join(out, retired)));
}
for (const retired of ['docs/.vitepress', 'config/legacy-links.json', 'config/language-links.json', 'lib/legacy-links.mjs', 'components/legacy-redirect.tsx', 'scripts/export-legacy-paths.mjs']) await assert.rejects(access(path.join(root, retired)));
for (const slug of [...expected, 'why-apfs', 'limitations', 'logging', 'troubleshooting']) assert.ok(!await exists(path.join(out, slug + '.html')), `Old root alias still exported: ${slug}`);
for (const slug of ['research/sandbox-symlink', 'research/sandbox-mountpoint', 'research/unplug-test', 'research/prelogin-mount', 'research/container-structure', 'research/data-integrity', 'why-apfs', 'limitations', 'logging', 'troubleshooting']) {
  for (const locale of locales) assert.ok(!await exists(path.join(out, prefix(locale), 'docs', slug + '.html')), `Retired route exported: ${locale}/${slug}`);
}
const articles = navigation.main.flatMap(entry => entry.children ?? [entry]);
assert.deepEqual(navigation.main.map(entry => entry.name), ['开始', '指南', '深入了解', '博客', '帮助与支持', '项目', '历史功能归档']);
assert.ok(navigation.main.every(entry => entry.children?.length), 'Every navigation group must list pages');
assert.equal(articles.length, 32);
assert.equal(articles[0].slug, 'AppPorts');
assert.equal(articles[0].name, '简介');
assert.equal(articles[1].slug, 'consensus');
assert.equal(articles[2].slug, 'faststart');
assert.equal(articles.at(-1).slug, 'archive/mount-experiments');
assert.deepEqual(navigation.main.find(entry => entry.name === '指南').children.map(entry => entry.slug), ['interface', 'core', 'datamigrae/operation', 'restore', 'storage-guide', 'settings']);
assert.deepEqual(navigation.main.find(entry => entry.name === '项目').children.map(entry => entry.slug), ['changelog', 'sponsor', 'contributing', 'licenses', 'privacy', 'glossary']);
assert.deepEqual(navigation.main.find(entry => entry.name === '帮助与支持').children.map(entry => entry.slug), ['faq', 'macos-27', 'storage-capabilities']);
assert.equal(navigation.main.at(-1).name, '历史功能归档');
assert.equal(navigation.main.at(-1).children.length, 4);
assert.deepEqual(navigation.auxiliary, []);
for (const group of navigation.main) for (const entry of group.children) assert.ok(catalogs['zh-Hans'].descriptions[entry.slug], `Missing description: ${entry.slug}`);
assert.deepEqual(JSON.parse(await readFile(path.join(out, 'sponsors.json'))), JSON.parse(await readFile(path.join(root, '../sponsors.json'))));
for (const asset of ['latest.json', 'logo.png']) assert.deepEqual(await readFile(path.join(out, asset)), await readFile(path.join(root, 'docs/public', asset)));
const latestRaw = await readFile(path.join(root, 'docs/public/latest.json'), 'utf8');
assert.equal(await readFile(path.join(out, 'latest-feed.json'), 'utf8'), latestRaw);
{
  const env = {
    UMAMI_INGEST_URL: 'https://umami-ingest.shimoko.com/api/send',
    UMAMI_WEBSITE_ID: '00000000-0000-0000-0000-000000000001',
    UMAMI_INGEST_SECRET: 'test-secret',
  };
  const ingestCalls = [];
  const waitPromises = [];
  const fakeFetch = async (target, init) => {
    if (target === 'https://docs-appports.shimoko.com/latest-feed.json') {
      return new Response(init?.method === 'HEAD' ? null : latestRaw, {
        status: 200,
        headers: { 'Content-Type': 'application/json', ETag: '"test-etag"' },
      });
    }
    ingestCalls.push({ target, init });
    return new Response('{}', { status: 200 });
  };
  const appResp = await latestEdgeHandler({
    request: new Request('https://docs-appports.shimoko.com/latest.json', {
      headers: { 'User-Agent': 'AppPorts-UpdateChecker', 'Accept-Language': 'zh-CN,zh;q=0.9' },
    }),
    clientIp: '203.0.113.42',
    env,
    waitUntil: promise => waitPromises.push(promise),
    fetchImpl: fakeFetch,
  });
  await Promise.all(waitPromises);
  assert.equal(appResp.status, 200);
  assert.equal(appResp.headers.get('cache-control'), 'no-store');
  assert.equal(await appResp.text(), latestRaw);
  assert.equal(ingestCalls.length, 1);
  assert.equal(ingestCalls[0].target, env.UMAMI_INGEST_URL);
  assert.equal(ingestCalls[0].init.headers['X-Ingest-Secret'], env.UMAMI_INGEST_SECRET);
  const sent = JSON.parse(ingestCalls[0].init.body);
  assert.equal(sent.type, 'event');
  assert.equal(sent.payload.website, env.UMAMI_WEBSITE_ID);
  assert.equal(sent.payload.url, '/latest.json');
  assert.equal(sent.payload.ip, '203.0.113.42');

  const browserResp = await latestEdgeHandler({
    request: new Request('https://docs-appports.shimoko.com/latest.json', {
      headers: { 'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)' },
    }),
    clientIp: '203.0.113.42',
    env,
    waitUntil: promise => waitPromises.push(promise),
    fetchImpl: fakeFetch,
  });
  assert.equal(browserResp.status, 200);
  assert.equal(ingestCalls.length, 1, 'Non-AppPorts UA must not trigger Umami ingest');

  const headResp = await latestEdgeHandler({
    request: new Request('https://docs-appports.shimoko.com/latest.json', {
      method: 'HEAD',
      headers: { 'User-Agent': 'AppPorts-UpdateChecker' },
    }),
    clientIp: '203.0.113.42',
    env,
    waitUntil: promise => waitPromises.push(promise),
    fetchImpl: fakeFetch,
  });
  assert.equal(headResp.status, 200);
  assert.equal(ingestCalls.length, 1, 'HEAD request must not trigger Umami ingest');

  const failingWait = [];
  const resilientResp = await latestEdgeHandler({
    request: new Request('https://docs-appports.shimoko.com/latest.json', {
      headers: { 'User-Agent': 'AppPorts-UpdateChecker' },
    }),
    clientIp: '203.0.113.42',
    env,
    waitUntil: promise => failingWait.push(promise),
    fetchImpl: async target => {
      if (target.endsWith('/latest-feed.json')) return new Response(latestRaw, { status: 200 });
      throw new Error('NAS offline');
    },
  });
  await Promise.all(failingWait);
  assert.equal(resilientResp.status, 200);
  assert.equal(await resilientResp.text(), latestRaw);
}
const sample = convert('# Test\n\n::: warning Important\n\nKeep {literal} and <path>.\n\n```sh\necho ":::"\n```\n\n:::\n\n::: details More\n\n[Link](/docs/faststart#install)\n\n:::\n', 'en');
assert.match(sample.body, /<Callout type="warning" title="Important">/);
assert.match(sample.body, /<details>/);
assert.match(sample.body, /\/en\/docs\/faststart#install/);
assert.match(sample.body, /echo ":::"/);
assert.equal(convert('## A chapter {#chapter}').body.trim(), '## A chapter [#chapter]');
const containers = convert('# Test\n\n::: steps\n\n::: step 安装应用\n\n把应用拖进「应用程序」文件夹。\n\n![拖拽安装](https://img.example.com/install-zh-hans-0123456789abcdef.webp)\n\n:::\n\n::: step 打开应用\n\n从「应用程序」打开 AppPorts。\n\n:::\n\n:::\n\n::: figure 总览页的五个标签 | markers 10,20;30,40\n\n![总览](https://img.example.com/overview-zh-hans-0123456789abcdef.webp)\n\n:::\n', 'zh-Hans');
assert.match(containers.body, /<Steps>\s*<Step title="安装应用">/);
const figureTag = containers.body.match(/<Figure[^>]*\/>/)?.[0];
for (const attribute of ['src="https://img.example.com/overview-zh-hans-0123456789abcdef.webp"', 'alt="总览"', 'caption="总览页的五个标签"', 'markers="10,20;30,40"']) assert.ok(figureTag?.includes(attribute), `Figure must keep ${attribute}`);
const portable = portableMarkdown(containers.tree, { sponsors: [] }, 'zh-Hans');
assert.match(portable, /1\. \*\*安装应用\*\*/);
assert.match(portable, /!\[总览\]\(https:\/\/img\.example\.com\/overview-zh-hans-0123456789abcdef\.webp\)\n\n\*总览页的五个标签\*/);
assert.throws(() => convert('::: step 孤立步骤\n\n:::\n'), /step must be inside steps/);
assert.throws(() => convert('::: steps\n\n::: steps\n\n:::\n\n:::\n'), /steps cannot nest/);
assert.throws(() => convert('::: figure 图注 | markers 101,0\n\n![x](/a.webp)\n\n:::\n'), /Invalid figure markers/);
assert.throws(() => convert('::: figure 图注\n\n![x](/a.webp)\n\n多余文字\n\n:::\n'), /exactly one image/);
assert.throws(() => convert('::: warning Oops\n\ntext'), /Unclosed/);
assert.throws(() => convert('## One {#same}\n\n## Two {#same}'), /Duplicate heading/);
assert.equal(failures.length, 0, failures.join('\n'));
console.log(`Verified ${pages.length} translated articles, ${routes.length} pages, metadata, internal links/anchors, portable Markdown, navigation, retired routes, and public assets.`);
