// 「App 全貌」截图用的库播种：读 tool/site_previews/fetch_library_fixtures.dart 产出的
// library.json，把公有领域 / CC 作品写进干净隔离库，并补上首页 dashboard 需要的进度、
// 学习时长与游戏游玩记录——空库拍出来全是空态，看不出 app 长什么样。
//
// library.json：{books:[{title, author, epub, cover}], videos:[{title, file, cover, seconds}],
//                manga:[{title, series, cbz, cover}], games:[{title, cover}],
//                music:[{title, artist, dir, cover}]}，路径相对该文件。
//
// 另有几块不靠下载素材、直接在这里写的演示数据（全部自拟，不含第三方版权内容）：
// 复习牌组（[seedSitePreviewReview]）、浏览页下载任务（[seedSitePreviewDownloads]）、
// 浏览器站点书签（[seedSitePreviewBrowserSites]）。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/source_library/add_local_folder_source.dart'
    show addLocalFolderAsSource;
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show singleVideoBookUid;
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/srs/srs_card_sample.dart' show srsSampleCardFields;
import 'package:fushi_engine/srs/srs_builtin.dart' show srsFushiCardFieldId;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show LocalProgressWrite, ReaderCharAnchor, ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

/// 播种结果：各域条目在库里的标识，供后续开页 / 断言。
class SitePreviewLibrary {
  SitePreviewLibrary(
    this.bookKeys,
    this.videoUids,
    this.mangaKeys,
    this.gameIds,
  );

  final List<String> bookKeys;
  final List<String> videoUids;
  final List<String> mangaKeys;
  final List<String> gameIds;
}

List<Map<String, Object?>> _items(Map<String, Object?> json, String key) =>
    <Map<String, Object?>>[
      for (final Object? e in (json[key] as List<Object?>? ?? <Object?>[]))
        e! as Map<String, Object?>,
    ];

