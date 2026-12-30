import 'package:analyzer/dart/ast/ast.dart' show Block, IfStatement;
import '../helpers/dart_decl_ast.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_engine_config.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_mask.dart' show compactCode;

/// 守卫：阅读器引擎 JS 的 per-nav 参数走 [ReaderEngineConfig] 运行时读取，引擎源码本身
/// 只依赖 view-mode 与编译期常量。
///
/// 为什么要这套守卫：
///
/// 1. **引擎源码"与导航状态无关"这条性质退化不会让任何现有测试变红**。一旦有人把某个
///    per-nav 值插回源码，memoize 就悄悄失效（每章重新拼装 + 压缩近万行，实测 9ms），
///    而功能完全正常。第 1 组把这条性质直接钉成断言。
/// 2. **本仓出过"守卫逃逸出覆盖范围"**：把判定从 JS 侧搬到 Dart 侧，三条扫 JS 源码的
///    守卫一个字都管不到，CI 照样全绿。判定从 Dart 插值搬到 JS 运行时正是同一类风险。
/// 3. **改动前的覆盖是单向的**：约 100 条脚本守卫都只断言各 builder 的返回值，没有一条
///    断言那些返回值真的进了注入物——漏装一个载荷（caret / longPressDrag / 某个 shell），
///    那 100 条照样全绿。第 2 组补这条链。
void main() {
  late String webview;

  setUpAll(() {
    webview = readReaderSources(
      dart: const <String>[
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
      ],
      engine: const <String>['install', 'wheel_paged'],
    ).replaceAll('\r\n', '\n');
  });

  group('1. 引擎源码与导航状态无关', () {
    test('引擎源码只由 view-mode 决定（memoize 的地基）', () {
      // ReaderEngineBundle 是 static、只收一个 ReaderViewMode：编译器保证引擎源码不可能
      // 掺进 _settings / 恢复目标 / MediaQuery 这类每次导航才知道的值。
      final String bundle = File(
        'lib/src/reader/reader_engine_bundle.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(bundle, contains('static String source(ReaderViewMode mode) =>'));
      expect(
        bundle,
        contains('static String assemble(\n    ReaderViewMode mode, {'),
      );
      expect(
        webview.contains('String _buildReaderSetupScript({'),
        isFalse,
        reason: '旧的 per-nav 拼装入口必须彻底消失，不能两条路并存',
      );
      expect(
        webview.contains('_buildReaderEngineSource'),
        isFalse,
        reason: '引擎由 ReaderEngineBundle 装配，webview 里不再有第二份拼装',
      );
    });

    test('同一进程里同一模式的引擎源码恒定（memoize 的前提）', () {
      expect(
        ReaderEngineBundle.source(ReaderViewMode.paginated),
        same(ReaderEngineBundle.source(ReaderViewMode.paginated)),
      );
      expect(
        ReaderEngineBundle.source(ReaderViewMode.continuous),
        same(ReaderEngineBundle.source(ReaderViewMode.continuous)),
      );
      expect(
        ReaderEngineBundle.source(ReaderViewMode.vn),
        same(ReaderEngineBundle.source(ReaderViewMode.vn)),
      );
      // 三种模式各自不同（没有被 memoize key 串味）。
      expect(
        ReaderEngineBundle.source(ReaderViewMode.paginated) ==
            ReaderEngineBundle.source(ReaderViewMode.continuous),
        isFalse,
      );
    });

    test('引擎只定义不执行，install 之外没有顶层副作用', () {
      final String src = ReaderEngineBundle.source(
        ReaderViewMode.paginated,
      ).trim();
      // 顶层是几何写入口（只定义函数；重复执行是空操作）与四个全局赋值：常量表、跨宿主片段表、模块函数表、mode 模块数组，最后是
      // install.js 的 window.__fushiEngine 对象字面量；模块体全部包在函数里，由 install
      // 按名调用——顶层副作用会脱离 install 的时序控制。
      final String head = ReaderEngineAssets.script(
        ReaderEngineAssets.manifest.head,
      ).trim();
      expect(
        head.startsWith(
          'window.__fushiReaderGeometry = '
          'window.__fushiReaderGeometry || (function() {',
        ),
        isTrue,
      );
      expect(src.startsWith(head), isTrue);
      expect(
        src.replaceFirst(head, '').trimLeft(),
        startsWith('window.__fushiEngineK = {'),
      );
      final String entry = readerEngineFile('install').trim();
      expect(entry.startsWith('window.__fushiEngine = {'), isTrue);
      expect(entry.endsWith('};'), isTrue);
      // 下发的脚本最后一句是就位标记：前面任何一处没执行到，文档里都不会有它。
      final String stamp =
          'window.__fushiEngineId = '
          '"${ReaderEngineBundle.script(ReaderViewMode.paginated).id}";';
      expect(stamp.allMatches(src).length, 1);
      expect(src.endsWith(stamp), isTrue);
      expect(src.replaceFirst(stamp, '').trimRight().endsWith('};'), isTrue);
      expect('install: function(C) {'.allMatches(src).length, 1);
    });
  });

  group('2. 引擎必须含有全部载荷（此前完全没有的一条链）', () {
    test('每个真实载荷都**整段原样**出现在最终引擎里', () {
      // 用整段比对而不是「挑一条特征行」：特征行会因为兄弟载荷里出现同名/同形的
      // 行而假绿（本轮负向验证实测过——删掉整个 caret 载荷，特征行版本照样全绿）。
      // 比对对象取压缩**之前**的引擎，因为载荷是字面拼接、压缩后才逐行剥注释。
      final Map<String, String> payloads = <String, String>{
        // 引擎里是选词脚本本体；`ReaderSelectionScripts.source()` 给别的宿主时多前置一份
        // 不带信封的事件发送口，阅读器的发送口由装章注入批的第一段装。
        'selection': readerEngineFile('selection'),
        'longPressDrag': readerEngineFile('long_press_drag'),
        'caret': readerEngineFile('caret'),
      };
      final Map<String, String> engines = <String, String>{
        'paged': ReaderEngineBundle.assemble(ReaderViewMode.paginated),
        'continuous': ReaderEngineBundle.assemble(ReaderViewMode.continuous),
        'vn': ReaderEngineBundle.assemble(ReaderViewMode.vn),
      };
      engines.forEach((String mode, String engine) {
        payloads.forEach((String name, String payload) {
          expect(
            engine.contains(payload),
            isTrue,
            reason:
                '$mode 引擎里 $name 载荷不是整段在场 —— 拼装时漏装了一整块，'
                '而各 builder 自己的守卫看不到这一层',
          );
        });
      });
      // 每种模式还必须整段带上**自己那一份** mode 文件（清单顺序）。
      const Map<String, ReaderViewMode> modes = <String, ReaderViewMode>{
        'paged': ReaderViewMode.paginated,
        'continuous': ReaderViewMode.continuous,
        'vn': ReaderViewMode.vn,
      };
      modes.forEach((String mode, ReaderViewMode viewMode) {
        for (final String name
            in ReaderEngineAssets.manifest.modes[viewMode]!) {
          expect(
            engines[mode]!.contains(readerEngineFile(name)),
            isTrue,
            reason: '$mode 引擎没有整段带上 $name.js',
          );
        }
      });
    });

    test('每种模式只装自己那一份 shell，分流点仍在 JS 侧读运行时 C', () {
      const Map<String, String> expected = <String, String>{
        'paged': 'paginated',
        'continuous': 'continuous',
        'vn': 'vn',
      };
      final Map<String, String> engines = <String, String>{
        'paged': ReaderEngineBundle.source(ReaderViewMode.paginated),
        'continuous': ReaderEngineBundle.source(ReaderViewMode.continuous),
        'vn': ReaderEngineBundle.source(ReaderViewMode.vn),
      };
      engines.forEach((String mode, String engine) {
        expect(
          engine.contains(
            'window.__fushiShells.${expected[mode]} = function(C)',
          ),
          isTrue,
          reason: '$mode 引擎必须装 ${expected[mode]} shell',
        );
        // 只装自己那一份：别的 mode 的工厂不在这份 bundle 里。
        for (final String other in expected.values) {
          if (other == expected[mode]) continue;
          expect(
            engine.contains('window.__fushiShells.$other = function(C)'),
            isFalse,
            reason: '$mode 引擎混进了 $other shell',
          );
        }
        // 运行时按 C.viewMode 取工厂（core 的 __fushiInstallShell）。
        expect(engine.contains('window.__fushiShells[name]'), isTrue);
        expect(engine.contains('window.__fushiInstallShell(C);'), isTrue);
      });
    });

    test('caret / furigana 的初始化改成读运行时 config', () {
      final String engine = ReaderEngineBundle.source(ReaderViewMode.paginated);
      expect(engine.contains('window.fushiCaret.init({'), isTrue);
      expect(engine.contains('color: C.caretColor,'), isTrue);
      // 振假名三态后 JS 不再按 C.furiganaMode 分支（隐藏由 CSS 承担，揭示在
      // fushiSelection.selectText）；旧的 partial click / toggle dblclick 监听器
      // 不得复活。
      expect(engine.contains("C.furiganaMode === 'partial'"), isFalse);
      expect(engine.contains("classList.toggle('show-rt')"), isFalse);
    });
  });

  group('3. 每章注入载荷必须保持极小（收益本身）', () {
    test('boot 载荷只有 config + 一次 install 调用，不含引擎本体', () {
      final String boot = ReaderEngineBundle.boot(_sampleConfig());
      expect(
        boot.length,
        lessThan(4096),
        reason:
            'per-nav 那一半必须只是 config；一旦有人把引擎本体拼回这里，'
            '引擎就不能再 memoize，每章又要重新拼装 + 压缩近万行',
      );
      expect(
        boot.contains(
          'window.__fushiEngine.install(window.__fushiReaderConfig);',
        ),
        isTrue,
      );
      // 引擎独有符号一个都不许出现在每章载荷里。
      for (final String engineOnly in <String>[
        'window.__fushiShells.paginated = function(C)',
        'buildNodeOffsets',
        'window.fushiSelection',
        'window.fushiCaret.init({',
      ]) {
        expect(
          boot.contains(engineOnly),
          isFalse,
          reason: 'boot 载荷里出现了引擎本体符号，说明引擎又被塞回每章注入路径了',
        );
      }
    });

    test('per-nav 参数确实进了 config 字面量（含 cue 原样拼接）', () {
      final ReaderEngineConfig cfg = _sampleConfig(
        sentenceAudioCuesJson: '[{"id":"c1","start":0}]',
      );
      final String literal = cfg.toJsLiteral();
      final Map<String, dynamic> decoded =
          jsonDecode(literal) as Map<String, dynamic>;
      expect(decoded['initialProgress'], 0.42);
      expect(decoded['navigationGeneration'], 17);
      expect(decoded['chromeBottomInset'], 64);
      expect(decoded['furiganaMode'], 'toggle');
      expect(decoded['dartPageWidth'], 800);
      expect(decoded['marginTop'], 1.3);
      expect(decoded['marginRight'], 4.2);
      expect((decoded['sentenceAudioCues'] as List<dynamic>).length, 1);
      expect(
        _sampleConfig().toJsLiteral().contains('"sentenceAudioCues":null'),
        isTrue,
      );
    });

    test('BUG-1812 engine turns margin percentages into Dart-sized pixels', () {
      final String engine = ReaderEngineBundle.source(ReaderViewMode.paginated);
      expect(engine, contains('window.__fushiApplyReaderMargins = function'));
      expect(
        engine,
        contains('window.__fushiReaderGeometry.margins(C, w, h);'),
      );
      expect(
        engine,
        contains(
          "setVar('--reader-margin-top', "
          "Math.round(h * percent(source.marginTop) / 100) + 'px')",
        ),
      );
      expect(
        engine,
        contains('right: Math.round(w * percent(source.marginRight) / 100)'),
      );
      expect(
        engine,
        contains("setVar('--reader-margin-right', rightMargin() + 'px')"),
      );
      expect(
        readerEngineModeJs(ReaderViewMode.paginated),
        contains(
          'window.__fushiApplyReaderMargins(newWidth, newViewportHeight)',
        ),
        reason: 'resizing a paginated reader must recompute pixel margins',
      );
      expect(
        readerEngineModeJs(ReaderViewMode.continuous),
        contains('window.__fushiApplyReaderMargins(newWidth, newHeight)'),
      );
      expect(
        readerEngineModeJs(ReaderViewMode.vn),
        contains('window.__fushiApplyReaderMargins(w, h)'),
      );
    });

    test('三种 shell 回传 immutable navigation generation', () {
      final String pagination = readerEngineModeJs(ReaderViewMode.paginated);
      final String continuous = readerEngineModeJs(ReaderViewMode.continuous);
      final String vn = readerEngineModeJs(ReaderViewMode.vn);
      for (final String shell in <String>[pagination, continuous, vn]) {
        expect(shell, contains("'onRestoreComplete'"));
        expect(
          shell,
          contains('C.navigationGeneration'),
          reason: 'restore 回调必须携带创建当前文档时捕获的代次',
        );
      }

      final String navigation = File(
        'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      // 代际判据在阅读位置机里（RestoreCompleted 的 reportedGeneration 不是当前一代
      // 就忽略，机测「旧代的回执被忽略」）；这里钉 shell 回报的代次原样交给它。
      final String guarded = DartSource(
        navigation,
      ).bodyCode('_acceptRestoreComplete');
      expect(guarded, contains('RestoreCompleted('));
      expect(guarded, contains('reportedGeneration: reportedGeneration,'));
      expect(
        guarded.contains("ReaderChapterPerfTrace.mark('jsInitRestore')"),
        isFalse,
        reason: '收尾只在位置机确认是当前一代之后（RestoreSucceeded）才做',
      );
      expect(webview, contains('navigationGeneration: gen,'));
      // BUG-3798 / G3：代次取自事件信封（ReaderJsEnvelope.split 统一校验，spreadReady 共用）。
      expect(webview, contains('reportedGeneration: event.generation,'));
    });
  });

  group('4. 时序保证（PR#461 / PR#469 建立的两条，不得被本改动动摇）', () {
    test('install 仍由 Dart 在 onLoadStop 之后一次 evaluateJavascript 触发', () {
      // 引擎源码 + boot 拼成同一份字符串、同一次注入，位置就是改动前
      // evaluateJavascript(整份 setup 脚本) 的那一处：docLoad 打点之后、
      // evalSetupScript 打点之前、同一个 _navigateGeneration 守卫下。
      final int buildIdx = webview.indexOf('await injectReaderChapterEngine(');
      final int evalIdx = webview.indexOf(
        RegExp(
          r'await controller\.evaluateJavascript\(\s*source: setupScript,',
        ),
      );
      final int markIdx = webview.indexOf(
        "ReaderChapterPerfTrace.mark('evalSetupScript')",
      );
      expect(buildIdx, isNonNegative);
      expect(evalIdx, greaterThan(buildIdx));
      expect(markIdx, greaterThan(evalIdx));
      expect(
        ReaderEngineBundle.source(
          ReaderViewMode.paginated,
        ).contains("if (document.readyState === 'complete')"),
        isTrue,
        reason: 'shell 的 load / readyState 双分支 boot 语义保持不变',
      );
    });

    test(
      '装章注入是一次往返：引擎 + boot + 光标 + 有声书桥 + 收藏高亮（各段只隔离运行时异常，语法错误整批不执行、由成败表缺失归因）',
      () {
        // 实测那条通道的固定往返约 7.5ms、与载荷大小几乎无关；以前这里是串行五次往返。
        final DartSource dart = DartSource.file(
          'lib/src/pages/implementations/reader_fushi/webview.part.dart',
        );
        final unit = dart.units.single;
        final Block block = nodesOf<Block>(unit).singleWhere(
          (b) => b.statements.any(
            (s) => s.toSource().startsWith(
              'final ReaderEngineConfig engineConfig =',
            ),
          ),
        );
        final int start = block.statements.indexWhere(
          (s) => s.toSource().startsWith(
            'final ReaderEngineConfig engineConfig =',
          ),
        );
        final int end = block.statements.indexWhere(
          (s) =>
              s is IfStatement &&
              s.expression.toSource() ==
                  'injected.succeeded(ReaderInjectionSegment.audiobookBridge)',
          start,
        );
        expect(end, greaterThan(start));
        final String region = compactCode(
          block.statements.getRange(start, end).map(dart.code).join(),
        );
        expect('evaluateJavascript('.allMatches(region).length, 1);
        // 每段是 ReaderInjectionBatch 里的一个独立执行单元（自己的 try/catch，失败经
        // onInjectionSegmentFailed 报回 Dart）。引擎由章节 <head> 引用的静态脚本带来，
        // 文档回报它没就位时才补发源码（injectReaderChapterEngine）。
        expect(region, contains('injectReaderChapterEngine('));
        expect(region, contains('ReaderEngineBundle.script('));
        expect(
          region,
          isNot(contains('ReaderEngineBundle.source(')),
          reason: '平时那一批不带引擎源码',
        );
        for (final String part in <String>[
          'ReaderInjectionSegment.boot: ReaderEngineBundle.boot(engineConfig)',
          // 晚到的光标重锚经 deferred 记在本段名下回报（ReaderInjectionBatch）。
          'whenInitialRestoreSettled(',
          'deferred(function() {',
          'readerCaretReanchorScript(',
          'ReaderInjectionSegment.audiobookBridge: audiobookBridge.script',
          'ReaderInjectionSegment.highlightBridge: HighlightBridge.installScript',
          'ReaderInjectionSegment.chapterHighlights: _chapterHighlightsScript(',
        ]) {
          expect(region, contains(compactCode(part)));
        }
        // 注入之后不再有逐块的补发往返。
        final int after = block.statements[end].offset;
        final int baseline = callsNamed(
          unit,
          'adoptPaginatedBaseline',
        ).single.offset;
        expect(baseline, greaterThan(after));
        for (final String name in [
          'evaluateJavascript',
          'inject',
          '_caretReanchor',
          '_applyChapterHighlights',
        ]) {
          expect(
            callsNamed(unit, name).where(
              (c) =>
                  c.offset >= after &&
                  c.offset < baseline &&
                  (name != 'inject' ||
                      c.toSource().startsWith('HighlightBridge.inject(')),
            ),
            isEmpty,
            reason: name,
          );
        }
      },
    );
  });

  group('5. 生成的 JS 真能解析（node --check）', () {
    test('引擎与 boot 都是合法 JS', () {
      final ProcessResult probe = _runNode(<String>['--version']);
      if (probe.exitCode != 0) {
        markTestSkipped('node 不可用，跳过真解析');
        return;
      }
      final Directory tmp = Directory.systemTemp.createTempSync('fushi-engine');
      try {
        for (final MapEntry<String, String> entry in <String, String>{
          'paged': ReaderEngineBundle.source(ReaderViewMode.paginated),
          'continuous': ReaderEngineBundle.source(ReaderViewMode.continuous),
          'vn': ReaderEngineBundle.source(ReaderViewMode.vn),
          'boot': ReaderEngineBundle.boot(_sampleConfig()),
        }.entries) {
          final File f = File('${tmp.path}/${entry.key}.js')
            ..writeAsStringSync(entry.value);
          final ProcessResult r = _runNode(<String>['--check', f.path]);
          expect(r.exitCode, 0, reason: '${entry.key} 解析失败: ${r.stderr}');
        }
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });
  });
}

ProcessResult _runNode(List<String> args) {
  try {
    return Process.runSync('node', args);
  } on ProcessException {
    return ProcessResult(0, 127, '', 'node not found');
  }
}

ReaderEngineConfig _sampleConfig({String? sentenceAudioCuesJson}) =>
    ReaderEngineConfig(
      navigationGeneration: 17,
      viewMode: ReaderViewMode.paginated,
      vnClickAdvance: false,
      scanNonJapaneseText: false,
      hoverAutoLookup: false,
      highlightOnTap: true,
      showChrome: true,
      debugLogging: false,
      swipeDistThreshold: 44,
      swipeFastDistThreshold: 22,
      swipeFastVelocity: 300,
      wheelGestureQuietMs: 450,
      continuousTurnPullPx: 20,
      continuousTurnPinMidGesture: false,
      furiganaMode: 'toggle',
      caretColor: 'rgba(0,0,0,0.5)',
      caretInsetTop: 0,
      caretInsetBottom: 64,
      initialProgress: 0.42,
      initialCharOffset: -1,
      initialCharOffsetEnd: -1,
      initialFragment: null,
      layout: const ReaderLayoutGeometry(
        chromeTopInset: 0,
        chromeBottomInset: 64,
        pageWidth: 800,
        pageHeight: 600,
        marginTop: 1.3,
        marginBottom: 2.7,
        marginLeft: 3.1,
        marginRight: 4.2,
      ),
      blurImages: false,
      revealedKeys: const <String>[],
      perfTraceEnabled: false,
      vnRevealSpeed: 0,
      vnScreenMode: 'block',
      vnSentencesPerScreen: 1,
      vnPreserveDialogue: false,
      vnMergeCrossScreenSentenceAudioCues: false,
      sentenceAudioCuesJson: sentenceAudioCuesJson,
    );
