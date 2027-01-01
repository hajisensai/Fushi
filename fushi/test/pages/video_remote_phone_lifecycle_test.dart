import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show AdvancedMiningSubmission;
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart'
    show SentenceContextSlot;
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show AdvancedMineFields, MinePopupResult;
import 'package:fushi/src/media/video/video_remote_control_layout.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_models.dart';
import 'package:fushi/src/pages/implementations/video_remote/video_remote_scaffold.dart';
import 'package:fushi/src/pages/implementations/video_remote_page.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_client.dart';
import 'package:fushi_anki/fushi_anki.dart' show MiningRequestOverrides;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// 弹框布局读到的那几项偏好；本机词典查询在遥控页里必须一次都不发生。
class _RemotePageAppModel extends AppModel {
  _RemotePageAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _RemotePageAppModelTheme
        ? theme
        : (_RemotePageAppModelTheme(theme)..onPreferencesLoaded()),
  );

  int localSearches = 0;

  @override
  int get maximumTerms => 10;
  @override
  List<String> get enabledAudioSources => const <String>[];
  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}
  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);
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
    localSearches++;
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _RemotePageAppModelPrefs
            ? prefsRepo
            : _RemotePageAppModelPrefs(prefsRepo),
      );
}

/// [_RemotePageAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _RemotePageAppModelPrefs extends PreferencesRepository {
  _RemotePageAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 360;

  @override
  double get popupMaxHeight => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;
}

