// app 与 Worker 共享的反馈线协议常量：唯一来源 contract/feedback_wire.js。
// 这里核对三件事：① app 侧入库的生成文件与唯一来源一致（改了契约不重新生成就红）；
// ② Worker 内部各处按它取值（扩展名 → 魔数分组表的键集合 = 共享白名单）；
// ③ 仓库书籍导入真相源中所有非危险书籍格式都已纳入共享白名单（新加可导入书格式没进白名单就红）。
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

const REPO_ROOT = new URL('../../../', import.meta.url);

/**
 * 反馈附件刻意不收的书籍导入格式（安全面登记表）：浏览器或系统打开即可能执行脚本的标记类
 * （见 src/feedback_files.js 文件头说明）。其它可导入书籍格式必须全部进白名单。
 */
const EXCLUDED_IMPORTABLE_BOOK_EXTS = Object.freeze({
  html: '浏览器或系统打开可能执行脚本（安全面不收 HTML）',
  htm: '浏览器或系统打开可能执行脚本（安全面不收 HTML）',
  xhtml: '浏览器或系统打开可能执行脚本（安全面不收 XHTML）',
  xml: '浏览器或系统打开可能执行脚本（安全面不收 XML）',
});

/** 仓库内可导入书籍格式的 Dart 真相源清单：[相对路径, 集合常量名]。 */
const IMPORTABLE_BOOK_FORMAT_SOURCES = Object.freeze([
  ['packages/fushi_engine/lib/epub/epub_container.dart', 'kKindleBookExtensions'],
  ['packages/fushi_engine/lib/epub/epub_container.dart', 'kEpubContainerExtensions'],
  ['packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart', 'kScanBookExtensions'],
  ['packages/fushi_engine/lib/media/audiobook/text_to_epub.dart', 'supportedExtensions'],
  ['packages/fushi_engine/lib/media/book_archive/book_archive_import.dart', 'kBookArchiveMemberExtensions'],
  ['fushi/lib/src/media/drag_drop/drop_classification.dart', 'kDragBookExtensions'],
]);

/** 从 Dart 集合常量声明里提取所有字符串字面量扩展名（去掉前导点、小写）。 */
function parseDartExtensionSet(relPath, constName) {
  const src = readFileSync(new URL(relPath, REPO_ROOT), 'utf8');
  const declRe = new RegExp(`\\b${constName}\\s*=\\s*(?:const\\s+)?(?:<\\s*String\\s*>\\s*)?\\{`);
  const match = declRe.exec(src);
  if (!match) throw new Error(`找不到 ${relPath} 中的 ${constName} 集合声明`);
  let i = match.index + match[0].length;
  let depth = 1;
  const exts = [];
  while (i < src.length && depth > 0) {
    const ch = src[i];
    if (ch === '/' && src[i + 1] === '/') {
      const nl = src.indexOf('\n', i + 2);
      i = nl === -1 ? src.length : nl + 1;
    } else if (ch === '/' && src[i + 1] === '*') {
      const end = src.indexOf('*/', i + 2);
      i = end === -1 ? src.length : end + 2;
    } else if (ch === '\'' || ch === '"') {
      let j = i + 1;
      while (j < src.length && src[j] !== ch) {
        j += src[j] === '\\' ? 2 : 1;
      }
      const lit = src.slice(i + 1, j).replace(/^\./, '').toLowerCase();
      if (lit) exts.push(lit);
      i = j + 1;
    } else {
      if (ch === '{') depth++;
      else if (ch === '}') depth--;
      i++;
    }
  }
  if (depth !== 0) throw new Error(`${relPath} 中的 ${constName} 集合花括号未闭合`);
  return exts;
}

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

  it('可导入书籍格式均已纳入反馈白名单（安全面刻意排除的除外）', () => {
    const importable = new Set();
    for (const [relPath, constName] of IMPORTABLE_BOOK_FORMAT_SOURCES) {
      const exts = parseDartExtensionSet(relPath, constName);
      expect(exts.length, `${relPath}::${constName} 未提取到任何扩展名`).toBeGreaterThan(0);
      for (const ext of exts) importable.add(ext);
    }
    const allowed = new Set(FEEDBACK_WIRE.fileExtensions);
    const missing = [...importable]
      .filter((ext) => !Object.prototype.hasOwnProperty.call(EXCLUDED_IMPORTABLE_BOOK_EXTS, ext) && !allowed.has(ext))
      .sort();
    expect(
      missing,
      `存在可导入书籍格式未纳入 feedback_wire.js 白名单：${missing.join(', ')}；`
      + '请同步更新 contract/feedback_wire.js、src/feedback_files.js 并运行 scripts/gen_dart_wire.mjs',
    ).toEqual([]);
    // 反向守卫：安全排除表里的格式绝不能进白名单，且每项都必须仍来自导入真相源（不留过期条目）。
    for (const ext of Object.keys(EXCLUDED_IMPORTABLE_BOOK_EXTS)) {
      expect(allowed.has(ext), `安全排除格式 .${ext} 不应进入反馈白名单`).toBe(false);
      expect(importable.has(ext), `排除表中的 .${ext} 已不在书籍导入真相源中，请清理`).toBe(true);
    }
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
