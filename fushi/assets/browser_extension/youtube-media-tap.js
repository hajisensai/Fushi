// YouTube 页面媒体分片留存（MAIN world，document_start）。
//
// 制卡要的那几秒音画，原先只能由服务端匿名向 YouTube 重新取流；YouTube 对某些出口 / 视频回
// 「Sign in to confirm you're not a bot」，换 client、换访客身份都过不去，卡就做不出来。而页面自己
// 能播放，说明这些字节已经在页面里：播放器喂给 SourceBuffer 的就是完整的 fMP4 / WebM 分片，时间戳
// 与 video.currentTime 同轴。这里旁路留一份播放点附近的分片，content.js 入队时按时间窗取走。
//
// 只读页面已经拿到的媒体字节：不发请求、不碰 cookie、不改播放（hook 纯透传，异常不外泄）。
(function (root, factory) {
  const api = factory();
  try { if (typeof module !== 'undefined' && module.exports) module.exports = api; } catch (_) { /* 页面自带 module */ }
  if (root && (root.MediaSource || root.ManagedMediaSource) && !root.__fushiYoutubeMediaTap) {
    root.__fushiYoutubeMediaTap = true;
    api.install(root);
  }
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  // 留存总量上限。超了先丢离播放点最远的分片，所以当前这几句总在。
  const MAX_BYTES = 96 * 1024 * 1024;
  // 单张卡带走的上限：base64 后要装进 /api/mine 的 64 MB 请求体。
  const MAX_CLIP_BYTES = 40 * 1024 * 1024;
  const GAP_SEC = 0.15;
  const MAX_SOURCES = 3;

  const u32 = (b, p) => ((b[p] << 24) >>> 0) + (b[p + 1] << 16) + (b[p + 2] << 8) + b[p + 3];
  const u64 = (b, p) => u32(b, p) * 4294967296 + u32(b, p + 4);
  function concat(parts) {
    let n = 0;
    for (const p of parts) n += p.length;
    const out = new Uint8Array(n);
    let o = 0;
    for (const p of parts) { out.set(p, o); o += p.length; }
    return out;
  }

  // ── fMP4 ──
  function boxes(b, from, to) {
    const out = [];
    let p = from;
    while (p + 8 <= to) {
      let size = u32(b, p);
      let head = 8;
      if (size === 1) { size = u64(b, p + 8); head = 16; }
      if (size < head || p + size > to) break;
      out.push({ type: String.fromCharCode(b[p + 4], b[p + 5], b[p + 6], b[p + 7]), start: p + head, end: p + size });
      p += size;
    }
    return out;
  }
  function findBox(b, from, to, path) {
    let r = { start: from, end: to };
    for (const type of path) {
      r = boxes(b, r.start, r.end).find((x) => x.type === type);
      if (!r) return null;
    }
    return r;
  }
  function mp4InitInfo(b) {
    const mdhd = findBox(b, 0, b.length, ['moov', 'trak', 'mdia', 'mdhd']);
    if (!mdhd) return null;
    const trex = findBox(b, 0, b.length, ['moov', 'mvex', 'trex']);
    return {
      timescale: u32(b, mdhd.start + (b[mdhd.start] === 1 ? 20 : 12)),
      duration: trex ? u32(b, trex.start + 12) : 0,
    };
  }
  function mp4SegmentTime(b, info) {
    const traf = findBox(b, 0, b.length, ['moof', 'traf']);
    if (!traf) return null;
    let start = null;
    let each = info.duration;
    let total = 0;
    for (const x of boxes(b, traf.start, traf.end)) {
      const flags = u32(b, x.start) & 0xffffff;
      if (x.type === 'tfhd') {
        let p = x.start + 8;
        if (flags & 0x1) p += 8;
        if (flags & 0x2) p += 4;
        if (flags & 0x8) each = u32(b, p);
      } else if (x.type === 'tfdt') {
        start = b[x.start] === 1 ? u64(b, x.start + 4) : u32(b, x.start + 4);
      } else if (x.type === 'trun') {
        const count = u32(b, x.start + 4);
        if (!(flags & 0x100)) { total += count * each; continue; }
        const stride = 4 * [0x100, 0x200, 0x400, 0x800].filter((f) => flags & f).length;
        let p = x.start + 8 + (flags & 0x1 ? 4 : 0) + (flags & 0x4 ? 4 : 0);
        for (let i = 0; i < count && p + 4 <= x.end; i++, p += stride) total += u32(b, p);
      }
    }
    if (start === null || !info.timescale) return null;
    return { start: start / info.timescale, end: (start + total) / info.timescale };
  }

  // ── WebM ──
  // EBML 变长整数。id=true 时保留长度标记位（元素 ID 的写法）。
  function vint(b, p, id) {
    if (p >= b.length) return null;
    let len = 1;
    let mask = 0x80;
    while (len <= 8 && !(b[p] & mask)) { mask >>= 1; len++; }
    if (len > 8) throw new Error('bad vint');
    if (p + len > b.length) return null;
    let v = id ? b[p] : b[p] & (mask - 1);
    let ones = !id && v === mask - 1;
    for (let i = 1; i < len; i++) { v = v * 256 + b[p + i]; if (b[p + i] !== 0xff) ones = false; }
    return { value: v, len, unknown: ones };
  }
  const EBML = 0x1a45dfa3, SEGMENT = 0x18538067, INFO = 0x1549a966, TRACKS = 0x1654ae6b, CLUSTER = 0x1f43b675;
  function elements(b, from, to) {
    const out = [];
    let p = from;
    while (p < to) {
      const id = vint(b, p, true);
      const size = id && vint(b, p + id.len, false);
      if (!size) break;
      const start = p + id.len + size.len;
      if (start + size.value > to) break;
      out.push({ id: id.value, start, end: start + size.value });
      p = start + size.value;
    }
    return out;
  }
  const uint = (b, x) => { let v = 0; for (let i = x.start; i < x.end; i++) v = v * 256 + b[i]; return v; };
  function webmSegmentTime(b, scale) {
    const cluster = elements(b, 0, b.length)[0];
    if (!cluster) return null;
    let base = null;
    let first = null;
    let last = null;
    let prev = null;
    const block = (x) => {
      const track = vint(b, x.start, false);
      const p = x.start + track.len;
      const t = base + (((b[p] << 8) | b[p + 1]) << 16 >> 16);
      if (first === null) first = t;
      if (last !== null && t > last) prev = last;
      if (last === null || t > last) last = t;
    };
    for (const x of elements(b, cluster.start, cluster.end)) {
      if (x.id === 0xe7) base = uint(b, x);
      else if (base !== null && x.id === 0xa3) block(x);
      else if (base !== null && x.id === 0xa0) {
        const inner = elements(b, x.start, x.end).find((y) => y.id === 0xa1);
        if (inner) block(inner);
      }
    }
    if (first === null) return null;
    // 末块没有时长字段：按它与前一块的间隔算。
    const sec = scale / 1e9;
    return { start: first * sec, end: (last + (prev === null ? 0 : last - prev)) * sec };
  }

  /**
   * 一条 SourceBuffer 的字节流切成完整分片。喂进来的块大小任意（YouTube 每次 16 KB 左右）。
   * [onSegment] 收到 {init, start, end, bytes}，时间是容器里的原始秒数。
   */
  class StreamCutter {
    constructor(mime, onSegment) {
      this.webm = /webm/i.test(mime);
      this.onSegment = onSegment;
      this.init = null;
      this.info = null;
      this.initParts = [];
      this.reset();
    }

    // 解析器复位（abort / 换格式）：丢掉没收全的分片，初始化段仍有效。
    reset() {
      this.parts = [];
      this.size = 0;
      this.need = 0;
      this.moof = null;
      this.dead = false;
    }

    push(bytes) {
      if (this.dead || !bytes.length) return;
      this.parts.push(bytes);
      this.size += bytes.length;
      if (this.size < this.need) return;
      let b = this.parts.length === 1 ? this.parts[0] : concat(this.parts);
      try {
        for (;;) {
          const used = this.webm ? this.takeWebm(b) : this.takeMp4(b);
          if (!used) break;
          b = b.subarray(used);
        }
      } catch (_) {
        // 认不出的流：停到下次复位，不拿错位的字节当分片。
        this.reset();
        this.dead = true;
        return;
      }
      this.parts = b.length ? [b] : [];
      this.size = b.length;
    }

    takeMp4(b) {
      this.need = 8;
      if (b.length < 8) return 0;
      let size = u32(b, 0);
      if (size === 1) {
        this.need = 16;
        if (b.length < 16) return 0;
        size = u64(b, 8);
      }
      if (size < 8) throw new Error('bad box');
      this.need = size;
      if (b.length < size) return 0;
      const type = String.fromCharCode(b[4], b[5], b[6], b[7]);
      if (type === 'ftyp') this.initParts = [b.slice(0, size)];
      else if (type === 'moov') {
        this.init = concat(this.initParts.concat([b.slice(0, size)]));
        this.initParts = [];
        this.info = mp4InitInfo(this.init);
      } else if (type === 'moof') this.moof = b.slice(0, size);
      else if (type === 'mdat' && this.moof) {
        if (this.info) this.emit([this.moof, b.subarray(0, size)], mp4SegmentTime(this.moof, this.info));
        this.moof = null;
      }
      return size;
    }

    takeWebm(b) {
      this.need = 12;
      const id = vint(b, 0, true);
      const size = id && vint(b, id.len, false);
      if (!size) return 0;
      const head = id.len + size.len;
      if (id.value === SEGMENT) {
        // 只取头、往里走；长度改写成「未知」，拼出来的文件才不会与原长度矛盾。
        this.initParts.push(new Uint8Array([0x18, 0x53, 0x80, 0x67, 0x01, 255, 255, 255, 255, 255, 255, 255]));
        return head;
      }
      if (size.unknown) throw new Error('unknown-size element');
      const total = head + size.value;
      this.need = total;
      if (b.length < total) return 0;
      if (id.value === EBML) this.initParts = [b.slice(0, total)];
      else if (id.value === INFO) {
        const scale = elements(b, head, total).find((x) => x.id === 0x2ad7b1);
        this.scale = scale ? uint(b, scale) : 1e6;
        this.initParts.push(b.slice(0, total));
      } else if (id.value === TRACKS) {
        this.initParts.push(b.slice(0, total));
        this.init = concat(this.initParts);
        this.initParts = [];
      } else if (id.value === CLUSTER && this.init) {
        const bytes = b.subarray(0, total);
        this.emit([bytes], webmSegmentTime(bytes, this.scale || 1e6));
      }
      return total;
    }

    emit(parts, time) {
      if (time) this.onSegment({ init: this.init, start: time.start, end: time.end, bytes: concat(parts) });
    }
  }

  /**
   * 从同一条轨的分片里取连续覆盖 [start, end]（秒）的一段；同一初始化段（同一画质）才能拼。
   * 有缺口返回 null。
   * @returns {{init: Uint8Array, start: number, segments: object[]}|null}
   */
  function coverWindow(segments, start, end) {
    const inits = [];
    for (let i = segments.length - 1; i >= 0; i--) if (!inits.includes(segments[i].init)) inits.push(segments[i].init);
    for (const init of inits) {
      const run = segments.filter((s) => s.init === init && s.end > start && s.start < end).sort((a, b) => a.start - b.start);
      if (!run.length || run[0].start > start + GAP_SEC) continue;
      let to = run[0].end;
      let ok = true;
      for (const s of run) {
        if (s.start > to + GAP_SEC) { ok = false; break; }
        to = Math.max(to, s.end);
      }
      if (ok && to >= end - GAP_SEC) return { init, start: run[0].start, segments: run };
    }
    return null;
  }

  /** 一个 MediaSource 的音 / 画分片。 */
  class SourceStore {
    constructor() { this.tracks = { audio: [], video: [] }; this.bytes = 0; }

    add(kind, seg) {
      const list = this.tracks[kind];
      // 回看时播放器会重喂同一段：替换，不重复占用。
      const at = list.findIndex((s) => s.init === seg.init && Math.abs(s.start - seg.start) < 0.001);
      if (at >= 0) this.bytes -= list.splice(at, 1)[0].bytes.length;
      list.push(seg);
      this.bytes += seg.bytes.length;
    }

    evict(now, max) {
      const distance = (s) => (now < s.start ? s.start - now : now > s.end ? now - s.end : 0);
      while (this.bytes > max) {
        let far = null;
        for (const list of [this.tracks.audio, this.tracks.video]) {
          for (const s of list) if (!far || distance(s) > distance(far.s)) far = { list, s };
        }
        if (!far) return;
        far.list.splice(far.list.indexOf(far.s), 1);
        this.bytes -= far.s.bytes.length;
      }
    }

    /**
     * 取 [startMs, endMs] 的音轨与画面轨。任一条没有完整覆盖就返回 null（不出缺音 / 缺画的半份）。
     * mediaStartMs 是两条轨里最早的时间戳，服务端按它把两条轨对齐。
     */
    clip(startMs, endMs, durationSec) {
      const end = Number.isFinite(durationSec) ? Math.min(endMs / 1000, durationSec) : endMs / 1000;
      const start = Math.max(0, startMs / 1000);
      if (!(end > start)) return null;
      const audio = coverWindow(this.tracks.audio, start, end);
      const video = coverWindow(this.tracks.video, start, end);
      if (!audio || !video) return null;
      const join = (t) => concat([t.init].concat(t.segments.map((s) => s.bytes)));
      const out = { audio: join(audio), video: join(video), mediaStartMs: Math.round(Math.min(audio.start, video.start) * 1000) };
      return out.audio.length + out.video.length > MAX_CLIP_BYTES ? null : out;
    }
  }

  function install(win) {
    const stores = new Map(); // MediaSource → SourceStore，按创建先后
    const urls = new Map(); // blob: URL → MediaSource
    const cutters = new WeakMap(); // SourceBuffer → {cutter, kind, store}
    const video = () => win.document.querySelector('#movie_player video, #shorts-player video, video');
    const attached = () => {
      const v = video();
      if (!v) return null;
      return stores.get(v.srcObject) || stores.get(urls.get(v.currentSrc || v.src)) || null;
    };
    const quiet = (fn) => { try { fn(); } catch (_) { /* 旁路失败不影响播放 */ } };
    // 方法包在真正定义它的那层原型上，每层只包一次。WebKit 的 ManagedMediaSource /
    // ManagedSourceBuffer 继承 MediaSource / SourceBuffer：各包各的会包两层，同一块数据喂两遍、
    // 切片错位；iPhone 上父类又不暴露给页面，只能从子类的原型链找到它。
    const wrapped = new Map(); // 原型 → 已包的方法名
    const ownerOf = (start, name) => {
      let proto = start;
      while (proto && !Object.hasOwn(proto, name)) proto = Object.getPrototypeOf(proto);
      if (!proto || typeof proto[name] !== 'function') return null;
      const names = wrapped.get(proto) || new Set();
      if (names.has(name)) return null;
      wrapped.set(proto, names.add(name));
      return proto;
    };
    const wrap = (start, name, before, after) => {
      const proto = ownerOf(start, name);
      if (!proto) return;
      const orig = proto[name];
      proto[name] = function (...args) {
        if (before) quiet(() => before(this, args));
        const r = orig.apply(this, args);
        if (after) quiet(() => after(this, args, r));
        return r;
      };
    };

    const track = (sb, mime, store) => {
      const kind = /^audio/i.test(mime) ? 'audio' : 'video';
      const entry = { store };
      entry.cutter = new StreamCutter(mime, (seg) => {
        // 时间戳平移过的流与服务端看到的容器时间不同轴，不留。
        if (sb.timestampOffset) return;
        store.add(kind, seg);
        const v = video();
        if (store.bytes > MAX_BYTES) store.evict(attached() === store && v ? v.currentTime : seg.start, MAX_BYTES);
      });
      cutters.set(sb, entry);
    };

    for (const MS of [win.MediaSource, win.ManagedMediaSource]) {
      if (!MS) continue;
      wrap(MS.prototype, 'addSourceBuffer', null, (ms, args, sb) => {
        if (!stores.has(ms)) {
          stores.set(ms, new SourceStore());
          while (stores.size > MAX_SOURCES) {
            const old = stores.keys().next().value;
            stores.delete(old);
            for (const [k, v] of urls) if (v === old) urls.delete(k);
          }
        }
        track(sb, String(args[0]), stores.get(ms));
      });
    }
    wrap(win.URL, 'createObjectURL', null, (_t, args, url) => {
      const MS = [win.MediaSource, win.ManagedMediaSource];
      if (!MS.some((C) => C && args[0] instanceof C)) return;
      urls.set(url, args[0]);
      while (urls.size > 16) urls.delete(urls.keys().next().value);
    });
    for (const SB of [win.SourceBuffer, win.ManagedSourceBuffer]) {
      if (!SB) continue;
      const appendOwner = ownerOf(SB.prototype, 'appendBuffer');
      // 取字节要在调用前：页面可能随后复用这块内存。append 抛错（缓冲满）时播放器会重喂，不算数。
      const orig = appendOwner && appendOwner.appendBuffer;
      if (appendOwner) appendOwner.appendBuffer = function (data) {
        const r = orig.apply(this, arguments);
        quiet(() => {
          const e = cutters.get(this);
          if (!e) return;
          const view = ArrayBuffer.isView(data)
            ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : new Uint8Array(data);
          e.cutter.push(view.slice());
        });
        return r;
      };
      wrap(SB.prototype, 'abort', null, (sb) => { const e = cutters.get(sb); if (e) e.cutter.reset(); });
      wrap(SB.prototype, 'changeType', null, (sb, args) => {
        const e = cutters.get(sb);
        if (e) track(sb, String(args[0]), e.store);
      });
    }

    const currentVideoId = () => {
      const p = win.document.querySelector('#movie_player, #shorts-player');
      if (p && p.classList && p.classList.contains('ad-showing')) return '';
      try { return (p && p.getVideoData && p.getVideoData().video_id) || ''; } catch (_) { return ''; }
    };
    win.addEventListener('message', (ev) => {
      if (ev.origin !== win.location.origin || ev.source !== win) return;
      const m = ev.data;
      if (!m || m.__fushiYoutubeMedia !== 'request') return;
      const reply = { __fushiYoutubeMedia: 'response', id: m.id, clips: [] };
      const transfer = [];
      quiet(() => {
        const store = m.videoId && currentVideoId() === m.videoId ? attached() : null;
        if (!store) return;
        for (const w of m.windows || []) {
          const c = store.clip(w.startMs, w.endMs, video().duration);
          if (!c) continue;
          reply.clips.push({ key: w.key, audio: c.audio.buffer, video: c.video.buffer, mediaStartMs: c.mediaStartMs });
          transfer.push(c.audio.buffer, c.video.buffer);
        }
      });
      // 自投一律用 targetOrigin '/'（BUG-769，同 netflix-bridge.js）。
      win.postMessage(reply, '/', transfer);
    });
  }

  return { StreamCutter, SourceStore, coverWindow, install };
});
