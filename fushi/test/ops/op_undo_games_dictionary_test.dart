import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, ItemImageRow, MediaImageKind, MediaKind, rootRegistry;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart';
import 'package:fushi/src/mining/galgame_text_process.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_ocr_line_source.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_merge.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi_engine/mining/metadata/galgame_scrape_snapshot.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_maintenance_service.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/ops/ctl_game_routes.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

/// 游戏与词典域写操作的撤销往返（spec §11）：经 [OpInvoker] 以模型身份执行 →
/// `undo.revert` → 状态回到执行前；执行后被手动改过的，撤销报 superseded 且不覆盖。

// ── 假 app：游戏仓储 + 词典仓库 ─────────────────────────────────────────────

class _TestAppModel extends AppModel {
  _TestAppModel({Directory? workDir})
    : _workDir = workDir,
      super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final Directory? _workDir;

  @override
  final FushiDatabase database = FushiDatabase.forTesting(
    NativeDatabase.memory(),
  );
  late final GalgameRepository repo = GalgameRepository(
    database,
    itemImagesDirectory: _workDir == null
        ? null
        : Directory('${_workDir.path}/item_images'),
    itemImageDownload: _workDir == null
        ? null
        : (String url) async {
            final int seed =
                int.tryParse(RegExp(r'\d+').stringMatch(url) ?? '') ?? 17;
            final File f =
                File(
                  '${_workDir.path}/dl_${DateTime.now().microsecondsSinceEpoch}.jpg',
                )..writeAsBytesSync(<int>[
                  0xFF,
                  0xD8,
                  0xFF,
                  0xE0,
                  ...List<int>.filled(16, seed & 0xFF),
                  0xFF,
                  0xD9,
                ]);
            return f;
          },
  );

  @override
  Directory get thumbnailsDirectory => _workDir ?? Directory.systemTemp;

  /// 词典仓库的「已提交」状态；读出去的一律是拷贝（与真仓库同纪律）。
  final List<Dictionary> stored = <Dictionary>[];

  @override
  GalgameRepository get galgameRepo => repo;

  Dictionary _copy(Dictionary d) => Dictionary.fromJson(d.toJson());

  Dictionary _stored(String name) =>
      stored.singleWhere((Dictionary d) => d.name == name);

  List<Dictionary> _ofType(DictionaryType type) => (<Dictionary>[
    for (final Dictionary d in stored)
      if (d.type == type) _copy(d),
  ]..sort((Dictionary a, Dictionary b) => a.order.compareTo(b.order)));

  @override
  Future<void> toggleDictionaryHidden(Dictionary dictionary) async {
    final Dictionary d = _stored(dictionary.name);
    final String ja = JapaneseLanguage.instance.languageCode;
    d.hiddenLanguages = d.hiddenLanguages.contains(ja)
        ? <String>[
            for (final String l in d.hiddenLanguages)
              if (l != ja) l,
          ]
        : <String>[...d.hiddenLanguages, ja];
  }

  @override
  Future<void> updateDictionaryOrder(
    List<Dictionary> newDictionaries, {
    String? moved,
  }) async {
    for (final Dictionary d in newDictionaries) {
      _stored(d.name).order = d.order;
    }
  }

  @override
  DictionaryMaintenanceService get dictionaryMaintenance => _maintenance;
  late final DictionaryMaintenanceService _maintenance = _TestMaintenance(this);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TestAppModelPrefs
            ? prefsRepo
            : _TestAppModelPrefs(prefsRepo),
      );

  @override
  late final DictionaryRepository dictRepo = _TestAppModelDict(this);
}

/// [_TestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
/// 词典维护替身：导入 / 删除落到 [_TestAppModel.stored]（已提交状态）。
class _TestMaintenance extends DictionaryMaintenanceService {
  _TestMaintenance(this._app) : super(_app, _app.dictionaryLookup);

  final _TestAppModel _app;

  @override
  Future<void> deleteDictionary(Dictionary dictionary) async {
    _app.stored.removeWhere((Dictionary d) => d.name == dictionary.name);
  }

  /// 导入 = 按文件名（去扩展名）新增一本 term 词典。
  @override
  Future<void> importDictionary({
    required File file,
    required ValueNotifier<String> progressNotifier,
    required Function() onImportSuccess,
    List<File> cssFiles = const <File>[],
    List<Directory> fontDirs = const <Directory>[],
    VoidCallback? onMemoryError,
    bool forceReplaceExisting = false,
    Map<String, String>? sourceOverride,
    Dictionary? replaceTarget,
  }) async {
    final String name = file.uri.pathSegments.last.split('.').first;
    _app.stored.add(
      Dictionary(
        name: name,
        formatKey: 'yomichan',
        order: _app.stored.length,
        hiddenLanguages: <String>[],
      ),
    );
    onImportSuccess();
  }
}

class _TestAppModelPrefs extends PreferencesRepository {
  _TestAppModelPrefs(super.base) : super.sharing();

  @override
  bool moduleEnabled(ModuleId module) => true;
}

