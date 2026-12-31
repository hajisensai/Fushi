// 互联主机**替别的设备**制卡（收转发 / 浏览器扩展 / 游戏串流接收端，BUG-4003）遵守本机挖词目标：
// `hostMiningAnkiRepositoryProvider` → `AppModel.hostMiningAnkiRepository` →
// `_AppModelRemoteLookupService`。目标是 Fushi 复习时落复习、不写 Anki；目标是 Anki
// （或复习模块关着）时与原来一样直接写本机 Anki。
//
// 装配与 main.dart 同形：真 ProviderContainer 里读 provider，AppModel 的委托指向它，
// 再经 AppModel 的生产工厂拿互联服务——只把平台 Anki 后端与复习库换成内存替身。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/profile/profile_settings_view.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/sync/game_stream_mining.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart'
    show buildRemoteMineResponse;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_engine/sync/remote_existing_card.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart';
import 'package:fushi_srs/fushi_srs.dart';

import '../helpers/fake_platform_services.dart';
import 'srs_test_support.dart';

/// 主机本机的 Anki 后端替身：记下每一次写入 / 查重，用来断言「写没写 Anki」。
class _RecordingAnki extends BaseAnkiRepository {
  final List<String> minedPayloads = <String>[];
  int duplicateChecks = 0;
  int sourceReads = 0;

  @override
  Future<AnkiSettings> loadSettings() async => const AnkiSettings(
    tags: 'host-tag',
    fieldMappings: <String, String>{'SentenceAudio': '{sentence-audio}'},
  );

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      throw UnimplementedError();

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    minedPayloads.add(rawPayloadJson);
    return const MineOutcome.success(deckName: 'Host Anki deck');
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async {
    duplicateChecks++;
    return false;
  }

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) async {
    sourceReads++;
    return null;
  }

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;

  @override
  Future<bool> createDeck(String name) async => false;
}

/// [_target] 非 null 时把挖词目标钉死（本机链与替对端链都读它）；null = 照常读偏好（含作品会话）。
class _TargetAppModel extends AppModel {
  _TargetAppModel(super.platformServices, this._target, this._db);

  final SrsMiningTarget? _target;

  /// 制卡按主库里的配置 / 组合解析落哪份复习库（组合阶段 4，`srs_library_resolver.dart`）。
  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;

  @override
  SrsMiningTarget get hostSrsMiningTarget =>
      _target ?? super.hostSrsMiningTarget;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TargetAppModelPrefs
            ? prefsRepo
            : _TargetAppModelPrefs(prefsRepo, this),
      );
}

/// [_TargetAppModel] 覆写的偏好成员，其余读写落到当下接着的那份偏好上。
class _TargetAppModelPrefs extends PreferencesRepository {
  _TargetAppModelPrefs(super.base, this._app) : super.sharing();

  final _TargetAppModel _app;

  @override
  SrsMiningTarget get srsMiningTarget => _app._target ?? super.srsMiningTarget;
}

