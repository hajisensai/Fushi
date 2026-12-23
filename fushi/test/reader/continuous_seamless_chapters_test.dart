import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_seamless_chapters_script.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_settings_ia.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';
import '../pages/reader_fushi_page_source_corpus.dart';
import '../helpers/reader_js_event_source.dart';

/// 反馈 R7k887yaJI ③：连续（滚动）模式章节无缝衔接（设计
/// `docs/specs/2026-11-07-continuous-seamless-chapters-design.md`）。
///
/// 真渲染层的行为（挂载 / 晋升 / 卸载时视口不动、索引只覆盖活动章、进度闸、真触摸晋升、
/// 开关关闭无宿主）由 `tool/reader_pitch_headless/continuous_seamless_chapters_probe.mjs`
/// 在真 Chromium 上实测。本文件锁：开关默认关与落盘、config 下发、模块只进连续 shell
/// 且以 `C.seamlessChapters` 为唯一安装条件、页面接线。
ReaderEngineConfig _config({
  bool seamless = false,
  int index = -1,
  List<ReaderSeamlessChapterEntry> order = const <ReaderSeamlessChapterEntry>[],
}) => ReaderEngineConfig(
  navigationGeneration: 1,
  viewMode: ReaderViewMode.continuous,
  vnClickAdvance: false,
  scanNonJapaneseText: false,
  hoverAutoLookup: false,
  hoverKey: 'shiftKey',
  hostHoverLookup: false,
  highlightOnTap: false,
  showChrome: false,
  debugLogging: false,
  swipeDistThreshold: 24,
  swipeFastDistThreshold: 12,
  swipeFastVelocity: 300,
  wheelGestureQuietMs: 300,
  continuousTurnPullPx: 20,
  continuousTurnPinMidGesture: false,
  furiganaMode: 'off',
  caretColor: '#000',
  caretInsetTop: 0,
  caretInsetBottom: 0,
  initialProgress: 0,
  initialCharOffset: -1,
  initialCharOffsetEnd: -1,
  initialFragment: null,
  layout: const ReaderLayoutGeometry(
    chromeTopInset: 0,
    chromeBottomInset: 0,
    pageWidth: 400,
    pageHeight: 800,
    marginTop: 0,
    marginBottom: 0,
    marginLeft: 0,
    marginRight: 0,
  ),
  blurImages: false,
  revealedKeys: const <String>[],
  perfTraceEnabled: false,
  vnRevealSpeed: 0,
  vnScreenMode: 'sentence',
  vnSentencesPerScreen: 1,
  vnPreserveDialogue: false,
  vnMergeCrossScreenSentenceAudioCues: false,
  seamlessChapters: seamless,
  seamlessChapterIndex: index,
  seamlessChapterOrder: order,
);

