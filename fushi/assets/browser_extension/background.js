// TODO-1087：自动配置默认值。app 安装助手在解压时把当前 server 真值写进 fushi-defaults.js，
// 于是加载已解压扩展后无需手填。用户仍可在 options 手动覆盖（chrome.storage.local 优先于默认）。
try { importScripts('fushi-defaults.js', 'auto-config.js', 'locales/en.js', 'i18n.js', 'connection-address.js', 'connection-diagnostics.js', 'mine-outcome.js', 'self-update.js', 'site-cookie-export.js', 'dict-media-key.js', 'browser-capabilities.js', 'profile-selection.js'); } catch (_) { /* 缺省文件时回落硬编码默认 */ }
const FUSHI_DEFAULTS =
    (self.FUSHI_DEFAULTS) || { host: '127.0.0.1', port: 19633, token: '' };
// 自动配置的连接三元组。初值 = SW 启动时 importScripts 读到的 fushi-defaults.js；app 改密钥 /
// 端口后会就地重写磁盘上的这个文件（build 不变 → 不触发自更新 reload），请求遇 401 / 连不上时由
// refreshAutoConfigDefaults() 重读磁盘替换这里。build 不在此列：它标识「当前加载的代码」，
// 自更新比对（maybeSelfReload / statusRequestBody）必须继续用 importScripts 时的 FUSHI_DEFAULTS。
let autoConfigDefaults = {
  host: FUSHI_DEFAULTS.host,
  port: FUSHI_DEFAULTS.port,
  token: FUSHI_DEFAULTS.token,
};

let connectionConfigPromise = null;
// 界面文案走 i18n.js（SW 里经 importScripts 装入；缺席时退回键名）。
function bgT(key, params) {
  return (typeof self.fushiT === 'function') ? self.fushiT(key, params) : key;
}
const LOOKUP_PERF_STORAGE_KEY = 'fushiLookupPerfLogs';
const LOOKUP_PERF_LIMIT = 80;
let lookupPerfSequence = 0;
let lookupPerfLogs = [];
let lookupPerfFlushTimer = null;
let lookupPerfStorageEpoch = 0;
let lookupPerfWritePromise = Promise.resolve();
const lookupPerfReady = chrome.storage.local.get(LOOKUP_PERF_STORAGE_KEY)
  .then((saved) => {
    const items = saved && saved[LOOKUP_PERF_STORAGE_KEY];
    lookupPerfLogs = Array.isArray(items) ? items.slice(-LOOKUP_PERF_LIMIT) : [];
  })
  .catch(() => { lookupPerfLogs = []; });

function nextLookupPerfId() {
  try {
    if (crypto && typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  } catch (_) {}
  return Date.now().toString(36) + '-' + (++lookupPerfSequence).toString(36);
}

function parseLookupServerTiming(header) {
  if (!header) return {};
  const names = {
    'request-json': 'serverRequestJsonMs',
    'handler-map': 'serverHandlerMapMs',
    'normalize': 'serverNormalizeMs',
    'popup-cache': 'serverPopupCacheMs',
    'full-cache': 'serverFullCacheMs',
    'ffi-cache': 'serverFfiCacheMs',
    'ffi-lookup': 'serverFfiLookupMs',
    'popup-json': 'serverPopupJsonMs',
    'service-total': 'serverServiceTotalMs',
    'json-encode': 'serverJsonEncodeMs',
    'server-total': 'serverTotalMs',
  };
  const out = {};
  for (const part of String(header).split(',')) {
    const match = /^\s*([a-z-]+)\s*;\s*dur=([0-9]+(?:\.[0-9]+)?)/i.exec(part);
    if (!match) continue;
    const key = names[match[1].toLowerCase()];
    if (!key) continue;
    const value = Number(match[2]);
    if (Number.isFinite(value)) out[key] = value;
  }
  return out;
}

function scheduleLookupPerfFlush() {
  if (lookupPerfFlushTimer !== null) clearTimeout(lookupPerfFlushTimer);
  const epoch = lookupPerfStorageEpoch;
  lookupPerfFlushTimer = setTimeout(() => {
    lookupPerfFlushTimer = null;
    const snapshot = lookupPerfLogs.slice();
    lookupPerfWritePromise = lookupPerfWritePromise.then(async () => {
      if (epoch !== lookupPerfStorageEpoch) return;
      await chrome.storage.local.set({ [LOOKUP_PERF_STORAGE_KEY]: snapshot });
    }).catch(() => {});
  }, 250);
}

function recordLookupPerf(entry, persist = true) {
  const source = entry && typeof entry === 'object' ? entry : {};
  const item = {
    at: new Date().toISOString(),
    ...source,
  };
  // 阅读/字幕原文属于敏感浏览数据。性能日志只保留字符数，不把词句写入 console、
  // chrome.storage 或“复制完整日志”；复现者用时间与 lookup id 关联即可。
  if (typeof item.term === 'string') {
    item.termLength = Array.from(item.term).length;
    delete item.term;
  }
  lookupPerfReady.then(() => {
    lookupPerfLogs.push(item);
    if (lookupPerfLogs.length > LOOKUP_PERF_LIMIT) {
      lookupPerfLogs.splice(0, lookupPerfLogs.length - LOOKUP_PERF_LIMIT);
    }
    if (persist) scheduleLookupPerfFlush();
  });
}
async function cfg() {
  if (!connectionConfigPromise) {
    // Yomitan 的热路径不会在每次扫描前重新读取扩展存储。连接配置在 service worker
    // 生命周期内复用；options 写入时由 storage.onChanged 精确失效。
    connectionConfigPromise = chrome.storage.local.get(['host', 'port', 'token', HOST_KIND_STORAGE_KEY])
      .then((saved) => {
        if (!hostKindSeen) hostKindSeen = storedHostKind(saved && saved[HOST_KIND_STORAGE_KEY]);
        return announceConnection(resolveConnection(saved));
      })
      .catch((error) => {
        connectionConfigPromise = null;
        throw error;
      });
  }
  return connectionConfigPromise;
}
// 生效连接换了就往 chrome.storage.local 写一个新代号：已打开的页面自己存着连接地址（词典媒体，见
// dict-media-config.js），靠 storage.onChanged 知道要重取。自动配置改端口 / 密钥时 host / port / token
// 三个键都不动，只有这里知道。代号不含地址与凭据。上一份连接记在只有扩展自己读得到、不落盘的
// storage.session 里，service worker 被回收后再起来时已经换了连接也认得出；没有上一份（浏览器刚启动）
// 就没有存着旧连接的页面，不写。
const CONNECTION_EPOCH_KEY = 'fushiConnectionEpoch';
const ANNOUNCED_CONNECTION_KEY = 'fushiAnnouncedConnection';
let announcedConnection = null;
async function announceConnection(conn) {
  try {
    const current = JSON.stringify([conn.base, conn.token]);
    const session = chrome.storage.session;
    const last = announcedConnection
      || (session ? (await session.get(ANNOUNCED_CONNECTION_KEY))[ANNOUNCED_CONNECTION_KEY] : null);
    announcedConnection = current;
    if (last === current) return conn;
    if (session) await session.set({ [ANNOUNCED_CONNECTION_KEY]: current });
    if (last) await chrome.storage.local.set({ [CONNECTION_EPOCH_KEY]: crypto.randomUUID() });
  } catch (_) { /* 写不进存储：页面下次加载时再取 */ }
  return conn;
}
// 连接配置的唯一取值规则：用户在 options 手动保存过的非空值优先，其余字段取当前自动配置。
// manual 记下哪几个字段是用户覆盖的——自动配置重读只会改变未覆盖的字段，设置页据此判断
// 「恢复自动配置」能不能解决当前问题。
function resolveConnection(saved) {
  const s = saved || {};
  const manual = {
    host: s.host != null && s.host !== '',
    port: s.port != null && s.port !== 0,
    token: s.token != null && s.token !== '',
  };
  const address = self.FUSHI_ADDRESS.resolve({
    host: manual.host ? s.host : '',
    port: manual.port ? s.port : 0,
    defaultHost: autoConfigDefaults.host,
    defaultPort: autoConfigDefaults.port,
  });
  // 自动配置的密钥只发给自动配置的那台机器；手填了别的地址又没填密钥时发空密钥，对方回 401 提示去填。
  const token = manual.token ? s.token : (address.autoHost ? autoConfigDefaults.token : '');
  // 地址解析不出来（设置页会拦，但旧版可能存过坏值）：没有 base，请求一律不发，诊断报 invalid-address。
  if (!address.ok) return { base: '', token, manual, addressError: address.error };
  // 端口写在 Host 栏里也算用户自己定的，不跟随自动配置。
  return { base: address.base, token, manual: { ...manual, port: manual.port || address.ownsPort } };
}

// 自动配置重读：取扩展目录里 fushi-defaults.js 的**磁盘当前内容**（扩展自身资源，cache:
// 'no-store' 绕过 HTTP 缓存），三元组变了才替换并让连接配置 / 诊断缓存失效。并发失败的请求
// 共用同一次读取。读不到 / 解析不出完整三元组时保持现值——原请求的失败照常上报，不被掩盖。
async function readDefaultsSourceFromDisk() {
  const r = await fetch(chrome.runtime.getURL('fushi-defaults.js'), { cache: 'no-store' });
  return r.ok ? r.text() : null;
}
// 扩展目录里现在那份副本的指纹 = chrome.runtime.reload() 会加载到的版本。读不出 → null。
async function readDiskBuild() {
  try {
    return self.FUSHI_AUTO_CONFIG.parseBuild(await readDefaultsSourceFromDisk());
  } catch (_) {
    return null; // 目录被删 / 不可读：重载同样加载不到新版
  }
}
let autoConfigRefresh = null;
function refreshAutoConfigDefaults() {
  if (!autoConfigRefresh) {
    autoConfigRefresh = (async () => {
      try {
        const fresh = self.FUSHI_AUTO_CONFIG.parseDefaultsSource(await readDefaultsSourceFromDisk());
        if (!fresh || self.FUSHI_AUTO_CONFIG.sameConnection(fresh, autoConfigDefaults)) return;
        autoConfigDefaults = fresh;
        connectionConfigPromise = null;
        connectionCache = null;
      } catch (_) { /* 文件不可读：没有可用的新配置 */ }
    })().finally(() => { autoConfigRefresh = null; });
  }
  return autoConfigRefresh;
}
// 重读自动配置后，生效连接（base / token）与失败请求用的那份不同 → 返回新连接；否则 null。
// 用户手动覆盖的字段不受自动配置影响，所以全覆盖时恒为 null（绝不静默替换用户的值）。
async function reconfiguredConnection(used) {
  await refreshAutoConfigDefaults();
  const now = await cfg();
  return (now.base !== used.base || now.token !== used.token) ? now : null;
}
// fetch 的网络层失败（拒绝连接 / 端口没人听）是 TypeError；超时 / 中止是 DOMException
// （TimeoutError / AbortError）——那时请求可能已被处理，不能重发。
function isNetworkFailure(error) {
  return !!error && error.name === 'TypeError';
}
// 一次 Fushi API 请求：request 是「给定连接 → fetch」的工厂。遇 401（密钥被拒）或连不上时
// 重读自动配置，生效连接确实变了才用新连接**只重试一次**；返回实际用的连接，调用方据此更新
// 自己的 base / token。
//
// 反馈 biLEesNqWb：工厂额外拿到 profileId（扩展所选 Fushi 配置，null = 跟随 Fushi）。按配置生效的
// 端点用 profileHeaders() 把它放进请求头；其余端点忽略。响应头报「所选配置已被删」时在这里统一回退。
async function fetchWithAutoConfigRetry(conn, request) {
  if (!conn.base) throw new Error('invalid Fushi address');
  const selection = await currentProfileSelection();
  const profileId = selection ? selection.id : null;
  const send = async (c) => {
    const r = await request({ ...c, profileId });
    observeProfileResponse(selection, r);
    return r;
  };
  let response;
  try {
    response = await send(conn);
  } catch (error) {
    if (!isNetworkFailure(error)) throw error;
    const next = await reconfiguredConnection(conn);
    if (!next) throw error;
    return { response: await send(next), base: next.base, token: next.token };
  }
  if (response.status !== 401) return { response, base: conn.base, token: conn.token };
  const next = await reconfiguredConnection(conn);
  if (!next) return { response, base: conn.base, token: conn.token };
  return { response: await send(next), base: next.base, token: next.token };
}

// ── 反馈 biLEesNqWb：扩展里手动选的 Fushi 配置（纯逻辑在 profile-selection.js）──
// 选择存 chrome.storage.local[FUSHI_PROFILE_SELECTION_KEY]；SW 生命周期内缓存，storage.onChanged 失效。
const FUSHI_PROFILE_API = self.FUSHI_PROFILE || null;
let profileSelectionPromise = null;
function currentProfileSelection() {
  if (!FUSHI_PROFILE_API) return Promise.resolve(null);
  if (!profileSelectionPromise) {
    const key = FUSHI_PROFILE_API.FUSHI_PROFILE_SELECTION_KEY;
    profileSelectionPromise = chrome.storage.local.get(key)
      .then((saved) => FUSHI_PROFILE_API.fushiNormalizeProfileSelection(saved && saved[key]))
      .catch(() => null);
  }
  return profileSelectionPromise;
}
// 按配置生效端点的请求头：在原有头上加所选配置 id（跟随 Fushi 时不加）。
function profileHeaders(headers, profileId) {
  return FUSHI_PROFILE_API ? FUSHI_PROFILE_API.fushiProfileRequestHeaders(headers, profileId) : headers;
}
// 写回选择与提示（null 选择 = 删键 = 跟随 Fushi）。
async function storeProfileSelection(selection, notice) {
  const keySel = FUSHI_PROFILE_API.FUSHI_PROFILE_SELECTION_KEY;
  const keyNotice = FUSHI_PROFILE_API.FUSHI_PROFILE_NOTICE_KEY;
  profileSelectionPromise = Promise.resolve(selection);
  if (selection) await chrome.storage.local.set({ [keySel]: selection });
  else await chrome.storage.local.remove(keySel);
  if (notice) await chrome.storage.local.set({ [keyNotice]: { ...notice, at: Date.now() } });
}
// 所选配置在 app 里被删：app 照常按当前配置处理了这条请求，并在响应头里报 missing。
// 回退到「跟随 Fushi」并留提示（工具栏菜单显示），后续请求不再带这个 id。
function observeProfileResponse(selection, response) {
  if (!FUSHI_PROFILE_API || !selection || !response || !response.headers) return;
  const fallback = FUSHI_PROFILE_API.fushiProfileFallbackFromResponse(
    selection, (name) => response.headers.get(name));
  if (!fallback) return;
  storeProfileSelection(fallback.selection, fallback.notice).catch(() => {});
}
async function fushiFetch(request) {
  return fetchWithAutoConfigRetry(await cfg(), request);
}
function authHeader(token) { return 'Basic ' + btoa('fushi:' + token); }
// /api/extension/fonts 的条目 → 给 options 下拉 / 覆盖层 @font-face 用的形状：只留 id/name/family/ext，
// 再拼上文件端点 URL（token 在查询串）。坏条目（无 id 或 family）丢掉。
function decorateSubtitleFonts(fonts, base, token) {
  if (!Array.isArray(fonts)) return [];
  const out = [];
  for (const f of fonts) {
    if (!f || typeof f.id !== 'string' || !f.id || typeof f.family !== 'string' || !f.family) continue;
    out.push({
      id: f.id,
      name: typeof f.name === 'string' ? f.name : f.family,
      family: f.family,
      ext: typeof f.ext === 'string' ? f.ext.toLowerCase() : '',
      url: base + '/api/extension/fonts/file?id=' + encodeURIComponent(f.id) + '&token=' + encodeURIComponent(token),
    });
  }
  return out;
}

// BUG-1079：/api/extension/status 请求体统一自报「浏览器中实际加载的版本」
// （FUSHI_DEFAULTS.build + manifest version）。此前写死 '{}'，app 端对浏览器里实际
// 跑的是哪个 build 零感知。旧 app 忽略 body → 向后兼容。
// installedPacked：这份扩展是不是从 .crx 安装的（self-update.js detectPacked），SW 启动时查一次。
let installedPacked = null;
const installKindReady = self.FUSHI_SELF_UPDATE
  ? self.FUSHI_SELF_UPDATE.detectPacked(chrome).then((packed) => { installedPacked = packed; })
  : Promise.resolve();
function statusRequestBody() {
  try {
    return self.FUSHI_SELF_UPDATE.statusRequestBody(
        FUSHI_DEFAULTS, chrome.runtime.getManifest().version, installedPacked);
  } catch (_) { return '{}'; }
}

let connectionCache = null;

// 这个地址上次报的 host 种类（connection-diagnostics.js hostKindOf）：'server' = fushi_server，null = app 或
// 没报过。服务端停了 / token 被吊销之后的诊断拿不到状态回包，文案仍要按服务端说，所以单独记着；按 base 认，
// 换地址即失效。SW 空闲几十秒就被回收，而那时恰好没有成功的回包能重新学到它，所以同时存进
// storage.local（只有地址，没有凭据），cfg() 读连接设置时一并取回。null = 还没读。
const HOST_KIND_STORAGE_KEY = 'fushiHostKind';
let hostKindSeen = null;
function storedHostKind(raw) {
  return raw && typeof raw.base === 'string' && raw.kind === self.FUSHI_CONNECTION.targets.server
    ? { base: raw.base, kind: raw.kind } : { base: '', kind: null };
}
// 只在变化时写盘（storage.onChanged 会惊动所有页面）；连 app 的用户从不写这个键。
function setHostKind(base, kind) {
  const before = hostKindSeen || { base: '', kind: null };
  hostKindSeen = { base, kind };
  if (before.kind === kind && (kind === null || before.base === base)) return;
  try {
    (kind ? chrome.storage.local.set({ [HOST_KIND_STORAGE_KEY]: hostKindSeen })
      : chrome.storage.local.remove(HOST_KIND_STORAGE_KEY)).catch(() => {});
  } catch (_) { /* 存不进去：这次 SW 生命周期内仍记得 */ }
}
/**
 * 诊断回给各界面的唯一形状。target 是「连的是谁」（connection-diagnostics.js targetOf）。
 * @param {{base: string, manual: object}} conn resolveConnection 的结果
 * @param {string} state
 * @param {string|null} [reason]
 */
function connectionValue(conn, state, reason) {
  const value = {
    state, base: conn.base, port: self.FUSHI_ADDRESS.portOf(conn.base), manual: conn.manual || null,
    reason: reason || null, hostKind: hostKindSeen && hostKindSeen.base === conn.base ? hostKindSeen.kind : null,
  };
  return { ...value, target: self.FUSHI_CONNECTION.targetOf(value) };
}

// BUG-4394：词典媒体 query 凭据的能力位缓存。host 在 /api/extension/status 里报
// dictionaryMediaKey（'fmk1'）时，回给页面的是由 token 派生的作用域 key（dict-media-key.js），不把 token
// 原值拼进 <img> URL；host 答了话但没报（旧 host / FushiApiServer）才回原 token——那些 host 只认它。
// 「没问到」不等于「不支持」：连不上 / 出错时不给任何凭据，页面下次查词前再问。connKey = base + '|' + token：
// 与当前 cfg() 不一致（换 host / 端口 / 密钥）即视为未命中；SW 回收后内存清空同样未命中。
// connKey 初值用空串（未查过）：与真 key 同为字符串，且真 key 必含 '|'，不会相等。
let dictMediaCapability = { connKey: '', scheme: null };
let dictMediaCapabilityInflight = null;
function dictMediaConnKey(conn) { return conn.base + '|' + conn.token; }
// 记下状态回包说明的事：host 的种类与词典媒体能力位。不是 Fushi 的回包什么都说明不了，不记。
function rememberHostStatus(base, token, status) {
  if (!status || status.app !== 'fushi') return;
  setHostKind(base, self.FUSHI_CONNECTION.hostKindOf(status));
  const scheme = typeof status.dictionaryMediaKey === 'string' ? status.dictionaryMediaKey : null;
  dictMediaCapability = { connKey: dictMediaConnKey({ base, token }), scheme };
}
// 当前连接的能力位未知时单飞地限时诊断一次（diagnoseConnection 在 connected / legacy 时记下能力位，401 / 连不上
// 时会随自动配置重读换连接）。
function probeDictMediaCapability() {
  if (!dictMediaCapabilityInflight) {
    dictMediaCapabilityInflight = diagnoseConnectionCapped()
      .finally(() => { dictMediaCapabilityInflight = null; });
  }
  return dictMediaCapabilityInflight;
}
/**
 * 页面取词典图片 / 字体用的地址与 query 凭据。能力位没问到 → 两项都是空串（没有可用的凭据）。
 * @returns {Promise<{base: string, token: string}>}
 */
async function dictMediaCredential() {
  let conn = await cfg();
  if (conn.base && dictMediaCapability.connKey !== dictMediaConnKey(conn)) {
    await probeDictMediaCapability();
    conn = await cfg();
  }
  if (!conn.base || dictMediaCapability.connKey !== dictMediaConnKey(conn)) return { base: '', token: '' };
  const token = dictMediaCapability.scheme === 'fmk1' && self.FUSHI_DICT_MEDIA_KEY
    ? await self.FUSHI_DICT_MEDIA_KEY.derive(conn.token) : conn.token;
  return { base: conn.base, token };
}
// 扩展主题（options 的 extensionTheme，见 theme.js）。显式 light/dark 时查词请求带
// colorScheme 提示，app 按该明暗生成弹窗 --md-* 配色；auto 不带（app 按自己当前明暗）。
// SW 里没有 matchMedia，「跟随系统」只能由各页面自己决议，这里只关心显式值。
let extensionThemePromise = null;
function extensionColorScheme() {
  if (!extensionThemePromise) {
    extensionThemePromise = chrome.storage.local.get('extensionTheme').then((saved) => {
      const v = saved && saved.extensionTheme;
      return (v === 'light' || v === 'dark') ? v : null;
    }).catch(() => null);
  }
  return extensionThemePromise;
}
try {
  chrome.storage.onChanged.addListener((changes, areaName) => {
    if (areaName !== 'local') return;
    if (changes.host || changes.port || changes.token) {
      connectionConfigPromise = null;
      connectionCache = null;
    }
    if (changes.extensionTheme) extensionThemePromise = null;
    if (FUSHI_PROFILE_API && changes[FUSHI_PROFILE_API.FUSHI_PROFILE_SELECTION_KEY]) {
      profileSelectionPromise = null;
    }
  });
} catch (_) { /* 非扩展测试壳没有 storage.onChanged。 */ }
// 反馈 biLEesNqWb：列出 Fushi 配置，并按最新列表校正保存的选择（被删 → 回退 + 提示；改名 → 更新名字 + 提示）。
// 旧 app 没有端点（404）/ 连不上 → ok:false，菜单只显示「跟随 Fushi」与保存的选择。
async function listFushiProfiles() {
  const selection = await currentProfileSelection();
  if (!FUSHI_PROFILE_API) return { ok: false, selection };
  const { response: r } = await fushiFetch(({ base, token }) => fetch(base + '/api/extension/profiles', {
    method: 'POST',
    signal: AbortSignal.timeout(8000),
    headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
    body: '{}',
  }));
  // 带上诊断：菜单要区分「没连上」与「连上了但这个 Fushi 没有配置列表」（fushi_server、旧 app）。
  if (!r.ok) return { ok: false, status: r.status, selection, ...(await failureDetails(r)) };
  const list = FUSHI_PROFILE_API.fushiParseProfileList(await responseJson(r));
  if (!list) return { ok: false, status: r.status, selection };
  const reconciled = FUSHI_PROFILE_API.fushiReconcileProfileSelection(selection, list);
  if (reconciled.changed) await storeProfileSelection(reconciled.selection, reconciled.notice);
  return { ok: true, profiles: list.profiles, activeProfileId: list.activeProfileId, selection: reconciled.selection };
}
// 用户在菜单里选了配置（null = 跟随 Fushi）。换选择即清掉旧提示。
async function selectFushiProfile(profile) {
  if (!FUSHI_PROFILE_API) return { ok: false };
  const selection = FUSHI_PROFILE_API.fushiNormalizeProfileSelection(profile);
  await storeProfileSelection(selection, null);
  await chrome.storage.local.remove(FUSHI_PROFILE_API.FUSHI_PROFILE_NOTICE_KEY);
  return { ok: true, selection };
}
async function responseJson(resp) {
  try { return await resp.json(); } catch (_) { return null; }
}
// 诊断用：status + 原始文本 + 能解析时的 JSON。403 的原因只在纯文本 body 里（app 的
// _accessDeniedMessage），只读 json() 会把它丢掉。
async function diagnosticResponse(resp) {
  let text = '';
  try { text = await resp.text(); } catch (_) {}
  let body = null;
  try { body = text ? JSON.parse(text) : null; } catch (_) {}
  return { status: resp.status, body, text };
}
// 业务请求失败（非 2xx）附给页面的说明：机读错误码（正文 {"error": code}，没有就不带）+ 限时连接诊断。
async function failureDetails(response) {
  const { body } = await diagnosticResponse(response);
  const code = body && typeof body.error === 'string' ? body.error : null;
  return { ...(code ? { code } : {}), connection: await diagnoseConnectionCapped() };
}
async function diagnoseConnection(force, healed) {
  const conn = await cfg();
  const { base, token } = conn;
  const states = self.FUSHI_CONNECTION.states;
  if (!base) return connectionValue(conn, states.invalidAddress, conn.addressError);
  const cacheKey = base + '|' + token;
  const now = Date.now();
  if (!force && connectionCache && connectionCache.key === cacheKey && now - connectionCache.at < 5000) {
    return connectionCache.value;
  }
  let primary = null;
  let legacy = null;
  let version = null;
  let networkError = false;
  try {
    const r = await fetch(base + '/api/extension/status', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
      body: statusRequestBody(),
    });
    primary = await diagnosticResponse(r);
    if (r.status === 404 || r.status === 405) {
      const old = await fetch(base + '/api/lookup/dictionary', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
        body: JSON.stringify({ term: '', popupOnly: true }),
      });
      legacy = await diagnosticResponse(old);
    }
    const preliminary = self.FUSHI_CONNECTION.classify(primary, legacy, null, false);
    if (preliminary !== states.connected && preliminary !== states.legacy &&
        preliminary !== states.unauthorized && preliminary !== states.forbidden) {
      const v = await fetch(base + '/serverVersion', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: '{}',
      });
      version = { status: v.status, body: await responseJson(v) };
    }
  } catch (_) {
    networkError = true;
  }
  // 密钥被拒（401）或连不上：先重读自动配置（app 改了密钥 / 端口会就地重写 fushi-defaults.js），
  // 生效连接变了就用新连接重测一次——与请求侧 fetchWithAutoConfigRetry 同一判据。
  // 403 不在此列：那是 app 按来源地址拒绝，换密钥 / 端口都不会变。
  const rejected = (primary && primary.status === 401) || (legacy && legacy.status === 401);
  if (!healed && (networkError || rejected) && await reconfiguredConnection(conn)) {
    return diagnoseConnection(true, true);
  }
  const state = self.FUSHI_CONNECTION.classify(primary, legacy, version, networkError);
  if (state === states.connected) {
    rememberHostStatus(base, token, primary.body);
  } else if (state === states.legacy) {
    setHostKind('', null);
    dictMediaCapability = { connKey: cacheKey, scheme: null }; // 没有状态端点的旧 app：只认原 token
  } else if (state === states.yomitanConflict || (state === states.wrongService && primary.status < 500)) {
    // 地址上答话的已经不是那台 Fushi 了：之前记的种类作废。5xx 不算——那是反向代理在说后面的服务端没开。
    setHostKind('', null);
  }
  const value = connectionValue(conn, state,
    state === states.forbidden ? self.FUSHI_CONNECTION.forbiddenReason(primary, legacy) : null);
  connectionCache = { key: cacheKey, at: now, value };
  return value;
}

