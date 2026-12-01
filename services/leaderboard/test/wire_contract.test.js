// app 与 Worker 共享的反馈线协议常量：唯一来源 contract/feedback_wire.js。
// 这里核对两件事：① app 侧入库的生成文件与唯一来源一致（改了契约不重新生成就红）；
// ② Worker 内部各处按它取值（扩展名 → 魔数分组表的键集合 = 共享白名单）。
import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { FEEDBACK_WIRE, FEEDBACK_WIRE_DOCS } from '../contract/feedback_wire.js';
import { DART_WIRE_PATH, renderFeedbackWireDart } from '../scripts/gen_dart_wire.mjs';
import { FEEDBACK_LIMITS } from '../src/feedback.js';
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

  it('样本文件槽位按共享个数派生', () => {
    for (let i = 0; i < FEEDBACK_WIRE.files; i++) expect(FILE_SLOT_RE.test(`f${i}`)).toBe(true);
    expect(FILE_SLOT_RE.test(`f${FEEDBACK_WIRE.files}`)).toBe(false);
  });
});