Future<SitePreviewLibrary> seedSitePreviewLibrary(
  AppModel appModel,
  Directory fixtures,
) async {
  final File manifest = File(p.join(fixtures.path, 'library.json'));
  final Map<String, Object?> json =
      jsonDecode(await manifest.readAsString()) as Map<String, Object?>;
  String abs(Object? rel) => p.normalize(p.join(fixtures.path, rel! as String));

  final FushiDatabase db = appModel.database;
  final DateTime now = DateTime.now();
  final String deviceId = await db.getOrCreateStudyDeviceId();

  Future<void> segment(
    String kind,
    String key,
    String title, {
    required int daysAgo,
    required int hour,
    required int minutes,
    int chars = 0,
  }) async {
    final DateTime start = DateTime(
      now.year,
      now.month,
      now.day - daysAgo,
      hour,
      5,
    );
    await db.upsertStudySegment(
      StudySegmentsCompanion.insert(
        uid: FushiDatabase.newStudySegmentUid(),
        deviceId: deviceId,
        mediaKind: kind,
        mediaKey: key,
        title: title,
        startAt: start.millisecondsSinceEpoch,
        endAt: start.add(Duration(minutes: minutes)).millisecondsSinceEpoch,
        dateKey: _kCal.dateKeyOf(start),
        hour: start.hour,
        durationMs: Value(minutes * 60 * 1000),
        chars: Value(chars),
        updatedAt: start.millisecondsSinceEpoch,
      ),
    );
  }

  // ── 书：倒序导入，让清单第一本成为「最近添加」之首；前几本带阅读进度 ──
  final List<String> bookKeys = <String>[];
  final List<Map<String, Object?>> books = _items(json, 'books');
  for (final Map<String, Object?> b in books.reversed) {
    final String path = abs(b['epub']);
    bookKeys.insert(
      0,
      await EpubImporter.importFromPath(
        db: db,
        filePath: path,
        fileName: p.basename(path),
      ),
    );
  }
  final ReaderProgressStore positions = ReaderProgressStore(db);
  // 进度：第一本读到约四成（首页「继续阅读」主卡），后两本少量。
  const List<(int, int)> bookProgress = <(int, int)>[
    (1, 4200),
    (0, 9000),
    (0, 2500),
  ];
  for (int i = 0; i < bookKeys.length && i < bookProgress.length; i++) {
    final EpubBookRow? row = await db.getEpubBook(bookKeys[i]);
    if (row == null) continue;
    await positions.commit(
      LocalProgressWrite(
        bookUid: row.uid,
        sectionIndex: bookProgress[i].$1,
        normCharOffset: bookProgress[i].$2,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );
  }
  for (int i = 0; i < bookKeys.length && i < 2; i++) {
    final String title = books[i]['title']! as String;
    await segment(
      kActivityMediaBook,
      bookKeys[i],
      title,
      daysAgo: 0,
      hour: 9 + i * 11,
      minutes: 72 - i * 30,
      chars: 21000 - i * 9000,
    );
    await segment(
      kActivityMediaBook,
      bookKeys[i],
      title,
      daysAgo: 1,
      hour: 21,
      minutes: 40,
      chars: 12000,
    );
  }

  // ── 视频：海报直接写 coverPath；全部带观看进度（「继续观看」排满），前三部记学习时长 ──
  final VideoBookRepository videoRepo = VideoBookRepository(db);
  final List<String> videoUids = <String>[];
  final List<Map<String, Object?>> videos = _items(json, 'videos');
  for (final Map<String, Object?> v in videos.reversed) {
    final String path = abs(v['file']);
    final String uid = singleVideoBookUid(path);
    await videoRepo.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value(uid),
        title: Value(v['title']! as String),
        videoPath: Value(rootRegistry.toStored(path)),
        coverPath: Value(rootRegistry.toStored(abs(v['cover']))),
      ),
    );
    videoUids.insert(0, uid);
  }
  for (int i = 0; i < videoUids.length; i++) {
    // 进度落在产物片长以内（三到八成），不然一抽到真实时长就显示「已看完」。
    final double seconds =
        double.tryParse('${videos[i]['seconds'] ?? ''}') ?? 3;
    await VideoProgressStore.of(db).putPosition(
      VideoProgressKey(videoUids[i]),
      positionMs: (seconds * 1000 * (0.3 + 0.1 * (i % 6))).round(),
      at: now.subtract(Duration(hours: i + 1)).millisecondsSinceEpoch,
    );
    if (i >= 3) continue;
    await segment(
      kActivityMediaVideo,
      videoUids[i],
      videos[i]['title']! as String,
      daysAgo: 0,
      hour: 14 + i,
      minutes: 25 - i * 6,
      chars: 600,
    );
  }

  // ── 漫画：每集一个 CBZ，封面即首页 ──
  final List<String> mangaKeys = <String>[];
  for (final Map<String, Object?> m in _items(json, 'manga').reversed) {
    mangaKeys.insert(
      0,
      await MangaArchiveImporter.importArchive(
        db: db,
        archivePath: abs(m['cbz']),
        title: m['title']! as String,
      ),
    );
  }

  // ── 游戏：假 exe 路径 + 封面 + 近几天的游玩记录 ──
  final List<String> gameIds = <String>[];
  final List<GalgameEntry> games = <GalgameEntry>[];
  final List<Map<String, Object?>> gameItems = _items(json, 'games');
  for (int i = 0; i < gameItems.length; i++) {
    final Map<String, Object?> g = gameItems[i];
    final String id = 'site-preview-game-$i';
    gameIds.add(id);
    games.add(
      GalgameEntry(
        id: id,
        name: g['title']! as String,
        exePath: 'C:\\Games\\site-preview-$i\\game.exe',
        workdir: 'C:\\Games\\site-preview-$i',
        addedAt: now.subtract(Duration(days: 20 - i)),
        coverPath: abs(g['cover']),
      ),
    );
  }
  await appModel.galgameRepo.addAll(games);
  for (int i = 0; i < gameIds.length; i++) {
    for (int d = 0; d < 3 - (i ~/ 2); d++) {
      final DateTime start = DateTime(
        now.year,
        now.month,
        // 从昨天往前排：今天的「继续」主卡留给书（游戏最近一次比读书早）。
        now.day - 1 - d - i,
        20 - i,
      );
      final DateTime end = start.add(Duration(minutes: 70 - i * 12));
      await db.insertGalgameSession(
        gameId: gameIds[i],
        startMs: start.millisecondsSinceEpoch,
        endMs: end.millisecondsSinceEpoch,
        durationSeconds: end.difference(start).inSeconds,
      );
    }
  }
  await appModel.galgameRepo.load();

  // ── 音乐：素材目录 music/ 整个登记成本地音乐来源，走真实扫描入库（标签 / 目录封面）──
  int musicTracks = 0;
  if (_items(json, 'music').isNotEmpty) {
    await addLocalFolderAsSource(
      db: db,
      transcribeAudiobook: null,
      kind: SourceLibraryKind.music,
      path: p.join(fixtures.path, 'music'),
    );
    musicTracks = (await db.select(db.musicTracks).get()).length;
  }

  debugPrint(
    '[site-preview] seeded books=${bookKeys.length} '
    'videos=${videoUids.length} manga=${mangaKeys.length} '
    'games=${gameIds.length} musicTracks=$musicTracks',
  );
  return SitePreviewLibrary(bookKeys, videoUids, mangaKeys, gameIds);
}

