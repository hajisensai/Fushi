// 正文丢了的 TXT 书换一种分章写法重新导入：按「第几章 + 章内偏移」存的东西都还在原来那句上。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/subtitle_body_anchor_remap.dart';
import 'package:fushi_engine/media/audiobook/text_split_anchor_remap.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/stats/study_char_count.dart';
import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/tts/cast/cast_first_person.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

const String _title = '换写法的书';
const String _marker = '标记句就在这里';
const TextChapterRule _custom = TextChapterRule.custom('^【.+】');
const TextChapterRule _bySize = TextChapterRule(TextChapterFormat.none);

/// 自定义写法 4 章、自动写法 12 章；标记句在自定义写法的第 3 章中段。
String _text({String tail = ''}) => <String>[
  for (int c = 0; c < 4; c++) ...<String>[
    '【第$c部】',
    for (int i = 0; i < 120; i++) ...<String>[
      if (i % 40 == 0) '第${c * 3 + i ~/ 40 + 1}章 计数的写法',
      if (c == 2 && i == 70) _marker,
      '第$c段第$i句，Lin looked up at the sky, 想着该往哪里走。',
      '',
    ],
  ],
  tail,
].join('\n');

void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('txt_split_');
    EpubStorage.debugBaseDirectoryOverride = tmp.path;
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    enginePaths = const UninstalledEnginePaths();
    tmp.deleteSync(recursive: true);
  });

  Future<EpubBookRow> import(
    TextChapterRule rule, {
    String? text,
    void Function()? onUncertain,
  }) async {
    final String key = await EpubImporter.import(
      db: db,
      bytes: TextToEpub.convertText(
        content: text ?? _text(),
        title: _title,
        language: BookLanguageEvidence.none,
        chapterRule: rule,
      ),
      fileName: '$_title.epub',
      onPositionsUncertain: onUncertain,
    );
    return (await db.getEpubBook(key))!;
  }

  String dirOf(EpubBookRow row) =>
      rootRegistry.localPathOrEmpty(row.extractDir);
  void lose(EpubBookRow row) =>
      Directory(dirOf(row)).deleteSync(recursive: true);

  /// 第 [section] 章的文件名。
  String hrefOf(EpubBookRow row, int section) =>
      EpubParser.parseFromExtracted(dirOf(row)).chapters[section].href;

  Future<Directory> castDir() =>
      enginePaths.areaDirectory(EngineStorageArea.ttsCast);

  /// 标记句在哪一章、章内第几个学习单位、第几个可匹配字符。
  ({int section, int study, int matchable}) markerIn(EpubBookRow row) {
    final EpubBook book = EpubParser.parseFromExtracted(dirOf(row));
    for (int s = 0; s < book.chapters.length; s++) {
      final String plain = book.chapterPlainText(s);
      final List<String> around = plain.split(_marker);
      if (around.length == 1) continue;
      return (
        section: s,
        study: countStudyChars(around.first),
        matchable: AudioTextNormalizer.normalizeBatch(<String>[
          plain,
        ]).single.indexOf(_marker),
      );
    }
    fail('标记句不见了');
  }

  for (final (TextChapterRule from, TextChapterRule to)
      in const <(TextChapterRule, TextChapterRule)>[
        (_custom, TextChapterRule.automatic),
        (TextChapterRule.automatic, _custom),
        (_custom, _bySize),
        (_bySize, _custom),
      ]) {
    test('${from.format.name} → ${to.format.name}：位置、书签、收藏、制卡、'
        '有声书 cue 都跟着那一句', () async {
      final EpubBookRow old = await import(from);
      final ({int section, int study, int matchable}) was = markerIn(old);
      const int length = _marker.length;
      final ReaderProgressStore store = ReaderProgressStore(db);
      await store.commit(
        LocalProgressWrite(
          bookUid: old.uid,
          sectionIndex: was.section,
          normCharOffset: 1,
          charAnchor: ReaderCharAnchor.exact(was.study),
          atMs: 1700000000000,
        ),
      );
      final ReaderPosition stamped = (await store.findByBookUid(old.uid))!;
      await db
          .into(db.bookmarks)
          .insert(
            BookmarksCompanion.insert(
              bookUid: old.uid,
              sectionIndex: was.section,
              normCharOffset: 1,
              label: 'b',
              createdAt: 1,
              charOffset: Value<int>(was.study),
            ),
          );
      final FavoriteSentenceRepository favorites = FavoriteSentenceRepository(
        db,
      );
      await favorites.add(
        FavoriteSentence(
          text: _marker,
          bookTitle: _title,
          createdAt: DateTime(2026),
          bookKey: old.bookKey,
          sectionIndex: was.section,
          normCharOffset: was.study,
          normCharLength: length,
        ),
      );
      await db.addFavoriteWord(
        expression: '标记',
        reading: '',
        glossary: '',
        sourceType: kStatSourceBook,
        dateKey: '2026-01-01',
        bookKey: old.bookKey,
        sectionIndex: was.section,
        normCharOffset: was.study,
        normCharLength: 2,
      );
      await db.addMinedSentence(
        source: kStatSourceBook,
        dateKey: '2026-01-01',
        sentence: _marker,
        bookKey: old.bookKey,
        sectionIndex: was.section,
        normCharOffset: was.study,
        normCharLength: length,
      );
      AudioCuesCompanion cue(int index, String fragment) =>
          AudioCuesCompanion.insert(
            bookKey: old.bookKey,
            chapterHref: index == 2
                ? 'srt://default'
                : hrefOf(old, was.section),
            sentenceIndex: index,
            textFragmentId: fragment,
            cueText: _marker,
            startMs: index * 1000,
            endMs: index * 1000 + 900,
            audioFileIndex: 0,
          );
      await db.replaceCuesForBook(old.bookKey, <AudioCuesCompanion>[
        cue(
          0,
          SubtitleRematchCodec.encodeHit(
            sectionIndex: was.section,
            normCharStart: was.matchable,
            normCharEnd: was.matchable + length,
          ),
        ),
        cue(1, ''),
        cue(2, ''),
      ]);
      final TtsCastStore casts = TtsCastStore(await castDir());
      final SeriesCastStore series = SeriesCastStore(await castDir());
      CastAvatar avatar() =>
          CastAvatar(file: 'a.png', book: old.bookKey, section: was.section);
      await casts.save(
        old.bookKey,
        TtsCast(
          lines: <String, TtsCastLine>{
            ttsLineKey(was.section, was.matchable): const TtsCastLine(
              speaker: '小林',
              source: TtsCastSource.user,
            ),
          },
          pov: <int, List<TtsCastPov>>{
            was.section: const <TtsCastPov>[TtsCastPov(name: '小林')],
          },
          leads: <int, List<String>>{
            was.section: <String>['小林'],
          },
          avatars: <String, List<CastAvatar>>{
            '小林': <CastAvatar>[avatar()],
          },
          annotatedSections: <int>{
            for (int s = 0; s < old.chapterCount; s++) s,
          },
        ),
      );
      await series.update('系列', (SeriesCastProfile profile) {
        addCastAvatar(profile.voices.avatars, '小林', avatar());
        addCastAvatar(
          profile.voices.avatars,
          '别的书',
          CastAvatar(file: 'b.png', book: 'other', section: was.section),
        );
      });
      await db.setTtsResumePoint(
        bookKey: old.bookKey,
        section: was.section,
        matchStart: was.matchable,
        offsetMs: 300,
        audioKey: 'a',
      );
      final TtsResumePointRow heard = (await db.getTtsResumePoint(
        old.bookKey,
      ))!;
      final ({int count, int maxId}) version = await db.audioCueVersion(
        old.bookKey,
      );

      lose(old);
      final EpubBookRow now = await import(to);
      expect(now.uid, old.uid);
      expect(TextChapterRule.tryDecode(now.textChapterRule), to);
      expect(now.chapterCount, isNot(old.chapterCount));
      final ({int section, int study, int matchable}) at = markerIn(now);

      final ReaderPosition pos = (await store.findByBookUid(old.uid))!;
      expect((pos.sectionIndex, pos.charOffset), (at.section, at.study));
      expect(pos.updatedAt, stamped.updatedAt, reason: '换写法不是一次阅读');
      final BookmarkRow mark = (await db.select(db.bookmarks).get()).single;
      expect((mark.sectionIndex, mark.charOffset), (at.section, at.study));
      final FavoriteSentence fav = (await favorites.getAll()).single;
      expect(
        (fav.sectionIndex, fav.normCharOffset, fav.normCharLength),
        (at.section, at.study, length),
      );
      final FavoriteWordRow word =
          (await db.select(db.favoriteWords).get()).single;
      expect((word.sectionIndex, word.normCharOffset), (at.section, at.study));
      final MinedSentenceRow mined =
          (await db.select(db.minedSentences).get()).single;
      expect(
        (mined.sectionIndex, mined.normCharOffset),
        (at.section, at.study),
      );
      final List<AudioCueRow> cues = await db.getCuesForBook(old.bookKey);
      final SubtitleRematchFragment hit = SubtitleRematchCodec.tryDecode(
        cues.first.textFragmentId,
      )!;
      expect(
        (hit.sectionIndex, hit.normCharStart, hit.normCharEnd),
        (at.section, at.matchable, at.matchable + length),
      );
      final TtsResumePointRow resume = (await db.getTtsResumePoint(
        old.bookKey,
      ))!;
      expect((resume.section, resume.matchStart), (at.section, at.matchable));
      expect((resume.offsetMs, resume.updatedAt), (300, heard.updatedAt));
      expect(cues.first.chapterHref, hrefOf(now, at.section));
      expect(
        cues[1].chapterHref,
        anyOf(<Matcher>[
          for (int s = 0; s < now.chapterCount; s++) equals(hrefOf(now, s)),
        ]),
      );
      expect(cues.last.chapterHref, 'srt://default');
      expect(cues.map((AudioCueRow c) => c.sentenceIndex), <int>[0, 1, 2]);
      expect(cues.last.textFragmentId, isEmpty);

      final TtsCast cast = await casts.load(old.bookKey);
      expect(cast.lines.keys, <String>[ttsLineKey(at.section, at.matchable)]);
      expect(cast.speakerOf(at.section, at.matchable), '小林');
      expect(cast.narratorsOf(at.section).single.name, '小林');
      expect(cast.leads[at.section], <String>['小林']);
      expect(cast.annotatedSections, <int>{
        for (int s = 0; s < now.chapterCount; s++) s,
      });
      final int start = cast.avatars['小林']!.single.section;
      expect(start, lessThanOrEqualTo(at.section));
      final CastAvatars shared = (await series.load('系列')).voices.avatars;
      expect(shared['小林']!.single.section, start);
      expect(shared['别的书']!.single.section, was.section);
      expect(await db.audioCueVersion(old.bookKey), isNot(version));
    });
  }

  Future<(int, int)> reread(
    EpubBookRow old, {
    required TextChapterRule rule,
    required String text,
    required (int, int) from,
  }) async {
    final ReaderProgressStore store = ReaderProgressStore(db);
    await store.commit(
      LocalProgressWrite(
        bookUid: old.uid,
        sectionIndex: from.$1,
        normCharOffset: 1,
        charAnchor: ReaderCharAnchor.exact(from.$2),
      ),
    );
    lose(old);
    await import(rule, text: text);
    final ReaderPosition pos = (await store.findByBookUid(old.uid))!;
    return (pos.sectionIndex, pos.charOffset!);
  }

  test('写法同是自动、识别规则改过（或老书没存写法）：章变了，位置照样跟着那一句', () async {
    for (final String? stored in <String?>[
      TextChapterRule.automatic.encode(),
      null,
    ]) {
      // 用另一种切法充当「旧版识别规则切出来的自动」。
      final EpubBookRow book = await import(_custom);
      await db.updateEpubBookChapters(
        book.bookKey,
        chapterCount: book.chapterCount,
        chaptersJson: book.chaptersJson,
        textChapterRule: Value<String?>(stored),
      );
      final ({int section, int study, int matchable}) was = markerIn(book);
      final (int, int) moved = await reread(
        book,
        rule: TextChapterRule.automatic,
        text: _text(),
        from: (was.section, was.study),
      );
      final EpubBookRow now = (await db.getEpubBook(book.bookKey))!;
      expect(now.chapterCount, isNot(book.chapterCount));
      final ({int section, int study, int matchable}) at = markerIn(now);
      expect(moved, (at.section, at.study));
      await db.deleteEpubBook(book.bookKey);
    }
  });

  test('写法没变、TXT 改过：章还是那几章，位置不动', () async {
    final EpubBookRow old = await import(_custom);
    expect(
      await reread(
        old,
        rule: _custom,
        text: _text().replaceFirst('第0段第0句', '第0段第0句改长了一些'),
        from: (2, 500),
      ),
      (2, 500),
    );
  });

  test('换了写法、TXT 后面又多了几章：前面的位置仍对得上', () async {
    final EpubBookRow old = await import(_custom);
    final ({int section, int study, int matchable}) was = markerIn(old);
    final (int, int) moved = await reread(
      old,
      rule: TextChapterRule.automatic,
      text: _text(tail: '第13章 新章\n新的正文。'),
      from: (was.section, was.study),
    );
    final ({int section, int study, int matchable}) at = markerIn(
      (await db.getEpubBook(old.bookKey))!,
    );
    expect(moved, (at.section, at.study));
  });

  test('旧口径的每章字数按比例折算；没有字数的老行不动', () async {
    for (final bool counted in <bool>[true, false]) {
      final EpubBookRow book = await import(_custom);
      final List<Object?> chapters = <Object?>[
        for (final Object? c in jsonDecode(book.chaptersJson) as List<Object?>)
          if (c case final Map<String, Object?> chapter)
            <String, Object?>{
              ...chapter,
              'charCaliber': 1,
              'characters': counted ? (chapter['characters']! as int) * 2 : 0,
            },
      ];
      await db.updateEpubBookChapters(
        book.bookKey,
        chapterCount: book.chapterCount,
        chaptersJson: jsonEncode(chapters),
      );
      final ({int section, int study, int matchable}) was = markerIn(book);
      final (int, int) moved = await reread(
        (await db.getEpubBook(book.bookKey))!,
        rule: TextChapterRule.automatic,
        text: _text(),
        from: (was.section, was.study),
      );
      final ({int section, int study, int matchable}) at = markerIn(
        (await db.getEpubBook(book.bookKey))!,
      );
      expect(
        moved,
        counted ? (at.section, at.study) : (was.section, was.study),
      );
      await db.deleteEpubBook(book.bookKey);
    }
  });

  test('读到章末的仍在那一章最后一个字之后；没有的章不迁', () {
    final TextSplitRemapper remapper = TextSplitRemapper(
      before: <int>[10, 10],
      after: <int>[5, 5, 0, 10],
      matchable: (lengths: <int>[8, 8, 0, 16], oldStarts: <int>[0, 16]),
    );
    (int, int)? to(int section, int offset) =>
        switch (remapper.remap(section, offset)) {
          final RemappedBodyOffset o => (o.section, o.offset),
          null => null,
        };
    expect(to(0, 4), (0, 4));
    expect(to(0, 5), (1, 0));
    expect(to(0, 10), (1, 5));
    expect(to(1, 0), (3, 0));
    expect(to(1, 99), (3, 10));
    expect(to(2, 0), isNull);
    (int, int)? matchable(int section, int offset) =>
        switch (remapper.remapMatchable(section, offset)) {
          final RemappedBodyOffset o => (o.section, o.offset),
          null => null,
        };
    expect(matchable(0, 7), (0, 7));
    expect(matchable(0, 8), (1, 0));
    expect(matchable(1, 3), (3, 3));
    expect(matchable(2, 0), isNull);
  });

  /// 把库里的每章字数改成旧口径（v4 之前按别的规则数，和现在差几个字）；[counted] 为
  /// false 时连字数也没有。
  Future<EpubBookRow> asOldCaliber(
    EpubBookRow book, {
    bool counted = true,
  }) async {
    final List<Object?> chapters = jsonDecode(book.chaptersJson) as List;
    await db.updateEpubBookChapters(
      book.bookKey,
      chapterCount: book.chapterCount,
      chaptersJson: jsonEncode(<Object?>[
        for (final (int i, Object? c) in chapters.indexed)
          if (c case final Map<String, Object?> chapter)
            <String, Object?>{
              ...chapter,
              'charCaliber': 1,
              'characters': counted
                  ? (chapter['characters']! as int) + 7 * (i + 1)
                  : 0,
            },
      ]),
    );
    return (await db.getEpubBook(book.bookKey))!;
  }

  test('旧口径的字数、写法没变：读到章首的老书恢复后还在章首', () async {
    for (final TextChapterRule rule in const <TextChapterRule>[
      _custom,
      TextChapterRule.automatic,
    ]) {
      final EpubBookRow book = await asOldCaliber(await import(rule));
      for (final int section in <int>[1, book.chapterCount - 1]) {
        expect(
          await reread(book, rule: rule, text: _text(), from: (section, 0)),
          (section, 0),
        );
        await asOldCaliber(book);
      }
      await db.deleteEpubBook(book.bookKey);
    }
  });

  test('换了写法又没有旧字数：位置不动，告诉调用方可能不准', () async {
    for (final bool counted in <bool>[true, false]) {
      final EpubBookRow book = await asOldCaliber(
        await import(_custom),
        counted: counted,
      );
      lose(book);
      int told = 0;
      await import(TextChapterRule.automatic, onUncertain: () => told++);
      expect(told, counted ? 0 : 1);
      await db.deleteEpubBook(book.bookKey);
    }
  });

  group('中途失败：库与书目录都停在恢复之前，再导入一次照样迁对', () {
    for (final (String what, String? trigger) in const <(String, String?)>[
      ('制卡历史', 'BEFORE UPDATE ON mined_sentences'),
      ('TTS 断点', 'BEFORE UPDATE ON tts_resume_points'),
      ('有声书 cue', 'BEFORE INSERT ON audio_cues'),
      ('换目录', null),
    ]) {
      test(what, () async {
        final EpubBookRow old = await import(_custom);
        final ({int section, int study, int matchable}) was = markerIn(old);
        final ReaderProgressStore store = ReaderProgressStore(db);
        await store.commit(
          LocalProgressWrite(
            bookUid: old.uid,
            sectionIndex: was.section,
            normCharOffset: 1,
            charAnchor: ReaderCharAnchor.exact(was.study),
          ),
        );
        await db.addMinedSentence(
          source: kStatSourceBook,
          dateKey: '2026-01-01',
          sentence: _marker,
          bookKey: old.bookKey,
          sectionIndex: was.section,
          normCharOffset: was.study,
          normCharLength: _marker.length,
        );
        await db.setTtsResumePoint(
          bookKey: old.bookKey,
          section: was.section,
          matchStart: was.matchable,
          offsetMs: 0,
          audioKey: 'a',
        );
        await db.replaceCuesForBook(old.bookKey, <AudioCuesCompanion>[
          AudioCuesCompanion.insert(
            bookKey: old.bookKey,
            chapterHref: 'c',
            sentenceIndex: 0,
            textFragmentId: SubtitleRematchCodec.encodeHit(
              sectionIndex: was.section,
              normCharStart: was.matchable,
              normCharEnd: was.matchable + _marker.length,
            ),
            cueText: _marker,
            startMs: 0,
            endMs: 900,
            audioFileIndex: 0,
          ),
        ]);
        final TtsCastStore casts = TtsCastStore(await castDir());
        final String line = ttsLineKey(was.section, was.matchable);
        await casts.save(
          old.bookKey,
          TtsCast(
            lines: <String, TtsCastLine>{
              line: const TtsCastLine(
                speaker: '小林',
                source: TtsCastSource.user,
              ),
            },
          ),
        );
        lose(old);
        // 换目录失败：书目录的位置被一个文件占着。
        final File blocker = File(dirOf(old));
        if (trigger == null) {
          blocker.writeAsStringSync('x');
        } else {
          await db.customStatement(
            'CREATE TRIGGER injected $trigger '
            "BEGIN SELECT RAISE(ABORT, 'injected'); END",
          );
        }
        Future<List<Object?>> snapshot() async => <Object?>[
          for (final String table in <String>[
            'epub_books',
            'reader_positions',
            'mined_sentences',
            'tts_resume_points',
            'audio_cues',
          ])
            for (final row
                in await db.customSelect('SELECT * FROM $table').get())
              row.data,
        ];
        final List<Object?> before = await snapshot();

        await expectLater(
          import(TextChapterRule.automatic),
          throwsA(isA<Exception>()),
        );
        expect(await snapshot(), before);
        expect((await casts.load(old.bookKey)).lines.keys, <String>[line]);
        expect(Directory(dirOf(old)).existsSync(), isFalse);
        expect(
          tmp.listSync().whereType<Directory>().where(
            (Directory d) => d.path.contains('.tmp-'),
          ),
          isEmpty,
        );

        if (trigger == null) {
          blocker.deleteSync();
        } else {
          await db.customStatement('DROP TRIGGER injected');
        }
        final EpubBookRow now = await import(TextChapterRule.automatic);
        expect(now.uid, old.uid);
        final ({int section, int study, int matchable}) at = markerIn(now);
        final ReaderPosition pos = (await store.findByBookUid(old.uid))!;
        expect((pos.sectionIndex, pos.charOffset), (at.section, at.study));
        expect((await casts.load(old.bookKey)).lines.keys, <String>[
          ttsLineKey(at.section, at.matchable),
        ]);
      });
    }
  });

  test('选角写坏了（存不下）：整次恢复回滚，再导入一次照样迁对', () async {
    final EpubBookRow old = await import(_custom);
    final ({int section, int study, int matchable}) was = markerIn(old);
    final TtsCastStore casts = TtsCastStore(await castDir());
    final String line = ttsLineKey(was.section, was.matchable);
    await casts.save(
      old.bookKey,
      TtsCast(
        lines: <String, TtsCastLine>{
          line: const TtsCastLine(speaker: '小林', source: TtsCastSource.user),
        },
      ),
    );
    // 落盘用的临时文件名被一个目录占着。
    final File saved = (await castDir()).listSync().whereType<File>().single;
    final Directory blocker = Directory('${saved.path}.tmp')..createSync();
    lose(old);
    await expectLater(
      import(TextChapterRule.automatic),
      throwsA(isA<FileSystemException>()),
    );
    expect((await db.getEpubBook(old.bookKey))!.chapterCount, old.chapterCount);
    expect(Directory(dirOf(old)).existsSync(), isFalse);
    expect((await casts.load(old.bookKey)).lines.keys, <String>[line]);

    blocker.deleteSync();
    final ({int section, int study, int matchable}) at = markerIn(
      await import(TextChapterRule.automatic),
    );
    expect((await casts.load(old.bookKey)).lines.keys, <String>[
      ttsLineKey(at.section, at.matchable),
    ]);
  });
}