Map<String, String> _fields(String expression, String reading) =>
    <String, String>{
      'expression': expression,
      'reading': reading,
      'glossary': '<ol><li>snow</li></ol>',
      'glossaryFirst': '<ol><li>snow</li></ol>',
    };

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late SrsDbStore store;
  late SrsMediaStore media;
  late _RecordingAnki anki;
  late PreferencesRepository prefs;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_host_mining_');
    (db, store) = await openSrsTestStore();
    // 激活配置就是复习副本那份（还没迁成组合格式：复习库 = 激活配置自己的 uid）。
    await db.customStatement(
      'INSERT INTO profiles (id, name, uid, created_at, updated_at) '
      "VALUES (1, 'Default', '$kSrsTestProfile', 0, 0)",
    );
    media = SrsMediaStore(Directory('${tmp.path}/srs_media/$kSrsTestProfile'));
    anki = _RecordingAnki();
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
  });

  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  /// 与 main.dart 同一接线：AppModel 的 `hostMiningRepositoryReader` 读根容器里的
  /// `hostMiningAnkiRepositoryProvider`，互联服务由 AppModel 的生产工厂给出。
  AppModel wiredAppModel({
    required bool srsEnabled,
    required SrsMiningTarget? target,
  }) {
    final ProviderContainer c = ProviderContainer(
      overrides: <Override>[
        platformServicesProvider.overrideWithValue(
          fakePlatformServices(createAnkiRepository: () => anki),
        ),
        appProvider.overrideWith(
          (Ref ref) => _TargetAppModel(
            fakePlatformServices(createAnkiRepository: () => anki),
            target,
            db,
          ),
        ),
        srsModuleEnabledProvider.overrideWithValue(srsEnabled),
        srsStoreProvider.overrideWith((Ref ref) async => store),
        srsMediaStoreProvider.overrideWith((Ref ref) async => media),
      ],
    );
    addTearDown(c.dispose);
    final AppModel app = c.read(appProvider);
    app.hostMiningRepositoryReader = () =>
        c.read(hostMiningAnkiRepositoryProvider);
    app.forwardedMiningRepositoryReader = () =>
        c.read(forwardedMiningAnkiRepositoryProvider);
    // 游戏串流适配器工厂会读 gal 制卡偏好（图像模式 / 动图格式等）。
    app.wireLocalAudioForTesting(
      prefsRepo: prefs,
      databaseDirectory: Directory('${tmp.path}/db')..createSync(),
    );
    return app;
  }

  Future<SrsTermStatus?> srsStatus(String expression, String reading) async {
    final Map<String, SrsTermStatus> hit = await store.lookupTermStatus(
      <SrsTermQuery>[SrsTermQuery(expression, reading)],
    );
    return hit[expression];
  }

  ForwardedMinePayload forwarded(String expression, String reading) =>
      ForwardedMinePayload(
        rawPayloadJson: jsonEncode(_fields(expression, reading)),
        sentence: '雪が降る。',
        documentTitle: 'Snow Country',
        coverBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        coverExt: 'png',
      );

  group('目标 = Fushi 复习', () {
    test('mineEntry（浏览器扩展 / 远程查词制卡）落复习、不写 Anki', () async {
      final FushiRemoteMiningService service = wiredAppModel(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
      ).syncHost.createRemoteMiningService();

      final RemoteMineResult out = await service.mineEntry(
        fields: _fields('雪', 'ゆき'),
        sentence: '雪が降る。',
      );

      expect(out.result, MineResult.success.name);
      expect(anki.minedPayloads, isEmpty, reason: '目标是复习时不得写主机 Anki');
      final SrsTermStatus? hit = await srsStatus('雪', 'ゆき');
      expect(hit, isNotNull, reason: '卡应落进主机的 Fushi 复习');
      expect(hit!.cardCount, greaterThan(0));
    });

    test('mineForwarded（对端「制卡到主机」）落复习、媒体进复习媒体库、不写 Anki', () async {
      final FushiRemoteMiningService service = wiredAppModel(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
      ).syncHost.createRemoteMiningService();

      final RemoteMineResult out = await service.mineForwarded(
        forwarded('雨', 'あめ'),
      );

      expect(out.result, MineResult.success.name);
      expect(anki.minedPayloads, isEmpty);
      final SrsTermStatus? hit = await srsStatus('雨', 'あめ');
      expect(hit, isNotNull);
      final SrsNoteView note = (await store.note(hit!.noteId))!;
      final String coverName = SrsMediaStore.contentName('x.png', <int>[
        1,
        2,
        3,
        4,
      ]);
      // 对端发来的封面字节在主机落成临时文件，再被复习层按内容哈希收进媒体库。
      expect(
        note.fields.values.any((String v) => v.contains(coverName)),
        isTrue,
      );
      expect(await media.load(coverName), <int>[1, 2, 3, 4]);
    });

    test('扩展覆写已有卡片：写进原卡、不新增，撤销恢复原样（反馈 NRFGJuBBVY）', () async {
      final FushiRemoteMiningService service = wiredAppModel(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
      ).syncHost.createRemoteMiningService();
      final FushiRemoteExistingCardService cards =
          service as FushiRemoteExistingCardService;
      expect(await cards.canManageExistingCards(), isTrue);

      await service.mineEntry(fields: _fields('雪', 'ゆき'), sentence: '雪が降る。');
      final SrsTermStatus first = (await srsStatus('雪', 'ゆき'))!;
      final Map<String, String> before = (await store.note(
        first.noteId,
      ))!.fields;
      final AnkiNoteHandle note = (await cards.findExistingCards(
        expression: '雪',
        reading: 'ゆき',
      )).single.ref.note;
      expect(cards.canUndoOverwrite(note), isFalse);
      Map<String, String> filled(Map<String, String> fields) =>
          <String, String>{
            for (final MapEntry<String, String> e in fields.entries)
              if (e.value.isNotEmpty) e.key: e.value,
          };

      final RemoteMineResult out = await cards.overwriteExistingCard(
        note,
        ImmersionMinePayload(fields: _fields('雪', 'ゆき'), sentence: '雪は白い。'),
      );
      expect(out.result, MineResult.success.name, reason: '${out.detail}');
      final SrsTermStatus second = (await srsStatus('雪', 'ゆき'))!;
      expect(second.noteId, first.noteId);
      expect(second.cardCount, first.cardCount, reason: '覆写不新增卡片');
      final Map<String, String> after = (await store.note(
        first.noteId,
      ))!.fields;
      expect(after.values.any((String v) => v.contains('雪は白い')), isTrue);
      expect(after.values.any((String v) => v.contains('雪が降る')), isFalse);
      expect(cards.canUndoOverwrite(note), isTrue);
      expect(
        (await cards.findExistingCards(
          expression: '雪',
          reading: 'ゆき',
        )).single.canUndoOverwrite,
        isTrue,
      );

      final RemoteOverwriteUndo undone = await cards.undoOverwrite(note);
      expect(undone.ok, isTrue, reason: undone.message);
      expect(undone.canUndo, isFalse);
      // 覆写把没映射到的字段写成空串；字段缺省与空串是同一个值（SrsNoteView.field）。
      expect(filled((await store.note(first.noteId))!.fields), filled(before));
      expect((await cards.undoOverwrite(note)).ok, isFalse, reason: '只撤一次');
      expect(anki.minedPayloads, isEmpty);
    });

    test('isDuplicate 与出处笔记先读复习，不问 Anki', () async {
      final AppModel app = wiredAppModel(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
      );
      final FushiRemoteMiningService service = app.syncHost
          .createRemoteMiningService();
      final String sourceId = CardSourceLink.newSourceId();
      final RemoteMineResult out = await service.mineForwarded(
        ForwardedMinePayload(
          rawPayloadJson: jsonEncode(_fields('風', 'かぜ')),
          sentence: '風が吹く。',
          documentTitle: 'Snow Country',
          source: AnkiMiningSource.book.name,
          sourceLink: CardSourceLink(
            kind: CardSourceKind.book,
            uid: 'book_1',
            sourceId: sourceId,
            chapterIndex: 3,
            charOffset: 120,
            charLength: 1,
            bookKey: 'Snow Country',
          ),
        ),
      );
      expect(out.result, MineResult.success.name);

      expect(await service.isDuplicate(expression: '風', reading: 'かぜ'), isTrue);
      expect(anki.duplicateChecks, 0);

      final FushiRemoteSourceNoteService notes =
          app.syncHost.createRemoteLookupService()
              as FushiRemoteSourceNoteService;
      final AnkiSourceNote? note = await notes.readSourceNote(sourceId);
      expect(note, isNotNull, reason: '对端制进主机复习的卡，回到出处时从复习读');
      expect(note!.sourceId, sourceId);
      expect(anki.sourceReads, 0);
      // 复习里没有的出处（切换前制进 Anki 的卡）才回落去问 Anki——SRS 层的既定语义。
      expect(await notes.readSourceNote(CardSourceLink.newSourceId()), isNull);
      expect(anki.sourceReads, 1);
    });
    test('BUG-4003：游戏串流主机制卡适配器落复习、不写 Anki', () async {
      // 串流卡是替接收端制的：AppModel 的生产工厂给出的适配器每次制卡读的仓库，
      // 必须是遵守挖词目标的主机制卡仓库，而不是裸 Anki 后端（旧实现在挖词目标是
      // 复习、又没配 Anki 牌组的主机上每张串流卡都失败）。
      final FushiGameStreamMiningAdapter adapter = wiredAppModel(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
      ).syncHost.createGameStreamMiningAdapter();

      final MineOutcome out = await adapter.repository().mineEntry(
        rawPayloadJson: jsonEncode(_fields('霧', 'きり')),
        context: const AnkiMiningContext(sentence: '霧が出た。'),
      );

      expect(out.result, MineResult.success);
      expect(anki.minedPayloads, isEmpty, reason: '目标是复习时串流卡不得写主机 Anki');
      final SrsTermStatus? hit = await srsStatus('霧', 'きり');
      expect(hit, isNotNull, reason: '串流卡应落进主机的 Fushi 复习');
      expect(hit!.cardCount, greaterThan(0));
    });
  });

  // 反馈 kEFPY4cuKZ：主机本机打开着一本带作品级配置的书时，替对端制卡仍按激活配置的挖词目标
  // 与落点——复习侧与 Anki 侧读同一份配置，不叠主机的作品会话。
  group('主机本机的作品会话不影响替对端制卡', () {
    /// 装上一层挖词目标 = [target] 的作品会话（绑定配置的快照只有这一个键）。
    void openBoundWork(SrsMiningTarget target) {
      final WorkProfileScope scope = WorkProfileScope.instance;
      addTearDown(scope.debugReset);
      final Object owner = Object();
      final Map<String, String> snapshot = <String, String>{
        PreferencesRepository.srsMiningTargetKey: PrefCodec.encode(target.wire),
      };
      scope.begin(owner);
      scope.install(
        owner,
        WorkProfileSession(
          owner: owner,
          view: ProfileSettingsView(
            profileId: 99,
            profileName: 'bound',
            prefsMap: snapshot,
            prefs: PreferencesRepository.readOnlySnapshot(db, snapshot),
            ankiSettings: const AnkiSettings(),
            dictionaries: const <Dictionary>[],
          ),
          writer: (int profileId, String key, String? raw) async {},
        ),
      );
    }

    test('激活配置 = 复习、书的配置 = Anki：对端转发的卡仍落主机复习', () async {
      await prefs.setSrsMiningTarget(SrsMiningTarget.srs);
      final AppModel app = wiredAppModel(srsEnabled: true, target: null);
      openBoundWork(SrsMiningTarget.anki);
      expect(
        app.prefsRepo.srsMiningTarget,
        SrsMiningTarget.anki,
        reason: '本机制卡跟着书走',
      );
      expect(app.hostSrsMiningTarget, SrsMiningTarget.srs);

      final RemoteMineResult out = await app.syncHost
          .createRemoteMiningService()
          .mineForwarded(forwarded('雪', 'ゆき'));

      expect(out.result, MineResult.success.name);
      expect(anki.minedPayloads, isEmpty, reason: '书的配置不能把对端的卡改发到 Anki');
      expect(await srsStatus('雪', 'ゆき'), isNotNull);
    });

    test('激活配置 = Anki、书的配置 = 复习：对端转发的卡仍写主机 Anki', () async {
      await prefs.setSrsMiningTarget(SrsMiningTarget.anki);
      final AppModel app = wiredAppModel(srsEnabled: true, target: null);
      openBoundWork(SrsMiningTarget.srs);
      expect(app.prefsRepo.srsMiningTarget, SrsMiningTarget.srs);
      expect(
        app.forwardedMiningAnkiRepository,
        same(anki),
        reason: '转发链上没有复习层也不重复制备',
      );
      expect(
        app.hostMiningAnkiRepository,
        isA<MiningSentenceTtsRepository>().having(
          (MiningSentenceTtsRepository r) =>
              (r.inner as MiningLoudnessRepository).inner,
          'inner',
          same(anki),
        ),
        reason: '扩展/主机链只套媒体制备、不套复习层',
      );

      final RemoteMineResult out = await app.syncHost
          .createRemoteMiningService()
          .mineForwarded(forwarded('雨', 'あめ'));

      expect(out.result, MineResult.success.name);
      expect(anki.minedPayloads, hasLength(1));
      expect(await srsStatus('雨', 'あめ'), isNull);
    });
  });

  group('目标 = Anki（与原行为一致）', () {
    for (final ({bool srsEnabled, SrsMiningTarget target}) c
        in <({bool srsEnabled, SrsMiningTarget target})>[
          (srsEnabled: true, target: SrsMiningTarget.anki),
          // 复习模块关着时偏好里的目标不起作用：链上根本没有 SRS 层。
          (srsEnabled: false, target: SrsMiningTarget.srs),
        ]) {
      test('srsEnabled=${c.srsEnabled} target=${c.target.name}：'
          'mineEntry / mineForwarded / isDuplicate 写的是本机 Anki，复习不动', () async {
        final AppModel app = wiredAppModel(
          srsEnabled: c.srsEnabled,
          target: c.target,
        );
        expect(
          app.forwardedMiningAnkiRepository,
          same(anki),
          reason: '转发链是裸本机后端',
        );
        expect(
          app.hostMiningAnkiRepository,
          isA<MiningSentenceTtsRepository>().having(
            (MiningSentenceTtsRepository r) =>
                (r.inner as MiningLoudnessRepository).inner,
            'inner',
            same(anki),
          ),
          reason: '扩展/主机链经媒体制备落本机后端',
        );
        expect(
          app.syncHost.createGameStreamMiningAdapter().repository(),
          same(app.hostMiningAnkiRepository),
          reason: '游戏串流卡走主机制卡仓库',
        );
        final FushiRemoteMiningService service = app.syncHost
            .createRemoteMiningService();

        final RemoteMineResult a = await service.mineEntry(
          fields: _fields('雪', 'ゆき'),
          sentence: '雪が降る。',
        );
        final RemoteMineResult b = await service.mineForwarded(
          forwarded('雨', 'あめ'),
        );
        await service.isDuplicate(expression: '雪', reading: 'ゆき');

        expect(a.result, MineResult.success.name);
        expect(a.deckName, 'Host Anki deck');
        expect(b.result, MineResult.success.name);
        expect(anki.minedPayloads, hasLength(2));
        expect(
          (jsonDecode(anki.minedPayloads[0])
              as Map<String, Object?>)['expression'],
          '雪',
        );
        expect(
          (jsonDecode(anki.minedPayloads[1])
              as Map<String, Object?>)['expression'],
          '雨',
        );
        expect(anki.duplicateChecks, 1);
        expect(await srsStatus('雪', 'ゆき'), isNull);
        expect(await srsStatus('雨', 'あめ'), isNull);
      });
    }
  });

  group('例句 TTS 兜底：扩展 /api/mine 生效、/api/mine/forward 不重复合成（BUG-6958）', () {
    test(
      'mineEntry / mineEntryTo 触发例句 TTS 且不叠主窗口打开作品语言；mineForwarded / mineForwardedTo 跳过',
      () async {
        await prefs.setDefaultContentLanguage('en');
        await setTtsLanguageVoice(
          prefs,
          'en',
          const MiningTtsFallbackVoice.preset('missing-en-sentence-voice'),
          use: TtsVoiceUse.sentence,
        );
        final AppModel app = wiredAppModel(
          srsEnabled: false,
          target: SrsMiningTarget.anki,
        );
        // 模拟主窗口正打开着日文书：替浏览器扩展制卡必须按激活配置的默认语言（en），不能被
        // 主窗口的 currentLookupLanguage（ja）顶掉。
        app.currentLookupLanguage = 'ja';
        final FushiRemoteMiningService service = app.syncHost
            .createRemoteMiningService();
        final FushiRemoteMiningTargetService targeted =
            service as FushiRemoteMiningTargetService;

        final RemoteMineResult ext = await service.mineEntry(
          fields: _fields('snow', 'snəʊ'),
          sentence: 'Snow falls.',
        );
        expect(ext.result, MineResult.success.name);
        expect(
          ext.message,
          isNotNull,
          reason: '浏览器扩展 /api/mine 必须经过例句 TTS 链，并按激活配置语言（en）尝试合成所选预设',
        );

        final RemoteMineLanding extTo = await targeted.mineEntryTo(
          fields: _fields('wind', 'wɪnd'),
          sentence: 'Wind blows.',
        );
        expect(extTo.result.result, MineResult.success.name);
        expect(extTo.result.message, isNotNull);

        final RemoteMineResult fwd = await service.mineForwarded(
          forwarded('雨', 'あめ'),
        );
        expect(fwd.result, MineResult.success.name);
        expect(
          fwd.message,
          isNull,
          reason: '互联转发 /api/mine/forward 已由来源设备制备过媒体，主机不得再合成例句 TTS',
        );

        final RemoteMineLanding fwdTo = await targeted.mineForwardedTo(
          forwarded('霧', 'きり'),
        );
        expect(fwdTo.result.result, MineResult.success.name);
        expect(fwdTo.result.message, isNull);
      },
    );

    test('扩展选非激活配置视图：按视图自身的例句 TTS 偏好合成，转发仍跳过', () async {
      final AppModel app = wiredAppModel(
        srsEnabled: false,
        target: SrsMiningTarget.anki,
      );
      final Map<String, String> viewPrefsMap = <String, String>{
        'default_content_language': PrefCodec.encode('en'),
        kSentenceTtsLanguageVoicesPref: PrefCodec.encode(
          jsonEncode(<String, String>{
            'en': const MiningTtsFallbackVoice.preset(
              'missing-view-sentence-voice',
            ).wire,
          }),
        ),
      };
      final ProfileSettingsView view = ProfileSettingsView(
        profileId: 2,
        profileName: 'English Profile',
        prefsMap: viewPrefsMap,
        prefs: PreferencesRepository.readOnlySnapshot(db, viewPrefsMap),
        ankiSettings: const AnkiSettings(
          fieldMappings: <String, String>{'SentenceAudio': '{sentence-audio}'},
        ),
        dictionaries: const <Dictionary>[],
      );

      expect(
        app.syncHost.hostMiningRepositoryForView(view),
        isA<MiningSentenceTtsRepository>().having(
          (MiningSentenceTtsRepository r) => r.inner,
          'inner',
          isA<MiningLoudnessRepository>(),
        ),
      );
      expect(
        app.syncHost.forwardedMiningRepositoryForView(view),
        isNot(isA<MiningSentenceTtsRepository>()),
      );

      final FushiRemoteMiningService activeService = app.syncHost
          .createRemoteMiningService();
      final FushiRemoteMiningService viewService = app.syncHost
          .extensionRequestServicesForView(view)
          .mining!;

      // 激活配置没配例句声音 → 不合成；视图配了英文例句声音 → 经视图的例句 TTS 链触发。
      final RemoteMineResult activeOut = await activeService.mineEntry(
        fields: _fields('ice', 'aɪs'),
        sentence: 'Ice melts.',
      );
      expect(activeOut.result, MineResult.success.name);
      expect(activeOut.message, isNull);

      final RemoteMineResult viewOut = await viewService.mineEntry(
        fields: _fields('ice', 'aɪs'),
        sentence: 'Ice melts.',
      );
      expect(viewOut.result, MineResult.success.name);
      expect(
        viewOut.message,
        isNotNull,
        reason: '非激活配置视图制卡必须按 view.prefs 走例句 TTS 兜底',
      );

      final RemoteMineResult viewFwd = await viewService.mineForwarded(
        forwarded('霜', 'しも'),
      );
      expect(viewFwd.result, MineResult.success.name);
      expect(viewFwd.message, isNull, reason: '非激活配置视图的转发链同样跳过例句 TTS');
    });

    // 扩展在视频字幕行制卡、取不到解码帧（受保护画面 / 跨源视频）又没有可裁原始流的站点，
    // 请求里只剩字幕时间窗，走纯文本落卡；这句本来有人声，不能配合成音（BUG-172）。
    for (final bool activeProfile in <bool>[true, false]) {
      test('只有字幕时间窗、没有媒体的 /api/mine 不合成例句音'
          '（${activeProfile ? '激活配置' : '非激活配置视图'}）', () async {
        const MiningTtsFallbackVoice voice = MiningTtsFallbackVoice.preset(
          'missing-sentence-voice',
        );
        final AppModel app = wiredAppModel(
          srsEnabled: false,
          target: SrsMiningTarget.anki,
        );
        final FushiRemoteMiningService service;
        if (activeProfile) {
          await prefs.setDefaultContentLanguage('en');
          await setTtsLanguageVoice(
            prefs,
            'en',
            voice,
            use: TtsVoiceUse.sentence,
          );
          service = app.syncHost.createRemoteMiningService();
        } else {
          final Map<String, String> viewPrefs = <String, String>{
            'default_content_language': PrefCodec.encode('en'),
            kSentenceTtsLanguageVoicesPref: PrefCodec.encode(
              jsonEncode(<String, String>{'en': voice.wire}),
            ),
          };
          service = app.syncHost
              .extensionRequestServicesForView(
                ProfileSettingsView(
                  profileId: 2,
                  profileName: 'English Profile',
                  prefsMap: viewPrefs,
                  prefs: PreferencesRepository.readOnlySnapshot(db, viewPrefs),
                  ankiSettings: const AnkiSettings(
                    fieldMappings: <String, String>{
                      'SentenceAudio': '{sentence-audio}',
                    },
                  ),
                  dictionaries: const <Dictionary>[],
                ),
              )
              .mining!;
        }

        final Map<String, dynamic> cue =
            await buildRemoteMineResponse(<String, dynamic>{
              'fields': _fields('snow', 'snəʊ'),
              'sentence': 'Snow falls.',
              'cueStartMs': 61000,
              'clipStartMs': 60800,
              'clipEndMs': 64700,
            }, mining: service);
        expect(cue['result'], MineResult.success.name);
        expect(cue['message'], isNull, reason: '视频字幕行没截到原声时不拿合成音盖过去');

        // 对照：同一份设置下，普通网页的纯文本请求照常配例句音。
        final Map<String, dynamic> text = await buildRemoteMineResponse(
          <String, dynamic>{
            'fields': _fields('wind', 'wɪnd'),
            'sentence': 'Wind blows.',
          },
          mining: service,
        );
        expect(text['result'], MineResult.success.name);
        expect(text['message'], isNotNull);
      });
    }
  });
}