/// [_TestAppModel] 覆写的 [DictionaryRepository] 成员。
class _TestAppModelDict extends Fake implements DictionaryRepository {
  _TestAppModelDict(this._app);

  final _TestAppModel _app;

  /// 元数据写队列（与真仓库同一语义：一段占队列一个位置，段内就地执行）。
  Future<void> _queue = Future<void>.value();
  bool _inside = false;

  @override
  Future<T> withMetadataWrite<T>(Future<T> Function() write) {
    if (_inside) return write();
    final Future<T> result = _queue.then((_) async {
      _inside = true;
      try {
        return await write();
      } finally {
        _inside = false;
      }
    });
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    for (final Dictionary d in _app.stored) _app._copy(d),
  ];

  @override
  List<Dictionary> get termDictionaries => _app._ofType(DictionaryType.term);

  @override
  List<Dictionary> get freqDictionaries =>
      _app._ofType(DictionaryType.frequency);

  @override
  List<Dictionary> get pitchDictionaries => _app._ofType(DictionaryType.pitch);

  @override
  List<Dictionary> get kanjiSectionDictionaries =>
      kanjiSectionDictionariesOf(dictionaries);

  @override
  Future<void> setDictionaryDisplayName(
    Dictionary dictionary,
    String? displayName,
  ) async {
    final String? v = displayName?.trim();
    _app._stored(dictionary.name).displayName =
        (v == null || v.isEmpty || v == dictionary.name) ? null : v;
  }

  @override
  Future<void> setDictionaryLanguageOverride(
    Dictionary dictionary,
    String? language,
  ) async {
    _app._stored(dictionary.name).languageOverride = language;
  }
}

class _Ref implements WidgetRef {
  _Ref(this.model);

  final AppModel model;

