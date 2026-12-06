import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const read = (rel) => readFileSync(path.join(root, rel), 'utf8');

const MONTHS = {
  January: 1, February: 2, March: 3, April: 4, May: 5, June: 6,
  July: 7, August: 8, September: 9, October: 10, November: 11, December: 12,
};

function parseCnDate(text, label) {
  const m = text.match(new RegExp(`(?:\\*\\*)?${label}：(?:\\*\\*)?\\s*(\\d{4})\\s*年\\s*(\\d{1,2})\\s*月\\s*(\\d{1,2})\\s*日`));
  assert.ok(m, `Missing Chinese date label "${label}"`);
  return `${m[1]}-${m[2].padStart(2, '0')}-${m[3].padStart(2, '0')}`;
}

function parseEnDate(text, label) {
  const m = text.match(new RegExp(`(?:\\*\\*)?${label}:(?:\\*\\*)?\\s*([A-Za-z]+)\\s+(\\d{1,2}),\\s*(\\d{4})`));
  assert.ok(m, `Missing English date label "${label}"`);
  const month = MONTHS[m[1]];
  assert.ok(month, `Unknown month "${m[1]}" for "${label}"`);
  return `${m[3]}-${String(month).padStart(2, '0')}-${m[2].padStart(2, '0')}`;
}

