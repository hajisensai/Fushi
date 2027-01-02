// leaderboard-worker.yml 只在列出的路径变动时跑。测试读到服务目录以外的文件，就必须把那个文件也列进去，
// 否则改了那边这里不跑，红在下一次无关的 Worker 改动或手动部署上。
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { importsOf, stripComments } from './repo_sources.js';

const SERVICE = fileURLToPath(new URL('../', import.meta.url));
const REPO = fileURLToPath(new URL('../../../', import.meta.url));
const WORKFLOW = readFileSync(join(REPO, '.github/workflows/leaderboard-worker.yml'), 'utf8');

/** 某个事件（pull_request / push）的 paths 列表。 */
function pathsOf(event) {
  const block = new RegExp(`^  ${event}:\\n((?:    .*\\n|\\s*\\n)*)`, 'm').exec(WORKFLOW.replace(/\r/g, ''))[1];
  return [...block.slice(block.indexOf('paths:')).matchAll(/^      - '([^']+)'$/gm)].map((m) => m[1]);
}

/** GitHub 的 paths 写法：`*` 不跨目录，`**` 跨。 */
function globOf(pattern) {
  const body = pattern.split('**').map((part) => part.split('*').map((s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[^/]*')).join('.*');
  return new RegExp(`^${body}$`);
}

/** 服务目录的代码读到的目录外路径（仓库相对；经 import 的再往下找）。 */
function outsidePaths() {
  const out = new Set();
  const follow = (file) => {
    const path = relative(REPO, file).replaceAll('\\', '/');
    if (path.startsWith('services/leaderboard/') || out.has(path)) return;
    out.add(path);
    importsOf(file).forEach(follow);
  };
  for (const dir of ['src', 'scripts', 'contract', 'test']) {
    for (const name of readdirSync(join(SERVICE, dir)).filter((f) => /\.m?js$/.test(f))) {
      const file = join(SERVICE, dir, name);
      importsOf(file).forEach(follow);
      for (const [, path] of stripComments(readFileSync(file, 'utf8')).matchAll(/['"`]((?:\.\.\/){3}[^'"`]+)['"`]/g)) {
        if (/\.m?js$/.test(path)) follow(join(dirname(file), path));
        else out.add(path.replace(/^(\.\.\/)+/, ''));
      }
    }
  }
  return [...out].sort();
}

describe('leaderboard-worker.yml 的触发路径', () => {
  it('测试用到的目录外文件都在 pull_request 与 push 的 paths 里', () => {
    const used = outsidePaths();
    expect(used).toEqual(expect.arrayContaining(['tool/env_proxy.mjs', 'tool/bug_status_samples.json', 'packages/fushi_engine/lib/feedback/feedback_wire.g.dart']));
    for (const event of ['pull_request', 'push']) {
      const listed = pathsOf(event).map(globOf);
      const covered = (path) => listed.some((glob) => glob.test(path));
      expect(used.filter((path) => !covered(path)), event).toEqual([]);
    }
  });
});
