import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import 'reader_fushi_page_source_corpus.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/source_guard.dart';

class _BarrierTapAppModel extends AppModel {
  _BarrierTapAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _BarrierTapAppModelTheme();
  }

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];

  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    fakeLookup,
  );

  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _BarrierTapAppModelPrefs
            ? prefsRepo
            : _BarrierTapAppModelPrefs(prefsRepo),
      );
}

/// [_BarrierTapAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _BarrierTapAppModelPrefs extends PreferencesRepository {
  _BarrierTapAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  double get popupMaxHeight => 360;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;
}

/// [_BarrierTapAppModel] 覆写的 [ThemeNotifier] 成员。
class _BarrierTapAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class _RecordingHostPage extends BaseSourcePage {
  const _RecordingHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<_RecordingHostPage> createState() =>
      _RecordingHostPageState();
}

class _RecordingHostPageState extends BaseSourcePageState<_RecordingHostPage> {
  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.other;

  // 测试宿主不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  // 测试宿主不因查词暂停播放，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  final List<Offset> barrierTaps = <Offset>[];

  @override
  void onDismissBarrierTap(Offset globalPos) {
    barrierTaps.add(globalPos);
    // Do NOT call super: only assert the hook receives the global position.
  }

  Future<void> topSearch(String term) {
    prunePopupStack(0);
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(40, 40, 8, 8),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: SizedBox.expand()),
        buildDictionary(),
      ],
    );
  }
}

class _DefaultHostPage extends BaseSourcePage {
  const _DefaultHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<_DefaultHostPage> createState() =>
      _DefaultHostPageState();
}

class _DefaultHostPageState extends BaseSourcePageState<_DefaultHostPage> {
  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.other;

  // 测试宿主不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  // 测试宿主不因查词暂停播放，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  Future<void> topSearch(String term) {
    prunePopupStack(0);
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(40, 40, 8, 8),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: SizedBox.expand()),
        buildDictionary(),
      ],
    );
  }
}

Widget _wrap({required AppModel appModel, required Widget child}) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (context, c) => c ?? const SizedBox.shrink(),
        home: Scaffold(body: child),
      ),
    ),
  );
}

