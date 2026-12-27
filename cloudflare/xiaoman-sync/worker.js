// 小满 · 只读快照同步 Worker
//
// 手机端把小满的只读快照（JSON）PUT 到这里，存在 KV 里；
// Muse 用读取令牌通过下面的 GET 接口查账、做分析。
//
// 环境变量（在 Cloudflare 后台以 Secret 配置）：
//   SYNC_TOKEN  手机上传用的令牌
//   READ_TOKEN  Muse 读取用的令牌
// 绑定：
//   XIAOMAN_KV  KV namespace（键 snapshot / snapshot_meta）

const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, PUT, POST, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type',
  'access-control-max-age': '86400',
};

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      ...CORS,
    },
  });
}

function empty(status = 204) {
  return new Response(null, { status, headers: CORS });
}

function err(status, code, message) {
  return json({ error: { code, message } }, status);
}

function timingSafeEqual(a, b) {
  if (!a || !b || a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

function bearer(request) {
  const h = request.headers.get('authorization') || '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  return m ? m[1].trim() : '';
}

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/;

// 返回 { date } 或 { ms }，无法解析返回 null
function parseTime(raw) {
  if (raw == null || raw === '') return null;
  const s = String(raw).trim();
  if (DATE_ONLY.test(s)) return { date: s };
  if (/^\d+$/.test(s)) return { ms: Number(s) };
  const ms = Date.parse(s);
  if (Number.isNaN(ms)) return null;
  return { ms };
}

// 按 from/to 过滤（date-only 用 localDate 比较，其余按 occurredAtMs）
function filterByDate(items, fromRaw, toRaw) {
  const from = parseTime(fromRaw);
  const to = parseTime(toRaw);
  if (fromRaw != null && fromRaw !== '' && !from) return { error: 'from 不是合法时间' };
  if (toRaw != null && toRaw !== '' && !to) return { error: 'to 不是合法时间' };
  if (!from && !to) return { items };
  return {
    items: items.filter((t) => {
      if (from) {
        if (from.date != null) {
          if (!t.localDate || t.localDate < from.date) return false;
        } else if (!(t.occurredAtMs >= from.ms)) return false;
      }
      if (to) {
        if (to.date != null) {
          if (!t.localDate || t.localDate > to.date) return false;
        } else if (!(t.occurredAtMs <= to.ms)) return false;
      }
      return true;
    }),
  };
}

async function loadSnapshot(env) {
  const raw = await env.XIAOMAN_KV.get('snapshot');
  if (!raw) return null;
  try {
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

function parseBool(raw) {
  if (raw == null || raw === '') return null;
  if (raw === 'true' || raw === '1') return true;
  if (raw === 'false' || raw === '0') return false;
  return undefined;
}

function parseNum(raw) {
  if (raw == null || raw === '') return null;
  const n = Number(raw);
  return Number.isFinite(n) ? n : undefined;
}

function categoryIds(snap, categoryId) {
  const ids = new Set([categoryId]);
  for (const c of snap.categories || []) {
    if (c.parentId === categoryId) ids.add(c.id);
  }
  return ids;
}

function categoryNameOf(snap, id) {
  const c = (snap.categories || []).find((x) => x.id === id);
  return c ? c.path || c.name : null;
}

function sortByTime(items, order) {
  const dir = order === 'asc' ? 1 : -1;
  return items.slice().sort((a, b) => {
    if (a.occurredAtMs !== b.occurredAtMs) {
      return a.occurredAtMs < b.occurredAtMs ? -dir : dir;
    }
    return a.id < b.id ? -dir : dir;
  });
}

function pct(part, total) {
  if (!total) return 0;
  return Math.round((part / total) * 1000) / 10;
}

function metaOf(snap, updatedAt) {
  return {
    apiVersion: 'v1',
    source: 'xiaoman',
    appVersion: snap.appVersion || null,
    dbSchema: snap.dbSchema || null,
    generatedAt: snap.generatedAt || null,
    generatedAtMs: snap.generatedAtMs || null,
    currency: snap.currency || 'CNY',
    timezoneOffsetMinutes: snap.timezoneOffsetMinutes ?? null,
    budgetType: snap.budgetType ?? null,
    budgetStartDay: snap.budgetStartDay ?? null,
    counts: snap.counts || {},
    updatedAt: updatedAt || null,
  };
}

async function readRequestBody(request) {
  const enc = (request.headers.get('content-encoding') || '').toLowerCase();
  if (enc.includes('gzip')) {
    if (!request.body) return '';
    const decompressed = request.body.pipeThrough(new DecompressionStream('gzip'));
    return await new Response(decompressed).text();
  }
  return await request.text();
}

async function handleSync(request, env) {
  if (!timingSafeEqual(bearer(request), env.SYNC_TOKEN)) {
    return err(401, 'unauthorized', '同步令牌不正确');
  }
  let body;
  try {
    body = await readRequestBody(request);
  } catch {
    return err(400, 'bad_encoding', '请求体解压失败');
  }
  if (body.length > 16 * 1024 * 1024) {
    return err(413, 'too_large', '快照过大（上限 16MB）');
  }
  let snap;
  try {
    snap = JSON.parse(body);
  } catch {
    return err(400, 'bad_json', '请求体不是合法 JSON');
  }
  if (!snap || snap.apiVersion !== 1) {
    return err(400, 'bad_snapshot', 'apiVersion 必须是 1');
  }
  if (!Array.isArray(snap.transactions) || !Array.isArray(snap.accounts)) {
    return err(400, 'bad_snapshot', '缺少 transactions / accounts 数组');
  }
  const updatedAt = new Date().toISOString();
  await env.XIAOMAN_KV.put('snapshot', body);
  await env.XIAOMAN_KV.put(
    'snapshot_meta',
    JSON.stringify({
      updatedAt,
      generatedAt: snap.generatedAt || null,
      appVersion: snap.appVersion || null,
      counts: snap.counts || {},
    }),
  );
  return json({
    ok: true,
    updatedAt,
    generatedAt: snap.generatedAt || null,
    counts: snap.counts || {},
  });
}

async function handleHealth(env) {
  const raw = await env.XIAOMAN_KV.get('snapshot_meta');
  if (!raw) {
    return json({ ok: true, apiVersion: 'v1', hasSnapshot: false });
  }
  let meta = {};
  try {
    meta = JSON.parse(raw);
  } catch {}
  return json({ ok: true, apiVersion: 'v1', hasSnapshot: true, ...meta });
}

async function handleTransactions(url, snap) {
  const q = url.searchParams;
  let items = snap.transactions || [];
  const from = q.get('from');
  const to = q.get('to');
  const filtered = filterByDate(items, from, to);
  if (filtered.error) return err(400, 'bad_time', filtered.error);
  items = filtered.items;

  const kind = q.get('kind');
  if (kind && kind !== 'all') items = items.filter((t) => t.kind === kind);

  const categoryId = parseNum(q.get('categoryId'));
  if (categoryId === undefined) return err(400, 'bad_param', 'categoryId 不合法');
  if (categoryId != null) {
    const ids = categoryIds(snap, categoryId);
    items = items.filter((t) => ids.has(t.categoryId));
  }

  const accountId = parseNum(q.get('accountId'));
  if (accountId === undefined) return err(400, 'bad_param', 'accountId 不合法');
  if (accountId != null) {
    items = items.filter((t) => t.accountId === accountId || t.toAccountId === accountId);
  }

  const inBudget = parseBool(q.get('inBudget'));
  if (inBudget === undefined) return err(400, 'bad_param', 'inBudget 只能是 true/false');
  if (inBudget != null) items = items.filter((t) => t.inBudget === inBudget);

  const minAmount = parseNum(q.get('minAmountCents'));
  if (minAmount === undefined) return err(400, 'bad_param', 'minAmountCents 不合法');
  if (minAmount != null) items = items.filter((t) => t.amountCents >= minAmount);

  const maxAmount = parseNum(q.get('maxAmountCents'));
  if (maxAmount === undefined) return err(400, 'bad_param', 'maxAmountCents 不合法');
  if (maxAmount != null) items = items.filter((t) => t.amountCents <= maxAmount);

  const mood = parseNum(q.get('mood'));
  if (mood === undefined) return err(400, 'bad_param', 'mood 不合法');
  if (mood != null) items = items.filter((t) => t.mood === mood);

  const kw = (q.get('q') || '').trim().toLowerCase();
  if (kw) {
    items = items.filter((t) =>
      [t.note, t.merchant, t.categoryPath, t.accountName, t.toAccountName, t.workState]
        .filter(Boolean)
        .some((s) => String(s).toLowerCase().includes(kw)),
    );
  }

  const order = q.get('order') === 'asc' ? 'asc' : 'desc';
  items = sortByTime(items, order);

  const total = items.length;
  let limit = parseNum(q.get('limit'));
  if (limit === undefined) return err(400, 'bad_param', 'limit 不合法');
  if (limit == null) limit = 100;
  limit = Math.max(1, Math.min(500, Math.trunc(limit)));
  let offset = parseNum(q.get('offset'));
  if (offset === undefined) return err(400, 'bad_param', 'offset 不合法');
  if (offset == null) offset = 0;
  offset = Math.max(0, Math.trunc(offset));

  return json({ total, limit, offset, items: items.slice(offset, offset + limit) });
}

function flowTotals(items) {
  let incomeCents = 0;
  let expenseCents = 0;
  let transferCents = 0;
  let incomeCount = 0;
  let expenseCount = 0;
  let transferCount = 0;
  for (const t of items) {
    if (t.kind === 'income') {
      incomeCents += t.amountCents;
      incomeCount++;
    } else if (t.kind === 'expense') {
      expenseCents += t.amountCents;
      expenseCount++;
    } else if (t.kind === 'transfer') {
      transferCents += t.amountCents;
      transferCount++;
    }
  }
  return {
    incomeCents,
    expenseCents,
    netCents: incomeCents - expenseCents,
    transferCents,
    txnCount: items.length,
    incomeCount,
    expenseCount,
    transferCount,
  };
}

function handleSummary(url, snap) {
  const q = url.searchParams;
  const filtered = filterByDate(snap.transactions || [], q.get('from'), q.get('to'));
  if (filtered.error) return err(400, 'bad_time', filtered.error);
  const totals = flowTotals(filtered.items);
  return json({
    from: q.get('from') || null,
    to: q.get('to') || null,
    ...totals,
  });
}

function handleBreakdown(url, snap) {
  const q = url.searchParams;
  const kind = q.get('kind') || 'expense';
  if (!['expense', 'income', 'transfer'].includes(kind)) {
    return err(400, 'bad_param', 'kind 只能是 expense / income / transfer');
  }
  const level = q.get('level') === 'sub' ? 'sub' : 'top';
  const filtered = filterByDate(snap.transactions || [], q.get('from'), q.get('to'));
  if (filtered.error) return err(400, 'bad_time', filtered.error);
  const items = filtered.items.filter((t) => t.kind === kind);
  const groups = new Map();
  let totalCents = 0;
  for (const t of items) {
    totalCents += t.amountCents;
    const isTop = level === 'top';
    const id = isTop ? t.topCategoryId ?? null : t.categoryId ?? null;
    const key = id == null ? 'none' : String(id);
    let g = groups.get(key);
    if (!g) {
      g = {
        categoryId: id,
        categoryName: isTop
          ? t.topCategoryName || '未分类'
          : t.categoryName || '未分类',
        categoryPath: isTop
          ? t.topCategoryName || '未分类'
          : t.categoryPath || '未分类',
        topCategoryId: t.topCategoryId ?? null,
        topCategoryName: t.topCategoryName || null,
        amountCents: 0,
        count: 0,
      };
      groups.set(key, g);
    }
    g.amountCents += t.amountCents;
    g.count++;
  }
  const out = Array.from(groups.values())
    .map((g) => ({ ...g, percent: pct(g.amountCents, totalCents) }))
    .sort((a, b) => b.amountCents - a.amountCents);
  return json({
    kind,
    level,
    from: q.get('from') || null,
    to: q.get('to') || null,
    totalCents,
    items: out,
  });
}

function handleMonthly(url, snap) {
  const q = url.searchParams;
  const yearRaw = q.get('year');
  let year = null;
  if (yearRaw != null && yearRaw !== '') {
    year = Number(yearRaw);
    if (!Number.isInteger(year) || year < 2000 || year > 2100) {
      return err(400, 'bad_param', 'year 不合法');
    }
  }
  const kind = q.get('kind'); // 可选：只统计某一种
  const map = new Map();
  for (const t of snap.transactions || []) {
    const month = t.localMonth;
    if (!month) continue;
    if (year != null && t.localYear !== year) continue;
    if (kind && kind !== 'all' && t.kind !== kind) continue;
    let m = map.get(month);
    if (!m) {
      m = {
        month,
        incomeCents: 0,
        expenseCents: 0,
        transferCents: 0,
        incomeCount: 0,
        expenseCount: 0,
        txnCount: 0,
      };
      map.set(month, m);
    }
    m.txnCount++;
    if (t.kind === 'income') {
      m.incomeCents += t.amountCents;
      m.incomeCount++;
    } else if (t.kind === 'expense') {
      m.expenseCents += t.amountCents;
      m.expenseCount++;
    } else if (t.kind === 'transfer') {
      m.transferCents += t.amountCents;
    }
  }
  let months;
  if (year != null) {
    months = [];
    for (let i = 1; i <= 12; i++) {
      const key = `${year}-${String(i).padStart(2, '0')}`;
      const m = map.get(key) || {
        month: key,
        incomeCents: 0,
        expenseCents: 0,
        transferCents: 0,
        incomeCount: 0,
        expenseCount: 0,
        txnCount: 0,
      };
      months.push({ ...m, netCents: m.incomeCents - m.expenseCents });
    }
  } else {
    months = Array.from(map.values())
      .sort((a, b) => (a.month < b.month ? -1 : 1))
      .map((m) => ({ ...m, netCents: m.incomeCents - m.expenseCents }));
  }
  return json({ year, kind: kind || 'all', months });
}

function handleAccounts(url, snap) {
  const includeArchived = parseBool(url.searchParams.get('includeArchived'));
  if (includeArchived === undefined) {
    return err(400, 'bad_param', 'includeArchived 只能是 true/false');
  }
  let items = snap.accounts || [];
  if (!includeArchived) items = items.filter((a) => !a.archived);
  return json({ items });
}

function handleCategories(url, snap) {
  const kind = url.searchParams.get('kind');
  let items = snap.categories || [];
  if (kind) items = items.filter((c) => c.kind === kind);
  return json({ items });
}

function buildOpenApi(origin) {
  const p = (name, where, required, desc, type = 'string') => ({
    name,
    in: where,
    required,
    description: desc,
    schema: { type },
  });
  const commonTime = [
    p('from', 'query', false, '开始时间：YYYY-MM-DD 或 ISO8601 / 毫秒时间戳，含当天'),
    p('to', 'query', false, '结束时间：YYYY-MM-DD 或 ISO8601 / 毫秒时间戳，含当天'),
  ];
  return {
    openapi: '3.0.3',
    info: {
      title: '小满只读数据接口',
      version: 'v1',
      description:
        '小满记账 App 通过手机端单向同步上来的只读快照。金额单位均为分（整数，100=1 元）。' +
        '所有 /v1 数据接口用 Authorization: Bearer <读取令牌> 鉴权；/v1/health 和 /openapi.json 不需要鉴权。',
    },
    servers: [{ url: origin }],
    components: {
      securitySchemes: {
        bearerAuth: { type: 'http', scheme: 'bearer' },
      },
    },
    security: [{ bearerAuth: [] }],
    paths: {
      '/v1/health': {
        get: {
          security: [],
          summary: '服务状态与快照概况（公开）',
          responses: { 200: { description: 'ok' } },
        },
      },
      '/v1/meta': {
        get: { summary: '快照元信息', responses: { 200: { description: 'ok' } } },
      },
      '/v1/snapshot': {
        get: { summary: '完整快照（原始 JSON）', responses: { 200: { description: 'ok' } } },
      },
      '/v1/transactions': {
        get: {
          summary: '查询流水',
          parameters: [
            ...commonTime,
            p('kind', 'query', false, 'expense / income / transfer / all'),
            p('categoryId', 'query', false, '分类 id（一级分类会包含其子分类）', 'integer'),
            p('accountId', 'query', false, '账户 id（转出或转入匹配）', 'integer'),
            p('inBudget', 'query', false, '是否计入预算 true/false', 'boolean'),
            p('minAmountCents', 'query', false, '最小金额（分）', 'integer'),
            p('maxAmountCents', 'query', false, '最大金额（分）', 'integer'),
            p('mood', 'query', false, '心情标记 0/1/2/3', 'integer'),
            p('q', 'query', false, '关键词：备注/商户/分类/账户/场景'),
            p('order', 'query', false, 'asc 或 desc（默认 desc）'),
            p('limit', 'query', false, '1-500，默认 100', 'integer'),
            p('offset', 'query', false, '默认 0', 'integer'),
          ],
          responses: { 200: { description: 'ok' } },
        },
      },
      '/v1/summary': {
        get: {
          summary: '收支汇总',
          parameters: commonTime,
          responses: { 200: { description: 'ok' } },
        },
      },
      '/v1/breakdown': {
        get: {
          summary: '分类占比',
          parameters: [
            ...commonTime,
            p('kind', 'query', false, 'expense（默认）/ income / transfer'),
            p('level', 'query', false, 'top（默认，一级分类）/ sub（二级分类）'),
          ],
          responses: { 200: { description: 'ok' } },
        },
      },
      '/v1/monthly': {
        get: {
          summary: '按月收支',
          parameters: [
            p('year', 'query', false, '年份，如 2026；不传则返回数据里出现的月份', 'integer'),
            p('kind', 'query', false, '可选：只统计 expense / income / transfer'),
          ],
          responses: { 200: { description: 'ok' } },
        },
      },
      '/v1/accounts': {
        get: {
          summary: '账户与当前余额',
          parameters: [p('includeArchived', 'query', false, '是否包含已归档 true/false', 'boolean')],
          responses: { 200: { description: 'ok' } },
        },
      },
      '/v1/categories': {
        get: {
          summary: '分类',
          parameters: [p('kind', 'query', false, 'expense / income')],
          responses: { 200: { description: 'ok' } },
        },
      },
      '/v1/budgets': {
        get: { summary: '预算规则与周期设置', responses: { 200: { description: 'ok' } } },
      },
      '/v1/wishes': {
        get: { summary: '计划清单', responses: { 200: { description: 'ok' } } },
      },
      '/v1/recurring': {
        get: { summary: '定期扣款规则', responses: { 200: { description: 'ok' } } },
      },
    },
  };
}

async function handleRead(url, path, request, env) {
  const snap = await loadSnapshot(env);
  if (!snap) return err(404, 'no_snapshot', '手机还没有同步过快照');
  if (!timingSafeEqual(bearer(request), env.READ_TOKEN)) {
    return err(401, 'unauthorized', '读取令牌不正确');
  }
  switch (path) {
    case '/v1/meta':
      {
        let updatedAt = null;
        const rawMeta = await env.XIAOMAN_KV.get('snapshot_meta');
        if (rawMeta) {
          try {
            updatedAt = JSON.parse(rawMeta).updatedAt || null;
          } catch {}
        }
        return json(metaOf(snap, updatedAt));
      }
    case '/v1/snapshot':
      return json(snap);
    case '/v1/transactions':
      return handleTransactions(url, snap);
    case '/v1/summary':
      return handleSummary(url, snap);
    case '/v1/breakdown':
      return handleBreakdown(url, snap);
    case '/v1/monthly':
      return handleMonthly(url, snap);
    case '/v1/accounts':
      return handleAccounts(url, snap);
    case '/v1/categories':
      return handleCategories(url, snap);
    case '/v1/budgets':
      return json({
        items: snap.budgets || [],
        budgetType: snap.budgetType ?? null,
        budgetStartDay: snap.budgetStartDay ?? null,
      });
    case '/v1/wishes':
      return json({ items: snap.wishes || [] });
    case '/v1/recurring':
      return json({ items: snap.recurring || [] });
    default:
      return err(404, 'not_found', '接口不存在');
  }
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, '') || '/';

    if (request.method === 'OPTIONS') return empty();

    try {
      if (path === '/' || path === '') {
        return json({
          name: 'xiaoman-sync',
          apiVersion: 'v1',
          docs: '/openapi.json',
          health: '/v1/health',
        });
      }
      if (path === '/openapi.json') return json(buildOpenApi(url.origin));
      if (path === '/v1/health') return handleHealth(env);
      if (path === '/v1/sync') {
        if (request.method !== 'PUT' && request.method !== 'POST') {
          return err(405, 'method_not_allowed', '请用 PUT 或 POST');
        }
        return await handleSync(request, env);
      }
      if (path.startsWith('/v1/')) {
        if (request.method !== 'GET') return err(405, 'method_not_allowed', '只读接口只支持 GET');
        return await handleRead(url, path, request, env);
      }
      return err(404, 'not_found', '接口不存在');
    } catch (e) {
      return err(500, 'internal_error', String(e && e.message ? e.message : e));
    }
  },
};
