// app 与 Worker 共享的反馈线协议常量：唯一来源 contract/feedback_wire.js。
// 这里核对两件事：① app 侧入库的生成文件与唯一来源一致（改了契约不重新生成就红）；
// ② Worker 内部各处按它取值（扩展名 → 魔数分组表的键集合 = 共享白名单）。
// 「可导入的媒体格式都在白名单里」由 app 侧守卫按真实集合核对：
// fushi/test/media/import/book_format_whitelist_sync_guard_test.dart。
import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { FEEDBACK_ATTACHMENT_SLOTS, FEEDBACK_SLOTS, FEEDBACK_WIRE, FEEDBACK_WIRE_DOCS } from '../contract/feedback_wire.js';
import { DART_WIRE_PATH, renderFeedbackWireDart } from '../scripts/gen_dart_wire.mjs';
import { FEEDBACK_LIMITS, INLINE_SLOT_RE, SCREENSHOT_SLOT_RE } from '../src/feedback.js';
import { FEEDBACK_API_ATTACHMENT_RE } from '../src/feedback_api.js';
import { findRoute } from '../src/router.js';
import { ROUTES } from '../src/routes.js';
import { FILE_EXTENSIONS, FILE_SLOT_RE } from '../src/feedback_files.js';
import { IMAGE_MAX_PIXELS, IMAGE_MAX_SIDE } from '../src/feedback_guard.js';

describe('feedback wire contract', () => {
  it('app 侧生成文件与契约一致（不一致就跑 node services/leaderboard/scripts/gen_dart_wire.mjs）', () => {
    const committed = readFileSync(DART_WIRE_PATH, 'utf8').replace(/\r\n/g, '\n');
    expect(committed).toBe(renderFeedbackWireDart());
  });

  it('每个共享常量都有说明', () => {
    expect(Object.keys(FEEDBACK_WIRE_DOCS).sort()).toEqual(Object.keys(FEEDBACK_WIRE).sort());
  });

  it('FEEDBACK_LIMITS 展开了全部共享数值上限', () => {
    for (const [k, v] of Object.entries(FEEDBACK_WIRE)) {
      if (typeof v === 'number') expect(FEEDBACK_LIMITS[k]).toBe(v);
    }
    expect(IMAGE_MAX_SIDE).toBe(FEEDBACK_WIRE.screenshotMaxSide);
    expect(IMAGE_MAX_PIXELS).toBe(FEEDBACK_WIRE.screenshotMaxPixels);
  });

  it('扩展名 → 魔数分组表的键集合等于共享白名单', () => {
    const shared = [...FEEDBACK_WIRE.fileExtensions].sort();
    expect(new Set(shared).size).toBe(shared.length);
    expect(Object.keys(FILE_EXTENSIONS).sort()).toEqual(shared);
  });

  it('槽位名按共享个数派生，只含小写字母与数字（可直接拼进正则）', () => {
    expect(FEEDBACK_SLOTS.screenshots).toHaveLength(FEEDBACK_WIRE.screenshots);
    expect(FEEDBACK_SLOTS.files).toHaveLength(FEEDBACK_WIRE.files);
    expect(new Set(FEEDBACK_ATTACHMENT_SLOTS).size).toBe(FEEDBACK_ATTACHMENT_SLOTS.length);
    for (const slot of FEEDBACK_ATTACHMENT_SLOTS) expect([slot, /^[a-z0-9]+$/.test(slot)]).toEqual([slot, true]);
  });

  it('每个契约槽位都能命中全部附件读写路由与上传校验；超出个数的槽位一律不命中', () => {
    const id = 'AbCdEfGh12';
    /** 附件读写路由：[方法, 路径模板] → 命中的路由必须是这条（不是兜底 404）。 */
    const routes = [
      ['PUT', (s) => `/v1/feedback/${id}/attachments/${s}`],
      ['GET', (s) => `/v1/dev/feedback/${id}/attachments/${s}`],
      ['GET', (s) => `/dev/f/${id}/a/${s}`],
    ].map(([m, at]) => [m, at, findRoute(ROUTES, m, at(FEEDBACK_SLOTS.log)).route]);
    for (const [, , r] of routes) expect(r.doc).not.toMatch(/其余路径|兜底/);
    const streamed = (s) => s === FEEDBACK_SLOTS.video || FILE_SLOT_RE.test(s);
    for (const slot of FEEDBACK_ATTACHMENT_SLOTS) {
      for (const [m, at, r] of routes) expect([slot, at(slot), findRoute(ROUTES, m, at(slot)).route]).toEqual([slot, at(slot), r]);
      expect([slot, FEEDBACK_API_ATTACHMENT_RE.test(`${id}/a/${slot}`)]).toEqual([slot, true]);
      // 上传：整读（日志 / 截图）与流式（视频 / 样本文件）恰好收下其中一种。
      expect([slot, INLINE_SLOT_RE.test(slot) !== streamed(slot)]).toEqual([slot, true]);
    }
    for (const s of FEEDBACK_SLOTS.screenshots) expect(SCREENSHOT_SLOT_RE.test(s)).toBe(true);
    const outOfRange = [`s${FEEDBACK_WIRE.screenshots}`, `f${FEEDBACK_WIRE.files}`, 'v1', 'logs'];
    for (const slot of outOfRange) {
      expect([slot, INLINE_SLOT_RE.test(slot), streamed(slot), SCREENSHOT_SLOT_RE.test(slot)]).toEqual([slot, false, false, false]);
      expect([slot, FEEDBACK_API_ATTACHMENT_RE.test(`${id}/a/${slot}`)]).toEqual([slot, false]);
      const hit = findRoute(ROUTES, 'GET', `/dev/f/${id}/a/${slot}`);
      expect([slot, hit?.route === routes[2][2]]).toEqual([slot, false]);
    }
  });
});
