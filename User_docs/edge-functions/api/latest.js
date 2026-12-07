// Note: /latest.json 边缘统计架构与隐私约束见 .agents/notes/implemented/feature/2026-12-08-latest-json-umami-launch-stats.md

const APPPORTS_UA_PATTERN = /^AppPorts(?:$|[-\s/])/;
const UMAMI_FALLBACK_UA =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';
const INGEST_TIMEOUT_MS = 4000;

function extractClientIp(context) {
  const { request } = context;
  const directIp = context.clientIp || request.eo?.clientIp;
  if (typeof directIp === 'string' && directIp.trim()) {
    return directIp.trim();
  }
  const headerCandidates = [
    request.headers.get('eo-connecting-ip'),
    request.headers.get('x-real-ip'),
    request.headers.get('x-forwarded-for'),
  ];
  for (const raw of headerCandidates) {
    if (!raw) continue;
    const first = raw.split(',')[0]?.trim();
    if (first) return first;
  }
  return '';
}

function buildUmamiPayload(context) {
  const { request, env = {} } = context;
  const ingestUrl = typeof env.UMAMI_INGEST_URL === 'string' ? env.UMAMI_INGEST_URL.trim() : '';
  const websiteId = typeof env.UMAMI_WEBSITE_ID === 'string' ? env.UMAMI_WEBSITE_ID.trim() : '';
  const ingestSecret = typeof env.UMAMI_INGEST_SECRET === 'string' ? env.UMAMI_INGEST_SECRET.trim() : '';
  if (!ingestUrl || !websiteId) return null;

  const clientIp = extractClientIp(context);
  const requestUrl = new URL(request.url);
  const acceptLanguage = request.headers.get('accept-language')?.split(',')[0]?.trim() || 'zh-CN';

  const payload = {
    website: websiteId,
    hostname: requestUrl.hostname || 'docs-appports.shimoko.com',
    url: '/latest.json',
    title: 'AppPorts Launch Check',
    language: acceptLanguage,
    screen: '1440x900',
    userAgent: UMAMI_FALLBACK_UA,
  };
  if (clientIp) {
    payload.ip = clientIp;
  }

  return { ingestUrl, ingestSecret, body: { type: 'event', payload } };
}

async function reportToUmami(context, fetchImpl) {
  const target = buildUmamiPayload(context);
  if (!target) return;

  const controller = typeof AbortController === 'function' ? new AbortController() : null;
  const timer = controller ? setTimeout(() => controller.abort(), INGEST_TIMEOUT_MS) : null;
  try {
    const headers = {
      'Content-Type': 'application/json',
      'User-Agent': UMAMI_FALLBACK_UA,
    };
    if (target.ingestSecret) {
      headers['X-Ingest-Secret'] = target.ingestSecret;
    }
    await fetchImpl(target.ingestUrl, {
      method: 'POST',
      headers,
      body: JSON.stringify(target.body),
      ...(controller ? { signal: controller.signal } : {}),
    });
  } catch {
    // Analytics failure must never affect release metadata delivery.
  } finally {
    if (timer) clearTimeout(timer);
  }
}

export async function onRequest(context) {
  const { request } = context;
  const method = (request.method || 'GET').toUpperCase();
  const fetchImpl = context.fetchImpl || fetch;

  if (method === 'OPTIONS') {
    return new Response(null, {
      status: 204,
      headers: {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Methods': 'GET, HEAD, OPTIONS',
        'Access-Control-Allow-Headers': 'Content-Type',
        'Access-Control-Max-Age': '172800',
      },
    });
  }

  if (method !== 'GET' && method !== 'HEAD') {
    return new Response('Method Not Allowed', {
      status: 405,
      headers: { Allow: 'GET, HEAD, OPTIONS' },
    });
  }

  const assetUrl = new URL('/latest-feed.json', request.url);
  const upstream = await fetchImpl(assetUrl.toString(), { method });

  const userAgent = request.headers.get('user-agent') || '';
  if (method === 'GET' && upstream.ok && APPPORTS_UA_PATTERN.test(userAgent)) {
    const reportPromise = reportToUmami(context, fetchImpl);
    if (typeof context.waitUntil === 'function') {
      context.waitUntil(reportPromise);
    } else {
      reportPromise.catch(() => {});
    }
  }

  const headers = new Headers();
  headers.set('Content-Type', 'application/json; charset=utf-8');
  headers.set('Cache-Control', 'no-store');
  headers.set('Access-Control-Allow-Origin', '*');
  const etag = upstream.headers.get('etag');
  if (etag) headers.set('ETag', etag);
  const lastModified = upstream.headers.get('last-modified');
  if (lastModified) headers.set('Last-Modified', lastModified);

  return new Response(method === 'HEAD' ? null : upstream.body, {
    status: upstream.status,
    headers,
  });
}

export default onRequest;
