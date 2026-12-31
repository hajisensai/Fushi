// 已有卡片的查看 / 覆写 / 撤销（反馈 NRFGJuBBVY）：网页弹窗（bridge-shim.js）与侧边栏
// （side-panel.js）共用的那几根桥。两边只差「怎么把消息送到 background」，由调用方以 send 传入
// （send(msg) → Promise<resp|null>，不抛）。
//
// app 端点见 packages/fushi_engine/lib/sync/remote_existing_card.dart。旧版 app、fushi_server 或
// 做不到的制卡后端（如 AnkiMobile）对它们回 404：find 回 null，popup.js 的面板就只剩「新增为
// 重复卡 / 取消」，✓ 上的提示也相应改口（duplicateReply 的 manageable）。
(function (g) {
  'use strict';

  function noteOf(raw) {
    return raw && Number.isInteger(raw.noteId) && raw.noteId > 0
      ? { noteId: raw.noteId, noteCollection: typeof raw.noteCollection === 'string' ? raw.noteCollection : null }
      : null;
  }

  function buttonOf(args) {
    var o = args && args.overrides;
    return o && o.miningButtonId ? { miningButtonId: o.miningButtonId } : {};
  }

  /** duplicateCheck 的回包：没有卡 / 问不到 → false；有卡 → 带上能不能覆写、查看。 */
  function duplicateReply(resp) {
    var data = resp && resp.ok ? resp.data : null;
    return data && data.duplicate === true
      ? { duplicate: true, manageable: data.manageable === true } : false;
  }

  /**
   * findMinedMatches：回命中的卡、{mineNew:true}（单击且 app 开着「允许重复」），或 null（列不出）。
   * 任何失败都回 null——照旧问用户，不误制。
   */
  async function find(send, args) {
    var a = args || {};
    var query = Object.assign({ expression: a.expression || '', reading: a.reading || '' }, buttonOf(a));
    var resp = await send(Object.assign(
      { type: 'cardMatches', openChooser: a.openChooser === true }, query));
    if (resp && resp.ok && resp.data) {
      if (resp.data.mineNew === true) return { mineNew: true };
      return Array.isArray(resp.data.matches) ? resp.data.matches : null;
    }
    // 没有这组端点的 app：单击的「允许重复」判据只能从查重回包里取（反馈 E0sdqm4h-F）。
    if (resp && resp.status === 404 && a.openChooser !== true) {
      var dup = await send(Object.assign({ type: 'duplicate' }, query));
      if (dup && dup.ok && dup.data && dup.data.allowDuplicates === true) return { mineNew: true };
    }
    return null;
  }

  async function open(send, args) {
    var note = noteOf(args);
    if (!note) return false;
    var resp = await send({ type: 'cardOpen', note: note });
    return !!(resp && resp.ok && resp.data && resp.data.opened === true);
  }

  /** 回 {ok, message, canUndo}；连不上时 message 为空，popup.js 用通用的失败文案。 */
  async function undo(send, args) {
    var note = noteOf(args);
    var resp = note ? await send({ type: 'cardOverwriteUndo', note: note }) : null;
    return resp && resp.ok && resp.data ? resp.data : { ok: false, message: '', canUndo: true };
  }

  var api = { noteOf: noteOf, duplicateReply: duplicateReply, find: find, open: open, undo: undo };
  g.fushiMinedCards = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);
