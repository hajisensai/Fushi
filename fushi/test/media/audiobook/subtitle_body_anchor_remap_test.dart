import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/subtitle_body_anchor_remap.dart';
import 'package:test/test.dart';

import '../../helpers/epub_zip_reader.dart';

class _SelectRecorder extends QueryInterceptor {
  final List<String> selects = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

/// 字幕书正文按 cue 重建后，书内锚点按句子身份迁到新正文
/// （拍板台 design-srtbook-body-rebuild-anchor-remap）。正文用真实生成器
/// （[CuesToEpub]）生成，坐标经阅读器同一张章节映射表（原生）。
AudioCue _cue(int idx, int startMs, String text) => AudioCue()
  ..bookKey = 'b'
  ..chapterHref = 'srt://default'
  ..sentenceIndex = idx
  ..textFragmentId = 'srt://$idx'
  ..text = text
  ..startMs = startMs
  ..endMs = startMs + 5000
  ..audioFileIndex = 0;

const List<String> _texts = <String>[
  '吾輩は猫である。',
  '名前はまだ無い。',
  'どこで生れたかとんと見当がつかぬ。',
  '何でも薄暗いじめじめした所で泣いていた。',
  '吾輩はここで始めて人間というものを見た。',
  'しかもあとで聞くとそれは書生という種族であった。',
  'この書生というのは時々我々を捕えて煮て食うという話である。',
  'しかしその当時は何という考もなかった!',
  'ただ彼の掌に載せられてスーと持ち上げられた時何だかフワフワした感じがあったばかりである。',
];

/// 9 句，每 10 秒一句（同一个音频文件）。
List<AudioCue> _cues(List<String> texts) => <AudioCue>[
  for (int i = 0; i < texts.length; i++) _cue(i, i * 10000, texts[i]),
];

/// 一个音频文件，在 0 / 30 / 60 秒有内嵌章节标记：分成三章（每章三句）。
const List<AudioFileChapterSource> _threeChapters = <AudioFileChapterSource>[
  AudioFileChapterSource(
    fileName: 'a.mp3',
    markers: <AudioChapterMarker>[
      AudioChapterMarker(startMs: 0, title: '一'),
      AudioChapterMarker(startMs: 30000, title: '二'),
      AudioChapterMarker(startMs: 60000, title: '三'),
    ],
  ),
];

Future<GeneratedBodyLayout> _layout(
  Directory dir,
  String name,
  List<AudioCue> cues, {
  List<AudioFileChapterSource> audioFiles = const <AudioFileChapterSource>[],
}) async {
  final String path = '${dir.path}/$name.epub';
  await CuesToEpub.convert(
    title: 'テスト',
    cues: cues,
    audioFiles: audioFiles,
    outputPath: path,
    language: 'ja',
  );
  final EpubZipReader zip = EpubZipReader(File(path).readAsBytesSync());
  final List<String> chapters = <String>[];
  for (int i = 1; zip['OEBPS/chapter-$i.xhtml'] != null; i++) {
    chapters.add(zip['OEBPS/chapter-$i.xhtml']!);
  }
  return GeneratedBodyLayout.fromChapterHtmls(chapters);
}

BodyCue _byId(GeneratedBodyLayout layout, int id) => layout.chapters
    .expand((BodyChapter c) => c.cues)
    .firstWhere((BodyCue c) => c.cueId == id);

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('srt_anchor_remap_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('生成器写出的 cue span 原样读回（转义、縦中横、多行文本）', () {
    const String xhtml =
        '  <p>\n'
        '    <span data-cue-id="3" data-start="1.500" data-end="2.000">'
        'A&amp;B &lt;x&gt;</span>\n'
        '    <span data-cue-id="4" data-start="2.000" data-end="3.000">'
        '何<span class="tcy">!</span>\nはい</span>\n'
        '  </p>\n';
    final List<GeneratedBodyCueSpan> spans = readGeneratedBodyCueSpans(xhtml);
    expect(spans.map((GeneratedBodyCueSpan s) => s.cueId), <int>[3, 4]);
    expect(spans[0].startMs, 1500);
    expect(spans[0].text, 'A&B <x>');
    expect(spans[1].text, '何!\nはい');
  });

  test('只改分章：同一句落到新章里同一个字上', () async {
    final GeneratedBodyLayout before = await _layout(tmp, 'a', _cues(_texts));
    final GeneratedBodyLayout after = await _layout(
      tmp,
      'b',
      _cues(_texts),
      audioFiles: _threeChapters,
    );
    expect(before.chapters, hasLength(1));
    expect(after.chapters, hasLength(3));
    final SubtitleBodyAnchorRemapper remapper = SubtitleBodyAnchorRemapper(
      before,
      after,
    );
    final BodyCue old = _byId(before, 4);
    final BodyCue moved = _byId(after, 4);
    expect(old.studyLength, greaterThan(3));
    expect(old.studyLength, moved.studyLength);
    final RemappedBodyOffset to = remapper.remap(0, old.studyStart + 2)!;
    expect(to.section, 1);
    expect(to.offset, moved.studyStart + 2);
    expect(to.sameSentence, isTrue);

    // 章标题（第一句之前）落到第一句的新章章首。
    final RemappedBodyOffset head = remapper.remap(0, 0)!;
    expect(head.section, 0);
    expect(head.offset, 0);
  });

  test('换了字幕：编号整体挪动时按文本找同一句；被删的句落到最近的前一句', () async {
    final GeneratedBodyLayout before = await _layout(tmp, 'a', _cues(_texts));
    final List<String> edited = List<String>.of(_texts)..removeAt(4);
    final List<AudioCue> newCues = <AudioCue>[
      for (int i = 0; i < edited.length; i++)
        _cue(i, (i < 4 ? i : i + 1) * 10000, edited[i]),
    ];
    final GeneratedBodyLayout after = await _layout(
      tmp,
      'b',
      newCues,
      audioFiles: _threeChapters,
    );
    final SubtitleBodyAnchorRemapper remapper = SubtitleBodyAnchorRemapper(
      before,
      after,
    );

    // 第 4 句被删：落到第 3 句（新编号仍是 3）的句首。
    final RemappedBodyOffset removed = remapper.remap(
      0,
      _byId(before, 4).studyStart + 1,
    )!;
    expect(removed.sameSentence, isFalse);
    expect(removed.section, _byId(after, 3).section);
    expect(removed.offset, _byId(after, 3).studyStart);

    // 第 6 句（旧编号 6、新编号 5）：按文本找到同一句。
    final BodyCue old6 = _byId(before, 6);
    final BodyCue new5 = _byId(after, 5);
    final RemappedBodyOffset kept = remapper.remap(0, old6.studyStart + 3)!;
    expect(kept.sameSentence, isTrue);
    expect(kept.section, new5.section);
    expect(kept.offset, new5.studyStart + 3);
  });

  group('remapBookBodyAnchors', () {
    late FushiDatabase db;
    late _SelectRecorder recorder;
    setUp(() {
      recorder = _SelectRecorder();
      db = FushiDatabase.forTesting(
        NativeDatabase.memory().interceptWith(recorder),
      );
    });
    tearDown(() async => db.close());

    test('阅读位置、书签、收藏句、收藏词、制卡历史一起按句子迁移', () async {
      const String uid = 'body-uid';
      const String key = 'body-key';
      final GeneratedBodyLayout before = await _layout(tmp, 'a', _cues(_texts));
      final GeneratedBodyLayout after = await _layout(
        tmp,
        'b',
        _cues(_texts),
        audioFiles: _threeChapters,
      );
      final int oldCount = before.chapters[0].studyUnitCount;
      int fraction(int offset, int count) => (offset * 10000 / count).round();

      // 阅读位置：精确锚在第 7 句里第 1 个字。
      final ReaderProgressStore store = ReaderProgressStore(db);
      await store.commit(
        LocalProgressWrite(
          bookUid: uid,
          sectionIndex: 0,
          normCharOffset: fraction(_byId(before, 7).studyStart + 1, oldCount),
          charAnchor: ReaderCharAnchor.exact(_byId(before, 7).studyStart + 1),
          atMs: 1700000000000,
        ),
      );
      final ReaderPosition stamped = (await store.findByBookUid(uid))!;

      // 书签：只有分数（旧书签），指着第 5 句句首。
      await db
          .into(db.bookmarks)
          .insert(
            BookmarksCompanion.insert(
              bookUid: uid,
              sectionIndex: 0,
              normCharOffset: fraction(_byId(before, 5).studyStart, oldCount),
              label: 'b',
              createdAt: 1,
              pageInChapter: const Value<int?>(3),
              totalPagesInChapter: const Value<int?>(9),
            ),
          );

      // 收藏句（书域）整句第 2 句；同 bookKey 的视频来源（毫秒）不能动。
      final BodyCue c2 = _byId(before, 2);
      final FavoriteSentenceRepository favorites = FavoriteSentenceRepository(
        db,
      );
      final FavoriteSentence fav = FavoriteSentence(
        text: _texts[2],
        bookTitle: 't',
        createdAt: DateTime(2026),
        bookKey: key,
        sectionIndex: 0,
        normCharOffset: c2.studyStart,
        normCharLength: c2.studyLength,
      );
      await favorites.add(fav);
      final FavoriteSentence video = FavoriteSentence(
        text: 'video',
        bookTitle: 't',
        createdAt: DateTime(2026),
        bookKey: key,
        sectionIndex: 0,
        normCharOffset: 123456,
        normCharLength: 2000,
        source: kFavoriteSentenceSourceVideo,
      );
      await favorites.add(video);

      final BodyCue c8 = _byId(before, 8);
      await db.addFavoriteWord(
        expression: '掌',
        reading: 'てのひら',
        glossary: '',
        sourceType: kStatSourceBook,
        dateKey: '2026-01-01',
        bookKey: key,
        sectionIndex: 0,
        normCharOffset: c8.studyStart + 3,
        normCharLength: 1,
      );
      await db.addMinedSentence(
        source: kStatSourceBook,
        dateKey: '2026-01-01',
        sentence: _texts[6],
        bookKey: key,
        sectionIndex: 0,
        normCharOffset: _byId(before, 6).studyStart,
        normCharLength: _byId(before, 6).studyLength,
      );

      // TTS 断点在第 7 句句首，口径是可匹配字符。
      await db.setTtsResumePoint(
        bookKey: key,
        section: 0,
        matchStart: _byId(before, 7).matchStart,
        offsetMs: 1200,
        audioKey: 'a',
      );
      final TtsResumePointRow heard = (await db.getTtsResumePoint(key))!;

      recorder.selects.clear();
      final SubtitleBodyAnchorRemapReport report = await remapBookBodyAnchors(
        db: db,
        bookUid: uid,
        bookKey: key,
        remapper: SubtitleBodyAnchorRemapper(before, after),
      );
      expect(report.moved.values.fold<int>(0, (int a, int b) => a + b), 6);
      expect(report.fellBack, isEmpty);
      final Iterable<String> minedReads = recorder.selects.where(
        (String s) => s.contains('mined_sentences'),
      );
      expect(minedReads, hasLength(1));
      expect(
        minedReads.single,
        allOf(isNot(contains('*')), isNot(contains('glossary'))),
        reason: '迁锚点不读释义全文',
      );

      final BodyCue n7 = _byId(after, 7);
      final TtsResumePointRow resume = (await db.getTtsResumePoint(key))!;
      expect((resume.section, resume.matchStart), (2, n7.matchStart));
      expect(resume.offsetMs, 1200);
      expect(resume.updatedAt, heard.updatedAt);
      final ReaderPosition pos = (await store.findByBookUid(uid))!;
      expect(pos.sectionIndex, 2);
      expect(pos.charOffset, n7.studyStart + 1);
      expect(
        pos.normCharOffset,
        fraction(n7.studyStart + 1, after.chapters[2].studyUnitCount),
      );
      expect(pos.updatedAt, stamped.updatedAt, reason: '迁移不是一次阅读');

      final BookmarkRow bookmark = (await db.select(db.bookmarks).get()).single;
      expect(bookmark.sectionIndex, 1);
      expect(bookmark.charOffset, _byId(after, 5).studyStart);
      expect(bookmark.pageInChapter, isNull);
      expect(bookmark.totalPagesInChapter, isNull);

      final List<FavoriteSentence> favs = await favorites.getAll();
      final FavoriteSentence movedFav = favs.firstWhere(
        (FavoriteSentence f) => f.id == fav.id,
      );
      expect(movedFav.sectionIndex, 0);
      expect(movedFav.normCharOffset, _byId(after, 2).studyStart);
      expect(movedFav.normCharLength, _byId(after, 2).studyLength);
      final FavoriteSentence keptVideo = favs.firstWhere(
        (FavoriteSentence f) => f.id == video.id,
      );
      expect(keptVideo.normCharOffset, 123456);
      // 旧内容键写了墓碑（别的设备上的旧份不再并回来），新键没有墓碑。
      final Set<String> tombstones = <String>{
        for (final SyncDeletionTombstoneRow r
            in await db.getSyncDeletionTombstonesOfType(
              kFavoriteSentenceTombstoneType,
            ))
          r.itemKey,
      };
      if (FavoriteSentenceRepository.itemKeyOf(fav) !=
          FavoriteSentenceRepository.itemKeyOf(movedFav)) {
        expect(tombstones, contains(FavoriteSentenceRepository.itemKeyOf(fav)));
      }
      expect(
        tombstones,
        isNot(contains(FavoriteSentenceRepository.itemKeyOf(movedFav))),
      );

      final FavoriteWordRow word = (await db.getAllFavoriteWords()).single;
      expect(word.sectionIndex, 2);
      expect(word.normCharOffset, _byId(after, 8).studyStart + 3);
      expect(word.normCharLength, 1);

      final MinedSentenceRow mined = (await db.getAllMinedSentences()).single;
      expect(mined.sectionIndex, 2);
      expect(mined.normCharOffset, _byId(after, 6).studyStart);
    });

    test('同文本的两条收藏句互换坐标：先迁的那条新键不被后迁那条的旧键墓碑压掉', () async {
      // 重复短句：B 在 (0,3)、A 在 (0,6)，前面删了一句后 A 迁到 (0,3)、B 迁到 (0,0)。
      // 先迁 A：B 的旧键 (0,3) 此刻正是 A 的新键，不能给它写墓碑。
      const String key = 'dup-key';
      final FavoriteSentenceRepository favorites = FavoriteSentenceRepository(
        db,
      );
      FavoriteSentence at(String id, int offset) => FavoriteSentence(
        id: id,
        text: 'はい。',
        bookTitle: 't',
        createdAt: DateTime(2026),
        bookKey: key,
        sectionIndex: 0,
        normCharOffset: offset,
        normCharLength: 3,
      );
      await favorites.add(at('a', 6));
      await favorites.add(at('b', 3));
      Future<FavoriteSentenceRow> row(String id) async =>
          (await db.getFavoriteSentenceRowById(id))!;

      expect(
        await favorites.relocateAnchor(
          await row('a'),
          sectionIndex: 0,
          normCharOffset: 3,
          normCharLength: 3,
        ),
        isTrue,
      );
      expect(
        await favorites.relocateAnchor(
          await row('b'),
          sectionIndex: 0,
          normCharOffset: 0,
          normCharLength: 3,
        ),
        isTrue,
      );

      final Set<String> tombstones = <String>{
        for (final SyncDeletionTombstoneRow r
            in await db.getSyncDeletionTombstonesOfType(
              kFavoriteSentenceTombstoneType,
            ))
          r.itemKey,
      };
      final List<FavoriteSentence> all = await favorites.getAll();
      expect(all, hasLength(2));
      for (final FavoriteSentence f in all) {
        expect(
          tombstones,
          isNot(contains(FavoriteSentenceRepository.itemKeyOf(f))),
          reason: '仍在的收藏句 ${f.id} 被墓碑压着，下次同步会被剔掉',
        );
      }
      expect(
        tombstones,
        contains(FavoriteSentenceRepository.itemKeyOf(at('a', 6))),
      );
    });

    test('阅读位置在迁移途中被改过就不覆盖', () async {
      final ReaderProgressStore store = ReaderProgressStore(db);
      await store.commit(
        const LocalProgressWrite(
          bookUid: 'u',
          sectionIndex: 0,
          normCharOffset: 10,
          charAnchor: ReaderCharAnchor.none,
        ),
      );
      final ReaderPosition first = (await store.findByBookUid('u'))!;
      final ReaderProgressOutcome stale = await store.commit(
        RelocatedProgressWrite(
          bookUid: 'u',
          sectionIndex: 4,
          normCharOffset: 20,
          charAnchor: ReaderCharAnchor.exact(5),
          expectedUpdatedAt: first.updatedAt - 1,
        ),
      );
      expect(stale.written, isFalse);
      final ReaderProgressOutcome ok = await store.commit(
        RelocatedProgressWrite(
          bookUid: 'u',
          sectionIndex: 4,
          normCharOffset: 20,
          charAnchor: ReaderCharAnchor.exact(5),
          expectedUpdatedAt: first.updatedAt,
        ),
      );
      expect(ok.written, isTrue);
      final ReaderPosition after = (await store.findByBookUid('u'))!;
      expect(after.sectionIndex, 4);
      expect(after.charOffset, 5);
      expect(after.updatedAt, first.updatedAt);
    });
  });
}
