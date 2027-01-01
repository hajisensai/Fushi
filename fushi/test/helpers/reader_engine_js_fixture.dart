import 'dart:convert';

import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi/src/media/audiobook/highlight_bridge.dart';
import 'package:fushi/src/reader/reader_bridge_capability.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';

/// test/js 的 jsdom 测试读的 Dart 产物夹具（相对 `fushi/`）。
const String kReaderEngineJsFixturePath =
    '../test/js/fixtures/reader_engine_dart.json';

/// 夹具注入批里事件发送口的文档 id。
const int kReaderEngineFixtureDocumentId = 7;

/// 夹具里代替引擎文件内容的占位符（jsdom 侧按名换成 `assets/reader_engine/<name>.js`）。
String readerEngineFilePlaceholder(String name) =>
    '/*@reader-engine-file:$name*/';

/// 夹具里代替注入段源码的占位符。
String readerInjectionSegmentPlaceholder(ReaderInjectionSegment segment) =>
    '/*@segment:${segment.wireName}*/';

/// boot 里代替 config 字面量的占位符。
const String kReaderEngineConfigPlaceholder = '/*@config*/';

/// jsdom 测试用的一份完整 config（每个字段都给值；mode 由 [mode] 定）。
ReaderEngineConfig readerEngineFixtureConfig(
  ReaderViewMode mode, [
  ReaderLayoutGeometry layout = const ReaderLayoutGeometry(
    chromeTopInset: 0,
    chromeBottomInset: 0,
    pageWidth: 400,
    pageHeight: 700,
    marginTop: 0,
    marginBottom: 0,
    marginLeft: 0,
    marginRight: 0,
  ),
  int initialCharOffset = -1,
]) => ReaderEngineConfig(
  navigationGeneration: 1,
  viewMode: mode,
  vnClickAdvance: true,
  scanNonJapaneseText: false,
  hoverAutoLookup: false,
  highlightOnTap: true,
  showChrome: true,
  debugLogging: false,
  swipeDistThreshold: 50,
  swipeFastDistThreshold: 20,
  swipeFastVelocity: 300,
  wheelGestureQuietMs: 120,
  continuousTurnPullPx: 72,
  continuousTurnPinMidGesture: false,
  furiganaMode: 'show',
  caretColor: 'rgba(255,138,0,0.98)',
  caretInsetTop: 0,
  caretInsetBottom: 0,
  initialProgress: 0,
  initialCharOffset: initialCharOffset,
  initialCharOffsetEnd: -1,
  initialFragment: null,
  layout: layout,
  blurImages: false,
  revealedKeys: const <String>[],
  perfTraceEnabled: false,
  vnRevealSpeed: 0,
  vnScreenMode: 'fill',
  vnSentencesPerScreen: 1,
  vnPreserveDialogue: true,
  vnMergeCrossScreenSentenceAudioCues: false,
);

/// 夹具全文：test/js 的 harness 只从这里拿装配结构、常量、宿主片段、config 与注入批的
/// 外壳，自己不再重写一遍 Dart 的装配逻辑——两边因此不会悄悄分叉
/// （`test/reader/reader_engine_js_fixture_test.dart` 核对夹具与 Dart 现状逐字一致）。
String readerEngineJsFixture() {
  final Map<String, Object?> data = <String, Object?>{
    'generatedBy':
        'fushi/test/reader/reader_engine_js_fixture_test.dart '
        '(FUSHI_JS_FIXTURE_WRITE=1 regenerates; do not edit by hand)',
    'constants': ReaderEngineConstants.values,
    'assembly': <String, String>{
      for (final ReaderViewMode mode in ReaderViewMode.values)
        mode.storedName: ReaderEngineBundle.assemble(
          mode,
          file: readerEngineFilePlaceholder,
        ),
    },
    'config': <String, Object?>{
      for (final ReaderViewMode mode in ReaderViewMode.values)
        mode.storedName: readerEngineFixtureConfig(mode).toJson(),
    },
    'boot': _bootTemplate(readerEngineFixtureConfig(ReaderViewMode.paginated)),
    'batch': ReaderInjectionBatch(<ReaderInjectionSegment, String>{
      for (final ReaderInjectionSegment segment
          in ReaderInjectionSegment.values)
        segment: readerInjectionSegmentPlaceholder(segment),
    }).script,
    'highlightBridgeInstall': HighlightBridge.installScript,
    // 有声书本章没有 cue 时并进装章注入的自动句子标注（`window.__fushiAnnotate`）。
    'audiobookAnnotate': AudiobookBridge.annotateScript,
    // 装章注入批第一段：带信封的事件发送口（doc 与 [readerEngineFixtureConfig] 的
    // navigationGeneration 对应 jsdom 测试里断言的信封）。
    'bridgeInstall': readerBodyEventBridgeScript(
      doc: kReaderEngineFixtureDocumentId,
      gen: 1,
    ),
    // 没有 router 的宿主（漫画 / 复习卡面 / 浏览器）经 ReaderSelectionScripts.source() 装的那份。
    'plainBridgeInstall': webViewEventBridgeScript(),
  };
  return '${const JsonEncoder.withIndent('  ').convert(data)}\n';
}

String _bootTemplate(ReaderEngineConfig config) {
  final String boot = ReaderEngineBundle.boot(config);
  final String literal = config.toJsLiteral();
  if (!boot.contains(literal)) {
    throw StateError('boot no longer embeds the config literal: $boot');
  }
  return boot.replaceFirst(literal, kReaderEngineConfigPlaceholder);
}