// 限时诊断的上限。自动配置连的是本机：拒绝连接几毫秒内就有结果。手动地址可能在局域网 / 公网 / https 后面，
// 一次握手就要几个来回，用本机的上限会把慢一点的服务端误报成「没有响应」。
const DIAGNOSE_CAP_LOCAL_MS = 750;
const DIAGNOSE_CAP_REMOTE_MS = 3000;
async function diagnoseConnectionCapped() {
  let conn;
  try { conn = await cfg(); } catch (_) { conn = resolveConnection(null); }
  const states = self.FUSHI_CONNECTION.states;
  if (!conn.base) return connectionValue(conn, states.invalidAddress, conn.addressError);
  let timer = null;
  const timeoutMs = connectionValue(conn, states.offline).target === self.FUSHI_CONNECTION.targets.auto
    ? DIAGNOSE_CAP_LOCAL_MS : DIAGNOSE_CAP_REMOTE_MS;
  // BUG-3146：限时内状态探测没回话 ≠ API 没开。连不上（拒绝连接 / 端口没人听）会在几毫秒内
  // 以 networkError 落成 offline；能拖过时限的只有「端口上的 Fushi 在跑却没有应答」。此前两者
  // 都报「Fushi API 未开启，请去设置里打开」——用户明明开着，只会被误导去翻设置。
  try {
    return await Promise.race([
      diagnoseConnection(true).catch(() => connectionValue(conn, states.offline)),
      new Promise((resolve) => {
        timer = setTimeout(() => resolve(connectionValue(conn, states.noResponse)), timeoutMs);
      }),
    ]);
  } finally {
    if (timer !== null) clearTimeout(timer);
  }
}

// BUG-1718：查词弹窗「CSS 尾段」缓存（词典包自带 styles.css + 用户全局/单典自定义 CSS）。
// 这三件套是 popup.js 渲染词典自带样式的唯一输入；app 内弹窗由 Dart 侧注入，扩展只能随查词
// 响应拿。但它体量大（实测整库 285 KB，单本 OALDPE 就 210 KB），不能每次 hover 查词都传，
// 故走 revision 门控：请求里带上已缓存的 revision，server 只在指纹变了（用户导入/删词典、
// 改自定义 CSS）时才回全量，其余时候只回指纹。SW 被回收后缓存清空，下次查词自动重取一次。
// 词典字体（dictionaryFontFaces / dictionaryFontCss / dictionaryLanguages）与 CSS 三件套同属弹窗
// 旁路数据，走同一条 revision 门控：用户在 app 里换词典字体 → 指纹变 → 下次查词全量重取。
const FUSHI_EMPTY_POPUP_CSS_BODY = Object.freeze({
  dictionaryStyles: {}, globalDictCSS: '', customDictCSS: {}, dictionaryDisplayNames: {},
  dictionaryFontFaces: [], dictionaryFontCss: '', dictionaryLanguages: {},
});
let fushiPopupCss = { revision: null, ...FUSHI_EMPTY_POPUP_CSS_BODY };

// 把服务端这次查词响应里的 CSS 尾段并进缓存，并把**完整**尾段回填进 data，
// 让 content.js / side-panel.js 无论命中缓存与否都能拿到同一份可直接赋给 window.* 的值。
function fushiMergePopupCss(data) {
  if (!data || typeof data !== 'object') return data;
  const revision = typeof data.dictionaryStylesRevision === 'string'
    ? data.dictionaryStylesRevision : null;
  if (revision === null) return data; // 老 app：没有该契约，保持旧行为（扩展侧退化为空样式）
  if (data.dictionaryStyles && typeof data.dictionaryStyles === 'object') {
    fushiPopupCss = {
      revision,
      dictionaryStyles: data.dictionaryStyles,
      globalDictCSS: typeof data.globalDictCSS === 'string' ? data.globalDictCSS : '',
      customDictCSS: (data.customDictCSS && typeof data.customDictCSS === 'object')
        ? data.customDictCSS : {},
      // 词典改名（v95）：真名 -> 显示名。与 CSS 同一条 revision 门控，改名会改
      // 指纹 → 下次查词全量重取一次。
      dictionaryDisplayNames:
        (data.dictionaryDisplayNames && typeof data.dictionaryDisplayNames === 'object')
          ? data.dictionaryDisplayNames : {},
      dictionaryFontFaces: Array.isArray(data.dictionaryFontFaces) ? data.dictionaryFontFaces : [],
      dictionaryFontCss: typeof data.dictionaryFontCss === 'string' ? data.dictionaryFontCss : '',
      dictionaryLanguages: (data.dictionaryLanguages && typeof data.dictionaryLanguages === 'object')
        ? data.dictionaryLanguages : {},
    };
  } else if (fushiPopupCss.revision !== revision) {
    // 指纹变了但这次响应没带正文（不该发生；真发生时宁可清空也不能用陈旧样式）。
    fushiPopupCss = { revision, ...FUSHI_EMPTY_POPUP_CSS_BODY };
  }
  data.dictionaryStyles = fushiPopupCss.dictionaryStyles;
  data.globalDictCSS = fushiPopupCss.globalDictCSS;
  data.customDictCSS = fushiPopupCss.customDictCSS;
  data.dictionaryDisplayNames = fushiPopupCss.dictionaryDisplayNames;
  data.dictionaryFontFaces = fushiPopupCss.dictionaryFontFaces;
  data.dictionaryFontCss = fushiPopupCss.dictionaryFontCss;
  data.dictionaryLanguages = fushiPopupCss.dictionaryLanguages;
  return data;
}

// BUG-726：扩展自更新。app 启动时会把 <appSupport> 的已解压副本刷新到当前内置版本，并把
// 内容指纹写进 fushi-defaults.js（build）+ 随查词响应下发（extensionBuild）。这里比对
// 两者：不一致 = 磁盘上已有新版而当前加载的还是旧版 → chrome.runtime.reload() 从磁盘拉新
// （等价于扩展管理页的「重新加载」，未解压包路径不变）。防护：
// - 任一侧缺指纹（旧 app / 占位默认）→ 不动（向后兼容，绝不空转 reload）；
// - 重载前重读磁盘上的指纹，磁盘还不是新版就不重载、不消耗机会，下次心跳再看（BUG-6330）；
// - storage 记录已为该指纹 reload 过 → 不再重复 reload（防浏览器没真正换上时无限循环）；
// - 正在 Netflix 逐句回放录制 → 跳过（reload 会杀掉 offscreen 录制，等录完下次查词再说）。
// BUG-1079：latch 不再是「永久静默」——每次心跳仍重新比对（决策抽成 self-update.js 的
// 纯状态机）：已 reload 过仍不一致（浏览器拒绝 reload），或磁盘持续不是新版（用户从别的目录
// 加载，reason='wrong-dir'），或扩展是从 .crx 安装的（reason='packed'，不跟磁盘走）= 自更新失效，落 chrome.storage.local.fushiUpdateStale
// {remote, local, reason?} 供 action-popup 提示 + 图标角标；恢复一致时清除 stale 与角标。
// app 当前 UI 语言（status 响应 `locale` / 查词响应 `appLocale`）落 chrome.storage.local.appLocale，
// i18n.js 默认「跟随 Fushi」读它。同值不重复写（storage.onChanged 会惊动所有页面）。
let lastAppLocale = null;
function rememberAppLocale(tag) {
  if (typeof tag !== 'string' || !tag || tag === lastAppLocale) return;
  lastAppLocale = tag;
  try { chrome.storage.local.set({ appLocale: tag }); } catch (_) {}
}