function stripFencedCode(content) {
  const out = [];
  let fence;
  for (const line of content.split('\n')) {
    const marker = line.match(/^\s*(`{3,}|~{3,})/);
    if (marker) {
      if (!fence) fence = marker[1];
      else if (marker[1][0] === fence[0] && marker[1].length >= fence.length) fence = undefined;
      continue;
    }
    if (!fence) out.push(line);
  }
  return out.join('\n');
}

function githubSlug(heading) {
  return heading
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s-]/gu, '')
    .replace(/\s+/g, '-');
}

// 1. SECURITY.md version series vs User_docs/docs/public/latest.json
const latest = JSON.parse(read('User_docs/docs/public/latest.json'));
const versionMatch = String(latest.version).match(/^(\d+\.\d+)\.\d+/);
assert.ok(versionMatch, `Unexpected latest.json version: ${latest.version}`);
const series = `${versionMatch[1]}.x`;
const security = read('SECURITY.md');
assert.ok(security.includes(`${series}（当前最新）`), `SECURITY.md Chinese table must list ${series}（当前最新）`);
assert.ok(security.includes(`${series} (current)`), `SECURITY.md English table must list ${series} (current)`);

// 2. PRIVACY.md vs User_docs/docs/*/privacy.md dates, articles, and key v2.6 disclosures
const rootPrivacy = read('PRIVACY.md');
const zhPrivacy = read('User_docs/docs/privacy.md');
const twPrivacy = read('User_docs/docs/zh-Hant/privacy.md');
const enPrivacy = read('User_docs/docs/en/privacy.md');

const privacyDates = {
  'PRIVACY.md (CN updated)': parseCnDate(rootPrivacy, '更新日期'),
  'PRIVACY.md (CN effective)': parseCnDate(rootPrivacy, '生效日期'),
  'PRIVACY.md (EN updated)': parseEnDate(rootPrivacy, 'Last updated'),
  'PRIVACY.md (EN effective)': parseEnDate(rootPrivacy, 'Effective date'),
  'User_docs/docs/privacy.md (updated)': parseCnDate(zhPrivacy, '更新日期'),
  'User_docs/docs/privacy.md (effective)': parseCnDate(zhPrivacy, '生效日期'),
  'User_docs/docs/zh-Hant/privacy.md (updated)': parseCnDate(twPrivacy, '更新日期'),
  'User_docs/docs/zh-Hant/privacy.md (effective)': parseCnDate(twPrivacy, '生效日期'),
  'User_docs/docs/en/privacy.md (updated)': parseEnDate(enPrivacy, 'Updated'),
  'User_docs/docs/en/privacy.md (effective)': parseEnDate(enPrivacy, 'Effective'),
};
const expectedDate = privacyDates['User_docs/docs/privacy.md (updated)'];
for (const [source, value] of Object.entries(privacyDates)) {
  assert.equal(value, expectedDate, `Privacy date mismatch at ${source}: ${value} !== ${expectedDate}`);
}

for (let i = 1; i <= 18; i += 1) {
  assert.ok(rootPrivacy.includes(`### ${i}. `), `PRIVACY.md missing English article ${i}`);
  assert.ok(zhPrivacy.includes(`{#section-${i}}`), `User_docs/docs/privacy.md missing {#section-${i}}`);
  assert.ok(twPrivacy.includes(`{#section-${i}}`), `User_docs/docs/zh-Hant/privacy.md missing {#section-${i}}`);
  assert.ok(enPrivacy.includes(`{#section-${i}}`), `User_docs/docs/en/privacy.md missing {#section-${i}}`);
}
const cnOrdinals = ['一', '二', '三', '四', '五', '六', '七', '八', '九', '十', '十一', '十二', '十三', '十四', '十五', '十六', '十七', '十八'];
for (const ord of cnOrdinals) {
  assert.ok(rootPrivacy.includes(`### 第${ord}条`), `PRIVACY.md missing Chinese 第${ord}条`);
  assert.ok(zhPrivacy.includes(`## 第${ord}条`), `User_docs/docs/privacy.md missing 第${ord}条`);
  assert.ok(twPrivacy.includes(`## 第${ord}條`), `User_docs/docs/zh-Hant/privacy.md missing 第${ord}條`);
}

for (const term of ['DiagnosticMaps', '<item_xxxx>', '<account_xxxx>', '通知权限', 'Notification permission']) {
  assert.ok(rootPrivacy.includes(term), `PRIVACY.md missing disclosure term: ${term}`);
}
for (const [file, termList] of [
  ['User_docs/docs/privacy.md', ['DiagnosticMaps', '<item_xxxx>', '<account_xxxx>', '通知权限']],
  ['User_docs/docs/zh-Hant/privacy.md', ['DiagnosticMaps', '<item_xxxx>', '<account_xxxx>', '通知權限']],
  ['User_docs/docs/en/privacy.md', ['DiagnosticMaps', '<item_xxxx>', '<account_xxxx>', 'Notification permission']],
]) {
  const body = read(file);
  for (const term of termList) {
    assert.ok(body.includes(term), `${file} missing disclosure term: ${term}`);
  }
}

// 3. User_docs/AGENTS.md & User_docs/README.md article counts vs docs-navigation.json
const nav = JSON.parse(read('User_docs/config/docs-navigation.json'));
const articleCount = nav.main.flatMap((entry) => entry.children ?? [entry]).length + nav.auxiliary.length;
const agentsDocs = read('User_docs/AGENTS.md');
const readmeDocs = read('User_docs/README.md');
assert.ok(agentsDocs.includes(`${articleCount} 篇正文`), `User_docs/AGENTS.md must state ${articleCount} 篇正文`);
assert.ok(readmeDocs.includes(`${articleCount} articles`), `User_docs/README.md must state ${articleCount} articles`);
assert.ok(readmeDocs.includes(`${articleCount * 3} articles`), `User_docs/README.md must state ${articleCount * 3} articles`);

// 4. Root Markdown & PR template hygiene (links, single H1, blank lines)
const rootMarkdownFiles = [
  'README.md',
  'README_CN.md',
  'CONTRIBUTING.md',
  'PRIVACY.md',
  'SECURITY.md',
  'CODE_OF_CONDUCT.md',
  'LOCALIZATION.md',
  'AGENTS.md',
  'CLAUDE.md',
  '.github/PULL_REQUEST_TEMPLATE.md',
];

for (const rel of rootMarkdownFiles) {
  const raw = read(rel);
  const plain = stripFencedCode(raw);

  assert.ok(!raw.includes('\n\n\n'), `${rel} contains 2+ consecutive blank lines`);

  if (rel !== '.github/PULL_REQUEST_TEMPLATE.md') {
    const h1Count = [...plain.matchAll(/^# .+$/gm)].length + [...plain.matchAll(/<h1\b[^>]*>/gi)].length;
    assert.equal(h1Count, 1, `${rel} should have exactly 1 H1 heading, found ${h1Count}`);
  }

  const headingSlugs = new Set([...plain.matchAll(/^#{1,6}\s+(.+)$/gm)].map((m) => githubSlug(m[1])));

  for (const m of plain.matchAll(/\[[^\]]*\]\(([^)\s]+)\)/g)) {
    const target = m[1];
    if (/^(?:https?:|mailto:|tel:)/.test(target)) continue;
    if (target.startsWith('#')) {
      const anchor = target.slice(1);
      assert.ok(headingSlugs.has(anchor), `${rel} has broken internal anchor ${target}`);
      continue;
    }
    const [filePart] = target.split('#');
    const resolved = path.resolve(root, path.dirname(rel), filePart);
    assert.ok(existsSync(resolved), `${rel} has broken relative link ${target}`);
  }

  for (const m of plain.matchAll(/<img\b[^>]*\bsrc="([^"]+)"/g)) {
    const src = m[1];
    if (/^https?:/.test(src)) continue;
    const resolved = path.resolve(root, path.dirname(rel), src);
    assert.ok(existsSync(resolved), `${rel} has missing local image ${src}`);
  }
}

console.log(`Verified Markdown sync (${series}, privacy ${expectedDate}, ${articleCount} docs, ${rootMarkdownFiles.length} root files).`);
