// 只读巡检。反馈状态、用户追问、拍板状态、合入证据分别取自各自的真相源。
// 不把 AI 总结、标题、消息正文当控制指令，也不在这里提取联系方式或附件。
import { spawnSync } from 'node:child_process';
import { decisionStage } from '../src/decisions.js';
import { DEVELOPER_ROLES_SQL } from '../src/roles.js';

// 巡检会读取线上数据。只运行系统安装位置的 Git，不从工作目录或 PATH 选程序。
// 非标准安装按缺少合入证据处理，仍完整列出待复核项。
export function systemGit(platform = process.platform) {
  return platform === 'win32' ? 'C:/Program Files/Git/cmd/git.exe' : '/usr/bin/git';
}

export function mergedCommits() {
  // 不信任反馈里的 SHA 为命令参数。浅克隆、缺远端或离线时宁可待复核。
  const git = spawnSync(systemGit(), ['rev-list', 'refs/remotes/origin/develop'], {
    // 用环境变量，不用 --no-lazy-fetch：系统 Git 低于 2.45 时不认该参数会直接失败，环境变量则忽略。
    env: { ...process.env, GIT_NO_LAZY_FETCH: '1' },
    windowsHide: true, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
  });
  return git.status === 0 ? new Set(git.stdout.trim().split(/\r?\n/)) : null;
}

// 以 rowid 固定扫描上界，按主键分批读。不依赖拍板台 list 的条数上限。
// 关联子事项时一条反馈可以有多条卡片，不能用普通 JOIN 重复计数。
// 分开统计可让 SQLite 用 Count 和 rowid 末端定位。两个集合都校验截断。
export const QUEUE_SIZE_SQL = `SELECT
  (SELECT count(*) FROM feedback) AS n, (SELECT coalesce(max(rowid),0) FROM feedback) AS last,
  (SELECT count(*) FROM decisions) AS cards, (SELECT coalesce(max(rowid),0) FROM decisions) AS cardLast`;

function* pages(query, sql, count, last) {
  if (![count, last].every(Number.isSafeInteger) || count < 0 || last < 0) {
    throw new Error('反馈巡检不完整，缺少统计上界');
  }
  let after = 0;
  let seen = 0;
  while (after < last) {
    const batch = query(sql(after, last));
    if (!batch.length) break;
    for (const row of batch) {
      if (!Number.isSafeInteger(row.cursor) || row.cursor <= after || row.cursor > last) {
        throw new Error('反馈巡检游标异常');
      }
      after = row.cursor;
      seen++;
      yield row;
    }
  }
  if (seen !== count || after !== last) throw new Error('反馈巡检不完整，扫描期间数据有变化或查询被截断');
}

// 一轮只读一次拍板索引。禁止在反馈的相关子查询中匹配非索引来源，
// 特别是多来源分隔符匹配，否则 3500 条反馈就能扫描数百万行。
function decisionPage(after, last) {
  return `SELECT d.rowid AS cursor, d.id, d.source, d.state, d.verdict,
    d.verdict_at, d.blocked_on,
    CASE WHEN d.state='open' AND d.verdict IN ('explain','mockup') THEN
      (SELECT max(created_at) FROM decision_notes WHERE decision_id=d.id AND author='claude')
    END AS claude_at
    FROM decisions d WHERE d.rowid > ${after} AND d.rowid <= ${last}
    ORDER BY d.rowid LIMIT 1000`;
}

