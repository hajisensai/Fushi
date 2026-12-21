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
  const git = spawnSync(systemGit(), ['--no-lazy-fetch', 'rev-list', 'refs/remotes/origin/develop'], {
    windowsHide: true, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
  });
  return git.status === 0 ? new Set(git.stdout.trim().split(/\r?\n/)) : null;
}

// 以 rowid 固定扫描上界，按主键分批读。不依赖拍板台 list 的条数上限。
// 关联子事项时一条反馈可以有多条卡片，不能用普通 JOIN 重复计数。
export const QUEUE_SIZE_SQL = 'SELECT count(*) AS n, coalesce(max(rowid), 0) AS last FROM feedback';

export function queueSql(after, last) {
  if (![after, last].every(Number.isSafeInteger)) throw new Error('反馈游标不合法');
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
    (SELECT json_group_array(json_object('id', d.id, 'state', d.state, 'verdict', d.verdict,
      'verdict_at', d.verdict_at, 'blocked_on', d.blocked_on,
      'claude_at', (SELECT max(created_at) FROM decision_notes WHERE decision_id=d.id AND author='claude')))
      FROM decisions d WHERE d.id=f.id OR d.source=f.id
        OR (instr(d.source, ' · ') > 0
          AND instr(' · ' || d.source || ' · ', ' · ' || f.id || ' · ') > 0)) AS cards
    FROM feedback f WHERE f.rowid > ${after} AND f.rowid <= ${last}
    ORDER BY f.rowid LIMIT 2000`;
}

export function scanQueue(query, merged) {
  const [{ n, last }] = query(QUEUE_SIZE_SQL);
  const rows = [];
  const counts = { total: n, active: 0, review: 0, merged: 0, dismissed: 0,
    unsummarized: 0, summarizedActive: 0, actions: {} };
  let after = 0;
  while (after < last) {
    const batch = query(queueSql(after, last));
    if (!batch.length) break;
    for (const row of batch) {
      if (!(row.cursor > after && row.cursor <= last)) throw new Error('反馈巡检游标异常');
      after = row.cursor;
      const cards = JSON.parse(row.cards).map((d) => ({
        id: d.id, stage: decisionStage(d), verdict: d.verdict, state: d.state,
      }));
      const active = row.status === 'open' || row.status === 'in_progress';
      const newReply = row.user_at > Math.max(row.fix_at, row.reply_at);
      const pending = cards.filter((d) => d.stage !== 'closed');
      const confirmed = merged?.has(row.fix_sha) ?? false;
      const declined = cards.some((d) => d.id === row.id && d.state === 'done'
        && ['skip', 'never'].includes(d.verdict));
      if (!active && !pending.length && !newReply) {
        if (confirmed) { counts.merged++; continue; }
        if ((row.status === 'closed' && row.status_author === 'user')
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
  }
  if (counts.active + counts.review + counts.merged + counts.dismissed !== n || after !== last) {
    throw new Error('反馈巡检不完整，扫描期间数据有变化或查询被截断，请重跑');
  }
  return { counts, gitAvailable: merged !== null, rows };
}
