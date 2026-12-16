// 拍板台 design-favorite-mining-subtitle-tracks：收藏句 / 收藏词在收藏那一刻冻结主 / 副字幕
// 原文（v187 两列），收藏批量制卡据此与即时制卡、网页档队列一样渲染 `{primary-subtitle}` /
// `{secondary-subtitle}`。钉住：
// - 收藏句模型：库行 / wire 往返、空串归一、旧 wire 没有这两个键时为 null；
// - 同步 / 备份合并：没记的一侧整对借记着的一侧，不拼两边；
// - 收藏词：写口冻结、读取口（扩展）还原；
// - 读取点单一实现：收藏句 → 批量制卡输入原样带上；
// - 批量制卡出卡：视频收藏（文件不在 → 纯文字卡）落卡上下文带双字幕，渲染出两个占位符。
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/favorites/favorite_batch_mining_plan.dart';
import 'package:fushi/src/media/favorites/favorite_batch_mining_runner.dart';
import 'package:fushi/src/media/favorites/favorite_mining_item.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_merge_service.dart';

import '../../helpers/memory_prefs.dart';
import '../../helpers/test_platform_services.dart';

const SubtitleTrackTexts _tracks = SubtitleTrackTexts(
  primary: 'これは言葉です。',
  secondary: '这是词语。',
);

FavoriteSentence _videoFavorite({
  String? primary = 'これは言葉です。',
  String? secondary = '这是词语。',
  DateTime? createdAt,
}) => FavoriteSentence(
  id: 'hl_fav',
  text: 'これは言葉です。',
  bookTitle: 'Ep1',
  createdAt: createdAt ?? DateTime(2026, 12, 7, 10),
  bookKey: 'video/missing',
  normCharOffset: 1000,
  normCharLength: 900,
  source: kFavoriteSentenceSourceVideo,
  expression: '言葉',
  reading: 'ことば',
  primarySubtitle: primary,
  secondarySubtitle: secondary,
);

/// 落卡上下文照收不误的仓库：一律成功（noteId 1）。
class _CapturingRepo extends BaseAnkiRepository {
  final List<AnkiMiningContext> contexts = <AnkiMiningContext>[];

  @override
  Future<AnkiFetchResult> fetchConfiguration() => throw UnimplementedError();

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    contexts.add(context);
    return const MineOutcome(
      MineResult.success,
      note: AnkiNoteHandle(collection: 'test', noteId: 1),
    );
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) =>
      throw UnimplementedError();

  @override
  Future<bool> createDeck(String name) => throw UnimplementedError();
}