/// 复习牌组里的一条演示词：词 / 带注音写法 / 读音 / 例句（`<b>` 标出目标词）/ 例句译文 / 释义。
///
/// 例句与释义全部自拟（用词取自本库播种的公有领域作品，不抄任何词典条目）。
typedef _ReviewWord = (String, String, String, String, String, String);

const List<(String, List<_ReviewWord>)>
_kReviewDecks = <(String, List<_ReviewWord>)>[
  (
    '吾輩は猫である',
    <_ReviewWord>[
      ('吾輩', '吾輩[わがはい]', 'わがはい', '<b>吾輩</b>は猫である。', '我是猫。', '我（旧时自称，略带自负）'),
      (
        '薄暗い',
        '薄暗[うすぐら]い',
        'うすぐらい',
        '<b>薄暗い</b>所で泣いていた。',
        '在昏暗的地方哭着。',
        '微暗的，昏暗的',
      ),
      ('記憶', '記憶[きおく]', 'きおく', 'その時の<b>記憶</b>だけはある。', '只记得那时的事。', '记忆'),
      (
        '書生',
        '書生[しょせい]',
        'しょせい',
        '<b>書生</b>という人間を見た。',
        '见到了一个叫书生的人。',
        '寄住他人家中的学生',
      ),
      ('掌', '掌[てのひら]', 'てのひら', '<b>掌</b>に載せられた。', '被放在了手掌上。', '手掌'),
      (
        '見当',
        '見当[けんとう]',
        'けんとう',
        'どこで生れたか<b>見当</b>がつかぬ。',
        '不知道是在哪里出生的。',
        '估计，头绪',
      ),
      ('穏やか', '穏[おだ]やか', 'おだやか', '<b>穏やか</b>な日が続く。', '平静的日子持续着。', '平稳的，安详的'),
      ('退屈', '退屈[たいくつ]', 'たいくつ', '毎日が<b>退屈</b>で仕方がない。', '每天都无聊得不得了。', '无聊，厌倦'),
    ],
  ),
  (
    '坊っちゃん',
    <_ReviewWord>[
      (
        '無鉄砲',
        '無鉄砲[むてっぽう]',
        'むてっぽう',
        '親譲りの<b>無鉄砲</b>で損ばかりしている。',
        '因为天生鲁莽，总是吃亏。',
        '鲁莽，不顾后果',
      ),
      ('損', '損[そん]', 'そん', '子供の時から<b>損</b>ばかりしている。', '从小就一直吃亏。', '吃亏，损失'),
      ('威張る', '威張[いば]る', 'いばる', '同級生に<b>威張って</b>みせた。', '在同学面前耍威风。', '摆架子，逞威风'),
      (
        '腰を抜かす',
        '腰[こし]を抜[ぬ]かす',
        'こしをぬかす',
        '驚いて<b>腰を抜かした</b>。',
        '吓得瘫软在地。',
        '吓瘫，吓得站不起来',
      ),
      ('乱暴', '乱暴[らんぼう]', 'らんぼう', '<b>乱暴</b>な口をきく。', '说话粗野。', '粗暴，蛮横'),
      ('勘定', '勘定[かんじょう]', 'かんじょう', '<b>勘定</b>を済ませて宿を出た。', '结了账离开旅馆。', '结账；计算'),
    ],
  ),
  (
    '羅生門',
    <_ReviewWord>[
      (
        '下人',
        '下人[げにん]',
        'げにん',
        '一人の<b>下人</b>が雨やみを待っていた。',
        '一个仆人在等雨停。',
        '仆人，地位低的人',
      ),
      ('雨やみ', '雨[あま]やみ', 'あまやみ', '羅生門の下で<b>雨やみ</b>を待つ。', '在罗生门下等雨停。', '雨停'),
      (
        '途方に暮れる',
        '途方[とほう]に暮[く]れる',
        'とほうにくれる',
        '行き所がなくて<b>途方に暮れて</b>いた。',
        '无处可去，一筹莫展。',
        '走投无路，不知所措',
      ),
      ('勇気', '勇気[ゆうき]', 'ゆうき', '盗人になる<b>勇気</b>が出なかった。', '鼓不起当强盗的勇气。', '勇气'),
      ('梯子', '梯子[はしご]', 'はしご', '<b>梯子</b>の中段に身を縮めた。', '缩身在梯子中段。', '梯子'),
    ],
  ),
  (
    '日常会話',
    <_ReviewWord>[
      ('大好き', '大好[だいす]き', 'だいすき', '甘いものが<b>大好き</b>です。', '我最喜欢甜食。', '非常喜欢'),
      ('通う', '通[かよ]う', 'かよう', '毎日図書館に<b>通って</b>いる。', '每天都去图书馆。', '往来，定期去'),
      (
        '待ち合わせ',
        '待[ま]ち合[あ]わせ',
        'まちあわせ',
        '駅前で<b>待ち合わせ</b>をした。',
        '约在车站前碰头。',
        '约好碰面',
      ),
      ('お腹が空く', 'お腹[なか]が空[す]く', 'おなかがすく', 'もう<b>お腹が空いた</b>。', '肚子已经饿了。', '肚子饿'),
      ('遠慮', '遠慮[えんりょ]', 'えんりょ', 'どうぞご<b>遠慮</b>なく。', '请别客气。', '客气，顾虑'),
      ('懐かしい', '懐[なつ]かしい', 'なつかしい', 'この歌は<b>懐かしい</b>。', '这首歌让人怀念。', '怀念的'),
      ('片付ける', '片付[かたづ]ける', 'かたづける', '部屋を<b>片付けた</b>。', '把房间收拾好了。', '收拾，整理'),
    ],
  ),
];

