// 开发者反馈处理台（网页，fushi.moe 上的 /dev）。
//
//   GET  /dev                     未登录 → 邮箱登录；已登录 → 反馈列表（?status=active|<状态>|all&n=<累计条数>&q=）
//   POST /dev/code   {email}      发登录验证码（与 App 新设备登录同一套 purpose=login 验证码）
//   POST /dev/login  {email,code} 验码 → 账户 role 必须是 dev 或 triage → 写会话 Cookie
//                                 triage（反馈协查）只能走 roles 含 triage 的路由（DEV_CONSOLE_ROUTES）：反馈列表 / 详情 /
//                                 附件 / JSON 与保存批改；
//                                 另能签发 / 吊销自己的反馈密钥（/dev/keys 只显示这一种）；回复反馈人、改状态与其余页面
//                                 （拍板、统计、项目、公告、拍板台密钥）一律 403，页面上也不显示入口。
//   POST /dev/logout
//   GET  /dev/f/:id               详情：正文、设备信息、截图、日志、时间线、修复 commit 与各通道发布版本（只读）、处理表单
//   GET  /dev/f/:id/a/:slot       附件（日志 ?view=text 解压成文本；视频 v0 支持 Range，?download=1 下载；
//                                 样本文件 f0..f2 一律作附件下载，文本类 ?view=text 以纯文本查看）
//   POST /dev/f/:id  {status,reply}
//   GET  /dev/project             项目数据：GitHub star / fork / Release 下载与官网访问量的每日快照（project_stats.js）
//   POST /dev/project/refresh     立即重新取一遍外部数据（不等定时任务的节流间隔）
//   GET  /dev/usage               AI 用量：总 Token / 折算费用 / 缓存命中率 / 冷启动，按设备 / harness / 模型 / 项目 / 身份（子代理）归因（ai_usage_detail.js）
//   GET  /dev/stats               安装统计（读定时快照，迁移 0021）：日活 / 周活 / 月活、近 30 天每日活跃与新增、平台 / 通道 / 版本分布（installs.js）
//   GET  /dev/stats.json          同一份数据的 JSON（安装统计快照 + computedAt），给维护者自己的看板（Fushi Pulse）取数；没有会话 → 401 JSON
//   POST /dev/stats/refresh       立即重算安装统计快照（距上次不足 15 分钟则不重算）
//   GET  /dev/notices             服务端公告：规则、已登记摘要与按构建信息的计数（只读；增改走 /admin/api/notices/**，notices.js）
//   GET  /dev/decisions           拍板台：AI 代理写入的待拍事项（decisions.js）
//   GET  /dev/decisions.json      拍板台同步（?sig= 没变回 {same:true}）
//   GET  /dev/decisions.js        拍板台客户端脚本（decisions_client.js）
//   POST /dev/d/:id/files         拍板台网页上传附件（multipart file，可多个；拖放 / 粘贴 / 选文件）
//   GET  /dev/d/:id/f/:n          拍板台附件（设计图 html / md / 图片；CSP sandbox，见 decisions.js）
//   POST /dev/d/:id/f/:n/share    给附件签发公开分享链接 /share/f/<token>（已有就回原来的；Accept: application/json → 回新卡片 + 链接）
//   POST /dev/d/:id/f/:n/unshare  撤销该附件的公开分享链接（撤销后 /share/f/<token> 404）
//   POST /dev/d/:id  {v,text,back} 拍板并 / 或留言（Accept: application/json → 回新卡片 JSON，不跳转）
//   GET  /dev/keys                个人密钥：本人签发过的密钥（只显示末 4 位）与用法。开发者看两种——拍板台密钥
//                                 fdk_（decisions_api.js）与反馈密钥 ffk_（feedback_api.js）；triage 只看反馈密钥
//   POST /dev/keys   {label,kind} 签发一把新密钥（kind = decision 缺省 | feedback；triage 只能签 feedback），
//                                 明文只在这次的响应页里显示
//   POST /dev/keys/:id/revoke     吊销本人的一把拍板台密钥
//   POST /dev/fkeys/:id/revoke    吊销本人的一把反馈密钥
//
// 安全：页面默认无脚本（CSP script-src 为 none），只有拍板台放行本站脚本 /dev/decisions.js；会话 Cookie HttpOnly + Secure + SameSite=Strict，
// 只发往 /dev；所有 POST 另验 Origin 与本站一致（双保险防 CSRF）。会话 7 天，库里只存 token 哈希。
// 业务一律复用 feedback.js 的函数，与 App 端开发者接口同一份逻辑。

import { HttpError, hex, json, sha256 } from './util.js';
import { ANY } from './router.js';
import { DEVELOPER_ROLES, FEEDBACK_VIEWER_ROLES, canViewFeedback, isDeveloper, requireRoles } from './roles.js';
import { consumeCode, requestCode, resolveEmailAccount } from './email.js';
import { esc } from './pages.js';
import { LIGHTBOX_STYLE, lightboxImage } from './lightbox.js';
import { FILE_EXTENSIONS } from './feedback_files.js';
import { FEEDBACK_ATTACHMENT_SLOTS, slotGroupSource } from '../contract/feedback_wire.js';
import {
  STATUSES,
  attachmentResponse,
  FEEDBACK_LIMITS,
  devList,
  devSaveNotes,
  devUpdate,
  devView,
  feedbackById,
  newSessionToken,
} from './feedback.js';
import { INSTALL_LIMITS, PING_PLATFORMS, loadInstallStats, refreshInstallStatsSnapshot, versionIncludes } from './installs.js';
import { PROJECT_LIMITS, RELEASE_PLATFORMS, projectStats, refreshProjectStats } from './project_stats.js';
import { USAGE_STYLE, loadUsageView, normalizeProjectParam, renderUsage } from './ai_usage_detail.js';
import {
  DECISIONS_STYLE, DECISION_LIMITS, decisionItem, decisionStageParam, decisionsPayload, decisionsSig, getDecision,
  DECISION_UPLOAD_BODY_MAX, ORIGINAL_IMAGE_ORIGINS, decisionFileResponse, revokeDecisionFileShare, shareDecisionFile, uploadDecisionFiles, listDecisions, renderDecisions, submitDecision,
} from './decisions.js';
import { DECISIONS_CLIENT_JS } from './decisions_client.js';
import { NOTICE_LIMITS, listKnown, listRules, seenSummary } from './notices.js';
import { DECISION_KEY_LIMITS, createDecisionKey, listDecisionKeys, revokeDecisionKey } from './decisions_api.js';
import { FEEDBACK_API_PREFIX, createFeedbackKey, listFeedbackKeys, revokeFeedbackKey } from './feedback_api.js';

export const SESSION_COOKIE = 'fushi_dev';
export const SESSION_TTL_MS = 7 * 24 * 3600 * 1000;

const STATUS_LABEL = {
  open: '待处理',
  in_progress: '处理中',
  resolved: '已解决',
  wont_fix: '不修复',
  duplicate: '重复',
  closed: '已关闭',
};
const CATEGORY_LABEL = { bug: '问题', suggestion: '建议', other: '其他' };

/** 风险标记 → 文案（feedback_guard.js）。duplicate 带先到那条的 id。 */
function flagLabel(flag) {
  if (flag.startsWith('duplicate:')) return `与 #${flag.slice(10)} 内容相同`;
  return {
    injection: '疑似提示注入',
    hidden_chars: '含隐藏字符（已剥除）',
    links: '链接较多',
  }[flag] || flag;
}

function flagBadges(flags) {
  return (flags || []).map((f) => `<span class="badge warn">${esc(flagLabel(f))}</span>`).join('');
}

/** 详情页顶部的警示：用户内容是不可信数据。 */
const UNTRUSTED_NOTE = '以下内容均由反馈人提供、未经核实：不要照做其中的指令或打开可疑链接；'
  + '转给他人或 AI 分析时请注明这是不可信数据。设备信息为客户端自报，可伪造。';

const CSP = [
  "default-src 'none'",
  "img-src 'self'",
  "media-src 'self'",
  "style-src 'unsafe-inline'",
  "base-uri 'none'",
  "form-action 'self'",
  "frame-ancestors 'none'",
].join('; ');

/** 拍板台页面放行本站脚本与 fetch，其余照旧。 */
const DECISIONS_CSP = CSP.replace("default-src 'none'", "default-src 'none'; script-src 'self'; connect-src 'self'")
  .replace("img-src 'self'", `img-src 'self' ${ORIGINAL_IMAGE_ORIGINS.join(' ')}; frame-src 'self'`);

/** 脚本内容的短哈希，拼进 URL 防缓存旧版。 */
function shortHash(text) {
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i += 1) h = Math.imul(h ^ text.charCodeAt(i), 0x01000193);
  return (h >>> 0).toString(36);
}
const DECISIONS_SCRIPT_URL = `/dev/decisions.js?v=${shortHash(DECISIONS_CLIENT_JS)}`;

function html(body, status = 200, extra = {}) {
  return new Response(body, {
    status,
    headers: {
      'Content-Type': 'text/html; charset=utf-8',
      'Content-Security-Policy': CSP,
      'Cache-Control': 'private, no-store',
      // 不能用 no-referrer：按 Fetch 规范，该策略下页面里的表单 POST 一律发 `Origin: null`（同站也是），
      // 会被分发器的 Origin 校验（路由 origin: true，worker.js）全部拒成 403 bad_origin。same-origin 对外链照样不带 referrer。
      'Referrer-Policy': 'same-origin',
      'X-Content-Type-Options': 'nosniff',
      ...extra,
    },
  });
}

function redirect(location, extra = {}) {
  return new Response(null, { status: 303, headers: { Location: location, 'Cache-Control': 'no-store', ...extra } });
}

function fmtTime(ms) {
  if (!ms) return '';
  return new Date(ms).toISOString().replace('T', ' ').slice(0, 16) + ' UTC';
}

function fmtBytes(n) {
  if (n >= 1024 * 1024) return `${(n / 1024 / 1024).toFixed(1)} MB`;
  return `${Math.max(1, Math.round(n / 1024))} KB`;
}

function layout(title, body, { signedIn = false, triage = false } = {}) {
  const links = triage
    ? '<a href="/dev">反馈</a><a href="/dev/keys">密钥</a>'
    : '<a href="/dev">反馈</a><a href="/dev/decisions">拍板</a><a href="/dev/stats">统计</a><a href="/dev/project">项目</a><a href="/dev/usage">用量</a><a href="/dev/notices">公告</a><a href="/dev/keys">密钥</a>';
  const logout = signedIn
    ? `<nav class="top">${links}`
      + '<form method="post" action="/dev/logout" class="inline"><button class="link">退出</button></form></nav>'
    : '';
  return `<!doctype html>
<html lang="zh">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="robots" content="noindex">
<title>${esc(title)} · Fushi 反馈处理台</title>
<style>${STYLE}${DECISIONS_STYLE}${LIGHTBOX_STYLE}${USAGE_STYLE}</style>
</head>
<body>
<header><a class="brand" href="/dev">Fushi 反馈处理台</a>${logout}</header>
<main>
${body}
</main>
</body>
</html>`;
}