// app 当前主题配色（查词响应 `theme`，app_model.dart browserExtensionThemeColors 下发的
// --md-* / --text-color / --background-color）按明暗镜像到 chrome.storage.local.appThemeMirror
// = { light?: {...}, dark?: {...} }，供扩展调色板「跟随 Fushi」（theme.js extensionPalette
// = 'app'）给设置页 / 侧边栏 / 抽屉 / 字幕覆盖层上色——那些表面没有查词响应可读。只是镜像、
// 只取颜色键；同值不重复写。
const APP_THEME_MIRROR_KEYS = [
  '--text-color', '--background-color', '--md-primary', '--md-on-primary',
  '--md-surface-container', '--md-surface-container-high', '--md-on-surface',
  '--md-on-surface-variant', '--md-outline-variant',
  // M3 容器 / tertiary / 错误角色（新 app 随 theme 下发；扩展「跟随 Fushi」时 M3E 色块与 app 同色）。
  '--md-primary-container', '--md-on-primary-container', '--md-secondary-container',
  '--md-on-secondary-container', '--md-tertiary', '--md-on-tertiary', '--md-tertiary-container',
  '--md-on-tertiary-container', '--md-surface-container-highest', '--md-error',
  // 完整 ColorScheme 表面 / 反色 / 错误容器角色，以及生成它的种子 / 变体 / 纯黑（app 2026-10-06 起随
  // theme 下发）：「跟随 Fushi」时扩展页面与 app 逐色一致，另一明暗按同一种子同一算法派生。
  '--md-surface', '--md-surface-container-lowest', '--md-surface-container-low', '--md-outline',
  '--md-inverse-surface', '--md-inverse-on-surface', '--md-inverse-primary', '--md-secondary',
  '--md-on-secondary', '--md-on-error', '--md-error-container', '--md-on-error-container',
  '--fushi-theme-seed', '--fushi-theme-variant', '--fushi-theme-neutral', '--fushi-pure-black',
  '--fushi-theme-system', '--fushi-theme-palette-id',
];
let appThemeMirror = null;
let appThemeMirrorLoaded = null;
function rememberAppTheme(theme) {
  if (!theme || typeof theme !== 'object') return;
  const scheme = theme['--fushi-color-scheme'];
  if (scheme !== 'light' && scheme !== 'dark') return;
  const colors = {};
  for (const k of APP_THEME_MIRROR_KEYS) {
    if (typeof theme[k] === 'string' && theme[k]) colors[k] = theme[k];
  }
  if (!colors['--text-color'] || !colors['--background-color'] || !colors['--md-primary']) return;
  if (!appThemeMirrorLoaded) {
    appThemeMirrorLoaded = chrome.storage.local.get('appThemeMirror').then((saved) => {
      const v = saved && saved.appThemeMirror;
      if (v && typeof v === 'object' && !appThemeMirror) appThemeMirror = v;
    }).catch(() => {});
  }
  appThemeMirrorLoaded.then(() => {
    const prev = appThemeMirror && appThemeMirror[scheme];
    // current = app 此刻的明暗：扩展「跟随 Fushi」+ 明暗「自动」时，侧边栏 / 设置页 / 页内浮层与
    // 查词弹窗一起跟它（theme.js resolve），不再一边跟 app、一边跟系统。
    if (prev && JSON.stringify(prev) === JSON.stringify(colors) && appThemeMirror.current === scheme) return;
    appThemeMirror = Object.assign({}, appThemeMirror || {}, { [scheme]: colors, current: scheme });
    try { chrome.storage.local.set({ appThemeMirror }); } catch (_) {}
  });
}

// 沉浸时间（视频）：content script 的 study-tracker.js 每秒交一个位置样本，这里原样
// POST /api/extension/study（与 popup-size 同一鉴权）。app 没开 / 旧 app 无此端点时退避
// 15s 再试，避免每秒一次白打；样本本身是幂等状态快照，丢几条不影响口径。
let studyBackoffUntil = 0;

// 标签页 → 这页此刻正在统计的网页视频 {mediaKey, title}（反馈 PtsjrnVmH9）。同一标签页里的
// 查词 / 制卡请求带上它（请求体 `study`），app 把这次查词 / 制卡记到该视频名下，统计中心
// 的观看页才有网页视频的查词 / 制卡数。按标签页而不是按「最近一条样本」认：两个标签页同时
// 开着视频时，在哪页查的就记哪页；页内查词弹窗 / 嵌套弹窗是扩展 iframe，sender.tab 仍是
// 这一页；独立打开的侧边栏没有 sender.tab，见 sidePanelStudyTabFor。ended 样本（换视频 /
// 关字幕 / 关页）与标签页关闭即删。标题在该视频第一条样本时
// 冻结（app 侧统计段的标题同样取第一条），document.title 中途变了不让计数分叉成两行。
// 只放内存：会话进行中样本每 1～5 秒一条，SW 不会被回收；万一重启，下一条样本即补回。
const studyTabSessions = new Map();

// ── 隐身窗口：浏览痕迹不外带 ──
// 发往 Fushi 的请求里，凡是「用户在看哪一页」（标题、网址、统计身份）都先过这里。页面脚本用
// subtitle-adapters.js 的 fushiIsPrivateWindow；SW 在 spanning 模式下恒属普通窗口，只能看发件
// 标签页。新增端点必须在 private-window.test.js 的清单里登记。

/** @param {object|undefined} sender @returns {boolean} 发件标签页是不是隐身窗口 */
function fushiSenderIsPrivate(sender) {
  return !!(sender && sender.tab && sender.tab.incognito);
}

/**
 * 制卡请求的来源部分（标题 / 网址 / 统计身份），单张、Netflix 剪辑、YouTube 批量共用。
 * 消息或队列项带了 privateSource 就以它为准（批量生成时所在的标签页不是制卡那一页），否则看发件
 * 标签页。隐身来源只发 `privateSource: true`；旧版 app 不认识它，会按视频 id 把标题查回来，
 * 所以 YouTube / bilibili 另带站名占住标题（新版 app 见到 privateSource 就丢弃）。
 * @param {object} item 消息或队列项
 * @param {{sender?: object, study?: object|null, site?: string|null}} ctx
 */
function fushiMineSourceBody(item, { sender, study, site }) {
  const isPrivate = typeof item.privateSource === 'boolean'
    ? item.privateSource : fushiSenderIsPrivate(sender);
  if (isPrivate) return { privateSource: true, ...(site ? { documentTitle: site } : {}) };
  return {
    ...(item.documentTitle ? { documentTitle: item.documentTitle } : {}),
    ...(item.sourceUrl ? { sourceUrl: item.sourceUrl } : {}),
    // 成功的卡记到这条网页视频名下（反馈 PtsjrnVmH9；旧 app 忽略）。
    ...(study ? { study } : {}),
  };
}

/**
 * 按样本更新标签页的统计身份。
 * @param {object|undefined} sender chrome.runtime 消息的 sender
 * @param {object} sample study-tracker.js 的样本
 */
function noteStudySample(sender, sample) {
  if (fushiSenderIsPrivate(sender)) return;
  const tabId = sender && sender.tab && Number.isInteger(sender.tab.id) ? sender.tab.id : null;
  if (tabId == null || !sample || typeof sample.mediaKey !== 'string' || !sample.mediaKey) return;
  if (sample.ended === true) {
    const cur = studyTabSessions.get(tabId);
    if (cur && cur.mediaKey === sample.mediaKey) studyTabSessions.delete(tabId);
    return;
  }
  const cur = studyTabSessions.get(tabId);
  if (cur && cur.mediaKey === sample.mediaKey) return;
  studyTabSessions.set(tabId, {
    mediaKey: sample.mediaKey,
    title: typeof sample.title === 'string' ? sample.title : '',
  });
}

/**
 * 查词 / 制卡请求要带的统计身份：消息里显式带的（批量队列项入队时冻结的）优先，否则取发
 * 消息的标签页此刻正在统计的视频；都没有 = null（不带字段，app 不归属）。
 * @param {object|undefined} sender
 * @param {object|undefined} explicit
 * @returns {Promise<{mediaKey: string, title: string}|null>}
 */
async function studyIdentityFor(sender, explicit) {
  if (explicit && typeof explicit.mediaKey === 'string' && explicit.mediaKey) {
    return { mediaKey: explicit.mediaKey, title: typeof explicit.title === 'string' ? explicit.title : '' };
  }
  if (fushiSenderIsPrivate(sender)) return null;
  const tabId = sender && sender.tab && Number.isInteger(sender.tab.id)
    ? sender.tab.id
    : await sidePanelStudyTabFor(sender);
  if (tabId == null) return null;
  return studyTabSessions.get(tabId) || null;
}

/**
 * 独立侧边栏（浏览器侧栏里的 side-panel.html，没有 sender.tab）发来的查词归属到哪个标签页
 * （拍板 PtsjrnVmH9-sidepanel）。侧边栏**仍不许自报 tabId**（side-panel.js 顶部 #1295 /
 * BUG-2426 的约束），身份全由浏览器背书：
 *   ① 发件人必须是本扩展的 side-panel.html 文档（sender.id / sender.url 由浏览器填，网页伪造
 *      不了；被网页嵌进 iframe 的侧边栏有 sender.tab，根本走不到这里）；
 *   ② 用 sender.documentId 在 runtime.getContexts 里找到这份 SIDE_PANEL 上下文，取浏览器给的
 *      tabId（按标签页打开的侧栏）或 windowId（全窗口侧栏）；
 *   ③ 全窗口侧栏取**该窗口此刻**的活动标签页——请求到达时现查浏览器，切页即以浏览器的活动
 *      标签页为准，不缓存会滞后的副本。
 * 是否真有在统计的视频仍由调用方查 studyTabSessions：活动页没在统计视频就不归属。任何一环
 * 拿不到（旧浏览器无 getContexts、上下文已销毁）一律 null，不猜。
 * @param {object|undefined} sender chrome.runtime 消息的 sender
 * @returns {Promise<number|null>}
 */
