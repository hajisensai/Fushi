import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_engine/media/import/epub_backed_srt_book.dart';
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 用户报「有声书没办法重新导入 / 导入音频没用 / 导不了字幕文件」的写入侧回归。
///
/// 这里守的是 [reimportSrtBook] 的四条不变式：
/// 1. 换字幕真的把 cue 整组换掉并改写 `SrtBooks.srtPath`（旧代码全仓没有这条路径）；
/// 2. 新字幕解析不出 cue 时**整次中止**，旧 cue / 旧 srtPath 一个字节都不动；
/// 3. **EPUB 有声书的配对行（`srtbook_epub_<bookKey>`）绝不重建正文**——那本书的
///    正文是用户自己的 EPUB，用 cue 重生成等于毁书；
/// 4. 换音频仍走 `replaceAudio` 的整组替换语义。
void main() {
  late FushiDatabase db;
  late SrtBookRepository repo;
  late Directory docsRoot;
  late Directory workDir;
  late List<({String bookKey, List<String> cueTexts})> rebuildCalls;
  late List<List<String>> rebuildAudioPaths;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SrtBookRepository(db);
    docsRoot = Directory.systemTemp.createTempSync('fushi_srt_reimport_docs');
    workDir = Directory.systemTemp.createTempSync('fushi_srt_reimport_work');
    AudiobookStorage.documentsRootResolver = () async => docsRoot;
    // 真实重建要跑 isolate 解压 + path_provider 临时目录，单测跑不动；这里只记录
    // 「有没有被调用、拿到的是不是新 cue」，判据本身照常由生产代码决定。
    rebuildCalls = <({String bookKey, List<String> cueTexts})>[];
    rebuildAudioPaths = <List<String>>[];
    debugBodyRebuilder =
        ({
          required FushiDatabase db,
          required EpubBookRow row,
          required SrtBook book,
          required List<AudioCue> cues,
          required List<String> audioPaths,
        }) async {
          rebuildCalls.add((
            bookKey: row.bookKey,
            cueTexts: cues.map((AudioCue c) => c.text).toList(),
          ));
          rebuildAudioPaths.add(audioPaths);
          return true;
        };
  });

  tearDown(() async {
    AudiobookStorage.documentsRootResolver = null;
    debugBodyRebuilder = null;
    await db.close();
    for (final Directory dir in <Directory>[docsRoot, workDir]) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });

  File writeSubtitle(
    String name,
    List<(String start, String end, String text)> lines,
  ) {
    final StringBuffer buf = StringBuffer();
    for (int i = 0; i < lines.length; i++) {
      final (String start, String end, String text) = lines[i];
      buf.writeln('${i + 1}');
      buf.writeln('$start --> $end');
      buf.writeln(text);
      buf.writeln();
    }
    final File file = File(p.join(workDir.path, name));
    file.writeAsStringSync(buf.toString());
    return file;
  }

  File writeAudio(String name) {
    final File file = File(p.join(workDir.path, name));
    file.writeAsBytesSync(<int>[0, 1, 2, 3]);
    return file;
  }

  Future<SrtBook> seedBook({
    required String uid,
    required String bookKey,
    required String srtPath,
    List<String>? audioPaths,
  }) async {
    final SrtBook book = SrtBook()
      ..uid = uid
      ..title = 'Demo'
      ..srtPath = srtPath
      ..bookKey = bookKey
      ..importedAt = 1
      ..audioPaths = audioPaths;
    await repo.save(book);
    return (await repo.findByUid(uid))!;
  }

  Future<void> bindToServer(String uid) =>
      RemoteAudioBindingRepository(db).save(
        RemoteAudioBinding(
          srtBookUid: uid,
          provider: RemoteAudioBinding.providerAudiobookshelf,
          serverConfigId: 'srv',
          itemId: 'item_1',
          tracks: const <RemoteAudioTrack>[
            RemoteAudioTrack(ino: '1', startOffsetMs: 0, durationMs: 2000),
            RemoteAudioTrack(ino: '2', startOffsetMs: 2000, durationMs: 8000),
          ],
          createdAt: 1,
          updatedAt: 1,
        ),
      );

  test('绑在服务器上、本机没有音频（流式播放）：整本时间轴按音轨切开', () async {
    final File oldSrt = writeSubtitle('old.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:01,500', '旧句'),
    ]);
    await seedBook(uid: 'srtbook_s', bookKey: '', srtPath: oldSrt.path);
    await bindToServer('srtbook_s');
    final File newSrt = writeSubtitle('new.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '第二轨里的句子'),
    ]);

    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_s',
      subtitlePath: newSrt.path,
    );

    final AudioCue cue = (await repo.cuesFor('srtbook_s')).single;
    expect(cue.audioFileIndex, 1);
    expect(cue.startMs, 1000);
    expect(cue.endMs, 2000);
  });

  test('绑定上的字幕来源：本机文件记 local，取自服务器的记 server:<ino>', () async {
    final File oldSrt = writeSubtitle('old.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:01,500', '旧句'),
    ]);
    await seedBook(uid: 'srtbook_o', bookKey: '', srtPath: oldSrt.path);
    await bindToServer('srtbook_o');
    Future<String> origin() async => (await RemoteAudioBindingRepository(
      db,
    ).get('srtbook_o'))!.subtitleOrigin;

    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_o',
      subtitlePath: writeSubtitle('server.srt', <(String, String, String)>[
        ('00:00:03,000', '00:00:04,000', '服务器上的字幕'),
      ]).path,
      subtitleOrigin: RemoteAudioBinding.subtitleOriginServer('42'),
    );
    expect(await origin(), 'server:42');

    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_o',
      subtitlePath: writeSubtitle('local.srt', <(String, String, String)>[
        ('00:00:03,000', '00:00:04,000', '本机的字幕'),
      ]).path,
    );
    expect(await origin(), RemoteAudioBinding.subtitleOriginLocal);
  });

  test('有绑定但本机有音频（播放走本机文件）：cue 原样，不按服务器音轨切', () async {
    final File oldSrt = writeSubtitle('old.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:01,500', '旧句'),
    ]);
    final File audio = writeAudio('local.mp3');
    await seedBook(
      uid: 'srtbook_l',
      bookKey: '',
      srtPath: oldSrt.path,
      audioPaths: <String>[audio.path],
    );
    await bindToServer('srtbook_l');
    final File newSrt = writeSubtitle('new.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '本机音频里的句子'),
    ]);

    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_l',
      subtitlePath: newSrt.path,
    );

    final AudioCue cue = (await repo.cuesFor('srtbook_l')).single;
    expect(cue.audioFileIndex, 0);
    expect(cue.startMs, 3000);
    expect(cue.endMs, 4000);
  });

  test('换字幕：cue 整组换掉且 srtPath 指向持久目录里的新文件', () async {
    final File oldSrt = writeSubtitle('old.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:02,000', '旧句一'),
    ]);
    await seedBook(uid: 'srtbook_1', bookKey: '', srtPath: oldSrt.path);
    await repo.saveCues(
      uid: 'srtbook_1',
      cues: await SrtParser.parse(
        srtFile: oldSrt,
        bookKey: 'srtbook_1',
        audioFileIndex: 0,
      ),
    );

    final File newSrt = writeSubtitle('new.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '新句一'),
      ('00:00:05,000', '00:00:06,000', '新句二'),
    ]);

    final SrtBookReimportOutcome outcome = await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_1',
      subtitlePath: newSrt.path,
    );

    expect(outcome.subtitleReplaced, isTrue);
    expect(outcome.audioReplaced, isFalse);
    // bookKey 为空 = 没有配对正文，重建无从谈起。
    expect(outcome.bodyRebuilt, isFalse);
    expect(outcome.cueCount, 2);

    final List<AudioCue> cues = await repo.cuesFor('srtbook_1');
    expect(cues.map((AudioCue c) => c.text).toList(), <String>['新句一', '新句二']);

    final SrtBook? saved = await repo.findByUid('srtbook_1');
    expect(saved, isNotNull);
    expect(p.basename(saved!.srtPath), 'new.srt');
    expect(
      File(saved.srtPath).existsSync(),
      isTrue,
      reason: '新字幕必须被复制进持久目录，而不是只记下用户的原始路径',
    );
    expect(
      p.isWithin(p.canonicalize(docsRoot.path), p.canonicalize(saved.srtPath)),
      isTrue,
    );
  });

  test('新字幕解析不出 cue：整次中止，旧 cue 与旧 srtPath 原样不动', () async {
    final File oldSrt = writeSubtitle('old.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:02,000', '旧句一'),
    ]);
    await seedBook(uid: 'srtbook_2', bookKey: '', srtPath: oldSrt.path);
    await repo.saveCues(
      uid: 'srtbook_2',
      cues: await SrtParser.parse(
        srtFile: oldSrt,
        bookKey: 'srtbook_2',
        audioFileIndex: 0,
      ),
    );

    final File junk = File(p.join(workDir.path, 'junk.srt'))
      ..writeAsStringSync('这不是字幕，没有任何时间码');

    await expectLater(
      reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'srtbook_2',
        subtitlePath: junk.path,
      ),
      throwsA(isA<SrtBookReimportEmptyCuesException>()),
    );

    final List<AudioCue> cues = await repo.cuesFor('srtbook_2');
    expect(cues.map((AudioCue c) => c.text).toList(), <String>['旧句一']);
    expect((await repo.findByUid('srtbook_2'))!.srtPath, oldSrt.path);
  });

  test('EPUB 有声书的配对行换字幕：绝不重建正文（不碰 epub_books 章节列）', () async {
    const String bookKey = 'user-epub-book';
    const String chaptersJson = '[{"id":"c1","href":"c1.xhtml"}]';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: 'User EPUB',
        epubPath: 'user.epub',
        extractDir: rootRegistry.toStored(p.join(workDir.path, 'extract')),
        chapterCount: 1,
        chaptersJson: chaptersJson,
        importedAt: 1,
      ),
    );

    final File oldSrt = writeSubtitle(
      'paired-old.srt',
      <(String, String, String)>[('00:00:01,000', '00:00:02,000', '旧句一')],
    );
    final String uid = epubBackedSrtBookUid(bookKey);
    await seedBook(uid: uid, bookKey: bookKey, srtPath: oldSrt.path);

    final File newSrt = writeSubtitle(
      'paired-new.srt',
      <(String, String, String)>[('00:00:03,000', '00:00:04,000', '新句一')],
    );

    final SrtBookReimportOutcome outcome = await reimportSrtBook(
      db: db,
      repo: repo,
      uid: uid,
      subtitlePath: newSrt.path,
    );

    expect(outcome.subtitleReplaced, isTrue);
    expect(
      outcome.bodyRebuilt,
      isFalse,
      reason: '配对行的正文是用户自己的 EPUB，用 cue 重生成会直接毁书',
    );
    expect(rebuildCalls, isEmpty, reason: '不是「重建失败」而是**根本不该走到重建**');

    final EpubBookRow? row = await db.getEpubBook(bookKey);
    expect(row, isNotNull);
    expect(row!.chaptersJson, chaptersJson);
    expect(row.chapterCount, 1);

    // 只剩配对行（没有 audiobooks 行）的书：身份绑在正文书上，新 cue 落在正文 bookKey
    // 命名空间（会话与 cuesFor 读的那个），uid 命名空间一条不留（v183 I1 复审）。
    expect(
      (await db.getCuesForBook(bookKey)).map((AudioCueRow c) => c.cueText),
      <String>['新句一'],
    );
    expect(await db.getCuesForBook(uid), isEmpty);
    expect((await repo.cuesFor(uid)).map((AudioCue c) => c.text), <String>[
      '新句一',
    ]);
  });

  test('普通字幕书换字幕：正文必须跟着用新 cue 重建', () async {
    const String bookKey = 'generated-body-book';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: 'Generated',
        epubPath: 'generated.epub',
        extractDir: rootRegistry.toStored(p.join(workDir.path, 'gen-extract')),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );

    final File oldSrt = writeSubtitle('gen-old.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:02,000', '旧句一'),
    ]);
    // uid 是 `srtbook_<ts>` 形态（首次导入由 cue 生成正文），不是配对行形态。
    await seedBook(uid: 'srtbook_gen', bookKey: bookKey, srtPath: oldSrt.path);

    final File newSrt = writeSubtitle('gen-new.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '新句一'),
      ('00:00:05,000', '00:00:06,000', '新句二'),
    ]);

    final SrtBookReimportOutcome outcome = await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_gen',
      subtitlePath: newSrt.path,
    );

    expect(outcome.bodyRebuilt, isTrue);
    expect(rebuildCalls, hasLength(1));
    expect(rebuildCalls.single.bookKey, bookKey);
    // 正文必须由**新**字幕的 cue 生成——阅读器把 cue 配回正文靠文本相等，
    // 拿旧 cue 重建等于什么都没换。
    expect(rebuildCalls.single.cueTexts, <String>['新句一', '新句二']);
  });

  test('换字幕重建正文：章节按这本书的音频定（与首次导入同一组输入）', () async {
    const String bookKey = 'generated-body-audio';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: 'Generated',
        epubPath: 'generated.epub',
        extractDir: rootRegistry.toStored(
          p.join(workDir.path, 'gen-audio-extract'),
        ),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    final File oldSrt = writeSubtitle('ga-old.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:02,000', '旧句'),
    ]);
    final List<String> bookAudio = <String>[
      writeAudio('01 Start.mp3').path,
      writeAudio('02 End.mp3').path,
    ];
    await seedBook(
      uid: 'srtbook_gen_audio',
      bookKey: bookKey,
      srtPath: oldSrt.path,
      audioPaths: bookAudio,
    );

    // 只换字幕：章节结构来自书现有的音频。
    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_gen_audio',
      subtitlePath: writeSubtitle('ga-new.srt', <(String, String, String)>[
        ('00:00:03,000', '00:00:04,000', '新句'),
      ]).path,
    );
    expect(rebuildAudioPaths, <List<String>>[bookAudio]);

    // 字幕与音频一起换：正文按**新**音频重建（cue 也是按它切的）。
    final List<String> newAudio = <String>[writeAudio('single.m4b').path];
    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_gen_audio',
      subtitlePath: writeSubtitle('ga-new2.srt', <(String, String, String)>[
        ('00:00:05,000', '00:00:06,000', '再新句'),
      ]).path,
      audioPaths: newAudio,
    );
    expect(rebuildAudioPaths.last, newAudio);
  });

  test('换音频：audioPaths 整组替换并复制进持久目录', () async {
    final File srt = writeSubtitle('a.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:02,000', '句一'),
    ]);
    await seedBook(
      uid: 'srtbook_3',
      bookKey: '',
      srtPath: srt.path,
      audioPaths: <String>['/gone/old.m4a'],
    );

    final File a1 = writeAudio('01.m4a');
    final File a2 = writeAudio('02.m4a');

    final SrtBookReimportOutcome outcome = await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_3',
      audioPaths: <String>[a1.path, a2.path],
    );

    expect(outcome.audioReplaced, isTrue);
    expect(outcome.subtitleReplaced, isFalse);

    final SrtBook saved = (await repo.findByUid('srtbook_3'))!;
    expect(saved.audioPaths, hasLength(2));
    expect(saved.audioRoot, isNull);
    for (final String path in saved.audioPaths!) {
      expect(File(path).existsSync(), isTrue);
      expect(
        p.isWithin(p.canonicalize(docsRoot.path), p.canonicalize(path)),
        isTrue,
      );
    }
  });

  test('两边都不给：无副作用直接返回', () async {
    final File srt = writeSubtitle('b.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:02,000', '句一'),
    ]);
    await seedBook(uid: 'srtbook_4', bookKey: '', srtPath: srt.path);

    final SrtBookReimportOutcome outcome = await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_4',
    );

    expect(outcome.audioReplaced, isFalse);
    expect(outcome.subtitleReplaced, isFalse);
    expect((await repo.findByUid('srtbook_4'))!.srtPath, srt.path);
  });

  // ── BUG-4810：换字幕是「拷新 → 重建正文 → 写库 → 删旧」 ─────────────────

  /// 先正常换一次字幕，让书的 srtPath 指向持久目录里的副本（首次导入后的常态）。
  Future<SrtBook> seedWithPersistedSubtitle({
    required String uid,
    required String bookKey,
  }) async {
    final File seedSrt = writeSubtitle('seed.srt', <(String, String, String)>[
      ('00:00:01,000', '00:00:02,000', '旧句一'),
    ]);
    await seedBook(uid: uid, bookKey: bookKey, srtPath: seedSrt.path);
    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: uid,
      subtitlePath: seedSrt.path,
    );
    rebuildCalls.clear();
    return (await repo.findByUid(uid))!;
  }

  List<String> persistedNames(Directory dir) => <String>[
    for (final FileSystemEntity f in dir.listSync())
      if (f is File) p.basename(f.path),
  ]..sort();

  test('换字幕成功：旧副本在写库后删掉，持久目录只留新的一份', () async {
    final SrtBook before = await seedWithPersistedSubtitle(
      uid: 'srtbook_swap',
      bookKey: '',
    );
    final Directory dir = await AudiobookStorage.ensurePersistDir(
      'srtbook_swap',
    );
    expect(persistedNames(dir), <String>['seed.srt']);

    final File newSrt = writeSubtitle('next.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '新句一'),
    ]);
    await reimportSrtBook(
      db: db,
      repo: repo,
      uid: 'srtbook_swap',
      subtitlePath: newSrt.path,
    );

    final SrtBook after = (await repo.findByUid('srtbook_swap'))!;
    expect(after.srtPath, isNot(before.srtPath));
    expect(persistedNames(dir), <String>['next.srt']);
  });

  test('拷新字幕失败：旧副本还在、库与正文都没动', () async {
    const String bookKey = 'generated-body-copy-fail';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: 'Generated',
        epubPath: 'generated.epub',
        extractDir: rootRegistry.toStored(p.join(workDir.path, 'gen-extract')),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    final SrtBook before = await seedWithPersistedSubtitle(
      uid: 'srtbook_copyfail',
      bookKey: bookKey,
    );
    final Directory dir = await AudiobookStorage.ensurePersistDir(
      'srtbook_copyfail',
    );
    final File newSrt = writeSubtitle('next.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '新句一'),
    ]);
    // 落点被一个同名目录占着：写文件必然失败（磁盘满 / 无权限的替身）。
    Directory(p.join(dir.path, 'next.srt')).createSync();

    await expectLater(
      reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'srtbook_copyfail',
        subtitlePath: newSrt.path,
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(
      File(before.srtPath).existsSync(),
      isTrue,
      reason: '库里指着的旧字幕副本不能在新副本落地之前删',
    );
    expect((await repo.findByUid('srtbook_copyfail'))!.srtPath, before.srtPath);
    expect(
      (await repo.cuesFor('srtbook_copyfail')).map((AudioCue c) => c.text),
      <String>['旧句一'],
    );
    expect(rebuildCalls, isEmpty, reason: '字幕副本没落地就不该动正文');
  });

  test('正文重建失败：新副本收走，旧副本与库原样', () async {
    const String bookKey = 'generated-body-rebuild-fail';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: 'Generated',
        epubPath: 'generated.epub',
        extractDir: rootRegistry.toStored(p.join(workDir.path, 'gen-extract')),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    final SrtBook before = await seedWithPersistedSubtitle(
      uid: 'srtbook_rebuildfail',
      bookKey: bookKey,
    );
    final Directory dir = await AudiobookStorage.ensurePersistDir(
      'srtbook_rebuildfail',
    );
    debugBodyRebuilder =
        ({
          required FushiDatabase db,
          required EpubBookRow row,
          required SrtBook book,
          required List<AudioCue> cues,
          required List<String> audioPaths,
        }) async => throw StateError('rebuild failed');
    final File newSrt = writeSubtitle('next.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '新句一'),
    ]);

    await expectLater(
      reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'srtbook_rebuildfail',
        subtitlePath: newSrt.path,
      ),
      throwsA(isA<StateError>()),
    );

    expect(persistedNames(dir), <String>['seed.srt']);
    expect(
      (await repo.findByUid('srtbook_rebuildfail'))!.srtPath,
      before.srtPath,
    );
    expect(
      (await repo.cuesFor('srtbook_rebuildfail')).map((AudioCue c) => c.text),
      <String>['旧句一'],
    );
  });

  test('写库失败：cue 与 srtPath 一起回滚，新副本收走', () async {
    final SrtBook before = await seedWithPersistedSubtitle(
      uid: 'srtbook_dbfail',
      bookKey: '',
    );
    final Directory dir = await AudiobookStorage.ensurePersistDir(
      'srtbook_dbfail',
    );
    // cue 先写、行后写：行写失败时 cue 必须跟着回滚。
    await db.customStatement(
      'CREATE TRIGGER fail_srt_write BEFORE UPDATE ON srt_books '
      "BEGIN SELECT RAISE(ABORT, 'injected'); END",
    );
    final File newSrt = writeSubtitle('next.srt', <(String, String, String)>[
      ('00:00:03,000', '00:00:04,000', '新句一'),
    ]);

    await expectLater(
      reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'srtbook_dbfail',
        subtitlePath: newSrt.path,
      ),
      throwsA(anything),
    );

    await db.customStatement('DROP TRIGGER fail_srt_write');
    expect(persistedNames(dir), <String>['seed.srt']);
    expect((await repo.findByUid('srtbook_dbfail'))!.srtPath, before.srtPath);
    expect(
      (await repo.cuesFor('srtbook_dbfail')).map((AudioCue c) => c.text),
      <String>['旧句一'],
    );
  });
}