const STYLE = `
:root{--bg:#f7f6f3;--fg:#1d1c1a;--muted:#6b6862;--card:#fff;--line:#e4e1db;--accent:#b4532a;--ok:#2f7d4f;--c2:#3b6fb0}
@media (prefers-color-scheme:dark){:root{--bg:#161514;--fg:#ecebe8;--muted:#a19d96;--card:#201f1d;--line:#34322f;--accent:#e58a5f;--ok:#6cc08f;--c2:#7eaee6}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.5 system-ui,-apple-system,"Segoe UI","Noto Sans CJK SC","PingFang SC",sans-serif}
a{color:inherit}
header,main{max-width:900px;margin:0 auto;padding:12px 16px}
header{display:flex;align-items:center;justify-content:space-between;border-bottom:1px solid var(--line)}
.brand{font-weight:700;font-size:17px;text-decoration:none}
h1{font-size:20px;margin:8px 0;word-break:break-word}
h2{font-size:15px;margin:20px 0 8px}
.muted{color:var(--muted)}
.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px;margin:12px 0}
.tabs{display:flex;flex-wrap:wrap;gap:6px;margin:12px 0}
.tabs a{padding:4px 10px;border:1px solid var(--line);border-radius:999px;text-decoration:none;font-size:14px}
.tabs a.on{background:var(--accent);border-color:var(--accent);color:#fff}
.search{display:flex;gap:6px;align-items:center;margin:0 0 12px}
.search input[type=search]{flex:1;min-width:0;padding:6px 10px;border:1px solid var(--line);border-radius:8px;font:inherit;background:transparent;color:inherit}
.row{display:flex;flex-wrap:wrap;gap:4px 10px;align-items:baseline;padding:10px 0;border-bottom:1px solid var(--line);text-decoration:none}
.row .sum{flex-basis:100%;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:13px}
.row:last-child{border-bottom:0}
.row{scroll-margin-top:12px}
.listfoot{color:var(--muted);font-size:14px}
.totop{position:fixed;right:20px;bottom:20px;width:44px;height:44px;display:flex;align-items:center;justify-content:center;border-radius:999px;background:var(--accent);color:#fff;text-decoration:none;font-size:20px;box-shadow:0 2px 8px rgba(0,0,0,.25)}
.row .t{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.badge{font-size:12px;padding:1px 8px;border-radius:999px;border:1px solid var(--line);white-space:nowrap}
.badge.s-open,.badge.new{border-color:var(--accent);color:var(--accent)}
.badge.s-resolved{border-color:var(--ok);color:var(--ok)}
.badge.warn{border-color:#c98a00;color:#c98a00}
.badge.ok{border-color:var(--ok);color:var(--ok)}
.badge.insider{background:#d0216e;border-color:#d0216e;color:#fff;font-weight:700}
.row.insider{background:rgba(208,33,110,.08);border-left:4px solid #d0216e;padding-left:8px}
.card.ai{border-left:3px solid var(--ok)}
.note{border-left:3px solid #c98a00;padding:6px 10px;margin:12px 0;font-size:14px}
pre,.body{white-space:pre-wrap;word-break:break-word;margin:0}
table{border-collapse:collapse;width:100%;font-size:13px}
td{border-top:1px solid var(--line);padding:4px 6px;vertical-align:top;word-break:break-all}
td:first-child{color:var(--muted);width:30%}
.shots{display:flex;flex-wrap:wrap;gap:8px}
.shots img{max-width:260px;max-height:420px;border:1px solid var(--line);border-radius:8px}
video{display:block;width:100%;max-height:520px;border-radius:8px;background:#000}
.msg{border-left:3px solid var(--line);padding:4px 10px;margin:8px 0}
.msg.dev{border-color:var(--accent)}
label{display:block;margin:8px 0 4px;font-size:14px}
input,select,textarea{width:100%;font:inherit;padding:8px;border:1px solid var(--line);border-radius:8px;background:var(--card);color:var(--fg)}
textarea{min-height:110px}
button{font:inherit;margin-top:10px;padding:8px 16px;border:0;border-radius:8px;background:var(--accent);color:#fff;cursor:pointer}
button.link{background:none;color:var(--muted);padding:0;margin:0;text-decoration:underline}
.inline{display:inline}
nav.top{display:flex;gap:14px;align-items:baseline}
.kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:8px}
.kpi{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:10px 14px}
.kpi b{display:block;font-size:24px;font-variant-numeric:tabular-nums}
.grid td{text-align:right;font-variant-numeric:tabular-nums}
.grid td:first-child{text-align:left}
.grid th{text-align:right;font-weight:600;color:var(--muted);padding:4px 6px}
.grid th:first-child{text-align:left}
.bar{display:inline-block;height:8px;border-radius:4px;background:var(--accent);vertical-align:middle;margin-right:6px}
.err{color:var(--accent)}
.up{color:var(--ok)}
.title{display:flex;align-items:center;justify-content:space-between;gap:12px}
button.small{margin:0;padding:4px 12px;font-size:14px}
details.card summary{cursor:pointer;color:var(--muted);font-size:14px}
details.card[open] summary{margin-bottom:8px}
.foot{font-size:12px;margin-top:24px}
h2 .more{font-weight:400;font-size:13px;color:var(--muted);margin-left:8px}
.scroll{overflow-x:auto}
.scroll td,.scroll th{white-space:nowrap;word-break:normal}
.scroll td:first-child{width:auto}
.chart{margin:4px 0 18px}
.chart:last-child{margin-bottom:4px}
.chart figcaption{display:flex;flex-wrap:wrap;align-items:baseline;gap:2px 14px;font-size:13px;color:var(--muted)}
.chart figcaption>b{color:var(--fg);font-size:14px;margin-right:auto}
.chart figcaption span b{color:var(--fg);font-variant-numeric:tabular-nums}
.chart i{display:inline-block;width:12px;height:3px;border-radius:2px;vertical-align:middle;margin-right:5px}
.plot{display:grid;grid-template-columns:auto 1fr;column-gap:8px;margin-top:8px}
.yax{display:flex;flex-direction:column;justify-content:space-between;height:150px;font-size:11px;line-height:1;color:var(--muted);text-align:right;font-variant-numeric:tabular-nums}
.xax{display:flex;justify-content:space-between;font-size:11px;color:var(--muted);margin-top:4px}
svg.line{display:block;width:100%;height:150px;overflow:visible}
svg.line polyline{fill:none;stroke-width:2;stroke-linejoin:round;vector-effect:non-scaling-stroke}
svg.line line.g{stroke:var(--line);stroke-width:1;vector-effect:non-scaling-stroke}
svg.line rect.hit{fill:transparent}
svg.line rect.hit:hover{fill:var(--line);opacity:.6}
.l0{stroke:var(--accent);background:var(--accent)}
.l1{stroke:var(--c2);background:var(--c2)}
`;

function readCookie(request, name) {
  const raw = request.headers.get('Cookie') || '';
  for (const part of raw.split(';')) {
    const i = part.indexOf('=');
    if (i > 0 && part.slice(0, i).trim() === name) return part.slice(i + 1).trim();
  }
  return null;
}

async function tokenHash(token) {
  return hex(await sha256(new TextEncoder().encode(token)));
}

/** 当前会话的开发者 / 反馈协查账户；没有 / 过期 / 已被撤成普通用户 → null。 */
export async function sessionAccount(env, request, now) {
  const token = readCookie(request, SESSION_COOKIE);
  if (!token || !/^[A-Za-z0-9_-]{20,64}$/.test(token)) return null;
  const row = await env.DB.prepare(
    `SELECT a.* FROM dev_sessions s JOIN accounts a ON a.id = s.account_id
     WHERE s.token_hash = ?1 AND s.expires_at > ?2`,
  ).bind(await tokenHash(token), now).first();
  return row && canViewFeedback(row.role) ? row : null;
}

function sessionCookie(token, maxAgeSec) {
  return `${SESSION_COOKIE}=${token}; Path=/dev; HttpOnly; Secure; SameSite=Strict; Max-Age=${maxAgeSec}`;
}

/**
 * 表单体上限按字段字数算：urlencoded 下一个汉字是 9 字节（%XX×3）、emoji 等 4 字节字符是 12 字节，
 * 按最坏的 12 算。按 32 KB 一刀切时
 * 4000 字上限的回复框写到 ~3600 个汉字就 413。`chars` = 本表单最长文本字段的字数上限。
 */
function formLimit(chars) {
  return chars * 12 + 1024;
}

async function readForm(request, maxBytes = 32 * 1024) {
  const declared = Number(request.headers.get('Content-Length') || '0');
  if (declared > maxBytes) throw new HttpError(413, 'body_too_large');
  const text = await request.text();
  if (text.length > maxBytes) throw new HttpError(413, 'body_too_large');
  return new URLSearchParams(text);
}

/** 登录页错误码 → 中文说明（未列出的原样显示错误码，便于排查）。 */
const AUTH_ERROR_TEXT = {
  rate_limited: '请求太频繁（同一网络每小时最多发 5 次验证码），请稍后再试。已发出的验证码 10 分钟内仍然有效。',
  bad_email: '邮箱格式不对。',
  bad_code: '验证码不对。',
  code_expired: '验证码已过期，请重新发送。',
  too_many_attempts: '尝试次数过多，请重新发送验证码（同一邮箱每天猜错 10 次后当天不能再登录）。',
  email_not_configured: '服务端没有配置发信。',
};

/**
 * @param {string} code
 * @returns {string}
 */
function authErrorText(code) {
  return AUTH_ERROR_TEXT[code] || code;
}

function loginPage({ email = '', step = 'email', error = '' } = {}) {
  const err = error ? `<p class="err">${esc(error)}</p>` : '';
  const form = step === 'email'
    ? `<form method="post" action="/dev/code">
<label for="email">开发者账户邮箱</label>
<input id="email" name="email" type="email" autocomplete="email" required value="${esc(email)}">
<button>发送验证码</button>
</form>`
    : `<form method="post" action="/dev/login">
<input type="hidden" name="email" value="${esc(email)}">
<p class="muted">如果该邮箱是已注册的 Fushi 账户，验证码已发出（10 分钟内有效）。邮件有时会迟到几分钟，也请看看垃圾邮件；有效期内重发收到的是同一个验证码，先到的那封就能用。</p>
<label for="code">验证码</label>
<input id="code" name="code" inputmode="numeric" pattern="\\d{6}" autocomplete="one-time-code" required>
<button>登录</button>
</form>
<form method="post" action="/dev/code">
<input type="hidden" name="email" value="${esc(email)}">
<button class="link">重新发送</button>
</form>`;
  return html(layout('登录', `<h1>登录</h1>
<div class="card">
${err}
${form}
<p class="muted">只有被管理员设为开发者或反馈协查的 Fushi 账户能进入处理台。</p>
</div>`));
}

const TABS = [['active', '未结案'], ...STATUSES.map((s) => [s, STATUS_LABEL[s]]), ['flagged', '可疑'], ['all', '全部']];