async function sidePanelStudyTabFor(sender) {
  try {
    if (!sender || sender.tab || sender.id !== chrome.runtime.id) return null;
    if (typeof sender.url !== 'string' || typeof sender.documentId !== 'string' || !sender.documentId) return null;
    if (sender.url.split(/[?#]/)[0] !== chrome.runtime.getURL('side-panel.html')) return null;
    if (typeof chrome.runtime.getContexts !== 'function') return null;
    const contexts = await chrome.runtime.getContexts({
      contextTypes: ['SIDE_PANEL'],
      documentIds: [sender.documentId],
    });
    const ctx = Array.isArray(contexts)
      ? contexts.find((c) => c && c.documentId === sender.documentId && c.contextType === 'SIDE_PANEL')
      : null;
    if (!ctx) return null;
    if (Number.isInteger(ctx.tabId) && ctx.tabId >= 0) return ctx.tabId;
    if (!Number.isInteger(ctx.windowId) || ctx.windowId < 0) return null;
    const tabs = await chrome.tabs.query({ active: true, windowId: ctx.windowId });
    const tab = Array.isArray(tabs) ? tabs[0] : null;
    return tab && Number.isInteger(tab.id) ? tab.id : null;
  } catch (_) {
    return null;
  }
}

try {
  chrome.tabs.onRemoved.addListener((tabId) => { studyTabSessions.delete(tabId); });
} catch (_) {}

async function forwardStudySample(sample) {
  if (!sample || typeof sample !== 'object') return { ok: false, error: 'no sample' };
  if (Date.now() < studyBackoffUntil) return { ok: false, error: 'backoff' };
  try {
    const { response: r } = await fushiFetch(({ base, token }) => fetch(base + '/api/extension/study', {
      method: 'POST',
      signal: AbortSignal.timeout(4000),
      headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
      body: JSON.stringify(sample),
    }));
    if (!r.ok) studyBackoffUntil = Date.now() + 15000;
    return { ok: r.ok, status: r.status };
  } catch (error) {
    studyBackoffUntil = Date.now() + 15000;
    return { ok: false, error: String(error && error.message || error) };
  }
}

async function maybeSelfReload(data) {
  try {
    rememberAppLocale(data && data.locale);
    const remote = data && data.extensionBuild;
    const local = FUSHI_DEFAULTS.build;
    await installKindReady;
    const st = await chrome.storage.local.get(
        ['fushiReloadedForBuild', 'fushiUpdateStale', 'fushiDiskPending']);
    const decide = async (disk) => self.FUSHI_SELF_UPDATE.decide(
        // 批量制卡进行中（Netflix 录制 / YouTube 队列）都先不重载：reload 会把循环拦腰斩断。
        remote, local, st.fushiReloadedForBuild,
        (await isOffscreenRecording()) || !!fushiYtBatch, disk, installedPacked);
    let decision = await decide();
    if (decision.action === 'probe') {
      decision = await decide({
        build: await readDiskBuild(), pending: st.fushiDiskPending, now: Date.now(),
      });
    }
    if (decision.action === 'wait') {
      if (decision.pending !== st.fushiDiskPending) {
        await chrome.storage.local.set({ fushiDiskPending: decision.pending });
      }
      return;
    }
    if (decision.action === 'clear') {
      if (st.fushiDiskPending) await chrome.storage.local.remove(['fushiDiskPending']);
      if (st.fushiUpdateStale) {
        await chrome.storage.local.remove(['fushiUpdateStale']);
        refreshUpdateBadge();
      }
      return;
    }
    if (decision.action === 'stale') {
      const prev = st.fushiUpdateStale;
      if (!prev || prev.remote !== remote || prev.local !== local || prev.reason !== decision.stale.reason) {
        await chrome.storage.local.set({ fushiUpdateStale: decision.stale });
      }
      refreshUpdateBadge();
      return;
    }
    if (decision.action !== 'reload') return;
    // BUG-1047：置重注入标记，reload 后新 SW 据此把 content script 补回已打开网页
    // （chrome.runtime.reload() 会让所有已注入页的 content script 上下文失效 → 不补的话
    // 用户必须手动刷新浏览器才恢复）。
    await chrome.storage.local.set({
      fushiReloadedForBuild: remote,
      fushiReinjectPending: true,
    });
    chrome.runtime.reload();
  } catch (_) { /* 自更新失败不影响查词本身 */ }
}

// BUG-1079：自更新失效角标。stale 存在且**不在录制**时在扩展图标打「↑」提醒；录制角标
// 优先（红点 ● 绝不被盖掉——录制中本函数整个跳过，录制结束由 setRecordingBadge(false)
// 回调这里恢复）。只动 badge，不动 title（title 归录制状态机管）。
async function refreshUpdateBadge() {
  try {
    if (await isOffscreenRecording()) return; // 录制角标优先
    const st = await chrome.storage.local.get(['fushiUpdateStale']);
    const stale = !!st.fushiUpdateStale;
    chrome.action.setBadgeBackgroundColor({ color: stale ? '#F9A825' : '#00000000' });
    chrome.action.setBadgeText({ text: stale ? '↑' : '' });
  } catch (_) { /* badge 在某些上下文不可用：忽略 */ }
}

// BUG-1047：自更新 chrome.runtime.reload() 会让所有已打开标签页里注入的 content script
// 上下文失效（"Extension context invalidated"），这些页在用户手动刷新前扩展就是死的。
// reload 后由新 SW 把 content script 重新注入已打开的普通网页，页面无感恢复，无需刷新浏览器。
// - 仅对 reload 前置的 fushiReinjectPending 标记生效，普通 SW 冷启动不全量重注入；
// - 逐页探测 window.__fushiExtension（content.js 注入后置真、隔离世界随 reload 被拆即丢），
//   已有活着的 content script 就跳过，避免重复注入导致重复监听；
// - 受限页（chrome:// / 扩展页 / file://）与注入被拒的 tab 逐个 try/catch 忽略。
// 主 content script 组：<all_urls> 且只进顶层页的那组。frame-gate.js 那组（all_frames）不算——
// 它只是内嵌 UI frame 的唤起闸门，顶层页里自己就早退。
function fushiMainContentScriptGroups() {
  return (chrome.runtime.getManifest().content_scripts || [])
      .filter((g) => Array.isArray(g.matches) && g.matches.includes('<all_urls>') && !g.all_frames);
}

// 内嵌 UI frame 按需注入（frame-gate.js 发 fushiInjectEmbeddedFrame）：asbplayer「Anki Export」
// 这类 about:blank 对话框 iframe 里用户按了 Shift，把主 content script 整套注入**那一个** frame。
// 已注入（window.__fushiExtension）就跳过，避免重复监听。
async function fushiInjectEmbeddedFrame(tabId, frameId) {
  if (!chrome.scripting || !Number.isInteger(tabId) || !Number.isInteger(frameId) || frameId === 0) return false;
  const target = { tabId, frameIds: [frameId] };
  try {
    const probe = await chrome.scripting.executeScript({ target, func: () => !!window.__fushiExtension });
    if (probe && probe[0] && probe[0].result === true) return true;
    for (const g of fushiMainContentScriptGroups()) {
      if (Array.isArray(g.css) && g.css.length) await chrome.scripting.insertCSS({ target, files: g.css });
      if (Array.isArray(g.js) && g.js.length) await chrome.scripting.executeScript({ target, files: g.js });
    }
    return true;
  } catch (_) { return false; }
}

async function reinjectOpenTabs() {
  if (!chrome.scripting || !chrome.tabs) return;
  const groups = fushiMainContentScriptGroups();
  if (!groups.length) return;
  let tabs = [];
  try { tabs = await chrome.tabs.query({}); } catch (_) { return; }
  for (const tab of tabs) {
    if (!tab || tab.id == null) continue;
    const url = tab.url || '';
    if (!/^https?:\/\//i.test(url)) continue;
    for (const g of groups) {
      try {
        const probe = await chrome.scripting.executeScript({
          target: { tabId: tab.id },
          func: () => !!window.__fushiExtension,
        });
        if (probe && probe[0] && probe[0].result === true) continue;
        if (Array.isArray(g.css) && g.css.length) {
          await chrome.scripting.insertCSS({ target: { tabId: tab.id }, files: g.css });
        }
        if (Array.isArray(g.js) && g.js.length) {
          await chrome.scripting.executeScript({ target: { tabId: tab.id }, files: g.js });
        }
      } catch (_) { /* 受限页/注入被拒：忽略该 tab */ }
    }
  }
}

async function maybeReinjectAfterReload() {
  try {
    const st = await chrome.storage.local.get(['fushiReinjectPending']);
    if (!st.fushiReinjectPending) return;
    await chrome.storage.local.set({ fushiReinjectPending: false });
    await reinjectOpenTabs();
  } catch (_) { /* 重注入失败：用户仍可手动刷新恢复，不影响其它功能 */ }
}

// 自更新升级点：启动即主动检查版本（此前只有用户实际查词后才比对 → app 升级当天不查词
// 就一直停在旧弹窗）。SW 每次唤醒（顶层）+ 浏览器启动（onStartup）+ 安装/更新（onInstalled）
// 都打一次 /api/extension/status 拿当前内置指纹，走同一个 maybeSelfReload：不一致即从磁盘
// 拉新。附带效果：这次请求也刷新 app 侧扩展 last-seen（连接检测据此判断「插件已正常启用」）。
async function checkVersionOnStartup() {
  try {
    await installKindReady; // 第一次自报就带上安装方式
    // BUG-1079：请求体自报 build/version（不再写死 '{}'），app 端据此显示「浏览器中
    // 实际加载的版本」并在与内置指纹不一致时给出更新提示。心跳每分钟走这里一次，
    // 401 / 连不上时顺带重读自动配置——app 改密钥 / 端口后 ≤1 分钟自愈。
    const { response: r, base, token } = await fushiFetch(({ base, token }) => fetch(base + '/api/extension/status', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
      body: statusRequestBody(),
    }));
    if (!r.ok) return;
    const status = await responseJson(r);
    rememberHostStatus(base, token, status);
    if (status) await maybeSelfReload(status);
  } catch (_) { /* server 未开 / 离线：启动检查静默失败，下次查词仍会兜底比对 */ }
}
checkVersionOnStartup(); // SW 每次启动都主动检查一次版本 + 刷新 last-seen。
chrome.runtime.onStartup.addListener(() => { checkVersionOnStartup(); });
chrome.runtime.onInstalled.addListener((details) => {
  checkVersionOnStartup();
  // 用户反馈「扩展配置根本看不见」：工具栏图标被 default_popup 占着（onClicked 永不触发，
  // 见下方注释），options_page 在 Chrome 里只能经「chrome://extensions → 详情 → 扩展程序
  // 选项」或右键图标进入，装完扩展的人根本不知道有这一页。首装（且仅首装）自动打开一次，
  // 让用户至少见过它一面；后续更新（details.reason === 'update'）不打扰。
  try {
    if (details && details.reason === 'install') chrome.runtime.openOptionsPage();
  } catch (_) { /* 无 UI 环境 / 已被用户关闭：忽略 */ }
});
maybeReinjectAfterReload(); // BUG-1047：若上一轮是自更新 reload，补回已打开网页的 content script。

// BUG-1045：app 侧「插件已连接」判定 = 扩展最近 120s 内打过本机 server，且该 last-seen
// 只存在 app 内存里（app 重启即丢）。MV3 SW 空闲 ~30s 被回收、无常驻定时器 → 用户不主动
// 划词就会在 ~120s 后被判「未连接」，app 重启后更是一直「未连接」直到下次划词唤醒 SW。
// 用 chrome.alarms 每 60s（< 120s 窗口）唤醒 SW 打一次 /api/extension/status 刷新 last-seen，
// 让连接指示真实反映「扩展已加载可达」，app 重启后 ≤60s 自愈。复用 checkVersionOnStartup
// （既刷 last-seen 又顺带比对版本），自更新仍只在 build 变化时触发一次、由 BUG-1047 无感恢复。
try { chrome.alarms.create('fushiHeartbeat', { periodInMinutes: 1 }); } catch (_) { /* 无 alarms 权限：跳过心跳 */ }
if (chrome.alarms && chrome.alarms.onAlarm) {
  chrome.alarms.onAlarm.addListener((alarm) => {
    if (alarm && alarm.name === 'fushiHeartbeat') {
      checkVersionOnStartup();
      maybeExportSiteCookies(null);
    }
  });
}

// BUG-2480：漫画源登录——把浏览器里已登录的站点会话送给 Fushi。
// app 登录页点「从浏览器导入」后在 status 回包里登记 { host, nonce } 并在系统浏览器打开
// 该站；这边在该站页面加载完成 / 心跳时看到登记就 getAll 后回传。见 site-cookie-export.js。
let siteCookieExportInflight = null;
async function fetchCookieImportRequest() {
  const api = self.FUSHI_SITE_COOKIES;
  if (!api) return null;
  const conn = await cfg();
  try {
    const { response: r, base, token } = await fetchWithAutoConfigRetry(conn, ({ base, token }) => fetch(base + '/api/extension/status', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
      body: statusRequestBody(),
    }));
    if (!r.ok) return null;
    const status = await responseJson(r);
    rememberHostStatus(base, token, status);
    return api.parseImportRequest(status);
  } catch (_) {
    return null;
  }
}
async function siteHasOpenTab(host) {
  const api = self.FUSHI_SITE_COOKIES;
  try {
    const tabs = await chrome.tabs.query({});
    return tabs.some((tab) => !(tab && tab.incognito) && api.hostBelongsTo(api.hostOfUrl(tab && tab.url), host));
  } catch (_) {
    return false;
  }
}
// 只在「登记的站点确实开着标签页」时才送：登记存在但站点没打开，说明用户还没走到
// 浏览器那一步，送一份陈旧会话只会让 app 那边误以为已导入。
async function maybeExportSiteCookies(loadedUrl) {
  const api = self.FUSHI_SITE_COOKIES;
  if (!api || !chrome.cookies) return;
  if (siteCookieExportInflight) return;
  siteCookieExportInflight = (async () => {
    const request = await fetchCookieImportRequest();
    if (!request) return;
    if (loadedUrl != null) {
      if (!api.hostBelongsTo(api.hostOfUrl(loadedUrl), request.host)) return;
    } else if (!(await siteHasOpenTab(request.host))) {
      return;
    }
    let cookies = [];
    try {
      cookies = await chrome.cookies.getAll({ domain: request.host });
    } catch (_) {
      return;
    }
    const conn = await cfg();
    try {
      await fetchWithAutoConfigRetry(conn, ({ base, token }) => fetch(base + '/api/extension/site-cookies', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
        body: JSON.stringify(api.toPayload(request, cookies)),
      }));
    } catch (_) { /* app 没开 / 登记已撤：下次再说 */ }
  })().finally(() => { siteCookieExportInflight = null; });
}
if (chrome.tabs && chrome.tabs.onUpdated) {
  chrome.tabs.onUpdated.addListener((tabId, info, tab) => {
    if (info && info.status === 'complete' && tab && tab.url && !tab.incognito) maybeExportSiteCookies(tab.url);
  });
}

// TODO-1000 Netflix：offscreen 文档承载 tabCapture MediaRecorder。批量生成时按字幕逐句「回放
// 录制」——每句 seek 到句首、播到句尾录成一段自包含 webm（beginClip/endClip），随 mineClip 发给
// Fushi 转 GIF+句子音频。点扩展图标启动（需 activeTab 手势 + 关硬件加速才非黑），跨集自动切换。
let captureActive = false;

// 同一扩展只允许一个 offscreen 文档：录制与单词发音（反馈 8KlXeA-A0f）共用这一份，声明两种
// 用途。并发调用（查词连点 ♪ / 发音撞上起录）共享同一次在途 createDocument，否则第二次
// create 会抛「Only a single offscreen document may be created」。
let offscreenCreating = null;

function hasOffscreenApi() {
  return self.FUSHI_CAPABILITIES
    ? self.FUSHI_CAPABILITIES.hasOffscreen(chrome)
    : !!(chrome.offscreen && typeof chrome.offscreen.createDocument === 'function');
}

async function ensureOffscreen() {
  if (!hasOffscreenApi()) {
    throw new Error('offscreen-unavailable');
  }
  const has = await chrome.offscreen.hasDocument?.();
  if (has) return;
  if (!offscreenCreating) {
    offscreenCreating = chrome.offscreen.createDocument({
      url: 'offscreen.html',
      reasons: ['USER_MEDIA', 'AUDIO_PLAYBACK'],
      justification: 'Record the streaming tab to build Anki GIF cards (TODO-1000), '
        + 'and play dictionary word audio outside the page CSP.',
    }).finally(() => { offscreenCreating = null; });
  }
  await offscreenCreating;
}

// 反馈 8KlXeA-A0f：页面层查词弹窗的单词发音交 offscreen 文档播（页面里的 <audio> 吃页面
// CSP 的 media-src，X 等站点会拦掉 sync server 的音频端点）。浏览器没有 offscreen API
// （部分移动端 Chromium）或播放失败 → {ok:false}，content 侧回落页面内 <audio>。
async function playWordAudioOffscreen(url, volume) {
  try {
    await ensureOffscreen();
    const resp = await chrome.runtime.sendMessage({
      target: 'offscreen', type: 'playWordAudio', url, volume,
    });
    return { ok: !!(resp && resp.ok === true), error: resp && resp.error ? String(resp.error) : undefined };
  } catch (e) {
    return { ok: false, error: String(e && e.message || e) };
  }
}

// 徽标反馈：录制中在扩展图标上打红点，让用户**看得见**正在录（否则不知道录没录 → 制卡无音频
// 时误以为坏了）。tabCapture 需用户手势（点图标）启动，无法自动开——这是 Chrome 平台约束。
function setRecordingBadge(on) {
  try {
    chrome.action.setBadgeBackgroundColor({ color: on ? '#D32F2F' : '#00000000' });
    chrome.action.setBadgeText({ text: on ? '●' : '' });
    chrome.action.setTitle({
      title: on
          ? bgT('bg_badge_generating')
          : bgT('bg_badge_idle'),
    });
  } catch (_) { /* setBadge 在某些上下文不可用：忽略，不影响录制 */ }
  // BUG-1079：录制角标撤下后恢复自更新失效角标（若 stale 仍在）。录制中绝不动录制红点。
  if (!on) refreshUpdateBadge();
}

// 录制真相源是 **offscreen 文档**（它持有 MediaStream，跨整场持续录），不是这个易失的
// captureActive 标志——MV3 的 service worker 空闲约 30s 就被杀、重启后全局变量复位成 false，
// 但 offscreen 仍在录。故所有「在不在录」的判断都回 offscreen 问真态，SW 重启也不误判。
async function isOffscreenRecording() {
  try {
    if (!hasOffscreenApi() || typeof chrome.offscreen.hasDocument !== 'function') return false;
    const has = await chrome.offscreen.hasDocument();
    if (!has) return false;
    const resp = await chrome.runtime.sendMessage({ target: 'offscreen', type: 'isRecording' });
    return !!(resp && resp.recording);
  } catch (_) { return false; }
}

// SW 启动 / 点图标前：从 offscreen 真态回填 captureActive + 徽标（修复休眠重启后红点消失、
// 制卡误判「没录制」）。
async function syncCaptureState() {
  captureActive = await isOffscreenRecording();
  setRecordingBadge(captureActive);
  return captureActive;
}
syncCaptureState().catch(() => {}); // SW 每次启动都对齐一次真态

async function startTabCapture(tabId) {
  await ensureOffscreen();
  const streamId = await chrome.tabCapture.getMediaStreamId({ targetTabId: tabId });
  const resp = await chrome.runtime.sendMessage({
    target: 'offscreen', type: 'startCapture', streamId,
  });
  captureActive = !!(resp && resp.ok);
  setRecordingBadge(captureActive);
  return captureActive;
}

async function stopTabCapture() {
  try {
    await chrome.runtime.sendMessage({ target: 'offscreen', type: 'stopCapture' });
  } catch (_) { /* offscreen 已关：忽略 */ }
  captureActive = false;
  setRecordingBadge(false);
}

// 点扩展图标（唯一手势入口）：
// - 正在生成中/残留卡住状态 → 取消并清理（逃生口）。
// - Netflix 剧集播放页且本集有待生成项 → **就地**逐句回放录制（不 reload！Netflix DRM 会拒绝
//   为一个正在被录屏的**新加载**播放器解密 → M7375；录一个**已经在放**的播放器则没问题）。
// - YouTube → 让页面跑 YouTube 队列生成（等同点浮动按钮）。
// ── YouTube 批量制卡（在 service worker 里跑）──
// 每条只是 {videoId, 起止} → POST /api/mine，服务端 resolveYoutubeSource 从真实流精确裁
// GIF+音频，无需录屏、无回放，也**不需要视频页**。旧实现把循环放在 YouTube 页的 content
// script 里，于是按钮只在 YouTube 页可点，用户得先「点队列条目跳到视频页、等页面加载完」才能
// 生成（用户 2026-10-04：「点进去放一会儿视频才能制卡，能不能全自动」）。挪到这里后任何 tab
// 都能直接生成。进度/结果：popup 开着时看按钮（fushiYtBatchProgress 广播），关了看图标角标
// （剩余张数）+ 点击时所在页的 toast（普通网页才有 content script，chrome:// 页只有角标）。
//
// 进行中状态只放内存：SW 被杀 = 循环也没了，内存态天然与事实一致；放 storage 会留下
// 「永远生成中」的残影把按钮锁死。
//
// MV3 会杀掉空闲 30 秒、或等一个 fetch 太久的 SW，而单条裁 GIF+音频可能很慢。所以：
// ① 每成功一条**立刻**出队——被杀最多丢在途那一条，重跑时服务端回 duplicate 照样出队；
// ② 批量期间定时调扩展 API 续命；③ 进度 toast 不用常驻（SW 死了不会有人来撤它）；
// ④ popup 在 running 态定时回问 fushiYtBatchStatus，SW 重启后内存态为 null 即自动解锁。
let fushiYtBatch = null; // {done, total}；null = 空闲（total 为 0 = 已占位、还在读队列）
const FUSHI_YT_KEEPALIVE_MS = 20000;

// All three transports consume the same frozen mining context. No scheme values
// are trusted on the wire: the host resolves this opaque ID in the active profile.
function fushiSubtitleTracksBody(primary, secondary, cues) {
  const subtitleTracks = {};
  if (typeof primary === 'string' && primary) subtitleTracks.primary = primary;
  if (typeof secondary === 'string' && secondary) subtitleTracks.secondary = secondary;
  if (Array.isArray(cues) && cues.length) subtitleTracks.cues = cues;
  return Object.keys(subtitleTracks).length ? { subtitleTracks } : {};
}

// 制卡请求送到哪：带 overwriteNote = 覆写那张已有的卡（反馈 NRFGJuBBVY），请求体相同、外加笔记句柄。
// 单独的端点：旧 app 不认识它只会 404，不会当成新制一张。
function fushiMineEndpoint(overwriteNote) {
  return overwriteNote
    ? { path: '/api/anki/overwrite', note: { noteId: overwriteNote.noteId, noteCollection: overwriteNote.noteCollection } }
    : { path: '/api/mine', note: {} };
}

// 已有卡片的查看 / 撤销（mined-cards.js 发来的消息类型 → 端点）。
const FUSHI_CARD_PATHS = {
  cardMatches: '/api/anki/matches',
  cardOpen: '/api/anki/note/open',
  cardOverwriteUndo: '/api/anki/overwrite/undo',
};

function fushiMiningButtonBody(fields) {
  if (!fields || !fields.miningOverrides) return {};
  const overrides = JSON.parse(fields.miningOverrides);
  if (!overrides || !Object.hasOwn(overrides, 'miningButtonId')) return {};
  const id = overrides.miningButtonId;
  if (typeof id !== 'string' || !id) throw new Error('Invalid mining button');
  return { miningButtonId: id };
}

// 队列项随身带的页面媒体（content.js fushiAttachPageClips 写入）：{audioBase64, videoBase64, mediaStartMs}。
const FUSHI_PAGE_CLIP_KEY = 'fushiPageClip:';
async function fushiQueuedPageClip(q) {
  if (!q || q.pageClip !== true) return null;
  const key = FUSHI_PAGE_CLIP_KEY + q.id;
  const got = await chrome.storage.local.get([key]);
  return got[key] || null;
}
// 队列项一离队（生成成功 / popup 里删除 / 清空），它的媒体一起删。出队的地方有好几处，只在这里收。
chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !changes.fushiQueue) return;
  const ids = (list) => (Array.isArray(list) ? list : []).filter((q) => q && q.pageClip === true).map((q) => q.id);
  const kept = new Set(ids(changes.fushiQueue.newValue));
  const gone = ids(changes.fushiQueue.oldValue).filter((id) => !kept.has(id));
  if (gone.length) void chrome.storage.local.remove(gone.map((id) => FUSHI_PAGE_CLIP_KEY + id));
});

