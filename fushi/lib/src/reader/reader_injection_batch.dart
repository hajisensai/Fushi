import 'dart:convert';

/// 装章 / 无缝换章时并进**同一次** `evaluateJavascript` 的各段脚本。
///
/// 段的顺序就是执行顺序；每段是一个独立的失败域（见 [ReaderInjectionBatch]）。
enum ReaderInjectionSegment {
  /// 这份文档的事件发送口 `window.fushiBridge`（带信封，`webViewEventBridgeScript`）。
  /// 必须排第一：其余各段与它们的失败回报都经它发事件。
  bridge,

  /// 正文引擎源码（按 view mode memoized 的那份，定义 `window.__fushiEngine`）。
  engine,

  /// 本次导航的 config + `window.__fushiEngine.install(...)`。
  boot,

  /// 无缝换章：本章的有声书 cue 下发给已装好的引擎。
  sentenceAudioCues,

  /// 有声书桥（样式 + 桥函数，本章无 cue 时再加 annotate）。Dart 侧的 cue 装载
  /// （`commit`）只在这一段确认执行成功后才做。
  audiobookBridge,

  /// 收藏高亮桥的安装。
  highlightBridge,

  /// 本章收藏画上去。
  chapterHighlights,

  /// 无缝换章：重置有声书 cue 推进锚点。
  resetImagePauseAnchor,

  /// 正文光标重新落位。这一段同步做的只是把重锚登记到
  /// `fushiReader.whenInitialRestoreSettled`，结果表里的成败只覆盖登记；真正的重锚在初次
  /// 恢复落定后才跑，用 `deferred(fn)` 包住（见 [ReaderInjectionBatch]），晚到的异常照样
  /// 记在本段名下经 `onInjectionSegmentFailed` 回报。
  caretReanchor;

  /// 这一段在不在恢复链上：发送口、引擎源码、boot 任一段没执行成功，这份文档的初次
  /// 恢复就不会开始、回执也到不了 Dart（发送口没装上时连失败回报都发不出来）。其余段
  /// 是旁路，失败只少那一块功能。
  bool get onRestoreChain => this == bridge || this == engine || this == boot;

  /// 段在 JS 里的标识（回报给 Dart 的 `onInjectionSegmentFailed` 与结果表的键）。
  String get wireName => name;

  static ReaderInjectionSegment? fromWireName(Object? raw) {
    for (final ReaderInjectionSegment segment in values) {
      if (segment.wireName == raw) return segment;
    }
    return null;
  }
}

/// JS 侧报告某段执行失败的 handler 名：`(segmentWireName, errorText)`。
const String kReaderInjectionSegmentFailedHandler = 'onInjectionSegmentFailed';

/// 把几段脚本拼成一次 `evaluateJavascript`，**每段各自一个失败域**。
///
/// 以前这几块是各自独立的 evaluate：引擎 install 同步抛错（`R.assertInterface`、
/// BUG-1017 那类）不会连带有声书桥、高亮桥。合成一次往返后若仍是一整段脚本，第一段
/// 抛错后面就全不执行，而 `evaluateJavascript` 不把 JS 异常抛回 Dart——Dart 照样认定
/// 桥已就位、提交 cue。这里把每段包成独立的执行单元：
///
/// ```js
/// (function() {
///   var ok = {};
///   try { (function(deferred) { <段源码> })(deferredFor('engine')); ok.engine = true; }
///   catch (e) { ok.engine = false; <经 onInjectionSegmentFailed 回报 Dart>; }
///   …
///   return JSON.stringify(ok);
/// })()
/// ```
///
/// 段源码包在函数里执行：各段只写 `window.x`（引擎、有声书桥、高亮桥都是这样写的），
/// 不依赖顶层声明跨段可见。失败不吞：每段的异常都经 [kReaderInjectionSegmentFailedHandler]
/// 回报，evaluate 的返回值是各段成败表，由 [ReaderInjectionResult.parse] 读回。
///
/// 成败表只能反映段的**同步**执行。段里排到以后才跑的动作（等初次恢复落定的光标重锚）
/// 用段函数的参数 `deferred(fn)` 包住回调：回调抛错时同样以本段名经
/// [kReaderInjectionSegmentFailedHandler] 回报（成败表早已返回，不再改它），不落到引擎
/// 等待队列只打 console 的那层兜底里。
class ReaderInjectionBatch {
  ReaderInjectionBatch(Map<ReaderInjectionSegment, String> segments)
    : segments = Map<ReaderInjectionSegment, String>.unmodifiable(segments);

  /// 按执行顺序（插入顺序）排列的段。
  final Map<ReaderInjectionSegment, String> segments;

  /// 拼好的整段脚本。
  String get script {
    final StringBuffer out = StringBuffer()
      ..writeln('(function() {')
      ..writeln('var ok = {};')
      ..writeln('function report(id, e) {')
      ..writeln(
        '  if (window.fushiBridge) window.fushiBridge.emit('
        "'$kReaderInjectionSegmentFailedHandler', id, "
        'String((e && e.stack) || e));',
      )
      ..writeln('}')
      ..writeln('function fail(id, e) {')
      ..writeln('  ok[id] = false;')
      ..writeln('  report(id, e);')
      ..writeln('}')
      ..writeln('function deferredFor(id) {')
      ..writeln('  return function(fn) {')
      ..writeln('    return function() {')
      ..writeln('      try { return fn.apply(this, arguments); }')
      ..writeln('      catch (e) { report(id, e); }')
      ..writeln('    };')
      ..writeln('  };')
      ..writeln('}');
    segments.forEach((ReaderInjectionSegment segment, String source) {
      final String id = jsonEncode(segment.wireName);
      out
        ..writeln('try { (function(deferred) {')
        ..writeln(source)
        ..writeln(
          '})(deferredFor($id)); ok[$id] = true; } catch (e) { fail($id, e); }',
        );
    });
    out
      ..writeln('return JSON.stringify(ok);')
      ..write('})()');
    return out.toString();
  }
}

/// [ReaderInjectionBatch] 的 evaluate 返回值：各段是否执行成功。
class ReaderInjectionResult {
  const ReaderInjectionResult._(this._succeeded, this._failed);

  /// 读 evaluate 的返回值（JSON 文本；个别平台已解码成 Map）。读不出来时一律当失败：
  /// 宁可不提交，也不在 JS 没装好的情况下认定桥已就位。
  factory ReaderInjectionResult.parse(Object? raw) {
    Object? decoded = raw;
    if (raw is String) {
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        decoded = null;
      }
    }
    final Set<ReaderInjectionSegment> ok = <ReaderInjectionSegment>{};
    final Set<ReaderInjectionSegment> failed = <ReaderInjectionSegment>{};
    if (decoded is Map) {
      decoded.forEach((Object? key, Object? value) {
        final ReaderInjectionSegment? segment =
            ReaderInjectionSegment.fromWireName(key);
        if (segment == null) return;
        (value == true ? ok : failed).add(segment);
      });
    }
    return ReaderInjectionResult._(ok, failed);
  }

  final Set<ReaderInjectionSegment> _succeeded;

  final Set<ReaderInjectionSegment> _failed;

  /// 成败表上明确报了失败、且在恢复链上（[ReaderInjectionSegment.onRestoreChain]）的
  /// 段。没提交的段不在表里，不算失败；读不出成败表时为空（说不出是哪一段）。
  Iterable<ReaderInjectionSegment> get failedRestoreChain =>
      _failed.where((ReaderInjectionSegment segment) => segment.onRestoreChain);

  bool succeeded(ReaderInjectionSegment segment) =>
      _succeeded.contains(segment);
}