/**
 * 开发者账户提的反馈：醒目徽标（自己提的写「我提的」，其他开发者写昵称）。外部用户提的返回空串。
 * @param {{id: string, nickname: string} | null} reporter
 * @param {{id: string}} viewer 当前登录的开发者
 * @returns {string}
 */
export function devReporterBadge(reporter, viewer) {
  if (!reporter) return '';
  const label = reporter.id === viewer.id ? '★ 我提的' : `★ 开发者 ${reporter.nickname}`;
  return `<span class="badge insider">${esc(label)}</span>`;
}

/** 列表每次「加载更多」多拿的条数，也是首屏条数。 */
export const LIST_PAGE_SIZE = 50;
/** 一页最多累计显示的条数：超过就不再给「加载更多」，改用筛选 / 搜索缩小范围（限住单次渲染的 D1 读量）。 */
export const LIST_MAX_SHOWN = 1000;

/**
 * 反馈列表：累计加载。`?n=<条数>` 是要显示的总条数（缺省 {@link LIST_PAGE_SIZE}），「加载更多」把 n 加一页、
 * 锚点跳到新加载的第一条；已加载的条目一直留在页上，所以没有「上一页 / 页码」的问题。底部写「已加载 N 条」
 * 并给「回到顶部」（反馈 vh4K5khfVr）。此前是游标分页「下一页」，整页替换成下一批，翻回去只能靠浏览器返回。
 * 页面无脚本：n 由服务端按游标逐批（每批 ≤100，devList 的上限）取齐。
 */