/**
 * 单条 YouTube 制卡请求。返回与 content 时代 mineYoutube 消息完全同形的 resp，
 * 交给 mine-outcome.js 的 fushiMineOutcome 分类。
 * @param {object} q 队列项（site:'youtube'）
 * @returns {Promise<{ok: boolean, status?: number, data?: object|null, error?: string}>}
 */
async function fushiMineYoutubeItem(q) {
  try {
    const pageClip = await fushiQueuedPageClip(q);
    const endpoint = fushiMineEndpoint(q.overwriteNote);
    const { response: r } = await fushiFetch(({ base, token, profileId }) => fetch(base + endpoint.path, {
      method: 'POST',
      headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
      body: JSON.stringify({
        ...endpoint.note,
        fields: q.fields, sentence: q.sentence || '',
        youtubeVideoId: q.youtubeId,
        clipStartMs: q.startV, clipEndMs: q.endV,
        ...(pageClip ? { pageClip } : {}),
        ...fushiSubtitleTracksBody(q.primarySubtitle, q.secondarySubtitle, q.subtitleCues),
        ...fushiMiningButtonBody(q.fields),
        // 标题由服务端从视频流解析，不用队列项里的。study 是入队那一刻冻结的统计身份（content.js
        // fushiEnqueue）：批量生成时不在视频页，只能靠它把成功的卡记到那条视频名下（反馈
        // PtsjrnVmH9）。旧队列项没有就不带。
        ...fushiMineSourceBody({ sourceUrl: q.sourceUrl, privateSource: q.privateSource === true }, {
          study: q.study && typeof q.study.mediaKey === 'string' && q.study.mediaKey
            ? { mediaKey: q.study.mediaKey, title: typeof q.study.title === 'string' ? q.study.title : '' } : null,
          site: 'YouTube',
        }),
      }),
    }));
    return await mineResponse(r);
  } catch (e) {
    return { ok: false, error: String(e && e.message || e), connection: await diagnoseConnectionCapped() };
  }
}
/**
 * /api/mine 的回包 → 交给 mine-outcome.js 分类的形状。没制成卡时带上连接诊断：同一个 404 / notConfigured
 * 在 app 与 fushi_server 上解法不同（app 里开服务 / 配 Anki，服务端去 WebUI 选卡存到哪）。
 * @param {Response} r
 * @returns {Promise<{ok: boolean, status: number, data: object|null, code?: string, connection?: object}>}
 */
async function mineResponse(r) {
  if (!r.ok) return { ok: false, status: r.status, data: null, ...(await failureDetails(r)) };
  const data = await r.json();
  return {
    ok: true, status: r.status, data,
    ...(data && data.result === 'notConfigured' ? { connection: await diagnoseConnectionCapped() } : {}),
  };
}

/**
 * 队列存储（chrome.storage.local）本身读写失败。只由下面三个队列存取函数包出来，批量循环只对这一类
 * 报「浏览器存储写不进去」；其余异常（分类器 / 逻辑 bug）照旧抛出，不被误报成存储故障（BUG-6364）。
 */
class FushiQueueStorageError extends Error {
  /** @param {unknown} cause */
  constructor(cause) {
    super(String((cause && cause.message) || cause));
    this.name = 'FushiQueueStorageError';
  }
}

/**
 * @template T
 * @param {() => Promise<T>} op 一次 chrome.storage.local 调用
 * @returns {Promise<T>}
 */
async function fushiQueueStorage(op) {
  try {
    return await op();
  } catch (e) {
    throw new FushiQueueStorageError(e);
  }
}

/** @returns {Promise<object[]>} 当前队列（storage 是跨标签唯一真相源）。 */
async function fushiReadQueue() {
  const got = await fushiQueueStorage(() => chrome.storage.local.get(['fushiQueue']));
  return Array.isArray(got.fushiQueue) ? got.fushiQueue : [];
}

/**
 * 只按 id 剔除一项：storage 读-改-写，生成期间别处新入队的不会被误删。
 * @param {string} id
 * @returns {Promise<void>}
 */
async function fushiRemoveQueuedId(id) {
  const fresh = await fushiReadQueue();
  await fushiQueueStorage(() => chrome.storage.local.set({ fushiQueue: fresh.filter((it) => !it || it.id !== id) }));
}

/**
 * 把一次失败记到队列项上（mine-outcome.js fushiQueueAfterMineFailure）：永久失败 / 反复失败的项
 * 进失败分组，不再参与下次生成（EMI05fe8RJ）。同样是 storage 读-改-写、只动这一项。
 * @param {string} id
 * @param {{cls: string, itemFault?: boolean, reason?: string|null}} outcome
 * @returns {Promise<boolean>} 这一次是否把该项移进了失败分组
 */
async function fushiRecordQueuedFailure(id, outcome) {
  const r = self.fushiQueueAfterMineFailure(await fushiReadQueue(), id, outcome);
  await fushiQueueStorage(() => chrome.storage.local.set({ fushiQueue: r.queue }));
  return r.movedToFailed;
}

/**
 * 与 action-popup.js fushiTabSite 同判据（hostname 后缀），不能用 URL 子串——
 * `google.com/search?q=netflix.com` 不是 Netflix 页。
 * @param {string} url
 * @returns {boolean}
 */
function fushiIsNetflixUrl(url) {
  try {
    const h = new URL(String(url || '')).hostname;
    return h === 'netflix.com' || h.endsWith('.netflix.com');
  } catch (_) { return false; }
}

/**
 * 借某个 tab 的 content script 弹 toast；没有 content script（chrome:// 页、已关）就算了。
 * @param {number|null|undefined} tabId
 * @param {string} text
 * @param {{sticky?: boolean, openSettings?: boolean}} [opts]
 * @returns {void}
 */
function fushiToastTab(tabId, text, opts) {
  if (!Number.isInteger(tabId)) return;
  const o = opts || {};
  try {
    // 只发顶层 frame：内嵌 UI frame（frame-gate.js 按需注入）里的实例不重复弹。
    chrome.tabs.sendMessage(tabId,
      { type: 'fushiToastMsg', text, sticky: !!o.sticky, openSettings: !!o.openSettings },
      { frameId: 0 },
      () => { try { void chrome.runtime.lastError; } catch (_) {} });
  } catch (_) {}
}

/** @returns {Promise<void>} 进度推给 popup（开着的话）+ 角标显示剩余张数。 */
async function fushiYtBatchPublish() {
  try {
    chrome.runtime.sendMessage({ type: 'fushiYtBatchProgress', batch: fushiYtBatch },
      () => { try { void chrome.runtime.lastError; } catch (_) {} });
  } catch (_) {}
  try {
    if (await isOffscreenRecording()) return; // Netflix 录制红点优先
    if (!fushiYtBatch) { await refreshUpdateBadge(); return; }
    chrome.action.setBadgeBackgroundColor({ color: '#1565C0' });
    chrome.action.setBadgeText({ text: String(fushiYtBatch.total - fushiYtBatch.done) });
  } catch (_) {}
}

/**
 * 逐条生成队列里全部待生成的 YouTube 项。只出队成功（含已存在）的项；可重试的失败留队，
 * 永久失败（服务端 errorKind:permanent / 请求不合法）与反复失败的项移进失败分组（EMI05fe8RJ：
 * 付费电影的卡旧实现永远留队，每次生成都先把它们重新解析一遍，拖慢并淹没新卡）。
 * @param {number|null|undefined} toastTabId 点击时的当前 tab（用来弹进度/结果 toast）
 * @returns {Promise<void>}
 */
async function fushiRunYoutubeQueue(toastTabId) {
  // 已在跑：重复点击不再开第二条循环。占位必须在第一个 await 之前同步完成——否则双击的两条
  // 消息都会先过这道检查再各自 await，跑出两条循环、每张卡制两遍。
  if (fushiYtBatch) return;
  fushiYtBatch = { done: 0, total: 0 };
  const keepAlive = setInterval(() => {
    try { chrome.runtime.getPlatformInfo(() => { try { void chrome.runtime.lastError; } catch (_) {} }); } catch (_) {}
  }, FUSHI_YT_KEEPALIVE_MS);
  let items = [];
  let ok = 0, unconfigured = 0, skipped = 0, movedToFailed = 0;
  let firstNotice = null;
  // 队列读写（chrome.storage.local）失败：浏览器的扩展存储坏了——典型是磁盘写满后 LevelDB
  // 停在 IO 错误态，腾出空间也要重启浏览器才恢复。此前这里一抛就冲出循环、连结果 toast 都不弹，
  // 用户看到的是「生成突然停了」。现在就地停下（成功的卡出不了队，接着制只会在下次重制），
  // 并如实说明原因与已制张数。
  let storageError = null;
  try {
    items = (await fushiReadQueue()).filter((it) =>
      it && it.site === 'youtube' && it.youtubeId && self.fushiQueueItemPending(it));
    if (!items.length) { fushiToastTab(toastTabId, bgT('gen_youtube_queue_empty')); return; }
    fushiYtBatch = { done: 0, total: items.length };
    await fushiYtBatchPublish();
    fushiToastTab(toastTabId, bgT('gen_progress', fushiYtBatch));
    for (const q of items) {
      // 生成期间用户可能在 popup 里删了/清空了：每条开工前对一次真相源，删掉的不制。
      if ((await fushiReadQueue()).some((it) => it && it.id === q.id)) {
        const o = self.fushiMineOutcome(await fushiMineYoutubeItem(q), bgT);
        if (o.cls === 'done') { ok++; await fushiRemoveQueuedId(q.id); }
        // 自带说明的（fushi_server）按它的说明报，不套「去 Fushi 里配 Anki」。
        else if (o.cls === 'unconfigured') { if (!o.notice) unconfigured++; }
        else if (await fushiRecordQueuedFailure(q.id, o)) movedToFailed++;
        // 一条条弹会被下一条进度盖掉；留第一条原因随最终结果一起给（同类失败通常同因）。
        if (o.notice && !firstNotice) firstNotice = o;
      } else {
        skipped++;
      }
      fushiYtBatch = { done: fushiYtBatch.done + 1, total: items.length };
      await fushiYtBatchPublish();
      fushiToastTab(toastTabId, bgT('gen_progress', fushiYtBatch));
    }
  } catch (e) {
    // 只认队列存储本身的失败；别的异常不是「存储坏了」，照旧抛出（finally 仍会清掉批次占位）。
    if (!(e instanceof FushiQueueStorageError)) throw e;
    storageError = e.message;
  } finally {
    clearInterval(keepAlive);
    fushiYtBatch = null;
    await fushiYtBatchPublish();
  }
  if (storageError !== null) {
    fushiToastTab(toastTabId, bgT('gen_stopped_storage_failed', { done: ok, error: storageError }), { sticky: true });
    return;
  }
  const fail = items.length - ok - skipped;
  let summary = unconfigured > 0
    ? bgT('gen_partial_anki_unconfigured', { done: ok, kept: fail })
    : bgT('gen_done_processed', { done: ok }) + (fail ? bgT('gen_done_failed_suffix', { fail }) : '');
  if (movedToFailed) summary += bgT('gen_done_moved_failed_suffix', { n: movedToFailed });
  if (firstNotice) summary += '\n' + firstNotice.notice;
  fushiToastTab(toastTabId, summary, { openSettings: !!(firstNotice && firstNotice.settingsFixable) });
}

// 能不能录标签页（Netflix 制卡的前提；安卓浏览器没有 tabCapture）。
function fushiCanRecordTab() {
  return !self.FUSHI_CAPABILITIES || self.FUSHI_CAPABILITIES.detect(chrome).tabCapture;
}

async function fushiIconClick(tab) {
  const got = await chrome.storage.local.get(['fushiQueue', 'fushiNfBatch']);
  if (got.fushiNfBatch && got.fushiNfBatch.active) {
    await stopTabCapture();
    try { await chrome.storage.local.remove(['fushiNfBatch']); } catch (_) {}
    try { await chrome.tabs.sendMessage(tab.id, { type: 'fushiToastMsg', text: bgT('bg_generation_cancelled') }, { frameId: 0 }); } catch (_) {}
    return;
  }
  const url = tab.url || '';
  const q = Array.isArray(got.fushiQueue) ? got.fushiQueue : [];
  // 与 action-popup.js fushiGenButtonState 同判据：只有「在 Netflix 页且有 Netflix 待生成项」才
  // 录 Netflix；其余一律在这里跑 YouTube 队列（不需要视频页，任何 tab 都行）。
  // 浏览器不能录标签页时同样只剩 YouTube 这一条。
  if (!(fushiCanRecordTab() && fushiIsNetflixUrl(url) && q.some((it) => it && it.site === 'netflix' && it.netflixId && self.fushiQueueItemPending(it)))) {
    await fushiRunYoutubeQueue(tab.id);
    return;
  }
  // 队列里所有含待生成项的剧集（去重）。当前正播这集若在其中，排到最前 → 它就地录（不导航、手势
  // 现成，最稳）；其余集靠导航（导航时**不录**，到位再录，避开「加载中录屏」的 M7375）。
  const episodes = [];
  for (const it of q) {
    // 与上面进 Netflix 分支同一判据：失败分组里的项不参与生成——只剩失败项的剧集不进批，否则会白导航、
    // 等播放器 / 片头门、开一次录屏，再因没有待生成项空跑一趟（EMI05fe8RJ）。
    if (it && it.site === 'netflix' && it.netflixId && self.fushiQueueItemPending(it)
      && episodes.indexOf(it.netflixId) < 0) episodes.push(it.netflixId);
  }
  if (!episodes.length) {
    try { await chrome.tabs.sendMessage(tab.id, { type: 'fushiToastMsg', text: bgT('bg_no_netflix_pending') }, { frameId: 0 }); } catch (_) {}
    return;
  }
  const curId = (url.match(/\/watch\/(\d+)/) || [])[1];
  if (curId && episodes.indexOf(curId) > 0) { episodes.splice(episodes.indexOf(curId), 1); episodes.unshift(curId); }
  await chrome.storage.local.set({ fushiNfBatch: { active: true, episodes: episodes, idx: 0, originalUrl: url } });
  if (curId && episodes[0] === curId) {
    // 第一集就是当前播放页 → 就地录：立刻起录屏（手势现成消费），content 收到 storage 变化即跑。
    await startTabCapture(tab.id);
  } else {
    // 当前不在第一集 → 导航过去（此时不录；到位后由 content 的 nfEnsureCapture 再开录）。
    await chrome.tabs.update(tab.id, { url: 'https://www.netflix.com/watch/' + episodes[0] });
  }
}

// TODO-1184：manifest 的 action 现在设了 default_popup（vendor/action-popup.html）→ 点图标只会
// 打开 popup，chrome.action.onClicked **永不触发**（故不再注册它）。原「点图标起录/跑队列」入口
// 迁到 action-popup.js 的「开始生成/录制」按钮：按钮点击是用户手势，query 到当前 tab 后发
// fushiIconAction 消息到这里，由下方 onMessage 分支调用同一个 fushiIconClick（逻辑不变，只换触发口）。

// 审计报告 #1295：抽屉 iframe 的面板过去把「宿主 origin」写在 URL 参数里自证——
// 任意网站嵌一句 `side-panel.html?fushiEmbed=1&fushiHostOrigin=https://evil.com`
// 就能让自己的 origin 通过校验。改为 **SW 背书的双向兑换**：
//   ① 抽屉 content script 要 token：SW 从 `sender.tab.url`（网页不可见、不可伪造）
//      取真 origin，签发一次性凭证（绑定 tabId，TTL 10 分钟）；
//   ② 面板 iframe 拿 token 来兑：核销 tabId 相符后回真 origin，供 ev.origin 校验。
// 攻击者直接嵌 iframe 手里没有 token（web 页发不了 runtime 消息），兑换必然落空 →
// EMBED_HOST_ORIGIN 恒为 ''，宿主消息全数丢弃（面板照常渲染，只是驱动不进来）。
const fushiEmbedTokens = new Map(); // token -> {tabId, origin, exp}
function fushiIssueEmbedToken(tabId, tabUrl) {
  let origin = '';
  try { origin = new URL(tabUrl).origin; } catch (_) { return null; }
  if (!origin || origin === 'null' || !Number.isInteger(tabId)) return null;
  const now = Date.now();
  for (const [t, r] of fushiEmbedTokens) if (r.exp < now) fushiEmbedTokens.delete(t);
  let token;
  try { token = crypto.randomUUID(); } catch (_) {
    token = now.toString(36) + '-' + Math.random().toString(36).slice(2);
  }
  fushiEmbedTokens.set(token, { tabId, origin, exp: now + 600000 });
  return token;
}
function fushiRedeemEmbedToken(token, senderTabId) {
  if (!token || typeof token !== 'string') return '';
  const rec = fushiEmbedTokens.get(token);
  if (!rec || rec.exp < Date.now()) { fushiEmbedTokens.delete(token); return ''; }
  // token 换 Tab 用不了：核销方必须是签发时那个标签页。
  if (!Number.isInteger(senderTabId) || rec.tabId !== senderTabId) return '';
  return rec.origin;
}

