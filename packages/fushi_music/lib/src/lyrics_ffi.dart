import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fushi_ffi_view/fushi_ffi_view.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

import 'fushi_music_library.dart';
import 'lyric_timeline.dart';

typedef _VersionC = Uint32 Function();
typedef _VersionDart = int Function();
typedef _ParseC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Int64,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _ParseDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _EmbeddedC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Int64,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _EmbeddedDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _MergeC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _MergeDart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _Bin2C =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _Bin2Dart =
    int Function(
      Pointer<Uint8>,
      int,
      Pointer<Uint8>,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

typedef _Bin1C =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _Bin1Dart =
    int Function(Pointer<Uint8>, int, Pointer<Pointer<Uint8>>, Pointer<Size>);

/// ASS 原样渲染（设计 §6.3）要喂给 libass 的脚本：已统一成 UTF-8，带画布尺寸
/// （`PlayResX/Y`，缺省按 libass 的规则补齐）。
class AssRawScript {
  const AssRawScript({
    required this.text,
    required this.playResX,
    required this.playResY,
  });

  final String text;
  final int playResX;
  final int playResY;
}

/// 歌词解析失败（格式不对 / 不支持的加密变体）。业务层失败：界面提示「这份歌词读不了」。
final class LyricsParseException implements Exception {
  const LyricsParseException(this.message);

  final String message;

  @override
  String toString() => 'LyricsParseException: $message';
}

/// 一条文件内嵌歌词。
class EmbeddedLyrics {
  const EmbeddedLyrics({
    required this.key,
    required this.format,
    required this.raw,
    required this.timeline,
  });

  /// 来源键：`lyrics`（USLT / Vorbis LYRICS / ©lyr）/ `unsyncedlyrics` / `sylt`。
  final String key;

  /// 解析出的格式（内嵌文本常常是一整份 LRC）。
  final String format;

  /// 可回存 `music_lyrics.raw` 的原文（SYLT 导出成增强 LRC）。
  final Uint8List raw;
  final LyricTimeline timeline;
}

typedef _SliceC =
    Int32 Function(
      Pointer<Uint8>,
      Size,
      Int64,
      Int64,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );
typedef _SliceDart =
    int Function(
      Pointer<Uint8>,
      int,
      int,
      int,
      Pointer<Pointer<Uint8>>,
      Pointer<Size>,
    );

class _LyricsBindings {
  _LyricsBindings(this._lib) {
    try {
      version = NativeFn(
        'ffm_lyrics_parser_version',
        (String s) => _lib.library.lookupFunction<_VersionC, _VersionDart>(s),
      );
      parse = NativeFn(
        'ffm_lyrics_parse',
        (String s) => _lib.library.lookupFunction<_ParseC, _ParseDart>(s),
      );
      embedded = NativeFn(
        'ffm_lyrics_embedded',
        (String s) => _lib.library.lookupFunction<_EmbeddedC, _EmbeddedDart>(s),
      );
      merge = NativeFn(
        'ffm_lyrics_merge',
        (String s) => _lib.library.lookupFunction<_MergeC, _MergeDart>(s),
      );
      export = NativeFn(
        'ffm_lyrics_export',
        (String s) => _lib.library.lookupFunction<_Bin2C, _Bin2Dart>(s),
      );
      assRaw = NativeFn(
        'ffm_lyrics_ass_raw',
        (String s) => _lib.library.lookupFunction<_Bin1C, _Bin1Dart>(s),
      );
      slice = NativeFn(
        'ffm_lyrics_slice',
        (String s) => _lib.library.lookupFunction<_SliceC, _SliceDart>(s),
      );
    } on ArgumentError catch (e) {
      throw _lib.missingSymbols('lyrics', e);
    }
  }

  final FushiMusic _lib;
  late final NativeFn<_VersionDart> version;
  late final NativeFn<_ParseDart> parse;
  late final NativeFn<_EmbeddedDart> embedded;
  late final NativeFn<_MergeDart> merge;
  late final NativeFn<_Bin2Dart> export;
  late final NativeFn<_Bin1Dart> assRaw;
  late final NativeFn<_SliceDart> slice;

  static _LyricsBindings? _instance;
  static _LyricsBindings get instance =>
      _instance ??= _LyricsBindings(FushiMusic.instance);

  /// 跑一次「交出字节」调用：出参、成败判断、释放都经 [NativeCalls.callBytes]，绑定里拿不到原始返回码；
  /// 失败抛带 `ffm_last_error` 原因的 [NativeCallException]。[body] 的 [Arena] 只管入参拷贝。
  Uint8List call<F extends Object>(
    NativeFn<F> fn,
    int Function(
      F f,
      Arena arena,
      Pointer<Pointer<Uint8>> out,
      Pointer<Size> len,
    )
    body,
  ) => _lib.calls.callBytes(
    fn,
    (F f, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
        using((Arena arena) => body(f, arena, out, len)),
  );

  /// 解析 / 内嵌读取：内容解析不了 / 文件读不了（`badInput`）转成 [LyricsParseException]（原因是
  /// `ffm_last_error` 的文字），其余失败原样抛 [NativeCallException]。
  Uint8List callParsing<F extends Object>(
    NativeFn<F> fn,
    int Function(
      F f,
      Arena arena,
      Pointer<Pointer<Uint8>> out,
      Pointer<Size> len,
    )
    body,
  ) {
    try {
      return call(fn, body);
    } on NativeCallException catch (e) {
      if (e.status == FfiStatus.badInput) {
        throw LyricsParseException(e.error?.message ?? e.toString());
      }
      rethrow;
    }
  }
}

Pointer<Uint8> _copyIn(Uint8List bytes, Allocator alloc) {
  final Pointer<Uint8> p = alloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  p.asTypedListOutOfLine(bytes.length).setAll(0, bytes);
  return p;
}

/// 歌词胖核心（native/fushi_music/src/lyrics）的同步入口。每个方法 = 一次 FFI 调用、整首处理。
///
/// 解析一般远小于 1 ms，但大文件 / 内嵌读取（IO）会更久：UI isolate 用 [FushiLyricsAsync]。
abstract final class FushiLyrics {
  /// 解析器版本：`music_lyrics.timeline_version` 不等于它的缓存要重建。
  static int get parserVersion => _LyricsBindings.instance.version.fn();

  /// 任意格式 → 统一时间轴。[hint] 是扩展名或格式名（可空，空时按内容嗅探）；
  /// [durationMs] 是曲长（补最后一行终点），未知传 null。失败抛 [LyricsParseException]。
  static LyricTimeline parse(
    Uint8List bytes, {
    String hint = '',
    int? durationMs,
  }) {
    final _LyricsBindings b = _LyricsBindings.instance;
    final Uint8List h = utf8.encode(hint);
    final Uint8List r = b.callParsing(
      b.parse,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) => f(
        _copyIn(bytes, a),
        bytes.length,
        _copyIn(h, a),
        h.length,
        durationMs ?? -1,
        out,
        len,
      ),
    );
    return decodeLyricTimeline(r);
  }

  /// 读音频文件的内嵌歌词（可能多条）。文件读不了抛 [LyricsParseException]。
  static List<EmbeddedLyrics> embedded(String path, {int? durationMs}) {
    final _LyricsBindings b = _LyricsBindings.instance;
    final Uint8List p = utf8.encode(path);
    final Uint8List r = b.callParsing(
      b.embedded,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
          f(_copyIn(p, a), p.length, durationMs ?? -1, out, len),
    );
    final ByteData v = ByteData.sublistView(r);
    int pos = 0;
    int u32() {
      final int x = v.getUint32(pos, Endian.little);
      pos += 4;
      return x;
    }

    Uint8List bytes() {
      final int n = u32();
      final Uint8List s = Uint8List.sublistView(r, pos, pos + n);
      pos += n;
      return s;
    }

    final int count = u32();
    return <EmbeddedLyrics>[
      for (int i = 0; i < count; i++)
        EmbeddedLyrics(
          key: utf8.decode(bytes()),
          format: utf8.decode(bytes()),
          raw: Uint8List.fromList(bytes()),
          timeline: decodeLyricTimeline(Uint8List.fromList(bytes())),
        ),
    ];
  }

  /// 原文 + 翻译按时间配对（≤ 300 ms 同行；对不上的成独立行）。
  static LyricTimeline mergeTranslation(
    LyricTimeline primary,
    LyricTimeline secondary,
    String lang,
  ) {
    final _LyricsBindings b = _LyricsBindings.instance;
    final Uint8List p = encodeLyricTimeline(primary);
    final Uint8List s = encodeLyricTimeline(secondary);
    final Uint8List l = utf8.encode(lang);
    final Uint8List r = b.call(
      b.merge,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) => f(
        _copyIn(p, a),
        p.length,
        _copyIn(s, a),
        s.length,
        _copyIn(l, a),
        l.length,
        out,
        len,
      ),
    );
    return decodeLyricTimeline(r);
  }

  /// 导出成 `ttml`（无损）或 `lrc`（丢声部 / 和声 / 注音）。
  static Uint8List export(LyricTimeline timeline, String format) {
    final _LyricsBindings b = _LyricsBindings.instance;
    final Uint8List t = encodeLyricTimeline(timeline);
    final Uint8List f = utf8.encode(format);
    final Uint8List r = b.call(
      b.export,
      (native, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
          native(_copyIn(t, a), t.length, _copyIn(f, a), f.length, out, len),
    );
    return r;
  }

  /// 按 `[startMs, endMs)` 截取并平移成区间内时间（[endMs] null = 到结尾）：CUE 整轨
  /// 一次转写出的字幕切给各曲目。与区间有交集的行保留并截断，不补任何字段。
  static LyricTimeline slice(LyricTimeline timeline, int startMs, int? endMs) {
    final _LyricsBindings b = _LyricsBindings.instance;
    final Uint8List t = encodeLyricTimeline(timeline);
    final Uint8List r = b.call(
      b.slice,
      (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
          f(_copyIn(t, a), t.length, startMs, endMs ?? -1, out, len),
    );
    return decodeLyricTimeline(r);
  }
}

/// ASS 原样渲染的准备（任意编码 → UTF-8 + 画布尺寸），整份一次 FFI。
AssRawScript prepareAssRawScript(Uint8List bytes) {
  final _LyricsBindings b = _LyricsBindings.instance;
  final Uint8List r = b.call(
    b.assRaw,
    (f, Arena a, Pointer<Pointer<Uint8>> out, Pointer<Size> len) =>
        f(_copyIn(bytes, a), bytes.length, out, len),
  );
  if (r.length < 8) {
    throw StateError('ffm_lyrics_ass_raw: ${r.length}-byte result');
  }
  final ByteData v = ByteData.sublistView(r);
  return AssRawScript(
    playResX: v.getUint32(0, Endian.little),
    playResY: v.getUint32(4, Endian.little),
    text: utf8.decode(Uint8List.sublistView(r, 8), allowMalformed: true),
  );
}

/// 后台 isolate 版本（UI isolate 用这些）：每次调用在 [Isolate.run] 里加载库并执行。
abstract final class FushiLyricsAsync {
  static Future<LyricTimeline> parse(
    Uint8List bytes, {
    String hint = '',
    int? durationMs,
  }) => runIsolateWithRoots(
    () => FushiLyrics.parse(bytes, hint: hint, durationMs: durationMs),
  );

  static Future<List<EmbeddedLyrics>> embedded(
    String path, {
    int? durationMs,
  }) => runIsolateWithRoots(
    () => FushiLyrics.embedded(path, durationMs: durationMs),
  );

  static Future<AssRawScript> assRaw(Uint8List bytes) =>
      runIsolateWithRoots(() => prepareAssRawScript(bytes));

  /// 一份整文件时间轴按多段区间切（[FushiLyrics.slice]），每段同时导出 TTML
  /// （[FushiLyrics.export]）：CUE 整轨的字幕切给各曲目。整批一次 isolate，结果与
  /// [ranges] 一一对应。
  static Future<List<({LyricTimeline timeline, Uint8List ttml})>> sliceAll(
    LyricTimeline timeline,
    List<({int startMs, int? endMs})> ranges,
  ) => runIsolateWithRoots(() {
    final List<({LyricTimeline timeline, Uint8List ttml})> out =
        <({LyricTimeline timeline, Uint8List ttml})>[];
    for (final ({int startMs, int? endMs}) r in ranges) {
      final LyricTimeline cut = FushiLyrics.slice(timeline, r.startMs, r.endMs);
      out.add((timeline: cut, ttml: FushiLyrics.export(cut, 'ttml')));
    }
    return out;
  });
}