/// 库接在内存库上的 [AppModel]（runner 只经 [database] / 偏好读写）。
class _RunnerAppModel extends AppModel {
  _RunnerAppModel(this._db) : super(testPlatformServices());

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

void main() {
  group('收藏句模型', () {
    late FushiDatabase db;
    late FavoriteSentenceRepository repo;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      repo = FavoriteSentenceRepository(db);
    });
    tearDown(() async => db.close());

    test('库行往返：主 / 副字幕原文原样落库、读回', () async {
      await repo.add(_videoFavorite());
      final FavoriteSentence stored = (await repo.getAll()).single;
      expect(stored.primarySubtitle, 'これは言葉です。');
      expect(stored.secondarySubtitle, '这是词语。');
      expect(stored.subtitleTracks, _tracks);
    });

    test('空串归一成 null；两侧都没有时读取口回 null', () async {
      await repo.add(_videoFavorite(primary: '', secondary: null));
      final FavoriteSentence stored = (await repo.getAll()).single;
      expect(stored.primarySubtitle, isNull);
      expect(stored.secondarySubtitle, isNull);
      expect(stored.hasSubtitleTracks, isFalse);
      expect(stored.subtitleTracks, isNull);
    });

    test('wire 往返；旧 wire 没有这两个键 → null；没有时整键省略', () {
      final Map<String, dynamic> json = _videoFavorite().toJson();
      expect(json['primarySubtitle'], 'これは言葉です。');
      expect(json['secondarySubtitle'], '这是词语。');
      final FavoriteSentence back = FavoriteSentence.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(back.subtitleTracks, _tracks);

      final Map<String, dynamic> legacy = Map<String, dynamic>.of(json)
        ..remove('primarySubtitle')
        ..remove('secondarySubtitle');
      final FavoriteSentence old = FavoriteSentence.fromJson(legacy);
      expect(old.subtitleTracks, isNull);
      expect(
        old.toJson().keys,
        isNot(
          anyOf(contains('primarySubtitle'), contains('secondarySubtitle')),
        ),
      );
    });

    test('改色 / 换来源身份的副本不丢字幕原文', () {
      final FavoriteSentence base = _videoFavorite();
      expect(base.withColor('red', DateTime(2026)).subtitleTracks, _tracks);
      expect(
        base
            .withOrigin(originSourceId: 'plex:a', originLocator: null)
            .subtitleTracks,
        _tracks,
      );
    });
  });

  group('同步合并', () {
    test('没记的一侧（旧设备 / v187 前的收藏）整对借记着的一侧', () {
      final FavoriteSentence recorded = _videoFavorite(
        createdAt: DateTime(2026, 12, 7, 11),
      );
      final FavoriteSentence legacy = _videoFavorite(
        primary: null,
        secondary: null,
        createdAt: DateTime(2026, 12, 7, 10),
      );
      for (final (List<FavoriteSentence>, List<FavoriteSentence>) sides
          in <(List<FavoriteSentence>, List<FavoriteSentence>)>[
            (<FavoriteSentence>[legacy], <FavoriteSentence>[recorded]),
            (<FavoriteSentence>[recorded], <FavoriteSentence>[legacy]),
          ]) {
        final FavoriteSentence merged =
            AggregateMergeService.mergeFavoriteSentences(
              sides.$1,
              sides.$2,
            ).single;
        expect(merged.createdAt, legacy.createdAt, reason: '身份仍取较早一侧');
        expect(merged.subtitleTracks, _tracks);
      }
    });

    test('两侧都记了：身份那一侧的一对原样保留，不拼两边', () {
      final FavoriteSentence early = _videoFavorite(
        primary: '早い方',
        secondary: null,
        createdAt: DateTime(2026, 12, 7, 10),
      );
      final FavoriteSentence late = _videoFavorite(
        primary: '遅い方',
        secondary: 'later',
        createdAt: DateTime(2026, 12, 7, 11),
      );
      final FavoriteSentence merged =
          AggregateMergeService.mergeFavoriteSentences(
            <FavoriteSentence>[late],
            <FavoriteSentence>[early],
          ).single;
      expect(merged.primarySubtitle, '早い方');
      expect(merged.secondarySubtitle, isNull);
    });
  });

  group('收藏词', () {
    late FushiDatabase db;

    setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() async => db.close());

    test('写口冻结主 / 副字幕原文，读取口还原；没给的来源为 null', () async {
      await db.addFavoriteWord(
        expression: '言葉',
        reading: 'ことば',
        glossary: 'word',
        sourceType: 'video',
        dateKey: '2026-12-07',
        sentence: 'これは言葉です。',
        normCharOffset: 1000,
        normCharLength: 900,
        primarySubtitle: _tracks.primary,
        secondarySubtitle: _tracks.secondary,
      );
      await db.addFavoriteWord(
        expression: '本',
        reading: 'ほん',
        glossary: 'book',
        sourceType: 'book',
        dateKey: '2026-12-07',
        sentence: '本を読む。',
      );
      final Map<String, FavoriteWordRow> rows = <String, FavoriteWordRow>{
        for (final FavoriteWordRow r in await db.select(db.favoriteWords).get())
          r.expression: r,
      };
      expect(rows['言葉']!.subtitleTracks, _tracks);
      expect(rows['本']!.subtitleTracks, isNull);
    });
  });

  test('收藏句 → 批量制卡输入：原样带上冻结的字幕原文', () {
    expect(
      favoriteMiningItemOfSentence(_videoFavorite())!.subtitleTracks,
      _tracks,
    );
    expect(
      favoriteMiningItemOfSentence(
        _videoFavorite(primary: null, secondary: null),
      )!.subtitleTracks,
      isNull,
    );
  });

  group('批量制卡出卡', () {
    late FushiDatabase db;
    late _CapturingRepo anki;
    late FavoriteBatchMiningRunner runner;

    setUp(() async {
      db = await openLoadedMemoryDb();
      final AppModel app = _RunnerAppModel(db);
      await wireMemoryPrefs(app, db: db);
      anki = _CapturingRepo();
      runner = FavoriteBatchMiningRunner(appModel: app, repo: anki);
    });

    Future<FavoriteBatchMineOutcome> mine(FavoriteMiningItem item) =>
        runner.mine(item, <String, String>{
          'expression': item.expression,
          'reading': item.reading,
          'glossary': 'word',
        });

    test('视频收藏（文件不在 → 纯文字卡）：落卡上下文带主 / 副字幕，两个占位符渲染出原文', () async {
      final FavoriteMiningItem item = favoriteMiningItemOfSentence(
        _videoFavorite(),
      )!;
      expect(
        await runner.planFor(item),
        isA<FavoriteTextOnlyPlan>().having(
          (FavoriteTextOnlyPlan p) => p.reason,
          'reason',
          FavoriteTextOnlyReason.videoMissing,
        ),
      );
      final FavoriteBatchMineOutcome outcome = await mine(item);
      expect(outcome.result.status, FavoriteBatchItemStatus.added);
      final AnkiMiningContext context = anki.contexts.single;
      expect(context.subtitleTracks, _tracks);
      const AnkiMiningPayload payload = AnkiMiningPayload(
        expression: '言葉',
        matched: '言葉',
      );
      expect(
        AnkiHandlebarRenderer.render('{primary-subtitle}', payload, context),
        'これは<b>言葉</b>です。',
      );
      expect(
        AnkiHandlebarRenderer.render('{secondary-subtitle}', payload, context),
        '这是词语。',
      );
    });

    test('v187 之前的旧收藏：没有字幕原文，占位符照旧是空串', () async {
      final FavoriteMiningItem item = favoriteMiningItemOfSentence(
        _videoFavorite(primary: null, secondary: null),
      )!;
      await mine(item);
      final AnkiMiningContext context = anki.contexts.single;
      expect(context.subtitleTracks, isNull);
      expect(
        AnkiHandlebarRenderer.render(
          '{primary-subtitle}',
          const AnkiMiningPayload(expression: '言葉', matched: '言葉'),
          context,
        ),
        '',
      );
    });
  });
}