// BUG-2574：B 站番剧（PGC）的 playurl 必须在**页面主世界**里取，返回原始响应体（音轨仍由
// 服务端解析）。
//
// 为什么不是服务端：`pgc/player/web/playurl` 的大会员内容要带 SESSDATA，而服务端是匿名请求
// （`bilibili_clip_miner.dart`）→ 拿不到音频流，整张卡失败。
// 为什么不是本 SW 直接 fetch：该接口的 CORS 只放行 `https://www.bilibili.com` 一个源（实测
// `Access-Control-Allow-Origin` 就是它 + `Access-Control-Allow-Credentials: true`），从
// chrome-extension 源发出的请求**读不到响应体**。
// 页面主世界两者都满足（Origin 是页面自己、cookie 自动带上），且只回传响应体——凭据不出浏览器。
// 番剧页 CSP 实测为空，`world:'MAIN'` 注入不会被拦；真被拦/未登录/接口改版都返回 null，
// 调用方据此回落到「没有可裁源」的既有行为。
const FUSHI_BILIBILI_PGC_RESOLVE_TIMEOUT_MS = 8000;

async function fushiResolveBilibiliPgcPlayurl(tabId, epId) {
  let results = null;
  try {
    results = await Promise.race([
      chrome.scripting.executeScript({
        target: { tabId: tabId },
        world: 'MAIN',
        // func 被序列化后注入另一个世界，**不得闭包引用本作用域**的任何变量。
        args: [String(epId)],
        func: async (epid) => {
          try {
            const res = await fetch(
              'https://api.bilibili.com/pgc/player/web/playurl?ep_id='
                + encodeURIComponent(epid) + '&fnval=4048&fourk=1',
              { credentials: 'include' });
            if (!res.ok) return null;
            return await res.text();
          } catch (_) {
            return null;
          }
        },
      }),
      // 注入可能被页面 CSP 拦、页面可能正忙：制卡不该被它挂住，超时即当作解析失败。
      new Promise((resolve) => {
        setTimeout(() => resolve(null), FUSHI_BILIBILI_PGC_RESOLVE_TIMEOUT_MS);
      }),
    ]);
  } catch (_) {
    return null;
  }
  const body = results && results[0] ? results[0].result : null;
  return (typeof body === 'string' && body) ? body : null;
}