/// 复习：建「日本語」父牌组与几个子牌组，按作品放演示词，答掉一部分，让今日计划、牌组进度
/// 都有数。调用前要先打开复习模块（模块关着时拿不到 [SrsDbStore]）。
Future<void> seedSitePreviewReview(SrsDbStore store) async {
  await store.ensureBuiltins();
  final String uid = store.profileUid;
  final String root = await store.createDeck('日本語');
  final DateTime now = DateTime.now();
  int created = 0;
  int answered = 0;
  for (int d = 0; d < _kReviewDecks.length; d++) {
    final (String deckName, List<_ReviewWord> words) = _kReviewDecks[d];
    final String deck = await store.createDeck(deckName, parentId: root);
    for (int i = 0; i < words.length; i++) {
      final (
        String term,
        String furigana,
        String reading,
        String sentence,
        String translation,
        String meaning,
      ) = words[i];
      final Map<String, String> fields = <String, String>{
        ...srsSampleCardFields(),
        'Term': term,
        'TermFurigana': furigana,
        'TermReading': reading,
        'Sentence': sentence,
        'SentenceTranslation': translation,
        'MainDefinition': meaning,
        'Glossary': meaning,
        'Media': '',
        'PitchPosition': '',
        'PitchCategories': '',
        'Frequency': '',
        'FrequencyRank': '',
        'Source': deckName,
        'IsWordAndSentenceCard': '',
      };
      final String note = await store.createNote(
        noteTypeId: store.fushiCardNoteTypeId,
        deckId: deck,
        createdAt: now
            .subtract(Duration(days: 12 - d * 2, minutes: i))
            .millisecondsSinceEpoch,
        fieldsById: <String, String>{
          for (final MapEntry<String, String> e in fields.entries)
            srsFushiCardFieldId(uid, e.key): e.value,
        },
      );
      created++;
      // 每个牌组前一半多一点答掉（有对有错），其余留作新卡。
      if (i < words.length ~/ 2 + 1) {
        final String card = (await store.cardsOfNote(note)).first.id;
        await store.answer(
          card,
          i % 3 == 2 ? 1 : 3,
          durationMs: 5200 + i * 700,
        );
        answered++;
      }
    }
  }
  debugPrint('[site-preview] seeded review notes=$created answered=$answered');
}