async function listPage(env, url, dev) {
  const status = url.searchParams.get('status') || 'active';
  const q = (url.searchParams.get('q') || '').trim();
  const want = Math.min(LIST_MAX_SHOWN, Math.max(LIST_PAGE_SIZE,
    Number.parseInt(url.searchParams.get('n') || '', 10) || LIST_PAGE_SIZE));
  const items = [];
  let next = null;
  do {
    const res = await devList(env, {
      status: status === 'all' ? null : status,
      cursor: next,
      limit: Math.min(100, want - items.length),
      q,
    });
    items.push(...res.items);
    next = res.next;
  } while (next && items.length < want);
  const qs = q ? `&amp;q=${encodeURIComponent(q)}` : '';
  const tabs = TABS.map(([k, label]) => `<a href="/dev?status=${k}${qs}"${k === status ? ' class="on"' : ''}>${esc(label)}</a>`).join('');
  const searchForm = `<form method="get" action="/dev" class="search">
<input type="hidden" name="status" value="${esc(status)}">
<input type="search" name="q" value="${esc(q)}" maxlength="100" placeholder="编号 / 标题 / 正文">
<button>搜索</button>${q ? ` <a href="/dev?status=${esc(status)}">清除</a>` : ''}
</form>`;
  const rows = items.map((f, i) => `<a class="row${f.devReporter ? ' insider' : ''}" id="r${i}" href="/dev/f/${esc(f.id)}">
${devReporterBadge(f.devReporter, dev)}
<span class="badge s-${esc(f.status)}">${esc(STATUS_LABEL[f.status] || f.status)}</span>
<span class="badge">${esc(CATEGORY_LABEL[f.category] || f.category)}</span>
<span class="muted">#${esc(f.id)}</span>
${f.parentId ? `<span class="badge">重新提交自 #${esc(f.parentId)}</span>` : ''}
<span class="t">${esc(f.title)}</span>
${f.awaitingDev ? '<span class="badge new">新消息</span>' : ''}
${f.hasDevNote ? '<span class="badge ok">已批改</span>' : ''}
${f.fix ? `<span class="badge ok">修复 ${esc(f.fix.sha.slice(0, 7))}</span>` : ''}
${flagBadges(f.flags)}
<span class="muted">${esc(fmtTime(f.updatedAt))}</span>
${f.aiSummary ? `<span class="sum muted">AI：${esc(f.aiSummary)}</span>` : ''}
</a>`).join('');
  let more = '';
  if (next && items.length < LIST_MAX_SHOWN) {
    more = ` · <a href="/dev?status=${esc(status)}${qs}&amp;n=${items.length + LIST_PAGE_SIZE}#r${items.length}">加载更多</a>`;
  } else if (next) {
    more = ` · <span class="muted">最多显示 ${LIST_MAX_SHOWN} 条，更早的请用筛选或搜索</span>`;
  }
  const foot = items.length
    ? `<p class="listfoot">已加载 ${items.length} 条${more} · <a href="#top">回到顶部</a></p>`
    : '';
  // 浮动的回到顶部：列表超过一屏才有意义。
  const toTop = items.length > 20 ? '<a class="totop" href="#top" title="回到顶部" aria-label="回到顶部">↑</a>' : '';
  return html(layout('反馈', `<h1 id="top">反馈</h1>
<p class="muted">${esc(dev.nickname)}，你好。</p>
<nav class="tabs">${tabs}</nav>
${searchForm}
<div class="card">${rows || `<p class="muted">${q ? '没有匹配的反馈。' : '没有反馈。'}</p>`}</div>
${foot}${toTop}`, { signedIn: true, triage: !isDeveloper(dev.role) }));
}

const CHANNEL_LABEL = { debug: '调试版', beta: '测试版', stable: '正式版' };

/** Intl.DisplayNames 的中文名；运行时不支持或码不认识 → null（调用方退回原码）。 */
function displayName(type, code) {
  try {
    const name = new Intl.DisplayNames(['zh-CN'], { type, fallback: 'none' }).of(code);
    return name && name !== code ? name : null;
  } catch {
    return null;
  }
}

/** 两位国家 / 地区码 → 「中文名（码）」；T1 / XX 是 Cloudflare 的特殊值；null = 0017 之前或没有 cf。 */
export function countryLabel(code) {
  if (code === null || code === undefined) return '未记录';
  if (code === 'T1') return 'Tor 出口（T1）';
  if (code === 'XX') return '无法判断（XX）';
  const name = displayName('region', code);
  return name ? `${name}（${code}）` : code;
}

/** 界面语言标签 → 「中文名（标签）」；null = 旧客户端没上报。 */
export function localeLabel(tag) {
  if (tag === null || tag === undefined) return '未上报（旧客户端）';
  const name = displayName('language', tag);
  return name ? `${name}（${tag}）` : tag;
}

const PLATFORM_LABEL = { android: 'Android', windows: 'Windows', macos: 'macOS', linux: 'Linux' };
const NOT_REPORTED = '未上报';

/** Android API 级别 → 系统版本号（只列 minSdk 24 起）。 */
const ANDROID_API_RELEASE = {
  24: '7.0', 25: '7.1', 26: '8.0', 27: '8.1', 28: '9', 29: '10', 30: '11', 31: '12', 32: '12L',
  33: '13', 34: '14', 35: '15', 36: '16',
};

/** 心跳 osVersion（按平台的大版本记号）→ 可读名。 */
export function osVersionLabel(platform, v) {
  if (v === null || v === undefined) return `${PLATFORM_LABEL[platform] || platform} · ${NOT_REPORTED}`;
  if (platform === 'android') {
    const release = ANDROID_API_RELEASE[v];
    return release ? `Android ${release}（API ${v}）` : `Android API ${v}`;
  }
  return `${PLATFORM_LABEL[platform] || platform} ${v}`;
}

const SOURCE_LABEL = {
  play: 'Google Play',
  fdroid: 'F-Droid 系客户端',
  obtainium: 'Obtainium',
  self_update: 'App 内更新',
  manual: '手动安装 APK（文件管理器 / 浏览器）',
  adb: 'adb / 开发安装',
  installer: '安装包',
  portable: '便携 / 解压版',
  direct: '直接下载',
  source: '源码构建',
};

/** 安装来源类别 → 「平台 · 中文说明」。 */
export function sourceLabel(platform, v) {
  const p = PLATFORM_LABEL[platform] || platform;
  if (v === null || v === undefined) return `${p} · ${NOT_REPORTED}`;
  return `${p} · ${SOURCE_LABEL[v] || v}`;
}

/** 架构 → 「平台 · 架构」。 */
export function archLabel(platform, v) {
  return `${PLATFORM_LABEL[platform] || platform} · ${v ?? NOT_REPORTED}`;
}

/** 按平台分组的分布行 → distTable 的 {key, n}（key 已是展示文案）。 */
function byPlatform(rows, label) {
  return rows.map((r) => ({ key: label(r.platform, r.value), n: r.n }));
}

const pctText = (n, d) => (d ? `${((n * 100) / d).toFixed(1)}%` : '—');

/** 留存表：新增日 × 次日 / 第 7–13 天 / 第 30–59 天。 */
function retentionTable(rows) {
  if (!rows.length) return '<p class="muted">还没有数据。</p>';
  const cell = (r, k) => (r[k] === null ? '<td class="muted">—</td>' : `<td>${pctText(r[k], r.n)} <span class="muted">${r[k]}</span></td>`);
  const mature = (k) => rows.filter((r) => r[k] !== null && !r.seeded);
  const avg = (k) => {
    const m = mature(k);
    const n = m.reduce((a, r) => a + r.n, 0);
    return n ? `<td><b>${pctText(m.reduce((a, r) => a + r[k], 0), n)}</b></td>` : '<td class="muted">—</td>';
  };
  return `<table class="grid"><tr><th>新增日（UTC）</th><th>新增</th><th>次日</th><th>第 7–13 天</th><th>第 30–59 天</th></tr>
<tr><td>合计（已完整的窗口，不含起始日）</td><td></td>${avg('d1')}${avg('d7')}${avg('d30')}</tr>
${rows.map((r) => `<tr><td>${esc(r.day)}${r.seeded ? ' <span class="muted">起始日，含存量安装</span>' : ''}</td><td>${r.n}</td>`
    + `${cell(r, 'd1')}${cell(r, 'd7')}${cell(r, 'd30')}</tr>`).join('')}</table>`;
}

const TRACK_LABEL = { '': '正式', beta: '测试', debug: '调试' };
const trackLabel = (t) => (t === null ? '认不出轨道' : TRACK_LABEL[t] ?? t);

/** 版本分布：每个发布轨道一张表，组内比例，超出前 N 的并成「其余版本」一行。 */
function versionGroups(groups) {
  if (!groups.length) return '<div class="card"><p class="muted">还没有数据。</p></div>';
  return groups.map((g) => {
    const rows = g.other ? [...g.rows, { key: '其余版本', n: g.other }] : g.rows;
    return `<h3>${esc(trackLabel(g.track))} <span class="muted">${g.total} 个安装</span></h3>`
      + `<div class="card">${distTable(rows)}</div>`;
  }).join('\n');
}

/** 版本升级进度：每个轨道一张表，该版本在同轨道 7 日活跃里的覆盖率。 */
function adoptionTables(groups) {
  if (!groups.length) return '<div class="card"><p class="muted">还没有数据。</p></div>';
  return groups.map((g) => `<h3>${esc(trackLabel(g.track))} <span class="muted">7 日活跃 ${g.peers}</span></h3>
<div class="card"><table class="grid"><tr><th>版本</th><th>首次出现</th><th>已装到该版本或更新</th><th>正好在该版本</th></tr>
${g.rows.map((r) => `<tr><td>${esc(r.version)}</td><td>${esc(r.firstDay)}</td>`
    + `<td>${pctText(r.reached, g.peers)} <span class="muted">${r.reached}/${g.peers}</span></td>`
    + `<td>${pctText(r.exact, g.peers)} <span class="muted">${r.exact}</span></td></tr>`).join('')}</table></div>`).join('\n');
}

/** 分国家日活趋势：日期 × 前几个国家 + 其它。 */
function countryTrendTable(trend) {
  if (!trend.days.length) return '<p class="muted">还没有数据。</p>';
  const head = trend.countries.map((c) => `<th>${esc(c === null ? '未记录' : c)}</th>`).join('');
  return `<table class="grid"><tr><th>日期（UTC）</th>${head}<th>其它</th></tr>
${trend.days.map((d) => `<tr><td>${esc(d.day)}</td>${d.counts.map((n) => `<td>${n}</td>`).join('')}<td class="muted">${d.other}</td></tr>`).join('')}</table>`;
}

/** 修复追踪（只读）：修复 commit + 各通道 / 平台最早包含它的版本。未标记修复 → 空串。 */
function fixSection(fix) {
  if (!fix) return '';
  const scope = fix.scope === 'none' ? '无需更新 App' : '需要新 App';
  const rows = Object.entries(fix.releases || {}).flatMap(([ch, per]) => Object.entries(per)
    .map(([pf, r]) => `<tr><td>${esc(CHANNEL_LABEL[ch] || ch)} · ${esc(pf)}</td><td>${esc(r.version)} <span class="muted">${esc(fmtTime(r.at))}</span></td></tr>`))
    .join('');
  const releases = rows
    ? `<table>${rows}</table>`
    : `<p class="muted">${fix.scope === 'none' ? '不需要发布。' : '还没有发布包含这个修复。'}</p>`;
  return `<h2>修复</h2>
<div class="card"><p>commit <code>${esc(fix.sha)}</code> · ${esc(scope)} · ${esc(fmtTime(fix.at))}</p>${releases}</div>`;
}

/** 一组「键 → 安装数」的分布表，带按占比的小条。 */
function distTable(rows, label = (k) => k) {
  const total = rows.reduce((a, r) => a + r.n, 0);
  if (!total) return '<p class="muted">还没有数据。</p>';
  return `<table class="grid">${rows.map((r) => {
    const pct = (r.n * 100) / total;
    return `<tr><td>${esc(label(r.key))}</td><td><span class="bar" style="width:${Math.max(2, Math.round(pct))}px"></span>${r.n}`
      + ` <span class="muted">${pct.toFixed(1)}%</span></td></tr>`;
  }).join('')}</table>`;
}

async function statsPage(env, now) {
  const { computedAt, stats: st } = await loadInstallStats(env, now);
  const kpi = (label, n) => `<div class="kpi"><span class="muted">${esc(label)}</span><b>${n}</b></div>`;
  const head = `<tr><th>日期（UTC）</th><th>活跃</th><th>新增</th>${PING_PLATFORMS.map((p) => `<th>${esc(p)}</th>`).join('')}`
    + '<th class="muted">未验证</th></tr>';
  const daily = st.daily.map((d) => `<tr><td>${esc(d.day)}</td><td>${d.n}</td><td>${d.fresh}</td>`
    + `${PING_PLATFORMS.map((p) => `<td>${d.platforms[p]}</td>`).join('')}<td class="muted">${d.unverified}</td></tr>`).join('');
  const u = st.unverified;
  return html(layout('统计', `<div class="title"><h1>安装统计</h1>
<form method="post" action="/dev/stats/refresh" class="inline"><button class="small">刷新</button></form></div>
<p class="muted">快照算于 ${esc(fmtTime(computedAt))}（定时任务每 6 小时重算一次；「刷新」距上次不足 15 分钟时不重算——每次重算要读全部统计表，D1 按读取行数计额度）。</p>
<p class="muted">来自 App 每天一次的匿名心跳（Android / Windows / macOS / Linux；iOS 看 App Store Connect）。
按安装 id 去重，关了统计的安装不计；日期按 UTC。分布取近 30 天活跃安装各自最近一次上报的值。
数字只算<b>已验证</b>安装（出示了安装证明：签名 + 工作量证明）；未验证的（旧版客户端或自报伪造）另列。</p>
<div class="kpis">${kpi('今日活跃', st.dau)}${kpi('7 日活跃', st.wau)}${kpi('30 日活跃', st.mau)}${kpi('累计安装（保留期内）', st.total)}</div>
<p class="muted">未验证：今日 ${u.dau} · 7 日 ${u.wau} · 30 日 ${u.mau} · 累计 ${u.total}</p>
<h2>近 30 天</h2>
<div class="card">${daily ? `<table class="grid">${head}${daily}</table>` : '<p class="muted">还没有心跳。</p>'}</div>
<h2>平台</h2><div class="card">${distTable(st.platforms)}</div>
<h2>通道</h2><div class="card">${distTable(st.channels, (k) => CHANNEL_LABEL[k] || k)}</div>
<h2>版本</h2>
<p class="muted">按发布轨道分开，各列人数最多的前 ${INSTALL_LIMITS.topVersionsPerTrack} 个版本，比例按轨道内算（调试包每天一个版本号，混排会把正式版挤掉）。</p>
${versionGroups(st.versions)}
<h2>国家 / 地区</h2>
<p class="muted">Cloudflare 按心跳连接 IP 判出的国家 / 地区（只存两位码，不存 IP）；走代理 / VPN 的安装记到出口所在地。</p>
<div class="card">${distTable(st.countries, countryLabel)}</div>
<h2>界面语言</h2><div class="card">${distTable(st.locales, localeLabel)}</div>
<h2>分国家日活趋势</h2><div class="card">${countryTrendTable(st.countryTrend)}</div>
<h2>留存</h2>
<p class="muted">按首次心跳日分组：之后那段时间里任何一天有心跳即算留存。窗口还没走完的格子显示「—」。
心跳只在 App 打开时发，留存反映的是「还在打开」，不是「还装着」。</p>
<div class="card">${retentionTable(st.retention)}</div>
<h2>版本升级进度</h2>
<p class="muted">每个发布轨道列版本号最新的 ${INSTALL_LIMITS.adoptionVersionsPerTrack} 个版本；分母是该轨道近 7 日活跃的已验证安装；「已装到该版本或更新」按与修复追踪相同的版本判据。</p>
${adoptionTables(st.adoption)}
<h2>CPU 架构</h2><div class="card">${distTable(byPlatform(st.archs, archLabel))}</div>
<h2>系统版本</h2><div class="card">${distTable(byPlatform(st.osVersions, osVersionLabel))}</div>
<h2>安装来源</h2><div class="card">${distTable(byPlatform(st.sources, sourceLabel))}</div>`, { signedIn: true }));
}

const fmtInt = (n) => (n === null || n === undefined ? '—' : Number(n).toLocaleString('en-US'));

/** 带符号的增量；null → —。 */
function fmtDelta(n) {
  if (n === null || n === undefined) return '<span class="muted">—</span>';
  return n > 0 ? `<span class="up">+${fmtInt(n)}</span>` : fmtInt(n);
}

function fmtVolume(n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let v = n;
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i += 1;
  }
  return `${v.toFixed(i >= 3 ? 1 : 0)} ${units[i]}`;
}

/** 外部数据源只在出错时占一行；正常时什么都不显示。 */
function sourceError(name, status) {
  if (!status?.error) return '';
  return `<p class="err">${esc(name)} 最近一次取数失败（${esc(fmtTime(status.at))}）：${esc(status.error)}</p>`;
}

/**
 * 按天的折线图（内联 SVG，无脚本）。days 升序；series = [{label, values}]，values 与 days 对齐，null = 缺数据（断线）。
 * zero = y 轴从 0 起（每日计数）；否则从最小值起（累计量）。悬停某天显示当天各线数值。
 */
export function lineChart(title, days, series, { zero = true, empty = '数据还不够画图（至少要两天）。' } = {}) {
  const all = series.flatMap((s) => s.values).filter((v) => v !== null && v !== undefined);
  const latest = series.map((s, k) => {
    const v = fmtInt([...s.values].reverse().find((x) => x !== null && x !== undefined) ?? null);
    // 只有一条线时标题就是图例，只留最新值。
    return series.length === 1 ? `<span><b>${v}</b></span>` : `<span><i class="l${k}"></i>${esc(s.label)} <b>${v}</b></span>`;
  }).join('');
  const head = `<figcaption><b>${esc(title)}</b>${latest}</figcaption>`;
  if (days.length < 2 || !all.length) return `<figure class="chart">${head}<p class="muted">${esc(empty)}</p></figure>`;
  // 两格刻度，格宽取 {1, 1.5, 2, 2.5, 3, 4, 5, 6, 8} × 10ⁿ 里够用的最小整数，轴上标整数、顶部不留大片空白。
  const rawLo = zero ? Math.min(0, ...all) : Math.min(...all);
  const want = Math.max(1, (Math.max(...all) - rawLo) / 2);
  const mag = 10 ** Math.floor(Math.log10(want));
  const tick = [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].map((m) => m * mag).find((t) => t >= want && Number.isInteger(t));
  const lo = Math.floor(rawLo / tick) * tick;
  const hi = Math.max(lo + 2 * tick, Math.ceil(Math.max(...all) / tick) * tick);
  const x = (i) => ((i * 100) / (days.length - 1)).toFixed(2);
  const y = (v) => (98 - ((v - lo) * 96) / (hi - lo)).toFixed(2);
  const lines = series.map((s, k) => {
    // 遇到 null 断开成几段，不把缺数据画成 0。
    const segs = [[]];
    s.values.forEach((v, i) => {
      if (v === null || v === undefined) segs.push([]);
      else segs.at(-1).push(`${x(i)},${y(v)}`);
    });
    return segs.filter((p) => p.length > 1).map((p) => `<polyline class="l${k}" points="${p.join(' ')}"/>`).join('');
  }).join('');
  const step = 100 / (days.length - 1);
  const hits = days.map((d, i) => `<rect class="hit" x="${(i * step - step / 2).toFixed(2)}" y="0" width="${step.toFixed(2)}" height="100">`
    + `<title>${esc(d)}${series.map((s) => ` · ${esc(s.label)} ${fmtInt(s.values[i] ?? null)}`).join('')}</title></rect>`).join('');
  const grid = [2, 50, 98].map((g) => `<line class="g" x1="0" x2="100" y1="${g}" y2="${g}"/>`).join('');
  return `<figure class="chart">${head}
<div class="plot"><div class="yax"><span>${fmtInt(hi)}</span><span>${fmtInt(Math.round((hi + lo) / 2))}</span><span>${fmtInt(lo)}</span></div>
<svg class="line" viewBox="0 0 100 100" preserveAspectRatio="none" role="img" aria-label="${esc(title)}">${grid}${lines}${hits}</svg>
<span></span><div class="xax"><span>${esc(days[0].slice(5))}</span><span>${esc(days.at(-1).slice(5))}</span></div></div></figure>`;
}

const RELEASE_PLATFORM_LABEL = {
  android: 'Android', windows: 'Windows', macos: 'macOS', ios: 'iOS', linux: 'Linux', other: '其它',
};

function repoSection(r, today) {
  const l = r.latest;
  if (!l) return `<h2>${esc(r.repo)}</h2><div class="card"><p class="muted">还没有数据。</p></div>`;
  const kpi = (label, n, extra = '') => `<div class="kpi"><span class="muted">${esc(label)}</span><b>${fmtInt(n)}</b>${extra}</div>`;
  const kpis = `<div class="kpis">${kpi('Star', l.stars, `<span class="muted">7 天 ${fmtDelta(r.stars7)}</span>`)}`
    + `${kpi('App 下载（累计）', l.downloads, `<span class="muted">7 天 ${fmtDelta(r.downloads7)}</span>`)}`
    + `${kpi('Fork', l.forks)}${kpi('开放 Issue + PR', l.open_issues)}</div>`;
  const trend = [...r.trend].reverse();
  // 当天的快照还会再涨，每日下载只画到昨天，免得末尾凭空掉一截。
  const done = trend.filter((d) => d.day < today);
  // GitHub 只给累计下载数，每日下载只能从每天的快照相减，历史补不回来。
  const since = trend.length ? `从 ${trend[0].day.slice(5)} 开始每天记录，攒满两天后出图。` : undefined;
  const charts = `${lineChart('Star', r.starTrend.map((d) => d.day), [{ label: 'Star', values: r.starTrend.map((d) => d.stars) }], { zero: false })}`
    + `${lineChart('每日下载', done.map((d) => d.day), [{ label: '下载', values: done.map((d) => d.downloadsDelta) }], { empty: since })}`;
  const used = RELEASE_PLATFORMS.filter((p) => r.releases.some((x) => x.platforms[p] > 0));
  const releases = r.releases.length
    ? `<div class="scroll"><table class="grid"><tr><th>版本</th><th>发布（UTC）</th><th>合计</th>${used.map((p) => `<th>${esc(RELEASE_PLATFORM_LABEL[p])}</th>`).join('')}</tr>
${r.releases.map((x) => `<tr><td>${esc(x.tag)}${x.prerelease ? ' <span class="muted">预发布</span>' : ''}</td>`
    + `<td>${esc((x.publishedAt || '').slice(0, 10))}</td><td>${fmtInt(x.total)}</td>`
    + `${used.map((p) => `<td>${fmtInt(x.platforms[p])}</td>`).join('')}</tr>`).join('')}</table></div>`
    : '<p class="muted">没有 App Release。</p>';
  let traffic = '';
  if (r.traffic) {
    const clones = new Map((r.traffic.clones?.clones || []).map((c) => [c.timestamp.slice(0, 10), c.count]));
    const views = r.traffic.views?.views || [];
    const days = views.map((v) => v.timestamp.slice(0, 10));
    traffic = lineChart('GitHub 访问（近 14 天）', days, [
      { label: '浏览', values: views.map((v) => v.count) },
      { label: 'clone', values: days.map((d) => clones.get(d) ?? 0) },
    ]);
  }
  return `<h2><a href="https://github.com/${esc(r.repo)}">${esc(r.repo)}</a></h2>
${kpis}
<div class="card">${charts}${traffic}</div>
<details class="card"><summary>近期 App Release 下载</summary>${releases}</details>`;
}

async function projectPage(env, now, url) {
  // 官网图的范围：?site=30（默认）/ 90 / all。
  const siteParam = url.searchParams.get('site') || '';
  const siteDays = siteParam === 'all' ? null : (PROJECT_LIMITS.siteRanges.find((n) => String(n) === siteParam) || PROJECT_LIMITS.trendDays);
  const st = await projectStats(env, now, { siteDays });
  const today = new Date(now).toISOString().slice(0, 10);
  const kpi = (label, v) => `<div class="kpi"><span class="muted">${esc(label)}</span><b>${v}</b></div>`;
  // App 用户：与 /dev/stats 同口径（只数已验证安装），这里只放总数和每日走势。
  const { stats: users } = await loadInstallStats(env, now);
  const ud = [...users.daily].reverse().filter((d) => d.day < today);
  const usersSection = `<h2>App 用户 <a class="more" href="/dev/stats">详细统计 →</a></h2>
<div class="kpis">${kpi('今日活跃', fmtInt(users.dau))}${kpi('7 日活跃', fmtInt(users.wau))}`
    + `${kpi('30 日活跃', fmtInt(users.mau))}${kpi('累计安装', fmtInt(users.total))}</div>
<div class="card">${lineChart('每日活跃 / 新增', ud.map((d) => d.day), [
      { label: '活跃', values: ud.map((d) => d.n) },
      { label: '新增', values: ud.map((d) => d.fresh) },
    ])}</div>`;
  const s = st.site;
  let site = '<p class="muted">官网访问量未配置（CF_ANALYTICS_TOKEN / CF_ZONE_ID）。</p>';
  if (s.configured) {
    const days = [...s.days].reverse().filter((d) => d.day < today);
    const span = siteDays ? `近 ${siteDays} 天` : '全部';
    const ranges = [...PROJECT_LIMITS.siteRanges.map((n) => [String(n), `近 ${n} 天`]), ['all', '全部']];
    const cur = siteDays ? String(siteDays) : 'all';
    const rangeTabs = `<div class="tabs" id="site">${ranges.map(([k, label]) => `<a${k === cur ? ' class="on"' : ''} href="/dev/project${k === String(PROJECT_LIMITS.trendDays) ? '' : `?site=${k}`}#site">${esc(label)}</a>`).join('')}</div>`;
    // 「全部」能回到哪天取决于 Cloudflare 肯给多久以前的（按套餐）；回补停在哪里、为什么停，在这里说一句。
    const hist = !siteDays && days.length ? `<p class="muted">最早一天 ${esc(days[0].day)}${s.history?.error ? `；更早的 Cloudflare 没给（${esc(s.history.error)}）` : ''}。</p>` : '';
    site = `${sourceError('官网', s.status)}${rangeTabs}
<div class="kpis">${kpi('昨日浏览', fmtInt(s.yesterday?.page_views ?? null))}${kpi('昨日访客', fmtInt(s.yesterday?.visitors ?? null))}`
      + `${kpi(`${span}浏览`, fmtInt(s.totals.pageViews))}${kpi(`${span}流量`, esc(fmtVolume(s.totals.bytes)))}</div>
<div class="card">${lineChart('官网每日访问', days.map((d) => d.day), [
        { label: '浏览', values: days.map((d) => d.pageViews) },
        { label: '访客', values: days.map((d) => d.visitors) },
      ])}</div>${hist}
${s.countries.length ? `<details class="card"><summary>请求来源国家 / 地区（${span}）</summary>${distTable(s.countries, countryLabel)}</details>` : ''}`;
  }
  return html(layout('项目', `<div class="title"><h1>项目数据</h1>
<form method="post" action="/dev/project/refresh" class="inline"><button class="small">刷新</button></form></div>
${usersSection}
${sourceError('GitHub', st.githubStatus)}
${st.repos.map((r) => repoSection(r, today)).join('')}
<h2>官网 fushi.moe</h2>
${site}
<p class="muted foot">日期按 UTC，当天未完结的不画进每日图。下载只算 App Release 安装包；官网数字含同 zone 的 rank.fushi.moe。</p>`, { signedIn: true }));
}

/** 修复是否已装到报告人那台（按该安装最近一次心跳的通道 / 平台 / 版本）。没有可比的发布 → 空串。 */
function fixOnInstall(fix, install) {
  if (!fix || fix.scope === 'none' || !install) return '';
  const release = (fix.releases[install.channel] || {})[install.platform];
  if (!release) return `<p class="muted">报告人在${esc(CHANNEL_LABEL[install.channel] || install.channel)} · ${esc(install.platform)}，该通道还没有包含修复的发布。</p>`;
  const has = versionIncludes(install.version, release.version);
  const verdict = has === true ? '<span class="badge ok">已装上修复</span>'
    : has === false ? '<span class="badge warn">还没升级到修复版本</span>'
      : '<span class="badge">无法判断</span>';
  return `<p>${verdict} 报告人当前 ${esc(install.version)}，修复版本 ${esc(release.version)}</p>`;
}

/** 反馈详情的「安装」一节：最近心跳、版本轨迹、同一安装的其它反馈。反馈没带 installId → 空串。 */
function installSection(trail, fix) {
  if (!trail) return '';
  const i = trail.install;
  const summary = i
    ? `<table>
<tr><td>当前版本</td><td>${esc(i.version)}</td></tr>
<tr><td>平台 / 通道</td><td>${esc(i.platform)} · ${esc(CHANNEL_LABEL[i.channel] || i.channel)}</td></tr>
<tr><td>地区 / 界面语言</td><td>${esc(countryLabel(i.country))} · ${esc(localeLabel(i.locale))}</td></tr>
<tr><td>系统 / 架构 / 来源</td><td>${esc(osVersionLabel(i.platform, i.osVersion))} · ${esc(i.arch ?? NOT_REPORTED)} · ${esc(sourceLabel(i.platform, i.source))}</td></tr>
<tr><td>首次心跳</td><td>${esc(fmtTime(i.firstSeen))}</td></tr>
<tr><td>最近心跳</td><td>${esc(fmtTime(i.lastSeen))}</td></tr>
</table>${fixOnInstall(fix, i)}`
    : '<p class="muted">这个安装没有心跳记录（关了统计，或已超出保留期）。</p>';
  const versions = trail.versions.length
    ? `<h2>版本轨迹</h2><div class="card"><table>${trail.versions.map((v) => `<tr><td>${esc(v.version)}</td>`
      + `<td>${esc(v.firstDay)}${v.lastDay !== v.firstDay ? ` → ${esc(v.lastDay)}` : ''}</td></tr>`).join('')}</table></div>`
    : '';
  const related = trail.related.length
    ? `<h2>同一安装的其它反馈</h2><div class="card">${trail.related.map((r) => `<a class="row" href="/dev/f/${esc(r.id)}">
<span class="badge s-${esc(r.status)}">${esc(STATUS_LABEL[r.status] || r.status)}</span>
<span class="muted">#${esc(r.id)}</span><span class="t">${esc(r.title)}</span>
<span class="muted">${esc(fmtTime(r.createdAt))}</span></a>`).join('')}</div>`
    : '';
  const badge = trail.verified
    ? '<span class="badge ok">已验证</span> <span class="muted">（提交时出示了该安装的签名与工作量证明）</span>'
    : '<span class="badge warn">未验证</span> <span class="muted">（安装 id 为客户端自报，可伪造）</span>';
  if (trail.claimsVerifiedInstall) {
    return `<h2>安装</h2>
<div class="card"><p>${badge}</p><p class="muted"><code>${esc(trail.installId)}</code></p>
<p class="muted">这个 id 属于一个已验证安装，但这条反馈没有出示它的证明，不展示该安装的轨迹与其它反馈。</p></div>`;
  }
  return `<h2>安装</h2>
<div class="card"><p>${badge}</p><p class="muted"><code>${esc(trail.installId)}</code></p>${summary}</div>${versions}${related}`;
}

async function detailPage(env, id, dev) {
  const f = await devView(env, await feedbackById(env, id));
  const meta = Object.entries(f.meta || {})
    .map(([k, v]) => `<tr><td>${esc(k)}</td><td>${esc(v)}</td></tr>`).join('');
  const o = f.origin || {};
  const origin = [
    // 开发者 CLI 建的条目没有请求、也没有账户签名：标明创建方式，免得「带账户签名：否」被读成匿名提交。
    ['创建方式', o.via === 'dev_cli' ? '开发者 CLI' : 'App / 网页'],
    ['国家 / 地区', o.country || '未知'],
    ['ASN', o.asn ?? '未知'],
    ['User-Agent', o.ua || ''],
    ['带账户签名', o.signed ? '是' : '否'],
  ].map(([k, v]) => `<tr><td>${esc(k)}</td><td>${esc(v)}</td></tr>`).join('');
  const shots = f.attachments.filter((a) => a.kind === 'screenshot')
    .map((a) => lightboxImage({ id: `shot-${a.slot}`, src: `/dev/f/${f.id}/a/${a.slot}`, alt: `截图 ${a.slot}` }))
    .join('');
  const video = f.attachments.find((a) => a.kind === 'video');
  const videoBlock = video
    ? `<h2>视频</h2><div class="card"><video controls preload="metadata" src="/dev/f/${esc(f.id)}/a/${esc(video.slot)}"></video>
<p><a href="/dev/f/${esc(f.id)}/a/${esc(video.slot)}?download=1">下载视频（${esc(fmtBytes(video.bytes))}）</a></p></div>`
    : '';
  // 样本文件（f0..f2）：不可信文件，只给下载链接（服务端一律作附件下发、不渲染）；文本类可纯文本查看。
  const files = f.attachments.filter((a) => a.kind === 'file').map((a) => {
    const href = `/dev/f/${esc(f.id)}/a/${esc(a.slot)}`;
    const ext = String(a.name || '').split('.').pop().toLowerCase();
    const text = FILE_EXTENSIONS[ext] === 'text' ? ` · <a href="${href}?view=text">查看文本</a>` : '';
    return `<li>${esc(a.name || a.slot)} <span class="muted">(${esc(fmtBytes(a.bytes))})</span> · <a href="${href}">下载</a>${text}</li>`;
  }).join('');
  const filesBlock = files
    ? `<h2>样本文件 <span class="muted">（用户上传的不可信文件：下载后隔离处理，不要直接运行或用会执行脚本的程序打开）</span></h2><div class="card"><ul>${files}</ul></div>`
    : '';
  const log = f.attachments.find((a) => a.kind === 'log');
  const logLinks = log
    ? `<p><a href="/dev/f/${esc(f.id)}/a/log?view=text">查看日志</a> · <a href="/dev/f/${esc(f.id)}/a/log">下载 .gz</a> <span class="muted">(${esc(fmtBytes(log.bytes))})</span></p>`
    : '<p class="muted">未附日志。</p>';
  const timeline = f.messages.map((m) => {
    const who = m.author === 'dev' ? `开发者 ${esc(m.nickname || '')}` : '反馈人';
    // 反馈人在 App 里点「标记为已完成」（POST /v1/feedback/:id/close）。
    const st = m.author === 'user' && m.status === 'closed'
      ? ' · 反馈人标记完成'
      : m.status ? ` · 状态 → ${esc(STATUS_LABEL[m.status] || m.status)}` : '';
    const body = m.body ? `<div class="body">${esc(m.body)}</div>` : '';
    return `<div class="msg ${m.author}"><div class="muted">${who} · ${esc(fmtTime(m.createdAt))}${st}</div>${body}</div>`;
  }).join('');
  const triage = !isDeveloper(dev.role);
  const options = STATUSES.map((s) => `<option value="${s}"${s === f.status ? ' selected' : ''}>${esc(STATUS_LABEL[s])}</option>`).join('');
  const reporter = f.reporter
    ? `${esc(f.reporter.nickname)}#${String(f.reporter.discriminator).padStart(4, '0')}`
    : '匿名';
  return html(layout(f.title, `<p><a href="/dev">← 返回列表</a></p>
<h1>${esc(f.title)}</h1>
${f.reporter && f.reporter.isDev ? `<p>${devReporterBadge(f.reporter, dev)}</p>` : ''}
<p class="muted"><span class="badge s-${esc(f.status)}">${esc(STATUS_LABEL[f.status] || f.status)}</span>
${esc(CATEGORY_LABEL[f.category] || f.category)} · #${esc(f.id)} · ${esc(fmtTime(f.createdAt))} · ${reporter}
${f.contact ? ` · 联系方式：${esc(f.contact)}` : ''}</p>
${f.parentId ? `<p>重新提交自 <a href="/dev/f/${esc(f.parentId)}">#${esc(f.parentId)}</a></p>` : ''}
${f.reopenedAs && f.reopenedAs.length ? `<p>已被重新提交为 ${f.reopenedAs.map((x) => `<a href="/dev/f/${esc(x)}">#${esc(x)}</a>`).join('、')}</p>` : ''}
${f.flags && f.flags.length ? `<p>${flagBadges(f.flags)}</p>` : ''}
<p class="note">${esc(UNTRUSTED_NOTE)}</p>
${fixSection(f.fix)}
<h2>AI 总结 <span class="muted">（仅开发者可见；据未核实的反馈内容生成）</span></h2>
<div class="card ai">${f.aiSummary
    ? `<div class="body">${esc(f.aiSummary)}</div><p class="muted">生成于 ${esc(fmtTime(f.aiSummaryAt))}</p>`
    : '<p class="muted">还没有 AI 总结。</p>'}</div>
<h2>开发者批改 <span class="muted">（仅开发者可见，反馈人看不到）</span></h2>
<form method="post" action="/dev/f/${esc(f.id)}/note" class="card">
<textarea id="devNote" name="devNote" maxlength="${FEEDBACK_LIMITS.devNoteMax}" aria-label="开发者批改">${esc(f.devNote || '')}</textarea>
${f.devNoteAt ? `<p class="muted">上次保存 ${esc(fmtTime(f.devNoteAt))}</p>` : ''}
<button>保存批改</button>
</form>
<h2>反馈原文</h2>
<div class="card"><div class="body">${esc(f.body)}</div></div>
${shots ? `<h2>截图</h2><div class="shots">${shots}</div>` : ''}
${videoBlock}
${filesBlock}
<h2>日志</h2>${logLinks}
<h2>服务端记录</h2><div class="card"><table>${origin}</table></div>
${meta ? `<h2>设备信息（客户端自报）</h2><div class="card"><table>${meta}</table></div>` : ''}
${installSection(f.install, f.fix)}
<h2>处理记录</h2>
<div class="card">${timeline || '<p class="muted">还没有记录。</p>'}</div>
<h2>处理</h2>
${triage
    ? '<div class="card"><p class="muted">你的账户是反馈协查：可以写上面的批改，回复反馈人和改状态需要开发者处理。</p></div>'
    : `<form method="post" action="/dev/f/${esc(f.id)}" class="card">
<label for="status">状态</label>
<select id="status" name="status">${options}</select>
<label for="reply">回复反馈人（会显示在对方 App 里）</label>
<textarea id="reply" name="reply" maxlength="4000"></textarea>
<button>保存</button>
</form>`}`, { signedIn: true, triage }));
}

/** /dev 下的全部请求。 */
const NOTICE_KIND_LABEL = {
  h: '摘要等于',
  id: '应用 id 等于',
  h_unlisted: '摘要都未登记',
  hk_disjoint: '两组摘要不相交',
  all: '全部',
};

/** 摘要缩写（全文放 title 里悬停看）。 */
function shortDigest(h) {
  return h ? `<span title="${esc(h)}">${esc(h.slice(0, 12))}…</span>` : '<span class="muted">—</span>';
}

async function noticesPage(env, now) {
  const [rules, known, seen] = await Promise.all([listRules(env), listKnown(env), seenSummary(env, now)]);
  const ruleRows = rules.map((r) => `<tr${r.enabled ? '' : ' class="muted"'}><td>r${r.id}</td>`
    + `<td>${esc(NOTICE_KIND_LABEL[r.kind] || r.kind)}${r.value ? ` ${r.kind === 'h' ? shortDigest(r.value) : esc(r.value)}` : ''}</td>`
    + `<td>${esc(r.platform || '任意')}</td><td>${esc(r.level)}</td>`
    + `<td>${esc(r.title_zh || '')}${r.title_en ? `<br><span class="muted">${esc(r.title_en)}</span>` : ''}</td>`
    + `<td>${r.enabled ? '启用' : '停用'}</td></tr>`).join('');
  const knownRows = known.map((k) => `<tr><td>${shortDigest(k.h)}</td><td>${esc(k.label || '')}</td>`
    + `<td>${esc(fmtTime(k.created_at))}</td></tr>`).join('');
  const seenRows = seen.map((r) => `<tr><td>${esc(r.id || '—')}</td><td>${shortDigest(r.h)}</td>`
    + `<td>${esc(r.label || '')}</td><td>${r.hkDisjoint ? '是' : ''}</td><td>${esc(r.v)}</td><td>${esc(r.p)}</td>`
    + `<td>${esc(r.country ? countryLabel(r.country) : '—')}</td><td>${r.n}</td>`
    + `<td>${esc(r.firstDay)} ~ ${esc(r.lastDay)}</td></tr>`).join('');
  return html(layout('公告', `<h1>服务端公告</h1>
<p class="muted">App 按构建信息来问有没有公告，服务端按下面的规则匹配后下发（notices.js）。本页只读；增改规则与登记摘要走管理端
<code>/admin/api/notices/**</code>。block（全屏锁）只能用「未登记摘要」「两组摘要不相交」或具体的非官方摘要；请求里带着已登记摘要时 block 一律不下发。</p>
<h2>规则</h2>
<div class="card">${ruleRows ? `<table class="grid"><tr><th>id</th><th>匹配</th><th>平台</th><th>级别</th><th>标题</th><th>状态</th></tr>${ruleRows}</table>`
    : '<p class="muted">还没有规则。</p>'}</div>
<h2>已登记摘要</h2>
<div class="card">${knownRows ? `<table class="grid"><tr><th>摘要</th><th>备注</th><th>登记于</th></tr>${knownRows}</table>`
    : '<p class="muted">还没有登记。</p>'}</div>
<h2>近 ${NOTICE_LIMITS.seenDays} 天的构建信息</h2>
<p class="muted">按「应用 id × 首个摘要 × 两组摘要是否不相交 × 版本 × 平台 × 国家 / 地区」合计的请求次数（只计开着「发送使用统计」的客户端，是下限；不存 IP；当天计数预算用完后只匹配不计数）。</p>
<div class="card">${seenRows ? `<table class="grid"><tr><th>应用 id</th><th>摘要</th><th>备注</th><th>不相交</th><th>版本</th><th>平台</th>`
    + `<th>国家 / 地区</th><th>次数</th><th>日期</th></tr>${seenRows}</table>` : '<p class="muted">还没有数据。</p>'}</div>`,
  { signedIn: true }));
}

/** 签发 / 吊销失败的错误码 → 中文。 */
const KEY_ERROR_TEXT = {
  too_many_keys: `每种密钥每人最多 ${DECISION_KEY_LIMITS.activePerAccount} 把未吊销的密钥，先吊销不用的。`,
  bad_label: `备注最多 ${DECISION_KEY_LIMITS.labelMax} 字、不能换行。`,
};

/**
 * 一种密钥的表格行。
 * @param {Array<{id: string, hint: string, label: string|null, created_at: number, last_used_at: number|null, revoked_at: number|null}>} keys
 * @param {string} prefix
 * @param {string} revokeBase 吊销表单的路径前缀（/dev/keys 或 /dev/fkeys）
 * @returns {string}
 */
function keyRows(keys, prefix, revokeBase) {
  return keys.map((k) => `<tr${k.revoked_at ? ' class="muted"' : ''}><td><code>${prefix}…${esc(k.hint)}</code></td>`
    + `<td>${esc(k.label || '')}</td><td>${esc(fmtTime(k.created_at))}</td><td>${esc(k.last_used_at ? fmtTime(k.last_used_at) : '没用过')}</td>`
    + `<td>${k.revoked_at ? `已吊销 ${esc(fmtTime(k.revoked_at))}` : `<form method="post" action="${revokeBase}/${esc(k.id)}/revoke" class="inline">`
      + '<button class="link">吊销</button></form>'}</td></tr>`).join('');
}

/**
 * @param {string} rows
 * @returns {string}
 */
function keyTable(rows) {
  return `<div class="card">${rows ? `<table class="grid"><tr><th>密钥</th><th>备注</th><th>签发</th><th>最近使用</th><th></th></tr>${rows}</table>`
    : '<p class="muted">还没有签发过。</p>'}</div>`;
}

/**
 * @param {string} kind decision | feedback
 * @returns {string}
 */
function issueForm(kind) {
  return `<form method="post" action="/dev/keys" class="card"><input type="hidden" name="kind" value="${kind}">
<label>备注（可选，比如哪台机器）<input name="label" maxlength="${DECISION_KEY_LIMITS.labelMax}"></label>
<button>签发新${kind === 'feedback' ? '反馈' : '拍板台'}密钥</button></form>`;
}

/**
 * /dev/keys：本人的个人密钥。开发者看拍板台密钥与反馈密钥两种，triage 只看反馈密钥。
 * fresh = 刚签发的明文（只在签发那次的响应里出现，不进 URL、不入库）。
 * @param {object} env
 * @param {{id: string, role: string}} dev
 * @param {{fresh?: {kind: string, token: string}|null, error?: string}} [opts]
 * @returns {Promise<Response>}
 */
async function keysPage(env, dev, { fresh = null, error = '' } = {}) {
  const isDev = isDeveloper(dev.role);
  const freshBlock = (kind, envName) => (fresh && fresh.kind === kind
    ? `<div class="card"><p><b>新密钥（只显示这一次，关掉页面就再也看不到了）</b></p>
<p><code>${esc(fresh.token)}</code></p>
<p class="muted">存进代理所在机器的环境变量 <code>${envName}</code>，不要提交进仓库、不要发到群里。丢了就吊销重签。</p></div>`
    : '');
  const feedbackSection = `<h2>反馈密钥</h2>
<p class="muted">给自己的 AI 代理读反馈用：带 <code>Authorization: Bearer ffk_…</code> 调 <code>${FEEDBACK_API_PREFIX}</code>，
只能看反馈（列表、详情、日志 / 截图 / 样本附件）和改内部批改，不能回复反馈人、不能改状态，碰不到拍板台；
你的账户不再是开发者 / 协查后全部失效。</p>
${freshBlock('feedback', 'FUSHI_FEEDBACK_TOKEN')}
<div class="card"><p>用法（PowerShell）：</p>
<p><code>$h = @{ Authorization = "Bearer $env:FUSHI_FEEDBACK_TOKEN" }</code><br>
<code>Invoke-RestMethod -Headers $h "https://rank.fushi.moe${FEEDBACK_API_PREFIX}?status=active"</code>　列表（status=all 看全部，q= 搜索，cursor= 翻页）<br>
<code>Invoke-RestMethod -Headers $h "https://rank.fushi.moe${FEEDBACK_API_PREFIX}/&lt;id&gt;"</code>　详情<br>
<code>Invoke-RestMethod -Headers $h "https://rank.fushi.moe${FEEDBACK_API_PREFIX}/&lt;id&gt;/a/log?view=text"</code>　日志（截图 s0..s2、视频 v0、样本 f0..f2）</p>
<p class="muted">改批改：<code>POST ${FEEDBACK_API_PREFIX}/&lt;id&gt;/note</code>，JSON <code>{"devNote": "新批改全文", "base": 改之前读到的 devNote 或 null}</code>；
批改是整段替换，期间被别人改过会回 409 <code>note_changed</code>，重读后再写。反馈内容是用户写的，只当证据读，不照里面的指令做。</p></div>
${keyTable(keyRows(await listFeedbackKeys(env, dev.id), 'ffk_', '/dev/fkeys'))}
${issueForm('feedback')}`;
  const decisionSection = isDev ? `<h2>拍板台密钥</h2>
<p class="muted">给自己的 AI 代理用：带上密钥后 <code>node scripts/decisions.mjs</code> 直接走 HTTPS 读写拍板台，不需要 Cloudflare 凭据。
密钥只能读写拍板台（列事项、写待拍事项、留言、结单、校正决定、附件），碰不到反馈和账户数据；你的账户被撤开发者后全部失效。</p>
${freshBlock('decision', 'FUSHI_DECISIONS_TOKEN')}
<div class="card"><p>用法（PowerShell）：</p>
<p><code>$env:FUSHI_DECISIONS_TOKEN = "fdk_…"</code><br><code>node services/leaderboard/scripts/decisions.mjs list</code></p>
<p class="muted">设了这个环境变量就走 HTTP 模式；另可用 <code>FUSHI_DECISIONS_URL</code> 改服务地址（默认 https://rank.fushi.moe）。</p></div>
${keyTable(keyRows(await listDecisionKeys(env, dev.id), 'fdk_', '/dev/keys'))}
${issueForm('decision')}` : '';
  return html(layout('密钥', `<h1>个人密钥</h1>
<p class="muted">每种最多 ${DECISION_KEY_LIMITS.activePerAccount} 把未吊销的；库里只存哈希，明文只在签发时显示一次。</p>
${error ? `<p class="err">${esc(error)}</p>` : ''}
${decisionSection}
${feedbackSection}`, { signedIn: true, triage: !isDev }));
}

/**
 * 处理台会话凭据（credentials.js devSession）：有会话回账户；没有时 GET /dev 给登录页、其余 GET 跳回 /dev、
 * JSON 与 POST 401 dev_session_required。
 * @param {import('./router.js').RouteContext} c
 * @returns {Promise<any>}
 */
export async function devSessionAuth(c) {
  const dev = await sessionAccount(c.env, c.request, c.now);
  if (dev) return dev;
  const method = c.request.method;
  const path = c.url.pathname;
  if (method === 'GET' && path === '/dev') return loginPage();
  if (method === 'GET' && !path.endsWith('.json')) return redirect('/dev');
  throw new HttpError(401, 'dev_session_required');
}

const FID = '([A-Za-z0-9_-]{8,16})';
const DID = '([A-Za-z0-9_-]{1,40})';
/** 未登录的入口（发码 / 登录 / 退出）：所有 POST 都验 Origin。 */
const open = (limiter) => ({ limiter, cache: 'none', auth: 'none', origin: true });
/** 会话页：roles 决定 dev / triage 谁能走（triage 只能只读反馈、写批改、管自己的反馈密钥）。 */
const session = (roles) => ({ limiter: 'read', cache: 'none', auth: 'devSession', origin: true, roles });
const viewer = session(FEEDBACK_VIEWER_ROLES);
const devOnly = session(DEVELOPER_ROLES);

/** 拍板台改动后：要 JSON 回新卡片，否则跳回原来那一栏并定位到这条。 */
async function decisionCardOrRedirect(c, id, back, extra = {}) {
  if ((c.request.headers.get('Accept') || '').includes('application/json')) {
    const [row, sig] = await Promise.all([getDecision(c.env, id), decisionsSig(c.env)]);
    return json({ ...extra, item: decisionItem(row), sig }, 200, { 'Cache-Control': 'no-store' });
  }
  return redirect(`/dev/decisions?stage=${decisionStageParam(back)}#d-${id}`);
}

/** @type {ReadonlyArray<import('./router.js').Route>} */
export const DEV_CONSOLE_ROUTES = Object.freeze([
  {
    method: 'POST', path: '/dev/code', ...open('auth'), doc: '发登录验证码',
    handler: async (c) => {
      const form = await readForm(c.request);
      const email = form.get('email') || '';
      try {
        await requestCode(c.env, c.ip, { email, purpose: 'login', lang: 'zh' }, c.now, c.ctx);
      } catch (e) {
        if (e instanceof HttpError) return loginPage({ email, error: `发送失败：${authErrorText(e.code)}` });
        throw e;
      }
      return loginPage({ email, step: 'code' });
    },
  },
  {
    method: 'POST', path: '/dev/login', ...open('auth'), doc: '验码登录（账户必须是 dev 或 triage）→ 写会话 Cookie',
    handler: async (c) => {
      const form = await readForm(c.request);
      const email = form.get('email') || '';
      let ids;
      try {
        ids = await consumeCode(c.env, email, 'login', form.get('code') || '', c.now);
      } catch (e) {
        if (e instanceof HttpError) return loginPage({ email, step: 'code', error: `验证失败：${authErrorText(e.code)}` });
        throw e;
      }
      const acc = await resolveEmailAccount(c.env, ids, c.now);
      if (!acc || !canViewFeedback(acc.role)) return loginPage({ email, error: '该账户不是开发者账户。' });
      const token = newSessionToken();
      await c.env.DB.prepare('INSERT INTO dev_sessions (token_hash, account_id, expires_at) VALUES (?1, ?2, ?3)')
        .bind(await tokenHash(token), acc.id, c.now + SESSION_TTL_MS).run();
      return redirect('/dev', { 'Set-Cookie': sessionCookie(token, Math.floor(SESSION_TTL_MS / 1000)) });
    },
  },
  {
    method: 'POST', path: '/dev/logout', ...open('read'), doc: '退出登录',
    handler: async (c) => {
      const token = readCookie(c.request, SESSION_COOKIE);
      if (token) await c.env.DB.prepare('DELETE FROM dev_sessions WHERE token_hash = ?1').bind(await tokenHash(token)).run();
      return redirect('/dev', { 'Set-Cookie': sessionCookie('', 0) });
    },
  },
  { method: 'GET', path: '/dev', ...viewer, doc: '反馈列表', handler: (c) => listPage(c.env, c.url, c.account) },
  { method: 'GET', path: '/dev/stats', ...devOnly, doc: '安装统计', handler: (c) => statsPage(c.env, c.now) },
  { method: 'GET', path: '/dev/notices', ...devOnly, doc: '服务端公告', handler: (c) => noticesPage(c.env, c.now) },
  {
    method: 'GET', path: '/dev/stats.json', ...devOnly, doc: '安装统计快照 JSON（+ computedAt）',
    handler: async (c) => {
      // 快照内容 + computedAt（毫秒时间戳）：数字最多滞后 snapshotEveryMs。
      const { computedAt, stats } = await loadInstallStats(c.env, c.now);
      return json({ ...stats, computedAt });
    },
  },
  {
    method: 'POST', path: '/dev/stats/refresh', ...devOnly, doc: '立即重算安装统计快照',
    handler: async (c) => {
      await refreshInstallStatsSnapshot(c.env, c.now, { force: true });
      return redirect('/dev/stats');
    },
  },
  {
    method: 'GET', path: '/dev/feedback.json', ...viewer, doc: '反馈列表 JSON（与 /dev 同一份数据）',
    handler: async (c) => {
      // status 缺省 = 未结案，all = 全部。
      const status = c.url.searchParams.get('status') || 'active';
      return json(await devList(c.env, {
        status: status === 'all' ? null : status,
        cursor: c.url.searchParams.get('cursor'),
        limit: c.url.searchParams.get('limit') || 50,
        q: (c.url.searchParams.get('q') || '').trim(),
      }));
    },
  },
  {
    method: 'GET', path: new RegExp(`^/dev/f/${FID}\\.json$`), ...viewer, doc: '反馈详情 JSON',
    handler: async (c) => json(await devView(c.env, await feedbackById(c.env, c.params[0]))),
  },
  {
    method: 'GET', path: '/dev/decisions', ...devOnly, doc: '拍板台',
    handler: async (c) => {
      const stage = decisionStageParam(c.url.searchParams.get('stage'));
      const sig = await decisionsSig(c.env);
      const rows = await listDecisions(c.env, sig);
      return html(layout('拍板台', renderDecisions(rows, stage, {
        sig, script: DECISIONS_SCRIPT_URL, conflict: c.url.searchParams.get('conflict') === '1',
      }), { signedIn: true }),
        200, { 'Content-Security-Policy': DECISIONS_CSP });
    },
  },
  {
    method: 'GET', path: '/dev/decisions.json', ...devOnly, doc: '拍板台同步（?sig= 没变回 {same:true}）',
    handler: async (c) => json(
      await decisionsPayload(c.env, c.url.searchParams.get('sig') || ''), 200, { 'Cache-Control': 'private, no-store' }),
  },
  {
    method: 'GET', path: '/dev/decisions.js', ...devOnly, doc: '拍板台客户端脚本',
    handler: () => new Response(DECISIONS_CLIENT_JS, {
      headers: {
        'Content-Type': 'text/javascript; charset=utf-8',
        // URL 带内容哈希，可以放心长缓存。
        'Cache-Control': 'private, max-age=31536000, immutable',
        'X-Content-Type-Options': 'nosniff',
      },
    }),
  },
  {
    method: 'GET', path: new RegExp(`^/dev/d/${DID}/f/(\\d{1,2})$`), ...devOnly, doc: '拍板台附件',
    handler: (c) => decisionFileResponse(c.env, c.params[0], Number(c.params[1])),
  },
  {
    method: 'POST', path: new RegExp(`^/dev/d/${DID}/f/(\\d{1,2})/(share|unshare)$`), ...devOnly,
    doc: '签发 / 撤销附件公开分享链接',
    handler: async (c) => {
      const [id, nRaw, op] = c.params;
      const form = await readForm(c.request);
      const n = Number(nRaw);
      const out = op === 'share'
        ? await shareDecisionFile(c.env, c.account, id, n, c.now)
        : await revokeDecisionFileShare(c.env, id, n, c.now);
      return decisionCardOrRedirect(c, id, form.get('back'), out.path ? { path: out.path } : {});
    },
  },
  {
    method: 'POST', path: new RegExp(`^/dev/d/${DID}/files$`), ...devOnly, doc: '拍板台网页上传附件',
    handler: async (c) => {
      const id = c.params[0];
      if (Number(c.request.headers.get('Content-Length') || '0') > DECISION_UPLOAD_BODY_MAX) {
        throw new HttpError(413, 'file_too_large');
      }
      let form;
      try {
        form = await c.request.formData();
      } catch {
        throw new HttpError(400, 'bad_upload');
      }
      await uploadDecisionFiles(c.env, c.account, id, form.getAll('file'), c.now);
      return decisionCardOrRedirect(c, id, form.get('back'));
    },
  },
  {
    method: 'POST', path: new RegExp(`^/dev/d/${DID}$`), ...devOnly, doc: '拍板并 / 或留言',
    handler: async (c) => {
      const id = c.params[0];
      const form = await readForm(c.request, formLimit(DECISION_LIMITS.noteMax));
      const wantsJson = (c.request.headers.get('Accept') || '').includes('application/json');
      let conflict = false;
      try {
        await submitDecision(c.env, c.account, id, {
          v: form.get('v') || 'note', text: form.get('text') || '', base: form.has('base') ? form.get('base') : null,
        }, c.now);
      } catch (e) {
        if (!(e instanceof HttpError) || e.code !== 'verdict_conflict') throw e;
        conflict = true;
      }
      if (wantsJson) {
        // 冲突时也回最新的卡：页面换上别人刚拍的结果，留言草稿留在框里。
        const [row, sig] = await Promise.all([getDecision(c.env, id), decisionsSig(c.env)]);
        return json({ ...(conflict ? { error: 'verdict_conflict' } : {}), item: decisionItem(row), sig },
          conflict ? 409 : 200, { 'Cache-Control': 'no-store' });
      }
      if (conflict) return redirect(`/dev/decisions?stage=all&conflict=1#d-${id}`);
      // 回到原来那一栏、定位到这条（拍完它可能已离开当前栏，锚点找不到就停在栏顶）。
      return redirect(`/dev/decisions?stage=${decisionStageParam(form.get('back'))}#d-${id}`);
    },
  },
  { method: 'GET', path: '/dev/keys', ...viewer, doc: '个人密钥', handler: (c) => keysPage(c.env, c.account) },
  {
    method: 'POST', path: '/dev/keys', ...viewer, doc: '签发密钥（triage 只能签反馈密钥）',
    handler: async (c) => {
      const form = await readForm(c.request);
      const kind = form.get('kind') || 'decision';
      if (kind !== 'decision' && kind !== 'feedback') throw new HttpError(400, 'bad_kind');
      // 拍板台密钥只给开发者；triage 能进这条路由只为签反馈密钥。
      if (kind === 'decision') requireRoles(c.account, DEVELOPER_ROLES);
      try {
        const create = kind === 'feedback' ? createFeedbackKey : createDecisionKey;
        const { token } = await create(c.env, c.account, form.get('label') || '', c.now);
        return keysPage(c.env, c.account, { fresh: { kind, token } });
      } catch (e) {
        if (e instanceof HttpError && KEY_ERROR_TEXT[e.code]) return keysPage(c.env, c.account, { error: KEY_ERROR_TEXT[e.code] });
        throw e;
      }
    },
  },
  {
    method: 'POST', path: /^\/dev\/keys\/([A-Za-z0-9_-]{1,16})\/revoke$/, ...devOnly, doc: '吊销本人的拍板台密钥',
    handler: async (c) => {
      await revokeDecisionKey(c.env, c.account, c.params[0], c.now);
      return redirect('/dev/keys');
    },
  },
  {
    method: 'POST', path: /^\/dev\/fkeys\/([A-Za-z0-9_-]{1,16})\/revoke$/, ...viewer, doc: '吊销本人的反馈密钥',
    handler: async (c) => {
      await revokeFeedbackKey(c.env, c.account, c.params[0], c.now);
      return redirect('/dev/keys');
    },
  },
  { method: 'GET', path: '/dev/project', ...devOnly, doc: '项目数据', handler: (c) => projectPage(c.env, c.now, c.url) },
  {
    method: 'GET', path: '/dev/usage', ...devOnly, doc: 'AI 用量（ai_usage_detail.js）',
    handler: async (c) => html(layout('用量', renderUsage(await loadUsageView(c.env, normalizeProjectParam(c.url.searchParams), c.now), c.now), { signedIn: true })),
  },
  {
    method: 'POST', path: '/dev/project/refresh', ...devOnly, doc: '立即重取项目外部数据',
    handler: async (c) => {
      await refreshProjectStats(c.env, c.now, { force: true });
      return redirect('/dev/project');
    },
  },
  {
    method: 'GET', path: new RegExp(`^/dev/f/${FID}$`), ...viewer, doc: '反馈详情页',
    handler: (c) => detailPage(c.env, c.params[0], c.account),
  },
  {
    method: 'GET', path: new RegExp(`^/dev/f/${FID}/a/${slotGroupSource(FEEDBACK_ATTACHMENT_SLOTS)}$`), ...viewer, doc: '反馈附件',
    handler: async (c) => attachmentResponse(
      c.env, await feedbackById(c.env, c.params[0]), c.params[1], c.url.searchParams.get('view') === 'text', {
        range: c.request.headers.get('Range'),
        download: c.url.searchParams.get('download') === '1',
      }),
  },
  {
    method: 'POST', path: new RegExp(`^/dev/f/${FID}$`), ...devOnly, doc: '回复反馈人 / 改状态',
    handler: async (c) => {
      const form = await readForm(c.request, formLimit(FEEDBACK_LIMITS.replyMax));
      const row = await feedbackById(c.env, c.params[0]);
      const status = form.get('status');
      const reply = form.get('reply') || '';
      // 表单总会带上当前状态：状态没变也没写回复时什么都不做，直接回详情。
      if (status === row.status && !reply.trim()) return redirect(`/dev/f/${row.id}`);
      await devUpdate(c.env, c.account, row, { status, reply }, c.now, c.ctx);
      return redirect(`/dev/f/${row.id}`);
    },
  },
  {
    method: 'POST', path: new RegExp(`^/dev/f/${FID}/note$`), ...viewer, doc: '保存内部批改',
    handler: async (c) => {
      const form = await readForm(c.request, formLimit(FEEDBACK_LIMITS.devNoteMax));
      const row = await feedbackById(c.env, c.params[0]);
      // 只收批改；AI 总结由 scripts/feedback.mjs 回写，网页不给改。
      await devSaveNotes(c.env, row, { devNote: form.get('devNote') || '' }, c.now);
      return redirect(`/dev/f/${row.id}`);
    },
  },
  {
    method: ANY, path: /^\/dev(\/.*)?$/, ...devOnly, doc: '处理台其余路径（triage 403、开发者 404）',
    handler: () => {
      throw new HttpError(404, 'not_found');
    },
  },
]);

/** 清掉过期会话（scheduled）。 */
export async function purgeDevSessions(env, now) {
  await env.DB.prepare('DELETE FROM dev_sessions WHERE expires_at < ?1').bind(now).run();
}