// 反馈 Atbl_kOuZK：B 站稿件（`/video/BV...`）的 view + playurl 也改在**页面主世界**里取，
// 回传 playurl 原始响应体，服务端只挑音轨。
//
// 为什么不再让服务端匿名去取：服务端发的是不带 cookie 的裸请求，B 站风控对它回
// HTTP 412（海外 IP / 代理出口尤其常见），而同一台机器、同一个出口上的页面本身能正常
// 播放——页面的请求带着用户自己的会话 cookie。这里发的就是页面自己会发的那两个请求
// （同源 Origin、浏览器自动带 cookie），不改 UA、不伪造任何头，凭据不出浏览器，只回传
// 响应体。取不到（注入被拦 / 接口改版 / 超时）返回 null，调用方照旧让服务端自己解析。
async function fushiResolveBilibiliUgcPlayurl(tabId, bvid, page) {
  let results = null;
  try {
    results = await Promise.race([
      chrome.scripting.executeScript({
        target: { tabId: tabId },
        world: 'MAIN',
        // func 被序列化后注入另一个世界，**不得闭包引用本作用域**的任何变量。
        args: [String(bvid), Number.isInteger(page) && page >= 1 ? page : 1],
        func: async (bv, p) => {
          try {
            const viewRes = await fetch(
              'https://api.bilibili.com/x/web-interface/view?bvid='
                + encodeURIComponent(bv),
              { credentials: 'include' });
            if (!viewRes.ok) return null;
            const view = await viewRes.json();
            if (!view || view.code !== 0 || !view.data) return null;
            const pages = Array.isArray(view.data.pages) ? view.data.pages : [];
            const entry = (p >= 1 && p <= pages.length) ? pages[p - 1] : pages[0];
            const cid = (entry && entry.cid) || view.data.cid;
            if (!cid) return null;
            const playRes = await fetch(
              'https://api.bilibili.com/x/player/playurl?bvid='
                + encodeURIComponent(bv) + '&cid=' + encodeURIComponent(String(cid))
                + '&fnval=4048&fourk=1',
              { credentials: 'include' });
            if (!playRes.ok) return null;
            return await playRes.text();
          } catch (_) {
            return null;
          }
        },
      }),
      new Promise((resolve) => {
        setTimeout(() => resolve(null), FUSHI_BILIBILI_PGC_RESOLVE_TIMEOUT_MS);
      }),
    ]);
  } catch (_) {
    return null;
  }
  const body = results && results[0] ? results[0].result : null;
  return (typeof body === 'string' && body) ? body : null;
}

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  // 发给 offscreen 的消息由 offscreen 处理，background 不插手。
  if (msg && msg.target === 'offscreen') return false;
  if (msg && msg.type === 'fushiInjectEmbeddedFrame') {
    const tabId = _sender && _sender.tab ? _sender.tab.id : null;
    const frameId = _sender ? _sender.frameId : null;
    fushiInjectEmbeddedFrame(tabId, frameId).then((ok) => sendResponse({ ok }), () => sendResponse({ ok: false }));
    return true;
  }
  // canvas 阅读器抓图取词（canvas-ocr.js）：canvas 被跨源图片污染、toDataURL 读不出像素时，
  // 截发消息那个标签页的可视区，由 content 按 canvas 的视口矩形裁剪。captureVisibleTab 截的是
  // **窗口里的活动标签页**：发消息的页不是活动页（后台标签）就不截，否则截到的是别的页面；
  // 子 frame 的视口坐标与整页截图对不上，也不截。
  if (msg && msg.type === 'canvasOcrCapture') {
    const tab = _sender && _sender.tab;
    if (!tab || tab.active !== true || (_sender.frameId || 0) !== 0) {
      sendResponse({ ok: false, error: 'tab-not-visible' });
      return false;
    }
    try {
      Promise.resolve(chrome.tabs.captureVisibleTab(tab.windowId, { format: 'png' })).then(
        (dataUrl) => sendResponse(typeof dataUrl === 'string' && dataUrl
          ? { ok: true, dataUrl }
          : { ok: false, error: 'empty-capture' }),
        (e) => sendResponse({ ok: false, error: String(e && e.message || e) }));
    } catch (e) {
      sendResponse({ ok: false, error: String(e && e.message || e) });
      return false;
    }
    return true;
  }
  // TODO-1184：来自 action popup「开始生成/录制」按钮的手势入口（替代已失效的 onClicked）。
  // popup 已 query 到当前 tab（{id,url}），这里直接跑原 fushiIconClick（Netflix 就地录 / YouTube 队列）。
  if (msg && msg.type === 'fushiIconAction') {
    fushiIconClick(msg.tab || {}).catch(() => {});
    sendResponse({ ok: true });
    return true;
  }
  // popup 打开时问一次 YouTube 批量进度（内存态，见 fushiYtBatch）。
  if (msg && msg.type === 'fushiYtBatchStatus') {
    sendResponse({ ok: true, batch: fushiYtBatch });
    return true;
  }
  // 原生浏览器侧边栏入口（**尽力而为的兜底路径**，不是主路径）。
  //
  // chrome.sidePanel.open() 要求「瞬态用户激活」，而扩展消息**不传递**用户激活：内容脚本里
  // Shift+S 那个真实按键的激活，跨 runtime.sendMessage 到达 service worker 时已经没有了。
  // 内容脚本自己又调不到 sidePanel API（该命名空间只存在于扩展页面/SW 上下文）。所以页面内
  // 的任何手势都开不了侧边栏——唯一可靠入口是扩展图标 popup，它本身就在扩展上下文里，
  // vendor/action-popup.js 已改成在 click 的同步栈第一句直接调 open()，不再绕这条消息。
  //
  // 这里保留本分支的意义有两条：① 若将来 Chrome 放宽（或 popup 兜底转发到这里）能直接生效；
  // ② **把失败原样回报给调用方**，让页面侧给用户可见提示，而不是静默什么都不发生。
  // 另外：open() 必须是拿到激活后的第一句——原实现先 `await setOptions(...)`，其 resolve 落在
  // 新的宏任务里，激活早已过期，等于自己把仅有的机会也丢掉了。setOptions 不需要激活，挪到
  // open() 之后补（manifest 的 side_panel.default_path 已足以让 open() 用对页面）。
  // 字幕抽屉（mobile-drawer.js）：iframe 里的扩展页拿不到宿主标签身份，content script
  // 又没有 chrome.tabs 可用。这里 SW 如实认出发信标签，据此签发嵌入 token（见下）；
  // tabId 一并回报只作诊断，**不供抽屉拼进 URL**——面板要用的 tabId 走 drawerEmbedVerify
  // 现取，参数自证的路已经拆掉（审计报告 #1295）。
  if (msg && msg.type === 'drawerSelfTab') {
    const tid = _sender && _sender.tab && Number.isInteger(_sender.tab.id) ? _sender.tab.id : null;
    sendResponse({
      ok: true,
      tabId: tid,
      // 审计报告 #1295：随标签 id 一并签发嵌入凭证（真 origin 由 SW 从 sender.tab.url
      // 取得，只有拿 token 来兑的面板能知道）。签发失败（异常 sender）回 null——
      // 面板端 fail-closed，宿主消息通道整个关死。
      token: tid != null ? fushiIssueEmbedToken(tid, _sender.tab.url) : null,
    });
    return true;
  }
  if (msg && msg.type === 'drawerEmbedVerify') {
    // 面板 iframe 持 token 核销；核销方 tab 必须与签发时一致。
    const senderTid = _sender && _sender.tab && Number.isInteger(_sender.tab.id)
      ? _sender.tab.id
      : null;
    // 审计报告 #1295 第二半：**目标 tabId 同样不许自证**。旧版把它写在
    // side-panel.html?fushiTabId=N 里，嵌入方随手填别人的号，就能拿这张面板去驱动
    // 受害者的另一个标签页（跨源读不到内容，但点击劫持能借用户的手点选轨/跳转）。
    // 面板真正该驱动的只有「装着它自己的那一页」——正是 sender.tab.id，SW 如实给出，
    // 网页伪造不了。它不依赖 token：file:// 这类签不出 origin 的页面照样拿得到 tabId，
    // 只是宿主消息通道仍关着（origin 兑不出）。
    sendResponse({
      ok: true,
      origin: fushiRedeemEmbedToken(msg.token, senderTid),
      tabId: senderTid,
    });
    return true;
  }
  if (msg && msg.type === 'openSubtitleSidePanel') {
    const tabId = Number.isInteger(msg.tabId)
      ? msg.tabId
      : (_sender && _sender.tab && Number.isInteger(_sender.tab.id) ? _sender.tab.id : null);
    if (tabId == null || !chrome.sidePanel || typeof chrome.sidePanel.open !== 'function') {
      const sidebar = self.FUSHI_CAPABILITIES ? self.FUSHI_CAPABILITIES.sidebarAction(chrome) : null;
      if (sidebar) {
        try {
          Promise.resolve(sidebar.open()).then(
            () => sendResponse({ ok: true }),
            (error) => sendResponse({ ok: false, error: String(error && error.message || error) }));
        } catch (error) {
          sendResponse({ ok: false, error: String(error && error.message || error) });
        }
        return true;
      }
      sendResponse({ ok: false, error: 'side-panel-unavailable' });
      return true;
    }
    let opening = null;
    try {
      opening = chrome.sidePanel.open({ tabId });
    } catch (error) {
      sendResponse({ ok: false, error: String(error && error.message || error) });
      return true;
    }
    Promise.resolve(opening).then(
      () => {
        try { chrome.sidePanel.setOptions({ tabId, path: 'side-panel.html', enabled: true }); } catch (_) {}
        sendResponse({ ok: true });
      },
      (error) => { sendResponse({ ok: false, error: String(error && error.message || error) }); });
    return true;
  }
  // 「打开扩展设置」：content script 里 chrome.runtime.openOptionsPage 不可用（只在扩展页面
  // 上下文存在），故页面侧（字幕面板齿轮、报错 toast）统一发这条消息，由 SW 代开。
  if (msg && msg.type === 'openOptions') {
    // 打不开（部分移动端浏览器）时退回普通标签页。
    const openInTab = () => {
      try { chrome.tabs.create({ url: chrome.runtime.getURL('options.html') }); } catch (_) {}
    };
    try {
      const opened = chrome.runtime.openOptionsPage();
      if (opened && typeof opened.catch === 'function') opened.catch(openInTab);
    } catch (_) { openInTab(); }
    sendResponse({ ok: true });
    return true;
  }
  // 反馈 biLEesNqWb：工具栏菜单的「Fushi 配置」下拉。
  if (msg && msg.type === 'fushiProfiles') {
    listFushiProfiles().then(sendResponse, (e) => sendResponse({ ok: false, error: String(e && e.message || e) }));
    return true;
  }
  if (msg && msg.type === 'fushiSelectProfile') {
    selectFushiProfile(msg.profile).then(sendResponse, (e) => sendResponse({ ok: false, error: String(e && e.message || e) }));
    return true;
  }
  if (msg && msg.type === 'playWordAudio') {
    playWordAudioOffscreen(msg.url, msg.volume).then(sendResponse);
    return true;
  }
  if (msg && msg.type === 'studySample') {
    // 隐身窗口不计学习统计，与 app 内浏览器的无痕标签页同一条规矩。
    if (fushiSenderIsPrivate(_sender)) {
      sendResponse({ ok: false, error: 'incognito' });
      return true;
    }
    noteStudySample(_sender, msg.sample);
    forwardStudySample(msg.sample).then(sendResponse, () => sendResponse({ ok: false }));
    return true;
  }
  // BUG-1525：查词性能诊断不走 cfg()/localhost，避免“记录日志”本身污染被测热路径。
  // 最近 80 条异步 debounce 到扩展本地存储；设置页可查看/复制/清空，SW 重启后仍在。
  if (msg && msg.type === 'lookupPerf') {
    recordLookupPerf(msg.entry);
    sendResponse({ ok: true });
    return true;
  }
  if (msg && msg.type === 'lookupPerfGet') {
    lookupPerfReady.then(() => sendResponse({ ok: true, logs: lookupPerfLogs.slice() }));
    return true;
  }
  if (msg && msg.type === 'lookupPerfClear') {
    lookupPerfReady.then(async () => {
      try {
        lookupPerfStorageEpoch += 1;
        lookupPerfLogs = [];
        if (lookupPerfFlushTimer !== null) clearTimeout(lookupPerfFlushTimer);
        lookupPerfFlushTimer = null;
        // 已经进入 storage.set 的旧写入必须先结束，再 remove；epoch 同时让尚未开始的
        // 旧快照失效，清空不会被竞态写回“复活”。
        await lookupPerfWritePromise.catch(() => {});
        await chrome.storage.local.remove(LOOKUP_PERF_STORAGE_KEY);
        sendResponse({ ok: true });
      } catch (error) {
        sendResponse({ ok: false, error: String(error && error.message || error) });
      }
    });
    return true;
  }
  const messageStartedAt = performance.now();
  const messageStartedEpochMs = performance.timeOrigin + messageStartedAt;
  const lookupTrace = msg && msg.type === 'lookup' ? {
    id: nextLookupPerfId(),
    term: String(msg.term || ''),
    maximumTerms: Number.isInteger(msg.maximumTerms)
      ? Math.max(1, Math.min(50, msg.maximumTerms))
      : 10,
    clientSentEpochMs: typeof msg.clientSentEpochMs === 'number'
      ? msg.clientSentEpochMs : null,
    phase: 'handler-enter',
    pendingTimers: [],
  } : null;
  if (lookupTrace) {
    // 正常的快速查询不在 in-flight 期间触发 storage 写入；若超过 1 秒，下面的
    // still-pending 记录会持久化 start + pending，崩溃/永久挂起也有证据。
    recordLookupPerf({
      id: lookupTrace.id,
      surface: 'service-worker',
      stage: 'request-start',
      term: lookupTrace.term,
      maximumTerms: lookupTrace.maximumTerms,
      ...(lookupTrace.clientSentEpochMs != null ? {
        dispatchToHandlerMs: Number(
          Math.max(0, messageStartedEpochMs - lookupTrace.clientSentEpochMs).toFixed(1)),
      } : {}),
    }, false);
    for (const thresholdMs of [1000, 3000]) {
      lookupTrace.pendingTimers.push(setTimeout(() => recordLookupPerf({
        id: lookupTrace.id,
        surface: 'service-worker',
        stage: 'still-pending',
        term: lookupTrace.term,
        maximumTerms: lookupTrace.maximumTerms,
        phase: lookupTrace.phase,
        pendingElapsedMs: thresholdMs,
        actualElapsedMs: Number((performance.now() - messageStartedAt).toFixed(1)),
      }), thresholdMs));
    }
  }
  (async () => {
    // cfg() 失败时（storage 不可读）catch 分支的诊断仍需要一个 base：取当前自动配置，
    // 与 cfg() 同一取值规则（resolveConnection），不另拼一份。
    let { base, token } = resolveConnection(null);
    let cfgMs = 0;
    // 本消息的 Fushi API 请求：401 / 连不上时经 fetchWithAutoConfigRetry 重读自动配置并
    // 至多重试一次；重试换了连接就同步更新这里的 base / token（字体 URL、诊断都用它们）。
    const fushiRequest = async (request) => {
      const out = await fetchWithAutoConfigRetry({ base, token }, request);
      ({ base, token } = out);
      return out.response;
    };
    try {
      if (lookupTrace) lookupTrace.phase = 'config';
      const cfgStartedAt = performance.now();
      ({ base, token } = await cfg());
      cfgMs = performance.now() - cfgStartedAt;
      if (msg.type === 'dictMediaConfig') {
        // TODO-1215: content-script dict media image rewrite needs the server
        // base URL + token to build GET /api/media/dictionary. Same source as
        // lookup/mine (cfg()): installer-injected defaults or options override.
        // BUG-4394：token 是派生的作用域 key 还是原值、什么时候什么都不给，见 dictMediaCredential。
        ({ base, token } = await dictMediaCredential());
        sendResponse({ ok: !!base, base, token });
      } else if (msg.type === 'subtitleFonts') {
        // 字幕外观的字体下拉 + 覆盖层 @font-face：字体真源在 app（自定义字体目录）。
        // 列表经 POST /api/extension/fonts（Basic 鉴权）；每条附上可直接进 @font-face 的
        // 文件 URL（GET /api/extension/fonts/file?id=&token=，与 dict-media 图片同款「查询串
        // 带 token」——content script 的 @font-face 请求发不了鉴权头）。app 没开 → ok:false，
        // 下拉只剩本机字体栈，覆盖层回落 CSS 默认字体。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/extension/fonts', {
          method: 'POST',
          signal: AbortSignal.timeout(8000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: '{}',
        }));
        const data = r.ok ? await r.json() : null;
        sendResponse({
          ok: r.ok,
          status: r.status,
          fonts: decorateSubtitleFonts(data && data.fonts, base, token),
          recommended: data && Array.isArray(data.recommended) ? data.recommended : [],
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'subtitleFontDownload') {
        // 下拉旁「下载」：让 app 走它自己的推荐字体下载（多源回退 + 校验 + 入目录），扩展只等结果。
        // CJK 字体十几 MB，给足超时；MV3 SW 有在途 fetch 不会被回收。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/extension/fonts/download', {
          method: 'POST',
          signal: AbortSignal.timeout(10 * 60 * 1000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({ name: String(msg.name || '') }),
        }));
        let data = null;
        try { data = await r.json(); } catch (_) {}
        sendResponse({
          ok: r.ok && !!(data && data.ok),
          status: r.status,
          error: data && data.error ? String(data.error) : (r.ok ? null : 'http_' + r.status),
          fonts: decorateSubtitleFonts(data && data.fonts, base, token),
        });
      } else if (msg.type === 'connectionStatus') {
        sendResponse({ ok: true, connection: await diagnoseConnection(msg.force === true) });
      } else if (msg.type === 'popupSize') {
        // 弹窗尺寸精细化 Phase D：content.js 拖弹窗右下角把手松手后，把最终基准最大宽高经此
        // 回写 app（POST /api/extension/popup-size，Basic auth 与查词同源）。app 侧 clamp
        // (250-2000/200-1600) + 「拖即解锁」extensionPopupIndependentSize=true + 写扩展键，
        // 下次查词以新尺寸下发。lookup 样板同款鉴权头，不新开无鉴权入口。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/extension/popup-size', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({ maxWidth: msg.maxWidth, maxHeight: msg.maxHeight }),
        }));
        sendResponse({ ok: r.ok, status: r.status });
      } else if (msg.type === 'popupSettings') {
        // 弹窗里的「弹窗设置」面板：读写 app 的同一份设置，回包带写入后的 theme。
        const colorScheme = await extensionColorScheme();
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/extension/popup-settings', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify(Object.assign({}, msg.request, colorScheme ? { colorScheme } : {})),
        }));
        sendResponse({ ok: r.ok, status: r.status, data: r.ok ? await r.json() : null });
      } else if (msg.type === 'lookup') {
        const lookupId = lookupTrace.id;
        const maximumTerms = lookupTrace.maximumTerms;
        const colorScheme = await extensionColorScheme();
        const study = await studyIdentityFor(_sender, null);
        lookupTrace.phase = 'fetch-headers';
        const fetchStartedAt = performance.now();
        // 查词 fetch 必须有上限：app 侧一旦长阻塞（词典重载/磁盘 stall），无超时的 await 会让
        // sendResponse 永不被调——Side Panel 的「正在查词…」就永久停留。超时走下方 catch 分支
        // 回错误响应，用户看到可重试的失败文案而不是无限转圈。上限 > Side Panel 兜底(8s)，
        // 正常慢查询不受影响。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/lookup/dictionary', {
          method: 'POST',
          signal: AbortSignal.timeout(10000),
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({
            term: msg.term,
            record: msg.record === true && !fushiSenderIsPrivate(_sender),
            // BUG-871: popup HTML already contains the entries; only bestLength is
            // consumed from result, so avoid transferring the full duplicate result.
            popupOnly: true,
            maximumTerms,
            lookupTraceId: lookupId,
            // BUG-1718：已缓存的弹窗 CSS 尾段指纹。字段在 = 本客户端认识该契约；
            // 与服务端当前指纹一致时服务端只回指纹不回正文（数百 KB 不上路）。
            stylesRevision: fushiPopupCss.revision,
            // 扩展主题显式 light/dark：让 app 按这个明暗生成弹窗配色（旧 app 忽略该字段）。
            ...(colorScheme ? { colorScheme } : {}),
            // 原文自带振假名 `[{s,e,r}]`（以 term 为坐标系）：app 让引擎把读音吻合的同长度
            // 候选排前面。只在非空时带（旧 app 忽略该字段）。
            ...(Array.isArray(msg.ruby) && msg.ruby.length ? { ruby: msg.ruby } : {}),
            // 本标签页正在统计的网页视频：有结果的查词记到它名下（反馈 PtsjrnVmH9；旧 app 忽略）。
            ...(study ? { study } : {}),
          }),
        }));
        const headersAt = performance.now();
        const serverTiming = parseLookupServerTiming(r.headers.get('server-timing'));
        const serverCache = r.headers.get('x-fushi-lookup-cache');
        const reflectedTraceId = r.headers.get('x-fushi-lookup-id');
        lookupTrace.phase = 'response-body';
        const raw = r.ok ? await r.text() : '';
        const bodyAt = performance.now();
        let data = null;
        let parseError = null;
        const parseStartedAt = performance.now();
        lookupTrace.phase = 'outer-json-parse';
        if (r.ok) {
          try {
            data = JSON.parse(raw);
            fushiMergePopupCss(data); // BUG-1718：并进/回填词典 CSS 尾段
            rememberAppLocale(data && data.appLocale);
            rememberAppTheme(data && data.theme);
          } catch (error) { parseError = String(error && error.message || error); }
        }
        const finishedAt = performance.now();
        lookupTrace.phase = 'response-ready';
        for (const timer of lookupTrace.pendingTimers) clearTimeout(timer);
        lookupTrace.pendingTimers = [];
        const lookupPerf = {
          id: lookupId,
          surface: 'service-worker',
          stage: 'response',
          term: String(msg.term || ''),
          maximumTerms,
          status: r.status,
          ok: r.ok && data !== null,
          ...(lookupTrace.clientSentEpochMs != null ? {
            dispatchToHandlerMs: Number(
              Math.max(0, messageStartedEpochMs - lookupTrace.clientSentEpochMs).toFixed(1)),
          } : {}),
          cfgMs: Number(cfgMs.toFixed(1)),
          fetchHeadersMs: Number((headersAt - fetchStartedAt).toFixed(1)),
          responseBodyMs: Number((bodyAt - headersAt).toFixed(1)),
          outerJsonParseMs: Number((finishedAt - parseStartedAt).toFixed(1)),
          totalMs: Number((finishedAt - messageStartedAt).toFixed(1)),
          slow: finishedAt - messageStartedAt >= 1000,
          responseChars: raw.length,
          responseBytes: Number(r.headers.get('content-length')) || null,
          contentEncoding: r.headers.get('content-encoding') || 'identity',
          ...(serverCache ? { serverCache } : {}),
          ...(reflectedTraceId ? { serverTraceMatched: reflectedTraceId === lookupId } : {}),
          ...serverTiming,
          ...(parseError ? { parseError } : {}),
        };
        let failed = null;
        if (!r.ok) {
          // HTTP 失败本身已经终态，先持久化；连接分类另设上限并单独计时，不能让
          // 一个无 timeout 的诊断把查词回调继续挂住或伪装成 SW/IPC 延迟。
          recordLookupPerf(lookupPerf);
          lookupTrace.phase = 'connection-diagnostic';
          const diagnosticStartedAt = performance.now();
          failed = await failureDetails(r);
          lookupPerf.diagnosticMs = Number(
            (performance.now() - diagnosticStartedAt).toFixed(1));
          recordLookupPerf({
            id: lookupId,
            surface: 'service-worker',
            stage: 'connection-diagnostic',
            term: lookupTrace.term,
            diagnosticMs: lookupPerf.diagnosticMs,
            connectionState: failed.connection.state,
          });
        }
        lookupPerf.responseReadyEpochMs = performance.timeOrigin + performance.now();
        sendResponse({
          ok: r.ok && data !== null,
          status: r.status,
          data,
          lookupPerf,
          ...(failed || {}),
        });
        // 先把结果交给页面，再异步写环形日志；诊断绝不延长弹框首显。
        if (r.ok) recordLookupPerf(lookupPerf);
        // BUG-726：先回结果再检查自更新（reload 杀 SW，绝不能挡在 sendResponse 前面）。
        maybeSelfReload(data);
      } else if (msg.type === 'lookupAudio') {
        // 单词音频：POST /api/lookup/audio，请求体 = popup.js 的 wordAudioRequestOf(entry)
        // （msg.request，原样转发，BUG-5946；app 侧由 WordAudioRequest.fromJson 解析）→ server 用
        // 与 app 同一 lookupAudio 解析出音频字节，回 {url,contentType}，url 是
        // 免鉴权短命 /api/lookup/audio/file?id=。content-script 的 HTML5 Audio 直接播该 url。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/lookup/audio', {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify(msg.request || {}),
        }));
        if (!r.ok) { sendResponse({ ok: false, status: r.status, url: null }); return; }
        const data = await r.json();
        sendResponse({ ok: !!(data && data.url), url: (data && data.url) || null, contentType: (data && data.contentType) || null });
      } else if (msg.type === 'lookupAudioList') {
        // 「选择音频源」菜单：POST /api/lookup/audio/list，请求体同上（msg.request 原样转发）→
        // {audioSources:[{name, variant, url, sourceIndex, variantIndex}]}（后两个是制卡时找回
        // 同一条发音的身份，旧 app 不带就不补），url 同为免鉴权短命 /api/lookup/audio/file?id=。
        // 旧 app 无该端点 → !r.ok → 空列表（popup.js 按「暂无发音」处理）。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/lookup/audio/list', {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify(msg.request || {}),
        }));
        if (!r.ok) { sendResponse({ ok: false, status: r.status, audioSources: [] }); return; }
        const data = await r.json();
        const list = data && Array.isArray(data.audioSources) ? data.audioSources : [];
        sendResponse({
          ok: true,
          audioSources: list.filter((s) => s && typeof s.url === 'string' && s.url).map((s) => ({
            name: typeof s.name === 'string' ? s.name : '',
            variant: typeof s.variant === 'string' ? s.variant : '',
            url: s.url,
            ...(typeof s.sourceIndex === 'string'
              ? { sourceIndex: s.sourceIndex, variantIndex: String(s.variantIndex || '0') } : {}),
          })),
        });
      } else if (msg.type === 'lookupLemmas') {
        // 弹窗「内容内搜索」变形匹配（搜 take 命中 took）：POST /api/lookup/lemmas
        // {texts:[…]} → {tokens:[[[start,length,lemma],…],…] | null}，由 app / 服务端的本机词典
        // 引擎代算（扩展里没有词典引擎）。旧 app 无该端点 / 失败 → tokens:null，popup.js 退回子串匹配。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/lookup/lemmas', {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({ texts: Array.isArray(msg.texts) ? msg.texts : [] }),
        }));
        if (!r.ok) { sendResponse({ ok: false, status: r.status, tokens: null }); return; }
        const data = await r.json();
        sendResponse({ ok: true, tokens: data && Array.isArray(data.tokens) ? data.tokens : null });
      } else if (msg.type === 'youtubeCaptions') {
        // A（BUG-783 后续）：扩展抓 YouTube 网页视频**真整集字幕**——POST /api/youtube/captions
        // {videoId,preferLang} → server 复用 app 内已修的解析器（androidVr getPlayerResponse +
        // format-3 timedtext），回全部轨（自动/人工）+ cue。Basic auth 与查词同源。best-effort：
        // 失败/无字幕回 {tracks:[]}，content.js 回退 live 采样。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/youtube/captions', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({ videoId: msg.videoId || '', preferLang: msg.preferLang || 'ja' }),
        }));
        sendResponse({
          ok: r.ok,
          status: r.status,
          data: r.ok ? await r.json() : null,
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'ocrImage') {
        // canvas 阅读器抓图取词：截图（base64 PNG）→ POST /api/ocr/image → app 用漫画 / 视频
        // 暂停帧同一套 OCR 识别，回每个字在截图里的位置。首次识别要加载本机模型（可达十几秒），
        // 上限放宽到 60s；超时由下方 catch 回 {ok:false, connection:no-response}。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/ocr/image', {
          method: 'POST',
          signal: AbortSignal.timeout(60000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({ image: typeof msg.image === 'string' ? msg.image : '' }),
        }));
        sendResponse({
          ok: r.ok,
          status: r.status,
          data: r.ok ? await r.json() : null,
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'parseSubtitle') {
        // B（asb 招牌）：给任意网页视频加载用户自己的外挂字幕文件——扩展读本地 srt/ass/vtt 文本
        // POST /api/subtitle/parse {filename,content} → server 复用 app 内已测 parser 解析成 cue。
        // BUG-3146：解析是纯 CPU 小活，正常几十毫秒回。此前没有上限——app 不应答时这条消息永远
        // 挂着，页面「导入了没反应」，直到 app 恢复应答才突然导进去。给上限并走限时诊断：
        // 超时由下方 catch 回 {ok:false, connection:no-response}，页面如实说「Fushi 没有响应」。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/subtitle/parse', {
          method: 'POST',
          signal: AbortSignal.timeout(15000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({ filename: msg.filename || '', content: msg.content || '' }),
        }));
        sendResponse({
          ok: r.ok,
          status: r.status,
          data: r.ok ? await r.json() : null,
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'subtitleAlign') {
        // 反馈 0wkJImhZUp：网页视频自动对轴。subtitle-align.js 边播边听攒的 100ms 栅格能量包络 +
        // 当前轨（已套偏移）的 cue → app 的自动对轴算法（与 app 视频页同一套互相关，Rust 本体），
        // 回「再平移多少」。纯 CPU 小活，给 15 秒上限，app 不应答时如实回 offline。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/subtitle/align', {
          method: 'POST',
          signal: AbortSignal.timeout(15000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({
            binMs: msg.binMs,
            startMs: msg.startMs,
            rmsDb: Array.isArray(msg.rmsDb) ? msg.rmsDb : [],
            cues: Array.isArray(msg.cues) ? msg.cues : [],
          }),
        }));
        sendResponse({
          ok: r.ok,
          status: r.status,
          data: r.ok ? await r.json() : null,
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'subtitleSearch') {
        // 查字幕①：Side Panel 搜索框 → server /api/subtitle/search。server 扇出
        // **用户已配好的全部在线字幕来源**（Jimaku / OpenSubtitles / AJATT，与 app 内
        // 视频页「找字幕」同一批 provider），一家挂了另几家照样出结果。
        //
        // 超时比别的端点长：AJATT 第一次搜索要拉约 9 MB 的静态目录（之后落盘缓存
        // 24 小时），20 秒会在首次使用时稳定超时，而那正是零配置用户的第一印象。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/subtitle/search', {
          method: 'POST',
          signal: AbortSignal.timeout(45000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({
            query: msg.query || '',
            ...(Number.isInteger(msg.episode) ? { episode: msg.episode } : {}),
            ...(typeof msg.anime === 'boolean' ? { anime: msg.anime } : {}),
          }),
        }));
        sendResponse({
          ok: r.ok,
          status: r.status,
          data: r.ok ? await r.json() : null,
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'subtitleFetch') {
        // 查字幕②：候选 handle → server 按 handle 找回候选、交还给**它自己的来源**下载，
        // 自动识别编码 + 解析，响应与 /api/subtitle/parse 同形（{format,cues}），
        // Side Panel 直接走既有 InstallTrack。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/subtitle/fetch', {
          method: 'POST',
          signal: AbortSignal.timeout(30000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({ handle: msg.handle || '' }),
        }));
        sendResponse({
          ok: r.ok,
          status: r.status,
          data: r.ok ? await r.json() : null,
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'mine') {
        // 立即出卡（不进批量剪辑队列的一切页面：普通网页 + 有字幕轨/有视频但尚无流解析器的
        // 站点，如 bilibili.com）。**媒体不再恒为空**：
        //   · screenshotBase64 = 页面 `<video>` 的当前解码帧（`frame-capture.js`；原生分辨率、
        //     无弹幕/无播放器 UI/无字幕层，取不到就不带，绝不退化成截屏）；
        //   · cueStartMs / clipStartMs / clipEndMs / mineAtMs = 当前字幕行的视频时间窗，
        //     服务端据此从原始流裁句子音频/动图（`immediate` 档站点）；
        //   · clipSourceKind / clipSourceId = 可裁原始流的站点身份（有解析器时才发）；
        //   · documentTitle = 页面标题 → Anki 视频名字段（不发则服务端回落字面 'Netflix'）。
        // 全部为可选：一个都不带时行为与改动前逐字等价（纯文本挖词回落）。
        // B 站番剧（PGC）的音轨由页面主世界解析（见 `fushiResolveBilibiliPgcPlayurl`）。
        // **解析不到就连 kind 一起不发**：服务端落到通用兜底（解码帧 + 例句、无句子音频），
        // 与改动前番剧页的行为逐字一致——既不谎报「有音频」去出坏卡，也不新增失败提示。
        // 稿件（'bilibili'）同样先在页面主世界里取（服务端匿名请求会被 B 站风控 412，
        // 反馈 Atbl_kOuZK）；取不到就不带响应体，kind 照发，服务端回落到自己解析。
        let pgcPlayurlBody = null;
        if (msg.clipSourceKind === 'bilibili-pgc' && msg.clipSourceId &&
            _sender && _sender.tab && Number.isInteger(_sender.tab.id)) {
          pgcPlayurlBody = await fushiResolveBilibiliPgcPlayurl(
            _sender.tab.id, msg.clipSourceId);
        } else if (msg.clipSourceKind === 'bilibili' && msg.clipSourceId &&
            _sender && _sender.tab && Number.isInteger(_sender.tab.id)) {
          pgcPlayurlBody = await fushiResolveBilibiliUgcPlayurl(
            _sender.tab.id, msg.clipSourceId, msg.clipSourcePart);
        }
        const clipSourceKind = (msg.clipSourceKind === 'bilibili-pgc' && !pgcPlayurlBody)
          ? null
          : msg.clipSourceKind;
        const mineStudy = await studyIdentityFor(_sender, msg.study);
        const endpoint = fushiMineEndpoint(msg.overwriteNote);
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + endpoint.path, {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({
            ...endpoint.note,
            fields: msg.fields, sentence: msg.sentence || '',
            ...(msg.screenshotBase64 ? { screenshotBase64: msg.screenshotBase64 } : {}),
            ...(msg.pageOrigin ? { pageOrigin: true } : {}),
            ...(typeof msg.cueStartMs === 'number' ? { cueStartMs: msg.cueStartMs } : {}),
            ...(typeof msg.clipStartMs === 'number' ? { clipStartMs: msg.clipStartMs } : {}),
            ...(typeof msg.clipEndMs === 'number' ? { clipEndMs: msg.clipEndMs } : {}),
            ...(typeof msg.mineAtMs === 'number' ? { mineAtMs: msg.mineAtMs } : {}),
            ...(clipSourceKind ? { clipSourceKind: clipSourceKind } : {}),
            ...(clipSourceKind ? { clipSourceId: msg.clipSourceId } : {}),
            ...(pgcPlayurlBody ? { clipSourcePlayurlBody: pgcPlayurlBody } : {}),
            ...(typeof msg.clipSourcePart === 'number'
              ? { clipSourcePart: msg.clipSourcePart } : {}),
            ...fushiMineSourceBody(msg, {
              sender: _sender, study: mineStudy,
              site: String(clipSourceKind || '').startsWith('bilibili') ? 'bilibili' : null,
            }),
            ...fushiSubtitleTracksBody(msg.primarySubtitle, msg.secondarySubtitle, msg.subtitleCues),
            ...fushiMiningButtonBody(msg.fields),
          }),
        }));
        sendResponse(await mineResponse(r));
      } else if (msg.type === 'minePreview') {
        // 「调整制卡」的字段页：这张卡有哪些字段、照映射会填什么。只要词条与句子，不带页面标题 / 网址 / 媒体。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/mine/preview', {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({
            fields: msg.fields, sentence: msg.sentence || '',
            ...fushiSubtitleTracksBody(msg.primarySubtitle, msg.secondarySubtitle, null),
          }),
        }));
        sendResponse({ ok: r.ok, status: r.status, data: r.ok ? await r.json() : null, ...(r.ok ? {} : await failureDetails(r)) });
      } else if (msg.type === 'duplicate') {
        // TODO-1176：查词弹窗制卡按钮真查重（+→✓，与 app 一致）。POST {expression,reading}
        // → server /api/duplicate，经 Anki 后端判断该词是否已存在，返回 {duplicate:bool}。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/duplicate', {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({ expression: msg.expression || '', reading: msg.reading || '',
            ...(msg.miningButtonId ? { miningButtonId: msg.miningButtonId } : {}) }),
        }));
        sendResponse({ ok: r.ok, status: r.status, data: r.ok ? await r.json() : null });
      } else if (Object.hasOwn(FUSHI_CARD_PATHS, msg.type)) {
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + FUSHI_CARD_PATHS[msg.type], {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify(msg.note || {
            expression: msg.expression || '', reading: msg.reading || '', openChooser: msg.openChooser === true,
            ...(msg.miningButtonId ? { miningButtonId: msg.miningButtonId } : {}),
          }),
        }));
        sendResponse({ ok: r.ok, status: r.status, data: r.ok ? await r.json() : null });
      } else if (msg.type === 'srsTermStatus') {
        // Fushi 复习词状态：POST {expression,reading} → server /api/srs/term-status，回
        // {status: null | {...}}。app 的复习模块关着时 404（bridge-shim 据此退避）。
        // 复习标记三个端点都带所选配置（X-Fushi-Profile-Id）：词状态 / 打开笔记按那份配置的复习。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/srs/term-status', {
          method: 'POST',
          signal: AbortSignal.timeout(8000),
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({ expression: msg.expression || '', reading: msg.reading || '' }),
        }));
        sendResponse({ ok: r.ok, status: r.status, data: r.ok ? await r.json() : null });
      } else if (msg.type === 'srsTermStatusBatch') {
        // 批量版：POST {terms:[{expression,reading}]} → /api/srs/term-status-batch，回
        // {statuses:[...]}（等长同序）。老 app 没有该端点 → 非 200，bridge-shim 退回逐条。
        const terms = Array.isArray(msg.terms) ? msg.terms : [];
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/srs/term-status-batch', {
          method: 'POST',
          signal: AbortSignal.timeout(8000),
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({
            terms: terms.map((t) => ({ expression: (t && t.expression) || '', reading: (t && t.reading) || '' })),
          }),
        }));
        sendResponse({ ok: r.ok, status: r.status, data: r.ok ? await r.json() : null });
      } else if (msg.type === 'srsOpenCard') {
        // 点复习标记：让 app 打开那张卡。POST {cardId,noteId} → /api/srs/open，回 {opened:bool}。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/srs/open', {
          method: 'POST',
          signal: AbortSignal.timeout(8000),
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({ cardId: msg.cardId || '', noteId: msg.noteId || '' }),
        }));
        sendResponse({ ok: r.ok, status: r.status, data: r.ok ? await r.json() : null });
      } else if (msg.type === 'favorite') {
        // BUG-3141：弹窗 ☆/★ 收藏。POST {toggle,expression,reading,glossary,sentence}
        // → server /api/extension/favorite，与 app 外浮窗 favoriteEntry / favoriteCheck 两个桥
        // 同一份 overlayToggleOrCheckFavoriteWord（跨源判 / 跨源删 / 单源写），回 {favorite:bool}。
        // 旧 app 没有这个端点 → 404 → ok:false，带连接诊断让页面说清楚为什么没收藏上。
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/extension/favorite', {
          method: 'POST',
          signal: AbortSignal.timeout(8000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({
            toggle: msg.toggle === true,
            expression: msg.expression || '',
            reading: msg.reading || '',
            glossary: msg.glossary || '',
            sentence: msg.sentence || '',
          }),
        }));
        const data = r.ok ? await responseJson(r) : null;
        sendResponse({
          ok: r.ok && !!data && typeof data.favorite === 'boolean',
          status: r.status,
          data,
          ...(r.ok ? {} : await failureDetails(r)),
        });
      } else if (msg.type === 'videoFavorite') {
        // 反馈 KGC1ifR1a3：看网页视频时收藏当前句 / 视频本身（video-favorite.js 构造消息）。
        // POST {op,kind,url,title,text,startMs,endMs} → server /api/extension/video-favorite，
        // 写 App 收藏夹同一份收藏句，回 {favorite?, video, sentences:[{text,startMs}]}。
        // 旧 app 没有这个端点 → 404 → ok:false（页面据此提示更新 Fushi）。
        // 隐身窗口：换页时自动查收藏状态会把网址发出去，不查；用户点收藏是主动保存，照发。
        if (msg.op !== 'toggle' && fushiSenderIsPrivate(_sender)) {
          sendResponse({ ok: false, error: 'incognito' });
          return;
        }
        const r = await fushiRequest(({ base, token }) => fetch(base + '/api/extension/video-favorite', {
          method: 'POST',
          signal: AbortSignal.timeout(8000),
          headers: { 'Content-Type': 'application/json', Authorization: authHeader(token) },
          body: JSON.stringify({
            op: msg.op === 'toggle' ? 'toggle' : 'state',
            kind: msg.kind === 'video' ? 'video' : 'sentence',
            url: msg.url || '',
            title: msg.title || '',
            text: msg.text || '',
            startMs: typeof msg.startMs === 'number' ? msg.startMs : null,
            endMs: typeof msg.endMs === 'number' ? msg.endMs : null,
          }),
        }));
        const data = r.ok ? await responseJson(r) : null;
        sendResponse({
          ok: r.ok && !!data && typeof data.video === 'boolean' && Array.isArray(data.sentences),
          status: r.status,
          data,
          // 打开视频时的静默状态查询不需要诊断，用户点了收藏才要。
          ...(!r.ok && msg.op === 'toggle' ? await failureDetails(r) : {}),
        });
      } else if (msg.type === 'openInAnki') {
        // Issue #1409：弹窗 ↗「在 Anki 中打开这个词的卡」。POST {expression,reading}
        // → server /api/anki/open，与 app 内 openInAnki 桥同一 repo.openWordInAnki，
        // 回 {outcome:'opened'|'noMatch'|'failed'}。
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + '/api/anki/open', {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({ expression: msg.expression || '', reading: msg.reading || '' }),
        }));
        const data = r.ok ? await r.json() : null;
        sendResponse({
          ok: r.ok, status: r.status, data,
          // 没打开时带上「连的是谁」：fushi_server 没有 Anki 程序可开，页面据此说清楚。
          ...(!r.ok ? await failureDetails(r)
            : data && data.outcome === 'failed' ? { connection: await diagnoseConnectionCapped() } : {}),
        });
      } else if (msg.type === 'mineClip') {
        const clipStudy = await studyIdentityFor(_sender, msg.study);
        // Netflix 回放录到的整段 webm → 服务端整段裁 [0,时长] 转 GIF+音频（无偏移运算）。
        // BUG-676（TODO-1361 ③）：带上剧名 documentTitle（服务端映射到 Anki {document-title} 视频名
        // 字段）；不发时服务端回落字面「Netflix」。空串不发（保持旧行为 → 回落 Netflix）。
        const endpoint = fushiMineEndpoint(msg.overwriteNote);
        const r = await fushiRequest(({ base, token, profileId }) => fetch(base + endpoint.path, {
          method: 'POST',
          headers: profileHeaders({ 'Content-Type': 'application/json', Authorization: authHeader(token) }, profileId),
          body: JSON.stringify({
            ...endpoint.note,
            fields: msg.fields, sentence: msg.sentence || '',
            clipBase64: msg.clipBase64, clipDurationMs: msg.clipDurationMs,
            // BUG-2192：可见画面比例矩形（{x,y,w,h} ∈ [0,1]），服务端抽帧前先 crop 掉黑边。
            ...(msg.clipCrop && typeof msg.clipCrop === 'object' ? { clipCrop: msg.clipCrop } : {}),
            // BUG-1416：片段时间基锚点 + 句首 + 制卡那一刻（都是**视频时间**），服务端在静态帧
            // 模式下据此在片段里定位取帧。null（老队列项/采样失败）就不发 → 服务端退片段起点。

            ...(typeof msg.clipAnchorMs === 'number' ? { clipAnchorMs: msg.clipAnchorMs } : {}),
            ...(typeof msg.clipAnchorUncertaintyMs === 'number'
              ? { clipAnchorUncertaintyMs: msg.clipAnchorUncertaintyMs } : {}),
            ...(typeof msg.cueStartMs === 'number' ? { cueStartMs: msg.cueStartMs } : {}),
            // BUG-2080：卡面时间窗透传到 /api/mine（与 fushiMineYoutubeItem 同名同语义）。两端都得是
            // 数字才发——只发一半会让服务端拿到半个窗，`end > start` 判据结果不可预期。
            ...(typeof msg.clipStartMs === 'number' && typeof msg.clipEndMs === 'number'
              ? { clipStartMs: msg.clipStartMs, clipEndMs: msg.clipEndMs } : {}),
            ...(typeof msg.mineAtMs === 'number' ? { mineAtMs: msg.mineAtMs } : {}),
            ...fushiMineSourceBody(msg, { sender: _sender, study: clipStudy }),
            ...fushiSubtitleTracksBody(msg.primarySubtitle, msg.secondarySubtitle, msg.subtitleCues),
            ...fushiMiningButtonBody(msg.fields),
          }),
        }));
        sendResponse(await mineResponse(r));
      } else if (msg.type === 'nfEnsureCapture') {
        // 到位后开录：还在录就复用，否则用仍有效的 activeTab 重取 streamId 起录（无需新手势）。
        const rec = await isOffscreenRecording();
        if (!rec && _sender.tab && _sender.tab.id != null) await startTabCapture(_sender.tab.id);
        sendResponse({ ok: true });
      } else if (msg.type === 'nfStopCapture') {
        // 切下一集前停录：录屏绝不在「切集重新加载」时活着 → 避开 M7375。
        await stopTabCapture();
        sendResponse({ ok: true });
      } else if (msg.type === 'nfNavigate') {
        if (_sender.tab && _sender.tab.id != null) await chrome.tabs.update(_sender.tab.id, { url: msg.url });
        sendResponse({ ok: true });
      } else if (msg.type === 'nfFinish') {
        await stopTabCapture();
        try { await chrome.storage.local.remove(['fushiNfBatch']); } catch (_) {}
        if (_sender.tab && _sender.tab.id != null && msg.originalUrl && _sender.tab.url !== msg.originalUrl) {
          try { await chrome.tabs.update(_sender.tab.id, { url: msg.originalUrl }); } catch (_) {}
        }
        sendResponse({ ok: true });
      } else {
        sendResponse({ ok: false, error: 'unknown' });
      }
    } catch (e) {
      let lookupPerf = null;
      if (lookupTrace) {
        for (const timer of lookupTrace.pendingTimers) clearTimeout(timer);
        lookupTrace.pendingTimers = [];
        lookupPerf = {
          id: lookupTrace.id,
          surface: 'service-worker',
          stage: 'error',
          term: lookupTrace.term,
          maximumTerms: lookupTrace.maximumTerms,
          cfgMs: Number(cfgMs.toFixed(1)),
          totalMs: Number((performance.now() - messageStartedAt).toFixed(1)),
          error: String(e && e.message || e),
        };
      }
      // 错误日志先落内存，连接诊断若本身超时也不会把真正失败阶段吞掉。
      if (lookupPerf) recordLookupPerf(lookupPerf);
      const diagnosticStartedAt = performance.now();
      // 所有消息一律限时诊断：失败的那一刻 app 常常正是不应答的状态，不限时的诊断会把
      // sendResponse 一起挂住（BUG-3146：页面上表现为「点了没反应」）。
      const connection = await diagnoseConnectionCapped();
      if (lookupPerf) {
        lookupPerf.diagnosticMs = Number(
          (performance.now() - diagnosticStartedAt).toFixed(1));
        lookupPerf.responseReadyEpochMs = performance.timeOrigin + performance.now();
        recordLookupPerf({
          id: lookupTrace.id,
          surface: 'service-worker',
          stage: 'connection-diagnostic',
          term: lookupTrace.term,
          diagnosticMs: lookupPerf.diagnosticMs,
          connectionState: connection.state,
        });
      }
      sendResponse({
        ok: false,
        error: String(e),
        ...(lookupPerf ? { lookupPerf } : {}),
        connection,
      });
    }
  })().catch((e) => {
    // catch 分支自身（连接诊断 / 记 perf）再抛时兜底：仍给页面回一个失败结果，消息通道不挂住
    // （sendResponse 已回过时，重复调用由 Chrome 忽略）。
    sendResponse({ ok: false, error: String(e) });
  });
  return true;
});