/// 浏览 › 下载：几条已完成的下载任务（Blender 开放电影，CC BY，官方经 BitTorrent 分发）。
/// 只写已完成态：进行中的任务会被下载流水线接手、真的去连 BT 网络。
Future<void> seedSitePreviewDownloads(FushiDatabase db) async {
  const List<(String, String, int, int)> films = <(String, String, int, int)>[
    ('Sintel', '08ada5a7a6183aae1e09d831df6748d566095a10', 2010, 3),
    ('Big Buck Bunny', 'dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c', 2008, 9),
    ('Tears of Steel', '209c8226b299b308beaf2b9cd3fb49212dbd13ec', 2012, 26),
    ('Cosmos Laundromat', 'c9e15763f722f23e98a29decdfae341b98d53056', 2015, 50),
  ];
  final int now = DateTime.now().millisecondsSinceEpoch;
  for (final (String title, String hash, int year, int hoursAgo) in films) {
    final int done = now - hoursAgo * 3600 * 1000;
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: 'site-preview-$hash',
        resourceProvider: 'manual',
        selectedResourceId: hash,
        magnetUri: Value<String?>('magnet:?xt=urn:btih:$hash'),
        torrentHash: Value<String?>(hash),
        resourceTitle: Value<String?>(title),
        mediaKind: 'movie',
        title: title,
        year: Value<int?>(year),
        backendKind: 'embedded',
        backendProfileId: const Value<String?>('default'),
        fingerprint: 'embedded/default',
        lifecycle: const Value<String>(VideoDownloadJobLifecycle.completed),
        stage: const Value<String>(VideoDownloadJobStage.import),
        stageProgress: const Value<double>(1),
        createdAt: done - 40 * 60 * 1000,
        updatedAt: done,
        completedAt: Value<int?>(done),
      ),
    );
  }
  debugPrint('[site-preview] seeded downloads=${films.length}');
}

/// 浏览器：几个学日语常用、内容公开的站点书签（只是书签，不抓任何站内内容）。
Future<void> seedSitePreviewBrowserSites(AppModel appModel) async {
  await appModel.prefsRepo.setWebBrowserSitesJson(
    jsonEncode(<Map<String, String>>[
      <String, String>{'name': '青空文庫', 'url': 'https://www.aozora.gr.jp/'},
      <String, String>{
        'name': 'Wikipedia（日本語）',
        'url': 'https://ja.wikipedia.org/',
      },
      <String, String>{
        'name': 'Pepper&Carrot',
        'url': 'https://www.peppercarrot.com/ja/',
      },
      <String, String>{
        'name': 'Blender Studio',
        'url': 'https://studio.blender.org/',
      },
      <String, String>{
        'name': 'Internet Archive',
        'url': 'https://archive.org/',
      },
      <String, String>{
        'name': 'Wiktionary（日本語）',
        'url': 'https://ja.wiktionary.org/',
      },
      <String, String>{
        'name': 'Wikisource（日本語）',
        'url': 'https://ja.wikisource.org/',
      },
      <String, String>{
        'name': '国立国会図書館デジタルコレクション',
        'url': 'https://dl.ndl.go.jp/',
      },
      <String, String>{'name': 'Tatoeba', 'url': 'https://tatoeba.org/ja/'},
      <String, String>{
        'name': 'Wikimedia Commons',
        'url': 'https://commons.wikimedia.org/',
      },
    ]),
  );
}