  @override
  T read<T>(ProviderListenable<T> provider) {
    if (identical(provider, appProvider)) return model as T;
    if (identical(provider, dictionaryMaintenanceProvider)) {
      return model.dictionaryMaintenance as T;
    }
    if (identical(provider, dictionaryRepositoryProvider)) {
      return model.dictRepo as T;
    }
    throw UnsupportedError('Unexpected provider: $provider');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

// ── 假 Hook 宿主：会话状态在内存里，条目写进内存 SQLite ───────────────────────────

const GalAudioTrack _trackA = GalAudioTrack(
  sourcePtr: 77,
  format: PcmFormat(
    sampleRate: 48000,
    channels: 2,
    bitsPerSample: 16,
    isFloat: false,
  ),
  avgBytes: 100,
  avgEnergy: 0.5,
  orderIndex: 0,
  clipCount: 3,
);

const GalAudioTrack _trackB = GalAudioTrack(
  sourcePtr: 88,
  format: PcmFormat(
    sampleRate: 48000,
    channels: 2,
    bitsPerSample: 16,
    isFloat: false,
  ),
  avgBytes: 100,
  avgEnergy: 0.4,
  orderIndex: 1,
  clipCount: 2,
);

const ExternalWindowInfo _windowA = ExternalWindowInfo(
  hwnd: 5,
  title: 'A',
  pid: 100,
);
const ExternalWindowInfo _windowB = ExternalWindowInfo(
  hwnd: 6,
  title: 'B',
  pid: 101,
);

class _GameHost implements GameCtlHost {
  /// 上锁游戏的 exe。
  Set<String> lockedExes = <String>{};
  Map<int, String> exeByPid = <int, String>{};

  @override
  Future<GameCtlExePredicate?> lockedGameExes() async =>
      lockedExes.isEmpty ? null : lockedExes.contains;

  @override
  String? executableOfWindow(ExternalWindowInfo window) => exeByPid[window.pid];

  _GameHost(this.repo);

  final GalgameRepository repo;

  GalHookSessionState state = const GalHookSessionState(
    phase: GalHookSessionPhase.running,
    boundWindow: _windowA,
    audioTracks: <GalAudioTrack>[_trackA, _trackB],
    selectedAudioSourcePtr: 77,
  );
  List<TexthookerTextThread> threads = <TexthookerTextThread>[
    for (final String key in <String>['t1', 't2'])
      TexthookerTextThread(
        key: key,
        label: key,
        lineCount: 0,
        latestAt: DateTime.utc(2026, 10, 26),
        observedLineCount: 1,
      ),
  ];
  String? selectedThread = 't1';
  GalTextProcessPipeline pipeline = const GalTextProcessPipeline();

  @override
  Future<void> setTextProcessPipeline(GalTextProcessPipeline next) async =>
      pipeline = next;
  List<TexthookerLineEntry> lines = <TexthookerLineEntry>[
    TexthookerLineEntry(
      id: 'l1',
      text: 'こんにちは',
      source: TexthookerLineSource.values.first,
      receivedAt: DateTime.utc(2026, 10, 26),
      textThreadKey: 't1',
    ),
  ];
  final Map<String, int> lineTrack = <String, int>{'l1': 77};
  GalLookupSurfaceMode? attachedMode = GalLookupSurfaceMode.auto;

  bool editAfterScrape = false;
  String? scrapeBackdropUrl;

  @override
  Future<bool> applyScrape(
    String gameId,
    SourceCandidate candidate, {
    bool replaceExistingCover = true,
    GalgameScrapeJournal? journal,
  }) async {
    Future<void> save(String name, {GalgameScrapeJournal? journal}) =>
        repo.saveScrapeResult(
          gameId: gameId,
          source: candidate.source,
          primarySource: candidate.source.key,
          draft: GalgameMetadataDraft(
            name: name,
            externalId: candidate.externalId,
          ),
          journal: journal,
        );
    await save('first', journal: journal);
    if (scrapeBackdropUrl case final String url) {
      await repo.applyScrapedBackdrop(
        gameId,
        url,
        replaceExisting: replaceExistingCover,
        journal: journal,
      );
    }
    if (editAfterScrape) await save('manual');
    return true;
  }

  @override
  Future<List<String>> metadataSources(String gameId) async => <String>[
    for (final row in await repo.sourcesOf(gameId)) row.source,
  ];

  @override
  Future<List<GalgameEntry>> loadGames() async => repo.games;

  @override
  GameCtlSessionSnapshot snapshot() => GameCtlSessionSnapshot(
    state: state,
    hasEngineSource: true,
    textThreads: threads,
    selectedThreadKey: selectedThread,
    sessionLines: lines,
    attachedExecutable: r'C:\games\a\a.exe',
    attachedMode: attachedMode,
    textProcessPipeline: pipeline,
  );

  @override
  String visibleText(TexthookerLineEntry entry) => entry.text;

  @override
  Future<bool> selectThread(
    TexthookerTextThread? thread, {
    bool Function()? ifCurrent,
  }) async {
    selectedThread = thread?.key;
    return true;
  }

  Future<void> Function()? onListWindows;

  @override
  Future<List<ExternalWindowInfo>> listWindows() async {
    await onListWindows?.call();
    return const <ExternalWindowInfo>[_windowA, _windowB];
  }

  @override
  Future<void> bindWindow(ExternalWindowInfo? window) async {
    state = window == null
        ? state.copyWith(clearBoundWindow: true)
        : state.copyWith(boundWindow: window);
  }

  @override
  Future<void> refreshAudioTracks() async {}

  @override
  void selectVoiceTrack(int sourcePtr) =>
      state = state.copyWith(selectedAudioSourcePtr: sourcePtr);

  @override
  void setTrackExcluded(int sourcePtr, bool excluded) {
    final Set<int> next = <int>{...state.excludedAudioSourcePtrs};
    excluded ? next.add(sourcePtr) : next.remove(sourcePtr);
    state = state.copyWith(excludedAudioSourcePtrs: next);
  }

  @override
  void setAudioFallbackPolicy(GalAudioFallbackPolicy policy) =>
      state = state.copyWith(audioFallbackPolicy: policy);

  @override
  ({GalOcrRegion region, bool binarize}) ocrDefaultsFor(
    ExternalWindowInfo window,
  ) => (region: GalOcrRegion.defaultDialogue, binarize: false);

  @override
  Future<String?> startOcr(
    ExternalWindowInfo window, {
    required GalOcrRegion region,
    required bool binarize,
  }) async {
    state = state.copyWith(
      boundWindow: window,
      externalWindowMode: true,
      ocrRegion: region,
      ocrBinarize: binarize,
    );
    return null;
  }

  @override
  void setOcrRegion(GalOcrRegion region) =>
      state = state.copyWith(ocrRegion: region);

  @override
  void setOcrBinarize(bool binarize) =>
      state = state.copyWith(ocrBinarize: binarize);

  @override
  void setOcrPaused(bool paused) => state = state.copyWith(ocrPaused: paused);

  @override
  Future<List<GalAudioTrack>> tracksForLine(String lineId) async =>
      const <GalAudioTrack>[_trackA, _trackB];

  @override
  int? lineVoiceSourcePtr(String lineId) => lineTrack[lineId];

  @override
  Future<bool> setLineVoiceTrack(
    String lineId,
    int sourcePtr, {
    bool Function()? ifCurrent,
  }) async {
    lineTrack[lineId] = sourcePtr;
    return true;
  }

  @override
  bool? toggleLineFavorite(String lineId) {
    bool? now;
    lines = <TexthookerLineEntry>[
      for (final TexthookerLineEntry l in lines)
        if (l.id == lineId) l.copyWith(favorited: now = !l.favorited) else l,
    ];
    return now;
  }

  @override
  Future<void> setLookupMode(
    GalLookupSurfaceMode mode, {
    bool Function()? ifCurrent,
  }) async => attachedMode = mode;

  @override
  Future<void> setGameJapaneseLocaleMode(String gameId, String modeKey) =>
      repo.setJapaneseLocaleMode(gameId, modeKey);

  @override
  Future<void> setGameUpscalingMode(String gameId, String modeKey) =>
      repo.setUpscalingMode(gameId, modeKey);

  @override
  Future<void> setGameLanguage(String gameId, String? language) =>
      repo.setLanguage(gameId, language);

  @override
  Future<void> setCustomData(String gameId, GalgameCustomData custom) =>
      repo.setCustomData(gameId, custom);

  @override
  Future<void> setPlayStatus(String gameId, GalgamePlayStatus status) =>
      repo.setPlayStatus(gameId, status);

  @override
  Future<void> updateEntry(GalgameEntry entry) => repo.updateEntry(entry);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TestAppModel app;
  late _GameHost host;
  late OpCatalog catalog;
  late OpInvoker invoker;

  setUp(() async {
    gameOpsPlatformSupported = () => true;
    final Directory workDir = Directory.systemTemp.createTempSync(
      'fushi_game_undo_',
    );
    addTearDown(() {
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    });
    app = _TestAppModel(workDir: workDir);
    addTearDown(app.database.close);
    await app.repo.addAll(<GalgameEntry>[
      GalgameEntry(
        id: 'g1',
        name: 'Game 1',
        exePath: r'C:\games\a\a.exe',
        workdir: r'C:\games\a',
        launchArgs: '-w',
        addedAt: DateTime.utc(2026, 10, 1),
        customData: const GalgameCustomData(
          summary: 'old summary',
          tags: <String>['a', 'b'],
          userRating: 7,
        ),
      ),
    ]);
    app.stored.addAll(<Dictionary>[
      for (final (int i, String n) in <(int, String)>[
        (0, 'JMdict'),
        (1, 'Daijirin'),
        (2, 'Meikyo'),
      ])
        Dictionary(
          name: n,
          formatKey: 'yomichan',
          order: i,
          hiddenLanguages: <String>[],
        ),
    ]);
    host = _GameHost(app.repo);
    final OpContext context = OpContext(ref: _Ref(app));
    debugOverrideGameCtlHost(context, host);
    // 只把 buildGameCtlRoutes 那一组换成绑假宿主的版本；同在 /api/admin/game/ 下、
    // 但由别的构造器提供的路由（如 Hook Code 配置）照常保留，否则它们的操作描述挂不上。
    final OpGates gates = OpGates.fake(
      windows: () => gameOpsPlatformSupported(),
    );
    final List<CtlRoute> gameRoutes = <CtlRoute>[
      ...buildGameCtlRoutesWith(host, gates: gates),
      for (final FushiOp op in buildGameOcrOpsWith(
        host,
        availability: gates.galgameHook,
      ))
        op.route,
    ];
    final Set<String> replaced = <String>{
      for (final CtlRoute r in gameRoutes) '${r.method} ${r.pattern}',
    };
    final List<CtlRoute> routes = <CtlRoute>[
      for (final CtlRoute r in buildDomainOpRoutes(context))
        if (!replaced.contains('${r.method} ${r.pattern}')) r,
      ...gameRoutes,
    ];
    catalog = buildAppOpCatalog(context, routes);
    invoker = OpInvoker(catalog);
  });

  tearDown(() => gameOpsPlatformSupported = () => Platform.isWindows);

  Future<OpUndoRecord> run(String id, Map<String, Object?> args) async {
    final OpInvocation done = await invoker.invoke(
      id,
      args,
      caller: OpCaller.model,
      captureUndo: true,
    );
    expect(done.undo, isNotNull, reason: '$id 应返回撤销载荷');
    return done.undo!;
  }

  Future<OpUndoStatus> undo(String id, OpUndoRecord record) async =>
      (await catalog[id]!.undo!.revert(record.payload)).status;

  GalgameEntry game() => app.repo.byId('g1')!;

  group('游戏条目快照（真实仓储、事务内比较写回）', () {
    test('game.rename：撤销清掉自定义名', () async {
      final OpUndoRecord r = await run('game.rename', <String, Object?>{
        'id': 'g1',
        'name': 'My Game',
      });
      expect(game().customData.name, 'My Game');
      expect(await undo('game.rename', r), OpUndoStatus.done);
      expect(game().customData.name, isNull);
      expect(game().customData.summary, 'old summary', reason: '别的覆盖项不受影响');
    });

    test('game.rename：执行后被手动改名 → superseded 且不覆盖', () async {
      final OpUndoRecord r = await run('game.rename', <String, Object?>{
        'id': 'game:g1',
        'name': 'My Game',
      });
      await host.setCustomData(
        'g1',
        const GalgameCustomData(name: 'Hand edited'),
      );
      expect(await undo('game.rename', r), OpUndoStatus.superseded);
      expect(game().customData.name, 'Hand edited');
    });

    test('game.rename：撤销读取库内最新值，保留缓存看不见的同列其他成员', () async {
      final r = await run('game.rename', <String, Object?>{
        'id': 'g1',
        'name': 'new',
      });
      await app.database.setGalgameCustomData(
        'g1',
        '{"name":"new","summary":"new summary","unknown":42}',
      );
      expect(await undo('game.rename', r), OpUndoStatus.done);
      expect(game().customData.name, isNull);
      expect(game().customData.summary, 'new summary');
      expect(
        (await app.database.getGalgame('g1'))!.customDataJson,
        contains('"unknown":42'),
      );
    });

    test('game.edit：缓存外改动任一目标字段时整组跳过', () async {
      final r = await run('game.edit', <String, Object?>{
        'id': 'g1',
        'summary': 'after',
        'launchArgs': '-f',
      });
      await app.database.setGalgameCustomData('g1', '{"summary":"manual"}');
      expect(await undo('game.edit', r), OpUndoStatus.superseded);
      final row = (await app.database.getGalgame('g1'))!;
      expect(row.launchArgs, '-f');
      expect(row.customDataJson, '{"summary":"manual"}');
    });

    test('game.scrape.apply：按本次写入记账，响应前同 ID 再次写入也不会误撤', () async {
      Future<OpUndoRecord> apply() => run(
        'game.scrape.apply',
        <String, Object?>{'id': 'g1', 'candidate': 'vndb:v1'},
      );
      final first = await apply();
      expect(await undo('game.scrape.apply', first), OpUndoStatus.done);
      expect(await app.repo.sourcesOf('g1'), isEmpty);
      host.editAfterScrape = true;
      final second = await apply();
      expect(await undo('game.scrape.apply', second), OpUndoStatus.superseded);
      expect(
        (await app.repo.sourcesOf('g1')).single.dataJson,
        contains('manual'),
      );
    });

    test('BUG-6325：game.scrape.apply 撤销恢复被替换的游戏横版背景并清除新增横版背景', () async {
      final ItemScrapeStore itemStore = ItemScrapeStore(
        app.database,
        imagesDirectory: app.repo.itemImagesDirectory,
      );
      final ItemScrapeKey gameKey = ItemScrapeKey(MediaKind.game, 'g1');
      final File oldBanner = File('${app.thumbnailsDirectory.path}/old_bg.jpg')
        ..writeAsBytesSync(<int>[
          0xFF,
          0xD8,
          0xFF,
          0xE0,
          ...List<int>.filled(16, 12),
          0xFF,
          0xD9,
        ]);
      await itemStore.writeScrapedImageFromFile(
        gameKey,
        MediaImageKind.backdrop,
        oldBanner,
        sourceUrl: 'https://img/orig_12.jpg',
      );

      // 替换已有横幅 → 撤销恢复原横幅。
      host.scrapeBackdropUrl = 'https://img/scraped_55.jpg';
      final OpUndoRecord replaced = await run(
        'game.scrape.apply',
        <String, Object?>{'id': 'g1', 'candidate': 'vndb:v1'},
      );
      expect(
        (await itemStore.firstImage(
          gameKey,
          MediaImageKind.backdrop,
        ))?.sourceUrl,
        'https://img/scraped_55.jpg',
      );
      expect(await undo('game.scrape.apply', replaced), OpUndoStatus.done);
      final ItemImageRow? restored = await itemStore.firstImage(
        gameKey,
        MediaImageKind.backdrop,
      );
      expect(restored?.sourceUrl, 'https://img/orig_12.jpg');
      expect(
        File(rootRegistry.resolve(restored!.path)).readAsBytesSync(),
        oldBanner.readAsBytesSync(),
      );

      // 原无横幅 → 新增横幅 → 撤销清除横幅。
      await itemStore.clearUserImage(gameKey, MediaImageKind.backdrop);
      host.scrapeBackdropUrl = 'https://img/scraped_66.jpg';
      final OpUndoRecord added = await run(
        'game.scrape.apply',
        <String, Object?>{'id': 'g1', 'candidate': 'vndb:v2'},
      );
      expect(
        await itemStore.firstImage(gameKey, MediaImageKind.backdrop),
        isNotNull,
      );
      expect(await undo('game.scrape.apply', added), OpUndoStatus.done);
      expect(
        await itemStore.firstImage(gameKey, MediaImageKind.backdrop),
        isNull,
      );
    });

    test('game.rename：撤销载荷不能冒领其他字段', () async {
      final r = await run('game.rename', <String, Object?>{
        'id': 'g1',
        'name': 'new',
      });
      (r.payload['key'] as Map)['keys'] = <String>['customName', 'summary'];
      (r.payload['old'] as Map)['summary'] = 'injected';
      (r.payload['new'] as Map)['summary'] = 'old summary';
      expect(await undo('game.rename', r), OpUndoStatus.superseded);
      expect(game().customData.name, 'new');
      expect(game().customData.summary, 'old summary');
    });

    test('game.play-status.set', () async {
      final GalgamePlayStatus before = game().playStatus;
      final GalgamePlayStatus target = GalgamePlayStatus.values.firstWhere(
        (GalgamePlayStatus s) => s != before,
      );
      final OpUndoRecord r = await run(
        'game.play-status.set',
        <String, Object?>{'id': 'g1', 'status': target.name},
      );
      expect(game().playStatus, target);
      expect(await undo('game.play-status.set', r), OpUndoStatus.done);
      expect(game().playStatus, before);
    });

    test('game.play-status.set：撤销离开已玩时恢复原完成时间', () async {
      await app.database.setGalgamePlayStatus(
        'g1',
        GalgamePlayStatus.played.value,
        now: 1234,
      );
      final r = await run('game.play-status.set', <String, Object?>{
        'id': 'g1',
        'status': 'playing',
      });
      expect((await app.database.getGalgame('g1'))!.completedAt, isNull);
      expect(await undo('game.play-status.set', r), OpUndoStatus.done);
      expect((await app.database.getGalgame('g1'))!.completedAt, 1234);
    });

    test('game.edit：设值 + 清空的字段都写回原值', () async {
      final OpUndoRecord r = await run('game.edit', <String, Object?>{
        'id': 'g1',
        'launchArgs': '-fullscreen',
        'tags': 'x, y',
        'developer': 'Studio',
        'clear': <String>['summary', 'rating'],
      });
      expect(game().launchArgs, '-fullscreen');
      expect(game().customData.tags, <String>['x', 'y']);
      expect(game().customData.summary, isNull);
      expect(await undo('game.edit', r), OpUndoStatus.done);
      expect(game().launchArgs, '-w');
      expect(game().customData.tags, <String>['a', 'b']);
      expect(game().customData.developer, isNull);
      expect(game().customData.summary, 'old summary');
      expect(game().customData.userRating, 7);
    });

    test('game.config.set：转区 / 语言写回', () async {
      final OpUndoRecord r = await run('game.config.set', <String, Object?>{
        'id': 'g1',
        'locale': 'on',
        'language': 'ja',
      });
      expect(game().japaneseLocaleMode, 'on');
      expect(game().language, 'ja');
      expect(await undo('game.config.set', r), OpUndoStatus.done);
      expect(game().japaneseLocaleMode, 'off', reason: '未设置按解析层回落值 off 写回');
      expect(game().language, isNull);
    });
  });

  group('会话细项快照（同一宿主内比较和写回）', () {
    test('game.thread.select：撤销选回原线程；被手动换过 → superseded', () async {
      final OpUndoRecord r = await run('game.thread.select', <String, Object?>{
        'key': 't2',
      });
      expect(host.selectedThread, 't2');
      expect(await undo('game.thread.select', r), OpUndoStatus.done);
      expect(host.selectedThread, 't1');

      final OpUndoRecord again = await run(
        'game.thread.select',
        <String, Object?>{'clear': true},
      );
      expect(host.selectedThread, isNull);
      host.selectedThread = 't2';
      expect(await undo('game.thread.select', again), OpUndoStatus.superseded);
      expect(host.selectedThread, 't2');
    });

    test('game.textproc.set：步骤是对象数组，经目录原样到路由；撤销放回，之后改过 → superseded', () async {
      const String id = 'game.textproc.set';
      expect(
        (catalog[id]!.spec.modelSchema()['properties']!
            as Map<String, Object?>)['pipeline'],
        allOf(
          containsPair('type', 'array'),
          containsPair('items', <String, Object?>{'type': 'object'}),
        ),
      );
      Future<OpUndoRecord> set() => run(id, <String, Object?>{
        'pipeline': <Object?>[
          <String, Object?>{'id': 'a', 'kind': 'filterDigits'},
        ],
      });
      final OpUndoRecord first = await set();
      expect(host.pipeline.steps.single.kind, GalTextProcessKind.filterDigits);
      expect(await undo(id, first), OpUndoStatus.done);
      expect(host.pipeline.steps, isEmpty);

      final OpUndoRecord second = await set();
      final GalTextProcessPipeline mine = GalTextProcessPipeline.fromJson(
        <Object?>[
          <String, Object?>{'id': 'b', 'kind': 'filterLatinLetters'},
        ],
      );
      host.pipeline = mine;
      expect(await undo(id, second), OpUndoStatus.superseded);
      expect(host.pipeline, mine);
    });

    test('game.window.bind：撤销绑回原窗口', () async {
      final OpUndoRecord r = await run('game.window.bind', <String, Object?>{
        'hwnd': 6,
      });
      expect(host.state.boundWindow?.hwnd, 6);
      expect(await undo('game.window.bind', r), OpUndoStatus.done);
      expect(host.state.boundWindow?.hwnd, 5);
    });

    test('game.window.bind：异步查找旧窗口期间手动解绑，不覆盖', () async {
      final r = await run('game.window.bind', <String, Object?>{'hwnd': 6});
      host.onListWindows = () => host.bindWindow(null);
      expect(await undo('game.window.bind', r), OpUndoStatus.superseded);
      expect(host.state.boundWindow, isNull);
    });

    test('game.track.select / game.track.exclude（按 body 里的 ptr 取快照）', () async {
      final OpUndoRecord sel = await run('game.track.select', <String, Object?>{
        'ptr': 88,
      });
      expect(host.state.selectedAudioSourcePtr, 88);
      expect(await undo('game.track.select', sel), OpUndoStatus.done);
      expect(host.state.selectedAudioSourcePtr, 77);

      final OpUndoRecord ex = await run('game.track.exclude', <String, Object?>{
        'ptr': 88,
      });
      expect(host.state.excludedAudioSourcePtrs, <int>{88});
      expect(await undo('game.track.exclude', ex), OpUndoStatus.done);
      expect(host.state.excludedAudioSourcePtrs, isEmpty);

      final OpUndoRecord ex2 = await run(
        'game.track.exclude',
        <String, Object?>{'ptr': 88},
      );
      host.setTrackExcluded(88, false);
      expect(await undo('game.track.exclude', ex2), OpUndoStatus.superseded);
      expect(host.state.excludedAudioSourcePtrs, isEmpty);
    });

    test('game.ocr.region.set：撤销写回原框与开关', () async {
      const GalOcrRegion original = GalOcrRegion(
        left: 0.05,
        top: 0.7,
        width: 0.9,
        height: 0.25,
      );
      host.state = host.state.copyWith(
        externalWindowMode: true,
        ocrRegion: original,
      );
      final OpUndoRecord r = await run('game.ocr.region.set', <String, Object?>{
        'left': 0.1,
        'top': 0.5,
        'width': 0.8,
        'height': 0.4,
        'binarize': true,
      });
      expect(host.state.ocrRegion?.top, 0.5);
      expect(host.state.ocrBinarize, isTrue);
      expect(await undo('game.ocr.region.set', r), OpUndoStatus.done);
      expect(host.state.ocrRegion, original);
      expect(host.state.ocrBinarize, isFalse);
    });

    test('game.ocr.region.set：只撤销二值化，之后用户重画的区域不受影响', () async {
      host.state = host.state.copyWith(ocrRegion: GalOcrRegion.defaultDialogue);
      final r = await run('game.ocr.region.set', <String, Object?>{
        'binarize': true,
      });
      const manual = GalOcrRegion(left: 0.1, top: 0.2, width: 0.7, height: 0.5);
      host.setOcrRegion(manual);
      expect(await undo('game.ocr.region.set', r), OpUndoStatus.done);
      expect(host.state.ocrRegion, manual);
      expect(host.state.ocrBinarize, isFalse);
    });

    test('game.track.select：新会话即使使用一样的轨号也不可回写', () async {
      final r = await run('game.track.select', <String, Object?>{'ptr': 88});
      host.state = host.state.copyWith(
        sessionStartedAt: DateTime.utc(2026, 12, 12),
      );
      expect(await undo('game.track.select', r), OpUndoStatus.superseded);
      expect(host.state.selectedAudioSourcePtr, 88);
    });

    test('game.ocr.pause：撤销设回执行前；之后又手动改过 / 换了局 → superseded', () async {
      host.state = host.state.copyWith(
        phase: GalHookSessionPhase.running,
        externalWindowMode: true,
        ocrRegion: GalOcrRegion.defaultDialogue,
        sessionStartedAt: DateTime.utc(2026, 12, 6),
      );
      final OpUndoRecord r = await run('game.ocr.pause', <String, Object?>{
        'paused': true,
      });
      expect(host.state.ocrPaused, isTrue);
      expect(await undo('game.ocr.pause', r), OpUndoStatus.done);
      expect(host.state.ocrPaused, isFalse);

      final OpUndoRecord again = await run('game.ocr.pause', <String, Object?>{
        'paused': true,
      });
      host.setOcrPaused(false);
      expect(await undo('game.ocr.pause', again), OpUndoStatus.superseded);

      final OpUndoRecord third = await run('game.ocr.pause', <String, Object?>{
        'paused': true,
      });
      host.state = host.state.copyWith(
        sessionStartedAt: DateTime.utc(2026, 12, 7),
      );
      expect(await undo('game.ocr.pause', third), OpUndoStatus.superseded);
      expect(host.state.ocrPaused, isTrue);
    });

    test('game.audio-policy.set', () async {
      final GalAudioFallbackPolicy before = host.state.audioFallbackPolicy;
      final GalAudioFallbackPolicy target = GalAudioFallbackPolicy.values
          .firstWhere((GalAudioFallbackPolicy p) => p != before);
      final OpUndoRecord r = await run(
        'game.audio-policy.set',
        <String, Object?>{'policy': target.storageKey},
      );
      expect(host.state.audioFallbackPolicy, target);
      expect(await undo('game.audio-policy.set', r), OpUndoStatus.done);
      expect(host.state.audioFallbackPolicy, before);
    });

    test(
      'game.line.track.set / game.line.favorite / game.lookup-mode.set',
      () async {
        final OpUndoRecord track = await run(
          'game.line.track.set',
          <String, Object?>{'id': 'l1', 'ptr': 88},
        );
        expect(host.lineTrack['l1'], 88);
        expect(await undo('game.line.track.set', track), OpUndoStatus.done);
        expect(host.lineTrack['l1'], 77);

        final OpUndoRecord fav = await run(
          'game.line.favorite',
          <String, Object?>{'id': 'l1'},
        );
        expect(host.lines.single.favorited, isTrue);
        expect(await undo('game.line.favorite', fav), OpUndoStatus.done);
        expect(host.lines.single.favorited, isFalse);

        final OpUndoRecord fav2 = await run(
          'game.line.favorite',
          <String, Object?>{'id': 'l1'},
        );
        host.toggleLineFavorite('l1');
        expect(await undo('game.line.favorite', fav2), OpUndoStatus.superseded);
        expect(host.lines.single.favorited, isFalse);

        final OpUndoRecord mode = await run(
          'game.lookup-mode.set',
          <String, Object?>{'mode': 'off'},
        );
        expect(host.attachedMode, GalLookupSurfaceMode.off);
        expect(await undo('game.lookup-mode.set', mode), OpUndoStatus.done);
        expect(host.attachedMode, GalLookupSurfaceMode.auto);
      },
    );

    test('非 Windows：游戏操作整体不可用', () async {
      gameOpsPlatformSupported = () => false;
      expect(
        catalog['game.list']!.currentAvailability().code,
        'platform_unsupported',
      );
    });
  });

  group('词典', () {
    Map<String, Dictionary> byName() => <String, Dictionary>{
      for (final Dictionary d in app.stored) d.name: d,
    };
    List<String> termOrder() => <String>[
      for (final Dictionary d in app.dictRepo.termDictionaries) d.name,
    ];

    test('dict.set：启停 + 排序 + 显示名一次撤销回原样', () async {
      final OpUndoRecord r = await run('dict.set', <String, Object?>{
        'name': 'Meikyo',
        'enabled': false,
        'position': 1,
        'displayName': '明鏡',
      });
      expect(termOrder(), <String>['Meikyo', 'JMdict', 'Daijirin']);
      expect(byName()['Meikyo']!.isTermHidden, isTrue);
      expect(byName()['Meikyo']!.displayName, '明鏡');
      expect(await undo('dict.set', r), OpUndoStatus.done);
      expect(termOrder(), <String>['JMdict', 'Daijirin', 'Meikyo']);
      expect(byName()['Meikyo']!.isTermHidden, isFalse);
      expect(byName()['Meikyo']!.displayName, isNull);
    });

    test('dict.set：手动改名只跳过名字，仍还原启用状态', () async {
      final OpUndoRecord r = await run('dict.set', <String, Object?>{
        'name': 'Meikyo',
        'enabled': false,
        'displayName': '明鏡',
      });
      await invoker.invoke('dict.set', <String, Object?>{
        'name': 'Meikyo',
        'displayName': '手动',
      });
      expect(await undo('dict.set', r), OpUndoStatus.partial);
      expect(byName()['Meikyo']!.displayName, '手动');
      expect(byName()['Meikyo']!.isTermHidden, isFalse);
    });

    test('dict.set：执行后被手动重排 → superseded 且不覆盖', () async {
      final OpUndoRecord r = await run('dict.set', <String, Object?>{
        'name': 'Meikyo',
        'position': 1,
      });
      await invoker.invoke('dict.set', <String, Object?>{
        'name': 'JMdict',
        'position': 1,
      });
      expect(termOrder(), <String>['JMdict', 'Meikyo', 'Daijirin']);
      expect(await undo('dict.set', r), OpUndoStatus.superseded);
      expect(termOrder(), <String>['JMdict', 'Meikyo', 'Daijirin']);
    });

    test('dict.set：position 按整个分区算，语言不分组（zBzX4B7037）', () async {
      app.stored.add(
        Dictionary(
          name: 'OALD',
          formatKey: 'yomichan',
          order: 1,
          languageOverride: 'en',
          hiddenLanguages: <String>[],
        ),
      );
      byName()['Daijirin']!.order = 2;
      byName()['Meikyo']!.order = 3;
      expect(termOrder(), <String>['JMdict', 'OALD', 'Daijirin', 'Meikyo']);
      final OpUndoRecord r = await run('dict.set', <String, Object?>{
        'name': 'Meikyo',
        'position': 1,
      });
      // 整个分区第 1 位：标了 en 的 OALD 与未标注的词典照常互相排先后。
      expect(termOrder(), <String>['Meikyo', 'JMdict', 'OALD', 'Daijirin']);
      expect(await undo('dict.set', r), OpUndoStatus.done);
      // 撤销回分区里的原位（第 4 位），其余词典的相对顺序不变。
      expect(termOrder(), <String>['JMdict', 'OALD', 'Daijirin', 'Meikyo']);
    });

    test('dict.import：撤销删掉刚导入的那本', () async {
      final Directory dir = Directory.systemTemp.createTempSync('fushi_dict_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File file = File('${dir.path}/Kenkyusha.zip')
        ..writeAsBytesSync(<int>[0]);
      final OpUndoRecord r = await run('dict.import', <String, Object?>{
        'paths': <String>[file.path],
      });
      expect(byName().keys, contains('Kenkyusha'));
      expect(await undo('dict.import', r), OpUndoStatus.done);
      expect(byName().keys, <String>['JMdict', 'Daijirin', 'Meikyo']);
      // 已被手动删掉：撤销报 superseded，不报错。
      final OpUndoRecord again = await run('dict.import', <String, Object?>{
        'paths': <String>[file.path],
      });
      app.stored.removeWhere((Dictionary d) => d.name == 'Kenkyusha');
      expect(await undo('dict.import', again), OpUndoStatus.superseded);
    });
  });
}