/// [_RemotePageAppModel] 覆写的 [ThemeNotifier] 成员。
class _RemotePageAppModelTheme extends ThemeNotifier {
  _RemotePageAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

void main() {
  // 「制卡后行为」读阅读器来源偏好：每条用例接一份内存库。
  declareMemoryMediaSourceDb();
  // V-B4：明文地址拿凭据前要当场 ping 核对 hostId；这些用例的对端是 MockClient，
  // 把身份核对视为通过。
  setUp(() {
    resetInterconnectRaceCache();
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl candidate, String? hostId) async => true;
  });
  tearDown(() {
    debugInterconnectAddressProbeOverride = null;
    resetInterconnectRaceCache();
  });
  setUpAll(installFakeInAppWebViewPlatform);
  const FushiClientUrl peer = FushiClientUrl(
    url: 'http://phone-test:8765',
    hostId: 'phone-test',
    token: 'paired-token',
  );
  late FushiDatabase database;
  late SyncRepository repository;
  late _PhoneHost host;
  late _RemotePageAppModel appModel;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    repository = SyncRepository(database);
    await repository.setFushiClientUrls(<FushiClientUrl>[peer]);
    host = _PhoneHost();
    appModel = _RemotePageAppModel();
    // 初始化完成后的宿主：查词弹框读主题 / 书库根目录 / 已装载的词典仓库。
    wireMemoryHost(appModel, await openMemoryHost());
    await ensureMemoryDictionaries(appModel);
  });
  tearDown(() async => database.close());

  VideoRemotePageState page(WidgetTester tester) =>
      tester.state<VideoRemotePageState>(find.byType(VideoRemotePage));

  int count(String operation) =>
      host.operations.where((String op) => op == operation).length;

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appProvider.overrideWith((Ref ref) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            home: VideoRemotePage(
              repository: repository,
              peer: peer,
              hostKey: peer.hostId ?? '',
              httpClient: host.client,
            ),
          ),
        ),
      ),
    );
    await _wait(tester, () => page(tester).rows.isNotEmpty);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    host.releaseEvents();
    await _flush(tester);
    host.client.close();
  }

  group('episode / subtitle track / volume (feedback SS9coDLqrd)', () {
    testWidgets('an older computer without capabilities greys the controls', (
      WidgetTester tester,
    ) async {
      await open(tester);
      final VideoRemotePageState state = page(tester);
      expect(state.capabilities, isEmpty);
      for (final VideoRemoteControlItem item in <VideoRemoteControlItem>[
        VideoRemoteControlItem.episodes,
        VideoRemoteControlItem.subtitleTrack,
        VideoRemoteControlItem.volume,
      ]) {
        expect(state.controlEnabled(item), isFalse, reason: item.name);
      }
      expect(state.controlEnabled(VideoRemoteControlItem.playPause), isTrue);
      await close(tester);
    });

    testWidgets('a single video keeps the episode control greyed', (
      WidgetTester tester,
    ) async {
      host.capabilities = const <String>[
        'volume',
        'episodes',
        'subtitleTracks',
      ];
      host.episodeCount = 1;
      await open(tester);
      final VideoRemotePageState state = page(tester);
      expect(state.controlEnabled(VideoRemoteControlItem.episodes), isFalse);
      expect(state.controlEnabled(VideoRemoteControlItem.volume), isTrue);
      expect(
        state.controlEnabled(VideoRemoteControlItem.subtitleTrack),
        isTrue,
      );
      await close(tester);
    });

    testWidgets(
      'on demand: picking a library video asks the computer to play it',
      (WidgetTester tester) async {
        host.capabilities = const <String>['openVideo'];
        await open(tester);
        expect(page(tester).canPickVideo, isTrue);
        // 顶栏按宽度排布要在新按钮出现后的下一帧重新测宽。
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('video-remote-pick-video')),
          findsOneWidget,
        );
        unawaited(page(tester).pickVideo());
        await tester.pumpAndSettle();
        expect(host.libraryQueries.single['offset'], 0);
        expect(find.text('Other book'), findsOneWidget);
        await tester.tap(find.text('Other book'));
        await _wait(tester, () => host.openedVideos.isNotEmpty);
        expect(host.openedVideos.single['bookUid'], 'other-book');
        expect(host.openedVideos.single['requestId'], isA<String>());
        await close(tester);
      },
    );

    testWidgets('on demand: re-picking the playing video sends nothing', (
      WidgetTester tester,
    ) async {
      host.capabilities = const <String>['openVideo'];
      await open(tester);
      unawaited(page(tester).pickVideo());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Shared book'));
      await tester.pumpAndSettle();
      await _flush(tester);
      expect(host.openedVideos, isEmpty);
      await close(tester);
    });

    testWidgets('on demand: an older computer shows no pick button', (
      WidgetTester tester,
    ) async {
      await open(tester);
      expect(page(tester).canPickVideo, isFalse);
      expect(
        find.byKey(const ValueKey<String>('video-remote-pick-video')),
        findsNothing,
      );
      await page(tester).pickVideo();
      expect(host.libraryQueries, isEmpty);
      await close(tester);
    });

    testWidgets('picking an episode sends the episode command', (
      WidgetTester tester,
    ) async {
      host.capabilities = const <String>['episodes'];
      host.episodeCount = 3;
      await open(tester);
      expect(
        page(tester).controlEnabled(VideoRemoteControlItem.episodes),
        isTrue,
      );
      unawaited(page(tester).pickEpisode());
      await tester.pumpAndSettle();
      expect(find.text('Episode title 2'), findsOneWidget);
      await tester.tap(find.text('Episode title 2'));
      await _wait(tester, () => host.commands.isNotEmpty);
      expect(host.commands.single['action'], 'episode');
      expect(host.commands.single['episodeIndex'], 2);
      expect(host.commands.single['sessionId'], 'episode-0');
      await close(tester);
    });

    testWidgets('choosing the current episode sends nothing', (
      WidgetTester tester,
    ) async {
      host.capabilities = const <String>['episodes'];
      host.episodeCount = 2;
      await open(tester);
      unawaited(page(tester).pickEpisode());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Episode title 0'));
      await tester.pumpAndSettle();
      await _flush(tester);
      expect(host.commands, isEmpty);
      await close(tester);
    });

    testWidgets(
      'subtitle picker turns subtitles off; unselectable rows stay inert',
      (WidgetTester tester) async {
        host.capabilities = const <String>['subtitleTracks'];
        await open(tester);
        unawaited(page(tester).pickSubtitleTrack());
        await tester.pumpAndSettle();
        expect(find.text('Japanese'), findsOneWidget);
        await tester.tap(find.text('Bitmap'));
        await tester.pumpAndSettle();
        await _flush(tester);
        expect(host.commands, isEmpty);
        await tester.tap(find.text(t.video_subtitle_off));
        await _wait(tester, () => host.commands.isNotEmpty);
        expect(host.commands.single['action'], 'subtitleTrack');
        expect(host.commands.single.containsKey('trackId'), isTrue);
        expect(host.commands.single['trackId'], isNull);
        await close(tester);
      },
    );

    testWidgets('volume sends the clamped value and shows the host volume', (
      WidgetTester tester,
    ) async {
      host.capabilities = const <String>['volume'];
      await open(tester);
      expect(page(tester).volume, 70);
      await page(tester).setVolume(140);
      expect(host.commands.single['action'], 'volume');
      expect(host.commands.single['volume'], 100);
      await close(tester);
    });

    testWidgets('an action_unsupported answer is shown as an update hint', (
      WidgetTester tester,
    ) async {
      expect(
        videoRemoteErrorText(const VideoRemoteError('action_unsupported')),
        t.video_remote_error_action_unsupported,
      );
    });
  });

  testWidgets(
    'history lookup confirms a different episode despite identical text and time',
    (WidgetTester tester) async {
      await open(tester);
      unawaited(page(tester).setFavoritesAllVideos(true));
      await _wait(tester, () => page(tester).favorites.isNotEmpty);
      unawaited(
        page(tester).openFavorite(page(tester).favorites.single, lookup: true),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(host.lookups, isEmpty);
      await tester.tap(find.widgetWithText(TextButton, t.cancel));
      await tester.pumpAndSettle();
      expect(host.operations, isNot(contains('openFavorite')));
      await close(tester);
    },
  );

  testWidgets(
    'history lookup waits for the target player event after route replacement',
    (WidgetTester tester) async {
      await open(tester);
      unawaited(page(tester).setFavoritesAllVideos(true));
      await _wait(tester, () => page(tester).favorites.isNotEmpty);
      unawaited(
        page(tester).openFavorite(page(tester).favorites.single, lookup: true),
      );
      await tester.pumpAndSettle();
      // 「打开收藏」走共享确认框（showFushiConfirmDialog），确认键文案是「播放」。
      await tester.tap(find.text(t.play).last);
      await _wait(tester, () => host.operations.contains('openFavorite'));
      await _flush(tester);
      expect(host.lookups, isEmpty);
      expect(find.text(t.video_remote_waiting), findsWidgets);
      host.publish(available: true, section: 1);
      await _wait(tester, () => host.lookups.isNotEmpty);
      expect(host.lookups.single['sessionId'], 'episode-1');
      expect(host.lookups.single['cueId'], 'cue-1');
      await close(tester);
    },
  );

  testWidgets(
    'background closes the lookup popup, ends the lookup and resume waits for disconnect',
    (WidgetTester tester) async {
      await open(tester);
      unawaited(page(tester).openLookup(page(tester).rows.first, 0));
      await _wait(tester, () => page(tester).lookupOpen);
      expect(host.lookups, hasLength(1));
      expect(host.operations, contains('dictionary'));
      expect(appModel.localSearches, 0);
      host.disconnectGate = Completer<void>();
      final int snapshots = count('snapshot');
      // iOS control centre / banners only reach `inactive`: keep the lease.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _flush(tester);
      expect(count('disconnect'), 0);
      expect(page(tester).lookupOpen, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _wait(tester, () => count('disconnect') > 0);
      await _flush(tester);
      expect(page(tester).lookupOpen, isFalse);
      // The lookup context ends (the computer resumes only its own pause)
      // before the lease is released.
      expect(host.ended, <String>['lookup-1']);
      expect(
        host.operations.lastIndexOf('lookupEnd'),
        lessThan(host.operations.lastIndexOf('disconnect')),
      );
      expect(count('disconnect'), 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _flush(tester);
      expect(count('snapshot'), snapshots);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flush(tester);
      expect(count('disconnect'), 1);
      expect(count('snapshot'), snapshots);
      host.disconnectGate!.complete();
      await _wait(tester, () => count('snapshot') > snapshots);
      expect(host.operations, isNot(contains('mine')));
      await close(tester);
    },
  );

  testWidgets(
    'the lookup context lives as long as the popup stack and follows the tapped line',
    (WidgetTester tester) async {
      host.dualTrack = true;
      await open(tester);
      final VideoRemotePageState state = page(tester);
      unawaited(state.openLookup(state.rows[1], 0));
      await _wait(tester, () => state.lookupOpen);
      expect(host.lookups.single['cueId'], 'primary-1');
      // Same line again: the context is reused, the computer is not re-paused.
      unawaited(state.openLookup(state.rows[1], 2));
      await _wait(tester, () => count('dictionary') >= 2);
      await _flush(tester);
      expect(count('lookupBegin'), 1);
      // Another line while open: one lookupBegin that names the context it
      // replaces, so the computer hands its pause over. No lookupEnd in
      // between: that would resume the video for a network round trip.
      unawaited(state.openLookup(state.rows[2], 0));
      await _wait(tester, () => count('lookupBegin') == 2);
      expect(host.lookups.last['cueId'], 'primary-2');
      expect(host.lookups.last['replaceContextId'], 'lookup-1');
      expect(host.lookups.first.containsKey('replaceContextId'), isFalse);
      expect(count('lookupEnd'), 0);
      expect(host.ended, isEmpty);
      await _wait(tester, () => state.lookupOpen);
      state.closeLookup();
      await _wait(tester, () => host.ended.isNotEmpty);
      expect(host.ended, <String>['lookup-2']);
      expect(state.lookupOpen, isFalse);
      expect(appModel.localSearches, 0);
      expect(tester.takeException(), isNull);
      await close(tester);
    },
  );

  testWidgets(
    'a refused row switch still ends the context it meant to replace',
    (WidgetTester tester) async {
      host.dualTrack = true;
      await open(tester);
      final VideoRemotePageState state = page(tester);
      unawaited(state.openLookup(state.rows[1], 0));
      await _wait(tester, () => state.lookupOpen);
      // The computer refuses the switch (e.g. the subtitles changed): the old
      // context is still open there and must not keep the video paused.
      host.lookupBeginError = 'subtitles_changed';
      unawaited(state.openLookup(state.rows[2], 0));
      await _wait(tester, () => host.ended.isNotEmpty);
      expect(host.lookups.last['replaceContextId'], 'lookup-1');
      expect(host.ended, <String>['lookup-1']);
      expect(tester.takeException(), isNull);
      await close(tester);
    },
  );

  testWidgets(
    'the looked-up word is highlighted in its line until the popup stack closes',
    (WidgetTester tester) async {
      host.dictionaryMatch = 6; // 'Shared'
      await open(tester);
      final VideoRemotePageState state = page(tester);
      expect(state.lookupHighlight, isNull);
      unawaited(
        state.openLookup(
          state.rows.first,
          0,
          anchor: const Rect.fromLTWH(20, 300, 120, 30),
        ),
      );
      await _wait(tester, () => state.lookupHighlight != null);
      final VideoRemoteLookupHighlight highlight = state.lookupHighlight!;
      expect(highlight.surface, VideoRemoteLookupSurface.transcript);
      expect(highlight.id, 'cue-0');
      expect(highlight.graphemeStart, 0);
      expect(highlight.graphemeCount, 6);
      // The transcript row draws it; the page stops swiping while it is open.
      expect(
        find.byKey(
          const ValueKey<String>('subtitle-transcript-lookup-highlight'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<VideoRemoteScaffold>(find.byType(VideoRemoteScaffold))
            .pageSwipeEnabled,
        isFalse,
      );
      state.closeLookup();
      await _flush(tester);
      expect(state.lookupOpen, isFalse);
      expect(state.lookupHighlight, isNull);
      expect(
        find.byKey(
          const ValueKey<String>('subtitle-transcript-lookup-highlight'),
        ),
        findsNothing,
      );
      expect(
        tester
            .widget<VideoRemoteScaffold>(find.byType(VideoRemoteScaffold))
            .pageSwipeEnabled,
        isTrue,
      );

      // A miss (no entries) does not highlight anything.
      host.dictionaryMatch = 0;
      unawaited(state.openLookup(state.rows.first, 7));
      await _wait(tester, () => count('dictionary') >= 2);
      await _flush(tester);
      expect(state.lookupHighlight, isNull);
      state.closeLookup();
      await _flush(tester);

      // Backgrounding closes the stack and the highlight with it.
      host.dictionaryMatch = 6;
      unawaited(state.openLookup(state.rows.first, 0));
      await _wait(tester, () => state.lookupHighlight != null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _wait(tester, () => count('disconnect') > 0);
      await _flush(tester);
      expect(state.lookupHighlight, isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flush(tester);
      await close(tester);
    },
  );

  testWidgets('an advanced card is frozen on the computer at submission', (
    WidgetTester tester,
  ) async {
    host.capabilities = const <String>['mineFreeze'];
    await open(tester);
    final VideoRemotePageState state = page(tester);
    unawaited(state.openLookup(state.rows.first, 0));
    await _wait(tester, () => state.lookupOpen);
    final AdvancedMiningSubmission submission = state.createMiningHandoff(
      () => false,
    )..begin(const MiningRequestOverrides());
    state.closeLookup();
    await _wait(tester, () => host.ended.isNotEmpty);
    await tester.runAsync(
      () => state.onMineEntry(
        AdvancedMineFields(<String, String>{'expression': '猫'}, submission),
      ),
    );
    expect(host.mines.single, containsPair('contextId', 'lookup-1'));
    expect(host.mines.single, containsPair('frozenId', 'frozen-1'));
    // 冻结先到，结束查词排在后面。
    expect(
      host.operations.indexOf('lookupContext'),
      lessThan(host.operations.indexOf('lookupEnd')),
    );
    await close(tester);
  });

  testWidgets('mining goes to the computer bound to the lookup context', (
    WidgetTester tester,
  ) async {
    await open(tester);
    final VideoRemotePageState state = page(tester);
    unawaited(state.openLookup(state.rows.first, 0));
    await _wait(
      tester,
      () =>
          state.lookupOpen &&
          find
              .byType(DictionaryPopupLayer, skipOffstage: false)
              .evaluate()
              .isNotEmpty,
    );
    // BUG-6307: the copy button used to be drawn with nothing to copy.
    expect(
      await tester
          .widget<DictionaryPopupLayer>(
            find.byType(DictionaryPopupLayer, skipOffstage: false).first,
          )
          .onCopySentence
          ?.call(),
      'Shared sentence',
    );
    late MinePopupResult result;
    await tester.runAsync(() async {
      result = await state.onMineEntry(<String, String>{
        'expression': '猫',
        'reading': 'ねこ',
        'glossary': 'cat',
        'sentence': 'Shared sentence',
      });
    });
    expect(result.queued, isTrue);
    expect(host.mines.single['contextId'], 'lookup-1');
    final Map<String, dynamic> fields =
        host.mines.single['fields'] as Map<String, dynamic>;
    expect(fields['rawFields'], containsPair('expression', '猫'));
    expect(fields['sentence'], 'Shared sentence');
    expect(host.operations, contains('mineStatus'));
    // Local Anki / favorites entry points stay disabled on the phone.
    expect(await state.checkDuplicate('猫', 'ねこ'), isFalse);
    expect(
      await state.onFavoriteEntry(<String, String>{'expression': '猫'}),
      isFalse,
    );
    state.closeLookup();
    await _wait(tester, () => host.ended.isNotEmpty);
    // 普通关栈不带 resume：电脑照常续播它造成的暂停。
    expect(host.endResume, <Object?>[null]);
    await close(tester);
  });

  testWidgets(
    'after mining with "close, keep paused" the lookup ends with resume: false',
    (WidgetTester tester) async {
      // 制卡后「关闭弹窗、不续播」：mineSettlement 收下后先调宿主的
      // dropLookupPauseMark 再关栈（onPop(0) = _popAt(0)）。手机这边的「暂停标记」
      // 在电脑上，所以关栈发的 lookupEnd 要告诉电脑别续播。
      await open(tester);
      final VideoRemotePageState state = page(tester);
      unawaited(state.openLookup(state.rows.first, 0));
      await _wait(tester, () => state.lookupOpen);
      // ignore: invalid_use_of_protected_member
      state.dropLookupPauseMark();
      state.closeLookup();
      await _wait(tester, () => host.ended.isNotEmpty);
      expect(host.ended, <String>['lookup-1']);
      expect(host.endResume, <Object?>[false]);

      // 标记只作用于那一次查词：下一次查词照常续播。
      unawaited(state.openLookup(state.rows.first, 0));
      await _wait(tester, () => state.lookupOpen);
      state.closeLookup();
      await _wait(tester, () => host.ended.length == 2);
      expect(host.endResume, <Object?>[false, null]);
      await close(tester);
    },
  );

  testWidgets(
    'after-mining behaviour follows the video row, not the lookup row',
    (WidgetTester tester) async {
      // 遥控页控制的是电脑上的视频：「制卡后行为」与停靠都听视频那一行。两行设成
      // 不同的值，读到的必须是视频那行（此前宿主没声明模块，落到查词那行）。
      await tester.runAsync(() async {
        await ReaderFushiSource.instance.setAfterMiningPopupAction(
          ModuleId.video,
          AfterMiningPopupAction.close,
        );
        await ReaderFushiSource.instance.setAfterMiningPopupAction(
          ModuleId.lookup,
          AfterMiningPopupAction.keepOpen,
        );
      });
      await open(tester);
      final VideoRemotePageState state = page(tester);
      expect(state.lookupHostModule, ModuleId.video);
      // ignore: invalid_use_of_protected_member
      expect(state.afterMiningPopupAction, AfterMiningPopupAction.close);
      await close(tester);
    },
  );

  testWidgets(
    'adjust-context dialog hooks drive the computer draft of the lookup',
    (WidgetTester tester) async {
      await open(tester);
      final VideoRemotePageState state = page(tester);
      // Before any lookup there is no context to adjust: answer locally.
      late int total;
      await tester.runAsync(() async {
        total = await state.onSetSentenceContextToDraft!(1, 1);
      });
      expect(total, 0);
      expect(host.contexts, isEmpty);

      unawaited(state.openLookup(state.rows.first, 0));
      await _wait(tester, () => state.lookupOpen);
      late Map<String, Object?> preview;
      late bool played;
      await tester.runAsync(() async {
        preview = await state.onSentenceContextPreviewToDraft!();
        total = await state.onSetSentenceContextToDraft!(2, 1);
        await state.onEditSentenceContextText!(
          SentenceContextSlot.prev,
          0,
          'Edited',
        );
        await state.onRemoveSentenceContext!(SentenceContextSlot.next, 0, true);
        played = await state.onPreviewSentenceAudioToDraft!();
        await state.onStopSentenceAudioPreviewToDraft!();
      });
      expect(preview['current'], 'Shared sentence');
      expect(total, 3);
      expect(played, isTrue);
      expect(
        host.contexts.map((Map<String, dynamic> body) => body['action']),
        <String>[
          'preview',
          'set',
          'edit',
          'remove',
          'previewAudio',
          'stopAudio',
        ],
      );
      expect(
        host.contexts.every(
          (Map<String, dynamic> body) =>
              body['contextId'] == 'lookup-1' && body['requestId'] is String,
        ),
        isTrue,
      );
      expect(host.contexts[1], containsPair('prev', 2));
      expect(host.contexts[1], containsPair('next', 1));
      expect(host.contexts[2], containsPair('slot', 'prev'));
      expect(host.contexts[2], containsPair('text', 'Edited'));
      expect(host.contexts[3], containsPair('removed', true));

      // The computer dropped the lookup: the dialog keeps its last preview
      // instead of hanging or throwing.
      host.contextError = 'lookup_expired';
      await tester.runAsync(() async {
        total = await state.onSetSentenceContextToDraft!(3, 3);
        played = await state.onPreviewSentenceAudioToDraft!();
      });
      expect(total, 3);
      expect(played, isFalse);
      expect(tester.takeException(), isNull);
      state.closeLookup();
      await _wait(tester, () => host.ended.isNotEmpty);
      await close(tester);
    },
  );

  testWidgets(
    'dual subtitles highlight and skip along the primary track only',
    (WidgetTester tester) async {
      host.dualTrack = true;
      await open(tester);
      await _wait(tester, () => page(tester).currentRowIndex >= 0);
      final VideoRemotePageState state = page(tester);
      // Rows interleave both tracks; the current line is the primary one.
      expect(state.currentRowIndex, 1);
      expect(state.isPrimaryRow(state.rows[0]), isFalse);
      expect(state.previousRowIndex, -1);
      expect(state.nextRowIndex, 2);
      unawaited(state.nextRow());
      await _wait(tester, () => host.commands.isNotEmpty);
      expect(host.commands.single['cueId'], 'primary-2');
      await close(tester);
    },
  );

  testWidgets(
    'BUG-5935: dual subtitles pair once per subtitle load, not on every host '
    'state push',
    (WidgetTester tester) async {
      host.dualTrack = true;
      await open(tester);
      await _wait(tester, () => page(tester).currentRowIndex >= 0);
      await _wait(tester, () => count('events') > 0);
      // The cue load lands in a setState; build that frame before reading.
      await tester.pump();
      List<VideoRemoteTranscriptLine> lines() => tester
          .widget<VideoRemoteScaffold>(find.byType(VideoRemoteScaffold))
          .lines;
      final List<VideoRemoteTranscriptLine> before = lines();
      // Primary lines only; the secondary line hangs under the one it overlaps.
      expect(before.map((VideoRemoteTranscriptLine l) => l.id), <String>[
        'primary-1',
        'primary-2',
      ]);
      expect(before.first.secondaryText, 'Translated sentence');
      expect(before.last.secondaryText, isNull);

      // The computer pushes playback state about once a second (and on every
      // cue / caret move). Same session and subtitles: the phone must hand
      // the transcript the very same list, not re-pair both tracks and make
      // the list look like a new transcript (row keys dropped, jump-recenter).
      final int polls = count('events');
      host.publish(available: true, section: 0);
      // The page applies the pushed state, then long-polls again.
      await _wait(tester, () => count('events') > polls);
      await tester.pump();
      expect(identical(lines(), before), isTrue);
      await close(tester);
    },
  );

  test('remote errors are localized and never show raw exception text', () {
    expect(
      videoRemoteErrorText(const VideoRemoteError('controller_busy')),
      t.video_remote_error_controller_busy,
    );
    expect(
      videoRemoteErrorText(
        const VideoRemoteError('favorite_source_unavailable', statusCode: 409),
      ),
      t.video_remote_error_favorite_source_unavailable,
    );
    // 新版电脑附上的细分原因按原因说清；不认识的原因（更新版本电脑）退回笼统文案。
    expect(
      videoRemoteErrorText(
        const VideoRemoteError(
          'favorite_source_unavailable',
          statusCode: 404,
          reason: 'peer_offline',
        ),
      ),
      t.video_favorite_peer_offline,
    );
    expect(
      videoRemoteErrorText(
        const VideoRemoteError(
          'favorite_source_unavailable',
          statusCode: 404,
          reason: 'online_source_missing',
        ),
      ),
      t.video_favorite_online_source_missing,
    );
    expect(
      videoRemoteErrorText(
        const VideoRemoteError(
          'favorite_source_unavailable',
          statusCode: 404,
          reason: 'from_the_future',
        ),
      ),
      t.video_remote_error_favorite_source_unavailable,
    );
    expect(
      videoRemoteErrorText(
        const VideoRemoteError('paired_peer_required', statusCode: 403),
      ),
      t.video_remote_error_pairing_rejected,
    );
    expect(
      videoRemoteErrorText(SyncAuthError('Video remote auth rejected')),
      t.video_remote_error_pairing_rejected,
    );
    expect(
      videoRemoteErrorText(
        const VideoRemoteError('brand_new', statusCode: 409),
      ),
      t.video_remote_error_unknown(code: 'brand_new'),
    );
    expect(
      videoRemoteErrorText(const VideoRemoteError('HTTP 404', statusCode: 404)),
      t.video_remote_unsupported,
    );
    expect(
      videoRemoteErrorText(const VideoRemoteError('lookup_cancelled')),
      '',
    );
  });

  testWidgets(
    'episode change during subtitle paging recovers from stale session',
    (WidgetTester tester) async {
      host.rejectFirstSubtitles = true;
      await open(tester);
      expect(
        host.operations.where((String op) => op == 'snapshot').length,
        greaterThanOrEqualTo(2),
      );
      unawaited(page(tester).openLookup(page(tester).rows.first, 0));
      await _wait(tester, () => host.lookups.isNotEmpty);
      expect(host.lookups.single['sessionId'], 'episode-1');
      await close(tester);
    },
  );
}

Future<void> _flush(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 5)),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

/// 等手机端 / 宿主状态到位：只看 [ready]，真实时钟上不按轮数封顶（满载时伪红）。
Future<void> _wait(WidgetTester tester, bool Function() ready) => pumpRealUntil(
  tester,
  ready,
  what: '手机端 / 宿主状态到位（见调用处的条件）',
  realStep: const Duration(milliseconds: 5),
  pumpStep: const Duration(milliseconds: 100),
);

final class _PhoneHost {
  final List<String> operations = <String>[];
  final List<Map<String, dynamic>> lookups = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> commands = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> mines = <Map<String, dynamic>>[];
  final List<String> ended = <String>[];

  /// `lookupEnd` 请求体里的 `resume`（没带 = null）。
  final List<Object?> endResume = <Object?>[];
  final List<Map<String, dynamic>> contexts = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> libraryQueries = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> openedVideos = <Map<String, dynamic>>[];
  String? contextError;

  /// The next `lookupBegin` answers this error code (409) once.
  String? lookupBeginError;
  final List<Completer<http.Response>> _events = <Completer<http.Response>>[];
  late final MockClient client = MockClient(_handle);
  Completer<void>? disconnectGate;
  bool available = true, rejectFirstSubtitles = false, dualTrack = false;

  /// The computer's dictionary matches the first [dictionaryMatch] characters
  /// of the query (0 = no entries).
  int dictionaryMatch = 0;
  int section = 0, revision = 1;

  /// Optional controls the fake computer advertises (empty = an older host
  /// whose snapshot has no `capabilities`).
  List<String> capabilities = const <String>[];
  int episodeCount = 0;

  Map<String, dynamic> get state => <String, dynamic>{
    if (capabilities.isNotEmpty) 'capabilities': capabilities,
    if (capabilities.isNotEmpty) 'episodeCount': episodeCount,
    if (capabilities.isNotEmpty) 'volume': 70,
    'available': available,
    'revision': revision,
    'sessionId': available ? 'episode-$section' : '',
    'subtitleVersion': section + 1,
    'favoriteVersion': 1,
    'identity': 'shared-book',
    'sectionIndex': section,
    'title': 'Episode $section',
    'cueCount': available ? cues.length : 0,
    'playing': false,
    'positionMs': 1500,
    'durationMs': 10000,
    'speed': 1.0,
  };
  Map<String, dynamic> get cue => <String, dynamic>{
    'id': 'cue-$section',
    'text': 'Shared sentence',
    'startMs': 1000,
    'endMs': 3000,
    'delayMs': 0,
    'track': 'primary',
  };

  /// Dual-track lists interleave both tracks by time; the secondary line at
  /// the same instant sorts first here on purpose.
  List<Map<String, dynamic>> get cues => dualTrack
      ? <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'secondary-1',
            'text': 'Translated sentence',
            'startMs': 1000,
            'endMs': 3000,
            'delayMs': 0,
            'track': 'secondary',
          },
          <String, dynamic>{...cue, 'id': 'primary-1'},
          <String, dynamic>{
            'id': 'primary-2',
            'text': 'Next sentence',
            'startMs': 4000,
            'endMs': 6000,
            'delayMs': 0,
            'track': 'primary',
          },
        ]
      : <Map<String, dynamic>>[cue];
  Map<String, dynamic> get favorite => <String, dynamic>{
    'id': 'episode-one-favorite',
    'text': 'Shared sentence',
    'title': 'Episode 1',
    'bookUid': 'shared-book',
    'sectionIndex': 1,
    'startMs': 1000,
  };
  http.Response _response(Map<String, dynamic> body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  Future<http.Response> _handle(http.Request request) async {
    final String operation = request.url.path.split('/').last;
    operations.add(operation);
    final Map<String, dynamic> body =
        jsonDecode(request.body) as Map<String, dynamic>;
    switch (operation) {
      case 'snapshot':
        return _response(state);
      case 'events':
        final Completer<http.Response> event = Completer<http.Response>();
        _events.add(event);
        return event.future;
      case 'subtitles':
        if (rejectFirstSubtitles) {
          rejectFirstSubtitles = false;
          section = 1;
          revision++;
          return _response(<String, dynamic>{'error': 'session_changed'}, 409);
        }
        return _response(<String, dynamic>{'total': cues.length, 'cues': cues});
      case 'favorites':
        final bool include = body['currentOnly'] != true || section == 1;
        return _response(<String, dynamic>{
          'total': include ? 1 : 0,
          'items': <Map<String, dynamic>>[if (include) favorite],
        });
      case 'openFavorite':
        available = false;
        revision++;
        return _response(<String, dynamic>{'ok': true});
      case 'library':
        libraryQueries.add(body);
        return _response(<String, dynamic>{
          'total': 2,
          'offset': 0,
          'currentBookUid': 'shared-book',
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'bookUid': 'shared-book',
              'title': 'Shared book',
              'positionMs': 0,
            },
            <String, dynamic>{
              'bookUid': 'other-book',
              'title': 'Other book',
              'positionMs': 0,
            },
          ],
        });
      case 'openVideo':
        openedVideos.add(body);
        return _response(<String, dynamic>{'ok': true});
      case 'lookupBegin':
        lookups.add(body);
        final String? refused = lookupBeginError;
        if (refused != null) {
          lookupBeginError = null;
          return _response(<String, dynamic>{'error': refused}, 409);
        }
        return _response(<String, dynamic>{
          'contextId': 'lookup-${lookups.length}',
          'sentence': 'Shared sentence',
        });
      case 'dictionary':
        return _response(<String, dynamic>{
          'type': 'dictionaryResult',
          'result': <String, dynamic>{
            'searchTerm': 'Shared sentence',
            'bestLength': dictionaryMatch,
            'entries': <dynamic>[
              if (dictionaryMatch > 0)
                <String, dynamic>{
                  'dictionaryName': 'Remote',
                  'word': 'Shared sentence'.substring(0, dictionaryMatch),
                  'meaning': 'gloss',
                },
            ],
          },
        });
      case 'lookupEnd':
        ended.add(body['contextId'].toString());
        endResume.add(body['resume']);
        return _response(<String, dynamic>{'ok': true});
      case 'lookupContext':
        if (contextError != null) {
          return _response(<String, dynamic>{'error': contextError}, 409);
        }
        contexts.add(body);
        return _response(<String, dynamic>{
          'prev': <String>['Earlier', 'Before'],
          'current': 'Shared sentence',
          'next': <String>['After'],
          'prevRemoved': <bool>[false, false],
          'nextRemoved': <bool>[body['action'] == 'remove'],
          'total': 3,
          if (body['action'] == 'previewAudio') 'played': true,
          if (body['action'] == 'freeze') 'frozenId': 'frozen-1',
        });
      case 'mine':
        mines.add(body);
        return _response(<String, dynamic>{
          'taskId': 'mine_1',
          'status': 'running',
        });
      case 'mineStatus':
        return _response(<String, dynamic>{
          'taskId': 'mine_1',
          'status': 'succeeded',
          'result': <String, dynamic>{'ankiConnect': true, 'success': true},
        });
      case 'command':
        commands.add(body);
        return _response(<String, dynamic>{'ok': true});
      case 'playbackOptions':
        return _response(<String, dynamic>{
          'episodes': <Map<String, dynamic>>[
            for (int i = 0; i < episodeCount; i++)
              <String, dynamic>{
                'index': i,
                'title': 'Episode title $i',
                'current': i == section,
              },
          ],
          'subtitleTracks': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'track-ja',
              'label': 'Japanese',
              'kind': 'embedded',
              'selected': true,
              'selectable': true,
            },
            <String, dynamic>{
              'id': 'track-pgs',
              'label': 'Bitmap',
              'kind': 'graphic',
              'selected': false,
              'selectable': false,
            },
          ],
          'subtitleOff': false,
        });
      case 'disconnect':
        await disconnectGate?.future;
        releaseEvents();
        return _response(<String, dynamic>{'ok': true});
      default:
        return _response(<String, dynamic>{'ok': true});
    }
  }

  void publish({required bool available, required int section}) {
    this.available = available;
    this.section = section;
    revision++;
    final List<Completer<http.Response>> pending = <Completer<http.Response>>[
      ..._events,
    ];
    _events.clear();
    for (final Completer<http.Response> event in pending) {
      event.complete(
        _response(<String, dynamic>{
          'revision': revision,
          'events': <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'state',
              'revision': revision,
              'payload': state,
            },
          ],
        }),
      );
    }
  }

  void releaseEvents() {
    final List<Completer<http.Response>> pending = <Completer<http.Response>>[
      ..._events,
    ];
    _events.clear();
    for (final Completer<http.Response> event in pending) {
      event.complete(
        _response(<String, dynamic>{
          'revision': revision,
          'events': <dynamic>[],
        }),
      );
    }
  }
}
