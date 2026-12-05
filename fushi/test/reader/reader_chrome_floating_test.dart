import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/reader/reader_chrome_floating.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi_core/fushi_core.dart';

import '../pages/reader_fushi_page_source_corpus.dart';

/// TODO-975: 阅读器顶部进度/底栏 悬浮化 + 关进度回收空白。
///
/// reader 页含真实 InAppWebView，整页 widget 测试挂不起来；故拆成
///  ① 纯函数真值表（预留高 / 可见性 / 时长归一）——挤压↔悬浮模型的单一真相源；
///  ② 偏好持久化（per-reader 分层 + 默认值 = 顶部进度/底栏默认悬浮开启）；
///  ③ 源码扫描守卫——钉死「预留高经派生 getter 单一真相、悬浮显隐不重锚、改预留高
///     走重锚通道、5 处三元式已收敛」等结构不变式（撤回任一即红）。
void main() {
  group('pure reserve / visibility helpers (TODO-975)', () {
    const double infoStrip = 18; // _infoFontSize(12) * 1.5
    const double chromeH = 56;

    test('top reserve: off -> 0 (requirement A: 关进度回收空白)', () {
      expect(
        topProgressReserve(
          showTopProgress: false,
          floating: false,
          infoStripHeight: infoStrip,
        ),
        0,
        reason: '顶部进度关闭时预留必须为 0（旧实现无条件加 18px → 留空白，本次根因修复）',
      );
    });

    test('top reserve: squeeze + shown -> infoStripHeight', () {
      expect(
        topProgressReserve(
          showTopProgress: true,
          floating: false,
          infoStripHeight: infoStrip,
        ),
        infoStrip,
      );
    });

    test('top reserve: floating -> 0 (浮于正文上，不占预留)', () {
      expect(
        topProgressReserve(
          showTopProgress: true,
          floating: true,
          infoStripHeight: infoStrip,
        ),
        0,
      );
    });

    test('bottom reserve: not occupying -> 0', () {
      expect(
        bottomChromeReserve(
          barOccupiesLayout: false,
          floating: false,
          chromeHeight: chromeH,
        ),
        0,
      );
    });

    test('bottom reserve: squeeze + occupying -> chromeHeight', () {
      expect(
        bottomChromeReserve(
          barOccupiesLayout: true,
          floating: false,
          chromeHeight: chromeH,
        ),
        chromeH,
      );
    });

    // BUG-3292：查词弹窗避让悬浮底部件——悬浮件画在弹层之上，点出来时弹窗必须让开。
    group('popup bottom reserve (BUG-3292)', () {
      test('squeeze bar occupying -> reader bottom reserve', () {
        expect(
          readerPopupBottomReserve(
            squeezeReserve: 56,
            readerBottomReserve: 90,
            floatingChromePainted: false,
            floatingChromeExtent: 0,
            chromeBaseBand: 0,
          ),
          90,
        );
      });

      test('floating chrome painted -> footer band + floating extent', () {
        expect(
          readerPopupBottomReserve(
            squeezeReserve: 0,
            readerBottomReserve: 34,
            floatingChromePainted: true,
            floatingChromeExtent: 152,
            chromeBaseBand: 40,
          ),
          192,
        );
      });

      test('floating chrome hidden or empty -> 0', () {
        expect(
          readerPopupBottomReserve(
            squeezeReserve: 0,
            readerBottomReserve: 34,
            floatingChromePainted: false,
            floatingChromeExtent: 152,
            chromeBaseBand: 40,
          ),
          0,
        );
        expect(
          readerPopupBottomReserve(
            squeezeReserve: 0,
            readerBottomReserve: 34,
            floatingChromePainted: true,
            floatingChromeExtent: 0,
            chromeBaseBand: 40,
          ),
          0,
        );
      });

      // 审查 PR #2083：贴边样式 + 「点空白隐藏控制栏」时底栏同样不占位（预留 0）、
      // 点出来后同样画在弹层之上——此前门控看的是悬浮工具栏样式，这一形态返回 0。
      test(
        'edge-attached bar + tap-to-hide, painted -> bar height over its base',
        () {
          // 贴边底栏 56（已按 chrome 缩放），读数并进播放条 → 贴屏底，下垫 34 的 inset。
          expect(
            readerPopupBottomReserve(
              squeezeReserve: 0,
              readerBottomReserve: 34,
              floatingChromePainted: true,
              floatingChromeExtent: 56,
              chromeBaseBand: readerBottomChromeBaseBand(
                floatingToolbars: false,
                separatePlaybackStatus: false,
                paintedFooterBand: 40,
                bottomInset: 34,
              ),
            ),
            90,
          );
          // 读数独立成行 → 底栏坐在状态行画出来的带之上。
          expect(
            readerPopupBottomReserve(
              squeezeReserve: 0,
              readerBottomReserve: 34,
              floatingChromePainted: true,
              floatingChromeExtent: 56,
              chromeBaseBand: readerBottomChromeBaseBand(
                floatingToolbars: false,
                separatePlaybackStatus: true,
                paintedFooterBand: 40,
                bottomInset: 34,
              ),
            ),
            96,
          );
        },
      );

      test('chrome base band follows the actual bottom chrome placement', () {
        expect(
          readerBottomChromeBaseBand(
            floatingToolbars: true,
            separatePlaybackStatus: false,
            paintedFooterBand: 40,
            bottomInset: 34,
          ),
          40,
        );
        expect(
          readerBottomChromeBaseBand(
            floatingToolbars: false,
            separatePlaybackStatus: true,
            paintedFooterBand: 40,
            bottomInset: 34,
          ),
          40,
        );
        expect(
          readerBottomChromeBaseBand(
            floatingToolbars: false,
            separatePlaybackStatus: false,
            paintedFooterBand: 40,
            bottomInset: 34,
          ),
          34,
        );
      });

      test('reader page wires popupBottomReserve through the helper', () {
        final String page = readReaderPageSource();
        expect(
          page,
          contains(
            'double get popupBottomReserve => '
            'readerPopupBottomReserve(',
          ),
        );
        // 门控看「底栏不占位」（_bottomBarFloating），不看工具栏样式。
        expect(
          page,
          contains(
            '_bottomBarFloating && !_lyrics.mode && _bottomBarShouldPaint',
          ),
        );
        expect(
          page,
          isNot(
            contains(
              '_floatingToolbars && !_lyrics.mode && _bottomBarShouldPaint',
            ),
          ),
        );
        expect(page, contains('chromeBaseBand: readerBottomChromeBaseBand('));
      });
    });

    test('bottom reserve: floating -> 0 even when occupying', () {
      expect(
        bottomChromeReserve(
          barOccupiesLayout: true,
          floating: true,
          chromeHeight: chromeH,
        ),
        0,
      );
    });

    test(
      'top visible: squeeze follows showTopProgress (transient ignored)',
      () {
        expect(
          topProgressVisible(
            showTopProgress: true,
            floating: false,
            transientVisible: false,
          ),
          isTrue,
        );
        expect(
          topProgressVisible(
            showTopProgress: false,
            floating: false,
            transientVisible: true,
          ),
          isFalse,
        );
      },
    );

    test('top visible: floating gated on transientVisible', () {
      expect(
        topProgressVisible(
          showTopProgress: true,
          floating: true,
          transientVisible: false,
        ),
        isFalse,
        reason: '悬浮态默认隐藏，未唤出不绘制',
      );
      expect(
        topProgressVisible(
          showTopProgress: true,
          floating: true,
          transientVisible: true,
        ),
        isTrue,
        reason: '悬浮态唤出后绘制',
      );
    });

    test(
      'bottom visible: floating ignores the squeeze switch (2026-09-13)',
      () {
        // 挤压态收起过一次再切悬浮开关，_showChrome 以 false 残留——此前这里先判
        // !chromeExpanded → false，任何唤出通道都翻了 transientVisible 却一像素不画。
        expect(
          bottomBarVisible(
            hasEverLoaded: true,
            chromeExpanded: false,
            floating: true,
            transientVisible: true,
          ),
          isTrue,
        );
        expect(
          bottomBarVisible(
            hasEverLoaded: true,
            chromeExpanded: true,
            floating: true,
            transientVisible: false,
          ),
          isFalse,
        );
        // 挤压态照旧随 chromeExpanded；未冷加载恒不画。
        expect(
          bottomBarVisible(
            hasEverLoaded: true,
            chromeExpanded: false,
            floating: false,
            transientVisible: true,
          ),
          isFalse,
        );
        expect(
          bottomBarVisible(
            hasEverLoaded: false,
            chromeExpanded: true,
            floating: true,
            transientVisible: true,
          ),
          isFalse,
        );
      },
    );

    test('autoHide millis: default 3000, clamps to 1000..10000', () {
      expect(kDefaultAutoHideChromeMillis, 3000);
      expect(normalizeAutoHideChromeMillis(3000), 3000);
      expect(normalizeAutoHideChromeMillis(0), 1000);
      expect(normalizeAutoHideChromeMillis(500), 1000);
      expect(normalizeAutoHideChromeMillis(99999), 10000);
      expect(normalizeAutoHideChromeMillis(5000), 5000);
    });
  });

  group('floating chrome defaults on (top progress + bottom bar float)', () {
    setUp(() => ReaderFushiSource.readerSettings = null);
    tearDown(() => ReaderFushiSource.readerSettings = null);

    test('topProgressFloating defaults true; autoHide defaults 3000', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      MediaSource.setDatabase(db);

      final source = ReaderFushiSource.instance;
      await MediaSource.reloadSharedPreferences();

      expect(source.topProgressFloating, isTrue);
      expect(source.autoHideChromeMillis, 3000);
    });

    test(
      'topProgressFloating round-trips through per-reader ReaderSettings',
      () async {
        final db = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        MediaSource.setDatabase(db);

        final source = ReaderFushiSource.instance;
        await MediaSource.reloadSharedPreferences();

        final ReaderSettings perBook = ReaderSettings(db);
        await perBook.refreshFromDb();
        ReaderFushiSource.readerSettings = perBook;

        // 默认悬浮开启；toggle 一次落到关闭并持久化。
        expect(source.topProgressFloating, isTrue);
        source.toggleTopProgressFloating();
        await Future<void>.delayed(Duration.zero);
        expect(perBook.topProgressFloating, isFalse);
        expect(source.topProgressFloating, isFalse);
        expect(
          await db.getPref('src:reader_fushi:top_progress_floating'),
          'false',
        );
      },
    );

    test(
      'autoHideChromeMillis round-trips + normalizes a bad stored value',
      () async {
        final db = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(db.close);
        MediaSource.setDatabase(db);

        final ReaderSettings perBook = ReaderSettings(db);
        await perBook.refreshFromDb();
        ReaderFushiSource.readerSettings = perBook;

        await perBook.setAutoHideChromeMillis(4000);
        expect(perBook.autoHideChromeMillis, 4000);
        expect(
          await db.getPref('src:reader_fushi:auto_hide_chrome_millis'),
          '4000',
        );

        // 越界存值（旧脏数据）读取时归一回区间。
        await db.setPref('src:reader_fushi:auto_hide_chrome_millis', '99999');
        await perBook.refreshFromDb();
        expect(perBook.autoHideChromeMillis, 10000);
      },
    );

    test('two books do not cross-contaminate top floating', () async {
      await _withMultipleDatabaseWarningDisabled(() async {
        final dbA = FushiDatabase.forTesting(NativeDatabase.memory());
        final dbB = FushiDatabase.forTesting(NativeDatabase.memory());
        addTearDown(dbA.close);
        addTearDown(dbB.close);

        final ReaderSettings bookA = ReaderSettings(dbA);
        final ReaderSettings bookB = ReaderSettings(dbB);
        await bookA.refreshFromDb();
        await bookB.refreshFromDb();

        // 两本书默认都悬浮开启；bookA 关掉不得影响 bookB。
        await bookA.toggleTopProgressFloating();
        expect(bookA.topProgressFloating, isFalse);
        expect(
          bookB.topProgressFloating,
          isTrue,
          reason: 'per-reader 偏好不得跨书泄漏',
        );
      });
    });
  });

  group('source-scan structural guards (TODO-975)', () {
    final String src = readReaderPageSource();

    test('reserve truth source: _readerTopOffset uses _topProgressReserve', () {
      // 按项断言而不是钉整行字面串：BUG-2166 批给桌面 ッツ 顶栏加了
      // _desktopHeaderReserve，四项相加后 formatter 折了行，单行串就永远对不上。
      // 顺手把新项也纳入守卫——否则谁把它从 _readerTopOffset 里删掉都没人管。
      final String topOffset = _slice(
        src,
        '  double get _readerTopOffset =>',
        '  double get _readerBottomReserve =>',
      );
      // macOS 那条 28pt 自绘拖拽带（BUG-1343）随「macOS 改用应用级 MD3 顶栏」
      // 删除，顶部预留不再含 _macosWindowTitlebarInset；派生 getter 本身仍是
      // 唯一真相源（关掉进度 / 桌面顶栏挤压都靠它回收空白）。
      for (final String term in <String>[
        '_viewport.topInset',
        '_topProgressReserve',
        '_desktopHeaderReserve',
      ]) {
        expect(
          topOffset.contains(term),
          isTrue,
          reason:
              '顶部预留必须经派生 getter（关进度回收空白 / 桌面顶栏挤压）：'
              '缺 $term',
        );
      }
      expect(
        src.contains(
          '_readerBottomReserve => _bottomChromeReserve + _statusFooterBand;',
        ),
        isTrue,
        reason: '底栏预留必须经派生 getter（悬浮归零 + 状态行底部带），单一真相源',
      );
    });

    test('floating reveal/hide does NOT re-anchor (悬浮显隐不改预留高)', () {
      final String reveal = _slice(
        src,
        '  bool _handleFloatingChromeReveal() {',
        '  /// TODO-693:',
      );
      expect(reveal.contains('_chromeTransientVisible'), isTrue);
      expect(
        reveal.contains('_armChromeAutoHide'),
        isFalse,
        reason: '用户 2026-09-14：点出来的栏不自动收起，只有下一次点击能关掉它',
      );
      expect(
        reveal.contains('_reanchor') || reveal.contains('_applyChromeInsets'),
        isFalse,
        reason: '悬浮唤出/收起只改 transient 旗，不改预留高 → 绝不重锚/重下 inset',
      );
    });

    test('reserve-changing chrome prefs go through the re-anchor channel', () {
      expect(
        src.contains('chromeReanchor: ()'),
        isTrue,
        reason: '改预留高的 chrome 偏好必须注册 onChromeReanchorLive 重锚通道',
      );
      expect(
        src.contains('_applyChromeInsetsAndReanchor'),
        isTrue,
        reason: '重锚通道必须重下 inset + 复用样式重锚保住连续模式滚动位置',
      );
    });

    test('auto-hide timer is cancelled in dispose (no leak)', () {
      expect(src.contains('_chromeAutoHideTimer?.cancel()'), isTrue);
    });
  });

  group('BUG-969: 120Hz 设置抽屉滚动/拖动帧率', () {
    test('pill blur 真值表：抽屉遮挡时跳过 blur，其余不变', () {
      expect(
        topProgressPillShowsBlur(floating: true, obscured: false),
        isTrue,
        reason: '正常阅读时悬浮 pill 照常毛玻璃',
      );
      expect(
        topProgressPillShowsBlur(floating: true, obscured: true),
        isFalse,
        reason:
            '设置抽屉开着时 pill 在 scrim 下，blur 不可见但每帧照付 '
            'saveLayer+高斯回读 → 必须跳过',
      );
      expect(
        topProgressPillShowsBlur(floating: false, obscured: false),
        isFalse,
      );
      expect(
        topProgressPillShowsBlur(floating: false, obscured: true),
        isFalse,
      );
    });

    test(
      'source guard: pill 的 BackdropFilter 必须经 topProgressPillShowsBlur 门控',
      () {
        final String src = readReaderPageSource();
        expect(
          src.contains('topProgressPillShowsBlur('),
          isTrue,
          reason: 'pill 的 blur 分支必须走纯函数门控（真值表可测），不得裸挂 BackdropFilter',
        );
        expect(
          src.contains('obscured: _appearanceSheetOpen'),
          isTrue,
          reason: '遮挡信号必须取自快速设置抽屉的重入守卫旗 _appearanceSheetOpen',
        );
      },
    );

    test('source guard: onSettingsChangedLive 必须经 CoalescedAsyncRunner 合并', () {
      final String src = readReaderPageSource();
      expect(
        src.contains('_liveSettingsRunner.trigger()'),
        isTrue,
        reason:
            '拖 slider 每 tick 直跑「CSS 注入+重锚+整页 setState」会一次拖动上百趟 '
            'WebView 往返（BUG-969 根因），必须经合并执行器收敛',
      );
      // 格式无关：tall style 会把 `CoalescedAsyncRunner(() async {` 折成
      // `CoalescedAsyncRunner(` + 换行 + `() async {`，判据只钉
      // 「runner 直接持有异步动作闭包」。
      expect(
        RegExp(r'CoalescedAsyncRunner\(\s*\(\)\s*async\s*\{').hasMatch(src),
        isTrue,
        reason: '合并动作本体（错误处理/tap-gate/setState）必须收在 runner 内',
      );
    });
  });

  group('first-load chrome inset re-apply (BUG-467 regression)', () {
    // 回归——TODO-975 把底栏预留 _bottomChromeReserve 门控进 `_hasEverLoaded &&
    // _showChrome`，但初始 WebView HTML 在 _hasEverLoaded=false 时求 chromeBottomInset
    // → 漏底栏高；内容就绪后从未补下 chrome insets → 竖排正文画进底栏（「文字去到底栏」）。
    // 修复=在每个内容首次就绪落点补 _reapplyChromeInsetsAfterFirstLoad()→_applyChromeInsets。
    final String src = readReaderPageSource();

    test('_reapplyChromeInsetsAfterFirstLoad exists and re-pushes insets', () {
      expect(
        src.contains('void _reapplyChromeInsetsAfterFirstLoad()'),
        isTrue,
        reason: 'BUG-467：必须有「内容首次就绪补下 chrome insets」的辅助方法',
      );
      final String body = _slice(
        src,
        'void _reapplyChromeInsetsAfterFirstLoad() {',
        '  /// TODO-975：预留高发生变化',
      );
      expect(
        body.contains('_applyChromeInsets()'),
        isTrue,
        reason: '辅助方法必须真重下 chrome insets（喂 WebView 此刻已正确的底栏预留）',
      );
    });

    test('all three content-ready flip points re-apply insets', () {
      // _hasEverLoaded 翻 true 的真实内容落点都必须补发，否则首屏底栏漏预留复活。
      final int calls = RegExp(
        r'_reapplyChromeInsetsAfterFirstLoad\(\)',
      ).allMatches(src).length;
      // 1 处定义体内不调用自身 + 3 处调用点（onRestoreComplete 正常/兜底 + spreadReady）。
      expect(
        calls,
        greaterThanOrEqualTo(3),
        reason:
            'BUG-467：onRestoreComplete 正常路径 + 兜底超时 + spreadReady 三处'
            '都必须在 _hasEverLoaded 翻 true 后补下 chrome insets',
      );
    });
  });
}

Future<T> _withMultipleDatabaseWarningDisabled<T>(
  Future<T> Function() body,
) async {
  final bool previous = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  try {
    return await body();
  } finally {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = previous;
  }
}

String _slice(String source, String start, String end) {
  final int s = source.indexOf(start);
  expect(s, isNonNegative, reason: 'Missing start: $start');
  final int e = source.indexOf(end, s + start.length);
  expect(e, isNonNegative, reason: 'Missing end: $end');
  return source.substring(s, e);
}