void main() {
  group('启用判据与章序', () {
    test('只有「连续模式 + 开关开 + 非双页文档」才启用', () {
      for (final bool continuous in <bool>[false, true]) {
        for (final bool enabled in <bool>[false, true]) {
          for (final bool spread in <bool>[false, true]) {
            expect(
              readerSeamlessChaptersActive(
                continuousMode: continuous,
                settingEnabled: enabled,
                spreadDocument: spread,
              ),
              continuous && enabled && !spread,
              reason: 'continuous=$continuous enabled=$enabled spread=$spread',
            );
          }
        }
      }
    });

    test('章序去掉被图片合并吸收的单图章，URL 原样取自 loadUrl 那一份', () {
      final List<ReaderSeamlessChapterEntry> order = readerSeamlessChapterOrder(
        chapterCount: 5,
        urlOf: (int i) => 'https://fushi.local/epub/c$i.xhtml',
        isAbsorbed: (int i) => i == 1 || i == 2,
      );
      expect(order.map((ReaderSeamlessChapterEntry e) => e.index), <int>[
        0,
        3,
        4,
      ]);
      expect(order[1].url, 'https://fushi.local/epub/c3.xhtml');
      expect(
        readerSeamlessChapterOrder(
          chapterCount: 3,
          urlOf: (int i) => '$i',
        ).map((ReaderSeamlessChapterEntry e) => e.index),
        <int>[0, 1, 2],
      );
    });
  });

  group('引擎 config', () {
    test('默认关：seamlessChapters=false、无章序（JS 侧模块不装）', () {
      final Map<String, Object?> json = _config().toJson();
      expect(json['seamlessChapters'], isFalse);
      expect(json['seamlessChapterIndex'], -1);
      expect(json['seamlessChapterOrder'], isEmpty);
    });

    test('启用时下发活动章号与章序（index + url），JS 字面量可解析', () {
      final ReaderEngineConfig config = _config(
        seamless: true,
        index: 3,
        order: const <ReaderSeamlessChapterEntry>[
          ReaderSeamlessChapterEntry(index: 2, url: 'https://fushi.local/a'),
          ReaderSeamlessChapterEntry(index: 3, url: 'https://fushi.local/b'),
        ],
      );
      final Map<String, dynamic> decoded =
          jsonDecode(config.toJsLiteral()) as Map<String, dynamic>;
      expect(decoded['seamlessChapters'], isTrue);
      expect(decoded['seamlessChapterIndex'], 3);
      expect(decoded['seamlessChapterOrder'], <Map<String, Object>>[
        <String, Object>{'index': 2, 'url': 'https://fushi.local/a'},
        <String, Object>{'index': 3, 'url': 'https://fushi.local/b'},
      ]);
    });
  });

  group('模块只在连续 shell、只按 C.seamlessChapters 安装（关闭时行为不变）', () {
    final String continuous = readerEngineModeJs(ReaderViewMode.continuous);
    final String paginated = readerEngineModeJs(ReaderViewMode.paginated);
    final String vn = readerEngineShellScript(ReaderViewMode.vn);

    test('连续 shell 含模块；翻页 / VN shell 与引擎源码都不含', () {
      expect(continuous, contains(readerEngineFile('part_seamless_chapters')));
      for (final String other in <String>[
        paginated,
        vn,
        ReaderEngineBundle.source(ReaderViewMode.paginated),
        ReaderEngineBundle.source(ReaderViewMode.vn),
      ]) {
        expect(other, isNot(contains('__fushiSeamless')));
        expect(other, isNot(contains('onSeamlessChapterActivated')));
        // 宿主标签名是引擎常量（K.seamlessChapterHostTag，K 表本身各 mode 同一份），
        // 只有无缝跨章模块读它。
        expect(other, isNot(contains('K.seamlessChapterHostTag')));
      }
      final ReaderEngineManifest manifest = ReaderEngineAssets.manifest;
      for (final String name in <String>[
        ...manifest.modules,
        ...manifest.modes[ReaderViewMode.paginated]!,
        ...manifest.modes[ReaderViewMode.vn]!,
        ...manifest.modes[ReaderViewMode.continuous]!,
        manifest.entry,
      ]) {
        if (name == 'part_seamless_chapters') continue;
        expect(
          readerEngineFile(name),
          isNot(contains(kSeamlessChapterHostTag)),
          reason: '$name.js 不得引用无缝跨章宿主标签',
        );
      }
      expect(
        ReaderEngineBundle.source(ReaderViewMode.continuous),
        contains('onSeamlessChapterActivated'),
      );
    });

    test('安装的第一道闸是 C.seamlessChapters !== true → return', () {
      final List<String> lines =
          maskJsComments(readerEngineFile('part_seamless_chapters'))
              .split('\n')
              .map((String l) => l.trim())
              .where((String l) => l.isNotEmpty)
              .toList();
      expect(
        lines[0],
        'window.__fushiReaderParts.seamlessChapters = function(C) {',
      );
      expect(lines[1], '(function() {');
      expect(lines[2], 'if (C.seamlessChapters !== true) return;');
    });

    test('模块之外，连续 shell 没有任何一处引用 __fushiSeamless（关闭时零接入点）', () {
      final String withoutModule = <String>[
        'core',
        'part_ruby_gap',
        'mode_continuous',
      ].map(readerEngineFile).join('\n');
      expect(withoutModule, isNot(contains('__fushiSeamless')));
      expect(withoutModule, isNot(contains(kSeamlessChapterHostTag)));
      expect(withoutModule, isNot(contains('K.seamlessChapterHostTag')));
    });

    test('模块在 boot 之前安装（装饰的 notifyRestoreComplete 要先于初次恢复就位）', () {
      final String mode = readerEngineFile('mode_continuous');
      final int module = mode.indexOf('P.seamlessChapters(C);');
      final int boot = mode.indexOf('R.bootInitializeOnLoad(C);');
      expect(module, greaterThan(0));
      expect(boot, greaterThan(module));
    });

    test('注入的引擎产物就是装配产物，带着无缝换章模块', () {
      final String source = ReaderEngineBundle.source(
        ReaderViewMode.continuous,
      );
      final ReaderEngineScript script = ReaderEngineBundle.script(
        ReaderViewMode.continuous,
      );
      final String assembled = ReaderEngineBundle.assemble(
        ReaderViewMode.continuous,
        file: ReaderEngineAssets.script,
      );
      expect(source.startsWith(assembled), isTrue);
      // 装配产物之外只多一句就位标记。
      expect(
        source.substring(assembled.length).trim(),
        'window.__fushiEngineId = "${script.id}";',
      );
      expect(source, contains('onSeamlessChapterActivated'));
    });

    test('晋升只认用户驱动的滚动、带迟滞带；进度在 ack 前返回 null', () {
      final String code = readerEngineFile('part_seamless_chapters');
      expect(
        containsCodeLine(
          code,
          "if (!S.started || busy() || S.lastViewportSource !== 'user') return false;",
        ),
        isTrue,
      );
      expect(code, contains('var HYSTERESIS = K.seamlessPromoteHysteresisPx;'));
      expect(
        ReaderEngineConstants.values['seamlessPromoteHysteresisPx'],
        kSeamlessPromoteHysteresisPx,
      );
      expect(
        containsCodeLine(code, 'if (S.awaitingAck()) return null;'),
        isTrue,
      );
      // 晋升时先清掉挂在旧活动章节点上的章内状态，再搬节点。
      final int clear = code.indexOf(
        'clearChapterScopedState();\n    preserveViewport',
      );
      expect(clear, greaterThan(0));
    });
  });

  group('页面接线', () {
    final String page = maskCommentsAndScriptLines(readReaderPageSource());

    test('注册 onSeamlessChapterActivated，config 由 _seamlessEngineConfig 派生', () {
      expect(page, contains('case ReaderSeamlessChapterActivated():'));
      expect(page, contains('seamlessChapters: seamless.active'));
      expect(page, contains('seamlessChapterIndex: seamless.index'));
      expect(page, contains('seamlessChapterOrder: seamless.order'));
      expect(page, contains('settingEnabled: s.continuousSeamlessChapters'));
      expect(page, contains('spreadDocument: _spreadDocumentLoaded'));
    });

    test('换章在第一个 await 之前完成：结算账本、递增代际、换章号', () {
      final int start = page.indexOf(
        'Future<void> _onSeamlessChapterActivated(',
      );
      expect(start, greaterThan(0));
      final String body = page.substring(start);
      final int firstAwaitAfterValid = body.indexOf(
        'await controller.evaluateJavascript',
      );
      final String syncPart = body.substring(0, firstAwaitAfterValid);
      for (final String needle in <String>[
        '_readLedger.leave();',
        // 代际 +1、换章号、恢复目标 / 可信位置落新章章首：位置机一次写齐（机测
        // 「无缝衔接换章」）。
        '_dispatchPosition(SeamlessSectionEntered(section: to));',
        'final int generation = _navigateGeneration;',
        '_audiobook.controller?.noteManualReaderNavigation();',
      ]) {
        expect(syncPart, contains(needle), reason: needle);
      }
      expect(body, contains('window.__fushiSeamless.ack(\$seq, \$generation)'));
      expect(
        body,
        contains(
          'ReaderInjectionSegment.chapterHighlights: _chapterHighlightsScript(',
        ),
      );
      expect(body, contains('_prepareAudiobookBridge()'));
      expect(body, contains('notifySectionRestoreCompleted('));
    });

    test('两边对不上时整章重载到 JS 的活动章（不在不一致状态上继续）', () {
      final int start = page.indexOf(
        'Future<void> _onSeamlessChapterActivated(',
      );
      final String body = page.substring(start);
      final int rejected = body.indexOf('if (!valid) {');
      expect(rejected, greaterThan(0));
      expect(
        body.substring(rejected, rejected + 1200),
        contains('_navigateToChapter(to, manual: true)'),
      );
    });

    test('探针文件存在（真 Chromium 行为的实测入口）', () {
      expect(
        File(
          '../tool/reader_pitch_headless/continuous_seamless_chapters_probe.mjs',
        ).existsSync(),
        isTrue,
      );
    });
  });

  // 反馈 R7k887yaJI 重开：「章节交界处长按慢拖，飞到下下章」。根因是无缝模式下有两个换章
  // 所有者：无缝模块在手势中途晋升邻章（换一章），连续 shell 的触摸边界拉动在松手时按
  // 手势起点的文档尽头 pin 再回传 onBoundarySwipe，Dart 从新章号再跨一章。真渲染复现与
  // 修复验证在探针 runSlowDragLateMount / runShortNeighborBoundaryPull；这里锁结构接线。
  group('无缝模式是文档内换章的唯一所有者（不与边界换章叠加）', () {
    final String continuous = readerEngineModeJs(ReaderViewMode.continuous);
    final String module = readerEngineFile('part_seamless_chapters');

    test('连续 shell 默认不在文档内换章：计数恒 0、从不认领边界换章', () {
      expect(
        containsCodeLine(
          continuous,
          'chapterTurnEpoch: function() { return 0; },',
        ),
        isTrue,
      );
      expect(
        containsCodeLine(
          continuous,
          'claimBoundaryTurn: function(direction) { return false; },',
        ),
        isTrue,
      );
    });

    test('模块装饰这两个方法：计数 = 晋升序号，认领先问模块', () {
      expect(module, contains("wrap('chapterTurnEpoch', function() {"));
      expect(
        containsCodeLine(module, 'return function() { return S.seq; };'),
        isTrue,
      );
      expect(module, contains("wrap('claimBoundaryTurn', function(orig) {"));
      expect(
        containsCodeLine(
          module,
          'if (S.claimBoundaryTurn(direction)) return true;',
        ),
        isTrue,
      );
    });

    test('模块的认领：邻章已挂 → 晋升并对齐；挂载中归模块；给不了邻章才交还 Dart', () {
      final int start = module.indexOf('S.claimBoundaryTurn = function(dir) {');
      expect(start, greaterThan(0));
      final String body = module.substring(
        start,
        module.indexOf('function scheduleEvaluate()', start),
      );
      for (final String line in <String>[
        'if (!S.started) return S._starting === true;',
        'if (!nb) return false;',
        'if (!host) return S.pending[nb.index] === true;',
        'if (!S.promote(host)) return false;',
        'if (side > 0) S.alignActiveStart();',
        'else S.alignActiveEnd();',
      ]) {
        expect(containsCodeLine(body, line), isTrue, reason: line);
      }
    });

    test('触摸边界控制器：手势里文档内换过章就不再换章，回传前先问认领', () {
      final int start = continuous.indexOf('function _bEnd(x, y, src) {');
      expect(start, greaterThan(0));
      final String bEnd = continuous.substring(
        start,
        continuous.indexOf("document.addEventListener('touchstart'", start),
      );
      final int epoch = bEnd.indexOf(
        'if (r.chapterTurnEpoch() !== downEpoch) return;',
      );
      final int claim = bEnd.indexOf('if (r.claimBoundaryTurn(dir)) return;');
      final int handoff = bEnd.indexOf(
        "fushiBridge.emit('onBoundarySwipe', dir)",
      );
      expect(epoch, greaterThan(0));
      expect(claim, greaterThan(epoch));
      expect(handoff, greaterThan(claim));
      // 起点记下当时的计数。
      final int bStart = continuous.indexOf('function _bStart(x, y) {');
      final String bStartBody = continuous.substring(
        bStart,
        continuous.indexOf('function _bMove(', bStart),
      );
      expect(
        containsCodeLine(
          bStartBody,
          'downEpoch = r0 ? r0.chapterTurnEpoch() : 0;',
        ),
        isTrue,
      );
    });

    test('按键 paginate 滚不动时先问认领，认领了不回 limit', () {
      expect(
        containsCodeLine(
          continuous,
          'return this.claimBoundaryTurn(direction) ? "scrolled" : "limit";',
        ),
        isTrue,
      );
    });

    test('滚轮试滚到尽头：先问认领再回传 onBoundarySwipe', () {
      final String corpus = maskCommentsAndScriptLines(readReaderPageSource());
      final int start = bodyEngineWheelListenerStart(corpus);
      expect(start, isNonNegative);
      final String wheel = balancedBlockFrom(
        corpus,
        start,
        lexicon: SourceLexicon.js,
        what: '正文引擎 wheel 监听回调体',
      );
      final int claim = wheel.indexOf(
        'if (r.claimBoundaryTurn(wheelDir)) return;',
      );
      final int handoff = wheel.indexOf("'onBoundarySwipe', wheelDir");
      expect(claim, isNonNegative);
      expect(handoff, greaterThan(claim));
    });

    test('Dart 边界换章：意图相对发出时的章号，await 期间换过章就作废', () {
      final String page = maskCommentsAndScriptLines(readReaderPageSource());
      final String body = readerJsEventCaseBody(page, 'ReaderBoundarySwipe');
      final int capture = body.indexOf(
        'final int fromChapter = _currentChapter;',
      );
      final int snapshot = body.indexOf(
        'await _prepareContinuousChapterTransition()',
      );
      final int recheck = body.indexOf('_currentChapter != fromChapter ||');
      final int navigate = body.indexOf("_handlePageTurnLimit('");
      expect(capture, isNonNegative);
      expect(snapshot, greaterThan(capture));
      expect(recheck, greaterThan(snapshot));
      expect(navigate, greaterThan(recheck));
    });
  });

  group('设置项', () {
    late FushiDatabase db;
    late ReaderSettings readerSettings;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      MediaSource.setDatabase(db);
      readerSettings = ReaderSettings(db);
      await readerSettings.refreshFromDb();
      ReaderFushiSource.readerSettings = readerSettings;
    });

    tearDown(() async {
      ReaderFushiSource.readerSettings = null;
      await db.close();
    });

    test('默认关；写入后重启读回；旁路写入同一个 key', () async {
      expect(readerSettings.continuousSeamlessChapters, isFalse);
      await readerSettings.setContinuousSeamlessChapters(true);
      final ReaderSettings restored = ReaderSettings(db);
      await restored.refreshFromDb();
      expect(restored.continuousSeamlessChapters, isTrue);

      ReaderFushiSource.readerSettings = null;
      await ReaderFushiSource.instance.setContinuousSeamlessChapters(false);
      await restored.refreshFromDb();
      expect(restored.continuousSeamlessChapters, isFalse);
    });

    testWidgets('开关只在滚动模式出现，位于翻页与手势页，改值写穿', (WidgetTester tester) async {
      late SettingsContext settingsContext;
      late SettingsItem item;
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith(
              (Ref ref) => AppModel(testPlatformServices()),
            ),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) {
                settingsContext = SettingsContext(
                  context: context,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () {},
                );
                item = buildSettingsSchema(settingsContext)
                    .expand((SettingsDestination d) => d.sections)
                    .expand((SettingsSection s) => s.items)
                    .singleWhere(
                      (SettingsItem i) =>
                          i.id ==
                          'reading_controls.continuous_seamless_chapters',
                    );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      final SettingsSwitchItem sw = item as SettingsSwitchItem;
      for (final ReaderViewMode mode in <ReaderViewMode>[
        ReaderViewMode.paginated,
        ReaderViewMode.vn,
      ]) {
        await readerSettings.setViewMode(mode);
        expect(sw.isVisible(settingsContext), isFalse, reason: mode.storedName);
      }
      await readerSettings.setViewMode(ReaderViewMode.continuous);
      expect(sw.isVisible(settingsContext), isTrue);
      expect(sw.value(settingsContext), isFalse);
      expect(
        kReaderSettingsSections
            .where(
              (ReaderSettingsSectionSpec s) =>
                  s.tab == ReaderSettingsTab.gestures,
            )
            .expand((ReaderSettingsSectionSpec s) => s.itemIds),
        contains('reading_controls.continuous_seamless_chapters'),
      );
      await sw.onChanged(settingsContext, true);
      expect(readerSettings.continuousSeamlessChapters, isTrue);
    });
  });
}
