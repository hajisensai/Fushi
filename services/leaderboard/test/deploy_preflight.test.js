import { readFileSync, readdirSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { deployedCommit, missingMigrations, regressions, wranglerJson } from '../scripts/deploy_preflight.mjs';

const FILES = readdirSync(new URL('../migrations/', import.meta.url)).filter((n) => n.endsWith('.sql'));
const WORKFLOW = readFileSync(
  new URL('../../../.github/workflows/leaderboard-worker-deploy.yml', import.meta.url), 'utf8');

// 2026-12-24 从线上 d1_migrations 读出的 0033 起的记录。D1 按文件名记账，已上线的文件名永远不能改。
const APPLIED = [
  '0033_srs_donation_format.sql', '0034_srs_donation_extras.sql', '0033_decision_blocks.sql',
  '0035_install_days_version_index.sql', '0035_srs_donation_content.sql',
  '0036_srs_donation_side_objects.sql', '0037_install_days_verified_day.sql',
];
const LIVE = 'deploy 47adb9deba26 (run 51133943790)';
const OK = { applied: APPLIED, files: FILES, message: LIVE, compareStatus: 'ahead' };

describe('部署前置门（BUG-6430）', () => {
  it('仓库里保留着线上已应用的迁移文件名', () => {
    expect(missingMigrations(APPLIED, FILES)).toEqual([]);
  });

  it('包含线上提交与全部迁移 → 放行；重发同一提交也放行', () => {
    expect(regressions(OK)).toEqual([]);
    expect(regressions({ ...OK, compareStatus: 'identical' })).toEqual([]);
  });

  it('旧部署分支（只到 0034）→ 拒绝，并点名缺的迁移', () => {
    const files = FILES.filter((n) => n < '0035' && n !== '0033_decision_blocks.sql');
    const [problem] = regressions({ ...OK, files });
    expect(problem).toContain('0033_decision_blocks.sql');
    expect(problem).toContain('0037_install_days_verified_day.sql');
  });

  it('已上线的迁移被改号 → 拒绝', () => {
    const files = FILES.map((n) => n.replace('0035_srs_donation_content', '0036_srs_donation_content'));
    expect(regressions({ ...OK, files })).toHaveLength(1);
  });

  it('不含线上提交，或查不到两者关系 → 拒绝', () => {
    for (const compareStatus of ['behind', 'diverged', null]) {
      expect(regressions({ ...OK, compareStatus })).toHaveLength(1);
    }
  });

  it('读不到线上状态 → 拒绝，不当成没问题', () => {
    expect(regressions({ ...OK, applied: [] })).toHaveLength(1);
    expect(regressions({ ...OK, message: undefined })).toHaveLength(1);
    expect(regressions({ ...OK, message: 'PR 5279 install index repair on aea6e72df0' })).toHaveLength(1);
  });

  it('从部署消息取提交', () => {
    expect(deployedCommit(LIVE)).toBe('47adb9deba26');
    expect(deployedCommit('deploy: merge')).toBeNull();
  });

  it('workflow 在迁移之前跑前置门，部署消息写实际检出的提交', () => {
    const gate = WORKFLOW.indexOf('node services/leaderboard/scripts/deploy_preflight.mjs');
    expect(gate).toBeGreaterThan(0);
    expect(gate).toBeLessThan(WORKFLOW.indexOf('$WRANGLER d1 migrations apply'));
    // GITHUB_SHA 是触发分支的尖端，不是 inputs.ref 检出的提交。
    expect(WORKFLOW).not.toMatch(/--message "[^"]*GITHUB_SHA/);
  });

  it('wranglerJson 仅放行前置门只读子命令并拒绝未白名单选项', () => {
    let spawned = false;
    const guardSpawn = () => {
      spawned = true;
      return { status: 0, stdout: '{}', stderr: '' };
    };
    expect(() => wranglerJson(['r2', 'object', 'delete', 'b/k'], { spawn: guardSpawn }))
      .toThrow(/不允许的 wrangler 子命令/);
    expect(() => wranglerJson(['deployments', 'status', '--json', '--evil-flag'], { spawn: guardSpawn }))
      .toThrow(/不允许的 wrangler 选项/);
    expect(spawned).toBe(false);
  });
});