const Offset _bareBarrierPoint = Offset(740, 560);

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUpAll(installFakeInAppWebViewPlatform);
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('behaviour: barrier onTapUp -> onDismissBarrierTap hook', () {
    testWidgets('forwards the global pointer position to the override', (
      WidgetTester tester,
    ) async {
      final appModel = _BarrierTapAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      final hostKey = GlobalKey<_RecordingHostPageState>();
      await tester.pumpWidget(
        _wrap(
          appModel: appModel,
          child: _RecordingHostPage(key: hostKey),
        ),
      );
      await tester.pump();
      await tester.pump();

      final host = hostKey.currentState!;
      await host.topSearch('first');
      await tester.pump();
      expect(host.debugPopupStack, hasLength(1));
      expect(host.dictionaryPopupShown, isTrue);

      await tester.tapAt(_bareBarrierPoint);
      await tester.pump();

      expect(
        host.barrierTaps,
        hasLength(1),
        reason: 'a tap on the bare barrier must invoke onDismissBarrierTap',
      );
      expect(
        host.barrierTaps.single,
        _bareBarrierPoint,
        reason:
            'the hook receives the GLOBAL pointer position so reader can '
            'globalToLocal it onto the WebView (TODO-1027)',
      );
    });

    testWidgets(
      'default override (video/home/audiobook parity) still clears the whole '
      'stack, hidden warm slot survives',
      (WidgetTester tester) async {
        final appModel = _BarrierTapAppModel();
        await ensureMemoryPrefs(appModel, tester: tester);
        final hostKey = GlobalKey<_DefaultHostPageState>();
        await tester.pumpWidget(
          _wrap(
            appModel: appModel,
            child: _DefaultHostPage(key: hostKey),
          ),
        );
        await tester.pump();
        await tester.pump();

        final host = hostKey.currentState!;
        await host.topSearch('first');
        await tester.pump();
        expect(host.dictionaryPopupShown, isTrue);

        await tester.tapAt(_bareBarrierPoint);
        await tester.pump();

        expect(
          host.dictionaryPopupShown,
          isFalse,
          reason:
              'default onDismissBarrierTap=clearDictionaryResult, '
              'tap-blank closes the visible stack (unchanged for non-reader)',
        );
        expect(
          host.debugPopupStack,
          hasLength(1),
          reason: 'the hidden warm slot survives (BUG-092)',
        );
        expect(host.debugPopupStack.single.visible, isFalse);
        expect(host.debugPopupStack.single.isWarmSlot, isTrue);
      },
    );
  });

  group('source guard: base barrier wiring', () {
    final String base = File(
      'lib/src/pages/base_source_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test(
      'barrier forwards onTapUp.globalPosition to onDismissBarrierTap, not a '
      'hardcoded onTap: clearDictionaryResult',
      () {
        // BUG-1757 起 barrier 手势收口进 LookupDismissBarrier 原语：宿主接钩子，
        // onTapUp + 坐标转发在原语里。守的语义（必须带全局坐标、不能是无参硬编码
        // onTap）没变，只是判据分两处。
        expect(
          base.contains('LookupDismissBarrier('),
          isTrue,
          reason: 'the barrier must go through the shared primitive',
        );
        expect(
          base.contains('onTapDismiss: onDismissBarrierTap'),
          isTrue,
          reason: 'the host must hand its overridable hook to the primitive',
        );
        final String barrier = File(
          'lib/src/utils/misc/lookup_dismiss_barrier.dart',
        ).readAsStringSync();
        expect(barrier.contains('onTapUp:'), isTrue);
        expect(
          barrier.contains('widget.onTapDismiss(d.globalPosition)'),
          isTrue,
          reason: 'the primitive forwards the GLOBAL position',
        );
        expect(
          base.contains('onTap: clearDictionaryResult'),
          isFalse,
          reason:
              'the barrier must NOT hardcode onTap: clearDictionaryResult '
              '(reader overrides the hook to forward taps to lookup)',
        );
      },
    );

    test('onDismissBarrierTap default still clears the whole stack', () {
      expect(
        base.contains(
          'void onDismissBarrierTap(Offset globalPos) => clearDictionaryResult();',
        ),
        isTrue,
        reason: 'default keeps video/home/audiobook "tap blank closes stack"',
      );
    });
  });

  group('source guard: reader override + onTapEmpty', () {
    final String corpus = readReaderPageSource();

    test('reader overrides onDismissBarrierTap and forwards the tap to lookup '
        'via globalToLocal + _selectTextAt', () {
      final int idx = corpus.indexOf(
        'void onDismissBarrierTap(Offset globalPos)',
      );
      expect(
        idx,
        greaterThan(0),
        reason: 'reader must override the barrier-tap hook (TODO-1027)',
      );
      final String body = methodBody(
        corpus,
        'void onDismissBarrierTap(Offset globalPos)',
      );
      // BUG-6783：全屏歌词动画盖着时歌词 WebView 停在屏外，落点必须先交给动画判，
      // 不能按屏幕坐标去看不见的页面上取词；取词面此时也为 null（悬停等同一出口）。
      final int visualizer = body.indexOf('if (_lyrics.visualizerShown) {');
      expect(visualizer, greaterThan(0));
      expect(visualizer, lessThan(body.indexOf('_surfaceWebViewKey')));
      expect(body, contains('_lyrics.visualizerLookup.lookupAt(globalPos)'));
      expect(
        RegExp(
          r'get _surfaceController =>\s*_lyrics\.visualizerShown\s*\? null',
        ).hasMatch(corpus),
        isTrue,
      );
      // 歌词覆盖层（独立 WebView）在场时用户点的是歌词文档：钥匙走
      // _surfaceWebViewKey（歌词态 → 歌词 WebView，否则 → 正文 _webViewKey）。
      // dart format 可能在 `?.` 前断行，比对时去空白。
      expect(
        body
            .replaceAll(RegExp(r'\s+'), '')
            .contains('_surfaceWebViewKey.currentContext?.findRenderObject()'),
        isTrue,
        reason: 'reader must map global -> WebView local via its RenderBox',
      );
      expect(
        RegExp(
          r'GlobalKey get _surfaceWebViewKey =>\s*'
          r'_lyrics\.mode \? _lyrics\.webViewKey : _webViewKey;',
        ).hasMatch(corpus),
        isTrue,
        reason: 'outside lyrics mode the surface key must be the body WebView',
      );
      expect(body.contains('obj.globalToLocal(globalPos)'), isTrue);
      expect(
        body.contains('_selectTextAt(local.dx, local.dy)'),
        isTrue,
        reason:
            'real tap path (fromHover:false): word->lookup, blank->onTapEmpty',
      );
      expect(
        body.contains('clearDictionaryResult();'),
        isTrue,
        reason: 'RenderBox-unavailable fallback still closes (no crash)',
      );
      // GitHub #3088: with "Look up words on tap" off, a tap outside the popup
      // only closes it -- it must not reach _selectTextAt (which would look up
      // the word under the finger). Lyrics overlay taps keep their own meaning.
      final int toggleGuard = body.indexOf(
        'if (!_lyrics.mode && !ReaderFushiSource.instance.highlightOnTap) {',
      );
      expect(toggleGuard, greaterThan(0));
      expect(
        toggleGuard,
        lessThan(body.indexOf('_selectTextAt(local.dx, local.dy)')),
        reason: 'tap-lookup-off guard must run before the lookup forward',
      );
      expect(
        body.substring(toggleGuard, body.indexOf('return;', toggleGuard)),
        contains('clearDictionaryResult();'),
      );
    });

    test('reader onTapEmpty clears the stack when a popup is visible', () {
      // 正文 WebView 与歌词覆盖层 WebView 各落地一个 onTapEmpty（各自 router 的 switch）：
      // 两个都必须在有可见弹窗时关栈。歌词那个经 _lyricsTapEmptyConsumed() 收口。
      final List<int> handlers = <int>[];
      for (
        int i = corpus.indexOf('case ReaderTapEmpty()');
        i >= 0;
        i = corpus.indexOf('case ReaderTapEmpty()', i + 1)
      ) {
        handlers.add(i);
      }
      expect(handlers, isNotEmpty);
      final int helperIdx = corpus.indexOf('bool _lyricsTapEmptyConsumed() {');
      final String helper = helperIdx < 0
          ? ''
          : corpus.substring(helperIdx, helperIdx + 400);
      bool sawBodyHandler = false;
      for (final int idx in handlers) {
        final String body = corpus.substring(idx, idx + 700);
        if (body.contains('lyricsTapEmptyConsumed()')) {
          expect(
            helper.contains('if (isDictionaryShown) {'),
            isTrue,
            reason:
                'lyrics blank tap with a popup visible must close the '
                'stack (TODO-1027)',
          );
          expect(helper.contains('clearDictionaryResult();'), isTrue);
          continue;
        }
        sawBodyHandler = true;
        // 正文 onTapEmpty 委托给 _handleReaderBlankTap（GitHub #3088），弹窗关栈
        // 语义在 helper 体内。
        if (body.contains('_handleReaderBlankTap(')) {
          final int helper = corpus.indexOf('void _handleReaderBlankTap(');
          expect(helper, greaterThan(0));
          final String helperBody = corpus.substring(
            helper,
            corpus.indexOf('\n  }\n', helper),
          );
          expect(
            helperBody.contains('if (isDictionaryShown) {'),
            isTrue,
            reason:
                'barrier-forwarded blank tap (popup visible) must close the '
                'stack, not toggle chrome (TODO-1027)',
          );
          expect(helperBody.contains('clearDictionaryResult();'), isTrue);
          continue;
        }
        expect(
          body.contains('if (isDictionaryShown) {'),
          isTrue,
          reason:
              'barrier-forwarded blank tap (popup visible) must close the '
              'stack, not toggle chrome (TODO-1027)',
        );
        expect(body.contains('clearDictionaryResult();'), isTrue);
      }
      expect(
        sawBodyHandler,
        isTrue,
        reason: 'the body WebView onTapEmpty handler must exist',
      );
    });
  });
}