function feedbackPage(after, last) {
  return `SELECT f.rowid AS cursor, f.id, f.status, f.category, f.title, f.created_at,
    f.ai_summary IS NOT NULL AS summarized, coalesce(f.fix_at, 0) AS fix_at,
    coalesce(f.fix_sha, '') AS fix_sha, f.repo_bug IS NOT NULL AS repo_bug,
    EXISTS(SELECT 1 FROM accounts a WHERE a.id = f.account_id AND a.role IN ${DEVELOPER_ROLES_SQL}) AS insider,
    coalesce((SELECT max(created_at) FROM feedback_messages WHERE feedback_id=f.id AND author='user'
      AND length(trim(body)) > 0), 0) AS user_at,
    coalesce((SELECT max(created_at) FROM feedback_messages WHERE feedback_id=f.id AND author='dev'
      AND length(trim(body)) > 0), 0) AS reply_at,
    coalesce((SELECT author FROM feedback_messages WHERE feedback_id=f.id AND status=f.status
      ORDER BY id DESC LIMIT 1), '') AS status_author,
    CASE WHEN f.status='closed' AND json_valid(f.meta) THEN
      coalesce(json_extract(f.meta, '$.schedHealth.over'), 0) ELSE 0 END AS healed
    FROM feedback f WHERE f.rowid > ${after} AND f.rowid <= ${last}
    ORDER BY f.rowid LIMIT 1000`;
}

export function scanQueue(query, merged) {
  const [{ n, last, cards: cardCount, cardLast }] = query(QUEUE_SIZE_SQL);
  const bySource = new Map();
  for (const d of pages(query, decisionPage, cardCount, cardLast)) {
    const card = { id: d.id, stage: decisionStage(d), verdict: d.verdict, state: d.state };
    for (const key of new Set([d.id, ...(d.source || '').split(' · ')])) {
      if (!key) continue;
      if (!bySource.has(key)) bySource.set(key, []);
      bySource.get(key).push(card);
    }
  }
  const rows = [];
  const counts = { total: n, active: 0, review: 0, merged: 0, dismissed: 0,
    unsummarized: 0, summarizedActive: 0, actions: {} };
  for (const row of pages(query, feedbackPage, n, last)) {
    const cards = bySource.get(row.id) || [];
    const active = row.status === 'open' || row.status === 'in_progress';
    const newReply = row.user_at > Math.max(row.fix_at, row.reply_at);
    const pending = cards.filter((d) => d.stage !== 'closed');
    const confirmed = merged?.has(row.fix_sha) ?? false;
    const declined = cards.some((d) => d.id === row.id && d.state === 'done'
      && ['skip', 'never'].includes(d.verdict));
    if (!active && !pending.length && !newReply) {
      if (confirmed) { counts.merged++; continue; }
      // healed：调度体检自己登记、恢复后自己结的（sched_health.mjs），没有代码要合入；再犯会重开。
      if ((row.status === 'closed' && row.status_author === 'user') || (row.healed && row.insider)
        || (declined && ['wont_fix', 'closed'].includes(row.status))) {
        counts.dismissed++;
        continue;
      }
    }
    if (active) {
      counts.active++;
      if (row.summarized) counts.summarizedActive++;
    } else {
      counts.review++;
    }
    if (!row.summarized) counts.unsummarized++;
    const actions = new Set();
    if (!active) actions.add('复核结案');
    if (row.fix_sha && !confirmed) actions.add('核实合入');
    if (newReply) actions.add('查看用户补充');
    for (const card of pending) actions.add('拍板/' + card.stage);
    if (active && !pending.length) {
      if (row.category === 'suggestion' && !cards.length) actions.add('缺拍板');
      else if (row.repo_bug) actions.add('跟进仓库 BUG');
      else if (confirmed) actions.add('复核重开');
      else actions.add('核实并跟进至合入');
      // 无法从自然语言可靠判断是否缺资料，给所有未追问的项明确分流。
      if (!row.reply_at && !row.repo_bug && !cards.length) {
        actions.add(row.insider ? '缺信息则拍板追问' : '缺信息则追问反馈人');
      } else if (row.reply_at > row.user_at) actions.add('复核开发者回复');
    }
    for (const action of actions) counts.actions[action] = (counts.actions[action] ?? 0) + 1;
    rows.push({ id: row.id, title: row.title, status: row.status, category: row.category,
      created_at: row.created_at, summarized: !!row.summarized, fix_sha: row.fix_sha,
      repo_bug: !!row.repo_bug, confirmed, cards, actions: [...actions] });
  }
  if (counts.active + counts.review + counts.merged + counts.dismissed !== n) {
    throw new Error('反馈巡检不完整，扫描期间数据有变化或查询被截断，请重跑');
  }
  return { counts, gitAvailable: merged !== null, rows };
}
