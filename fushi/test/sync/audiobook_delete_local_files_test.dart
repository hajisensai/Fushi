/// 有声书删除 + 「同时删除本地文件」的端到端契约（仓库层）：
/// ① 只删这条记录**显式登记**的原件，同目录里别的书的音频绝不牵连；
/// ② app 持久目录里的副本不算原件（持久目录是这本书的受管文件，删行后由回收器
///    ManagedFileKeeper 整目录回收，BUG-5825；删除路径自己不碰它）；
/// ③ 墓碑排在**所有**磁盘操作之前——磁盘尾活会抛（权限拒绝 / 网络盘掉线 / 句柄
///    占用），排在它后面一次失败就静默吞掉用户「从所有设备删除」的意图；
/// ④ 按单一身份删（v183 I1）：身份名下的配对行、cue、各 uid 的持久目录一起走，删完
///    阅读器换算不到这本有声书、身份行消失。
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

void main() {
  late FushiDatabase db;
  late AudiobookRepository repo;
  late Directory tmp;
  late Directory docs;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = AudiobookRepository(db);
    tmp = await Directory.systemTemp.createTemp('fushi-ab-del-');
    docs = Directory(p.join(tmp.path, 'documents'))
      ..createSync(recursive: true);
    AudiobookStorage.documentsRootResolver = () async => docs;
  });
  tearDown(() async {
    AudiobookStorage.documentsRootResolver = null;
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<void> insertAudiobook({
    required String bookKey,
    List<String>? audioPaths,
    String? audioRoot,
  }) => db.upsertAudiobook(
    AudiobooksCompanion.insert(
      bookKey: bookKey,
      alignmentFormat: 'srt',
      alignmentPath: rootRegistry.toStored(p.join(tmp.path, 'align.srt')),
      audioPathsJson: Value<List<StoredPath>?>(
        audioPaths == null ? null : rootRegistry.toStoredAll(audioPaths),
      ),
      audioRoot: Value<StoredPath?>(rootRegistry.toStoredNullable(audioRoot)),
    ),
  );

  Future<List<SyncDeletionTombstoneRow>> tombstones() =>
      db.getSyncDeletionTombstonesOfType(SyncTombstoneKind.audiobook.dbValue);

  test('只删登记的那几个；同一 audioRoot 下别的书的音频原样保留', () async {
    final Directory music = Directory(p.join(tmp.path, 'music'))
      ..createSync(recursive: true);
    final File mine = File(p.join(music.path, 'A-01.mp3'))
      ..writeAsStringSync('1');
    final File others = File(p.join(music.path, 'B-01.mp3'))
      ..writeAsStringSync('2');
    // 用户为这本书挑的文件（文件列表模式，没有目录标记）。
    await insertAudiobook(bookKey: 'book/a', audioPaths: <String>[mine.path]);

    final LocalFileDeleteReport report = await repo.deleteAudiobookIdentity(
      audiobookIdForBook('book/a'),
      deleteLocalFiles: true,
    );

    expect(report.removedSet, <String>{mine.path});
    expect(mine.existsSync(), isFalse);
    expect(
      others.existsSync(),
      isTrue,
      reason: '旧版按 audioRoot 做目录清扫，删 A 会把 B 的音频一起删掉',
    );
    expect(music.existsSync(), isTrue, reason: '只删文件，绝不删目录');
  });

  test('纯 audioRoot 的旧行：一个文件都不删（没有可安全删除的清单）', () async {
    final Directory music = Directory(p.join(tmp.path, 'legacy'))
      ..createSync(recursive: true);
    final File a = File(p.join(music.path, '01.mp3'))..writeAsStringSync('1');
    final File b = File(p.join(music.path, '02.mp3'))..writeAsStringSync('2');
    await insertAudiobook(bookKey: 'book/legacy', audioRoot: music.path);

    final LocalFileDeleteReport report = await repo.deleteAudiobookIdentity(
      audiobookIdForBook('book/legacy'),
      deleteLocalFiles: true,
    );

    expect(report.isEmpty, isTrue);
    expect(a.existsSync(), isTrue);
    expect(b.existsSync(), isTrue);
  });

  test('两本旧目录模式的书共用一个文件夹：启动修复落表后，删其中一本连同本地文件，'
      '一个文件都不删（落表的清单来自目录扫描，含另一本的音频）', () async {
    final Directory shared = Directory(p.join(tmp.path, 'shared'))
      ..createSync(recursive: true);
    final File a = File(p.join(shared.path, 'A-01.mp3'))
      ..writeAsStringSync('1');
    final File b = File(p.join(shared.path, 'B-01.mp3'))
      ..writeAsStringSync('2');
    await insertAudiobook(bookKey: 'book/a', audioRoot: shared.path);
    await insertAudiobook(bookKey: 'book/b', audioRoot: shared.path);
    expect((await materializeLegacyAudioRoots(db)).filled, 2);
    final AudiobookRow filled = (await db.getAudiobookByBookKey('book/a'))!;
    expect(
      filled.audioPathsJson,
      rootRegistry.toStoredAll(<String>[a.path, b.path]),
      reason: '前提：A 的清单里列着 B 的文件',
    );

    final LocalFileDeleteReport report = await repo.deleteAudiobookIdentity(
      audiobookIdForBook('book/a'),
      deleteLocalFiles: true,
    );

    expect(report.isEmpty, isTrue);
    expect(a.existsSync(), isTrue);
    expect(b.existsSync(), isTrue, reason: 'B 还在架上，它的音频绝不能被牵连');
  });

  test('坏 audioPaths JSON 不得回落成目录清扫', () async {
    final Directory music = Directory(p.join(tmp.path, 'broken'))
      ..createSync(recursive: true);
    final File a = File(p.join(music.path, '01.mp3'))..writeAsStringSync('1');
    await db.upsertAudiobook(
      AudiobooksCompanion.insert(
        bookKey: 'book/broken',
        alignmentFormat: 'srt',
        alignmentPath: rootRegistry.toStored(p.join(tmp.path, 'align.srt')),
        audioRoot: Value<StoredPath?>(
          rootRegistry.toStoredNullable(music.path),
        ),
      ),
    );
    // 坏值只可能是库里已有的脏数据（写入边界拒收解不开的路径 JSON）：裸 SQL 落进去。
    await db.customStatement(
      "UPDATE audiobooks SET audio_paths_json = '{not json' "
      "WHERE book_key = 'book/broken'",
    );

    // 一次 JSON 解码失败绝不能把爆炸半径从「删这几个文件」升级成
    // 「删这个目录里全部音频」。
    final SrtBookRepository srt = SrtBookRepository(db);
    await db.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srt/broken',
        title: 'broken',
        srtPath: rootRegistry.toStored(p.join(tmp.path, 'x.srt')),
        importedAt: 0,
        audioRoot: Value<StoredPath?>(
          rootRegistry.toStoredNullable(music.path),
        ),
      ),
    );
    await db.customStatement(
      "UPDATE srt_books SET audio_paths_json = '{not json' "
      "WHERE uid = 'srt/broken'",
    );
    final SrtBookDeleteResult result = await srt.delete(
      'srt/broken',
      deleteLocalFiles: true,
    );

    expect(result.localFiles.isEmpty, isTrue);
    expect(a.existsSync(), isTrue);
  });

  test('app 持久目录里的副本不算用户原件', () async {
    final Directory persist = await AudiobookStorage.ensurePersistDir(
      'book/copy',
    );
    final File copy = File(p.join(persist.path, '01.mp3'))
      ..writeAsStringSync('1');
    await insertAudiobook(
      bookKey: 'book/copy',
      audioPaths: <String>[copy.path],
    );

    final LocalFileDeleteReport report = await repo.deleteAudiobookIdentity(
      audiobookIdForBook('book/copy'),
      deleteLocalFiles: true,
    );

    expect(report.isEmpty, isTrue, reason: '副本随持久目录归回收器，不该在原件删除里重复计数');
    expect(
      persist.existsSync(),
      isTrue,
      reason: '持久目录只由回收器删（BUG-5825），删除路径不是删除者',
    );
  });

  test('磁盘尾活（原件删除的解析）抛异常时 audiobook 墓碑仍然写下去', () async {
    await insertAudiobook(
      bookKey: 'book/throws',
      audioPaths: <String>[p.join(tmp.path, 'throws.mp3')],
    );
    AudiobookStorage.documentsRootResolver = () async =>
        throw const FileSystemException('boom');

    await expectLater(
      repo.deleteAudiobookIdentity(
        audiobookIdForBook('book/throws'),
        propagateDeletion: true,
        deleteLocalFiles: true,
      ),
      throwsA(isA<FileSystemException>()),
    );

    final List<SyncDeletionTombstoneRow> rows = await tombstones();
    expect(rows, hasLength(1), reason: '尾活炸了，但用户的删除意图必须已经落账');
    expect(rows.single.itemKey, 'book/throws');
    expect(await db.getAudiobookByBookKey('book/throws'), isNull);
  });

  group('按单一身份删（v183 I1）', () {
    Future<void> insertPairedRow(String bookKey, {String? audioRoot}) =>
        db.upsertSrtBook(
          SrtBooksCompanion.insert(
            uid: '$kEpubBackedSrtUidPrefix$bookKey',
            title: bookKey,
            srtPath: rootRegistry.toStored(p.join(tmp.path, '$bookKey.srt')),
            importedAt: 1,
            bookKey: Value<String>(bookKey),
            audioPathsJson: Value<List<StoredPath>?>(<StoredPath>[
              StoredPath.external('/a.mp3'),
            ]),
            audioRoot: Value<StoredPath?>(
              rootRegistry.toStoredNullable(audioRoot),
            ),
          ),
        );

    Future<void> insertCue(String bookKey) => db.customStatement(
      'INSERT INTO audio_cues (book_key, chapter_href, sentence_index, '
      'text_fragment_id, cue_text, start_ms, end_ms, audio_file_index) '
      "VALUES (?, 'c1', 0, 'f0', 'line', 0, 1, 0)",
      <Object>[bookKey],
    );

    Future<int> identityCount() async =>
        (await db.select(db.audiobookIdentities).get()).length;

    test('audiobooks 行 + 配对行 + cue：一起删，阅读器换算不到、身份行消失', () async {
      await insertAudiobook(bookKey: 'K');
      await insertPairedRow('K');
      await insertCue('K');
      final Directory bookDir = await AudiobookStorage.ensurePersistDir('K');
      final Directory uidDir = await AudiobookStorage.ensurePersistDir(
        '${kEpubBackedSrtUidPrefix}K',
      );
      expect(await repo.resolveReaderBook('K'), isNotNull);

      await repo.deleteAudiobookIdentity(audiobookIdForBook('K'));

      expect(await repo.resolveReaderBook('K'), isNull);
      expect(await identityCount(), 0);
      expect(await db.getAllSrtBooks(), isEmpty);
      expect(await repo.cuesForBook('K'), isEmpty);
      // 正文 bookKey 与配对行 uid 的持久目录都归回收器（按书键派生登记，BUG-5825）：
      // 删除路径不碰，由 ManagedFileKeeper 整目录删。
      expect(bookDir.existsSync(), isTrue);
      expect(uidDir.existsSync(), isTrue);
    });

    test('只剩配对行（audiobooks 行已没了）的身份也能删', () async {
      await insertPairedRow('P');
      await insertCue('P');
      expect(await repo.resolveReaderBook('P'), isNotNull);

      await repo.deleteAudiobookIdentity(
        audiobookIdForBook('P'),
        propagateDeletion: true,
      );

      expect(await repo.resolveReaderBook('P'), isNull);
      expect(await identityCount(), 0);
      expect(await repo.cuesForBook('P'), isEmpty);
      final List<SyncDeletionTombstoneRow> rows = await tombstones();
      expect(rows.map((SyncDeletionTombstoneRow r) => r.itemKey), <String>[
        'P',
      ], reason: '配对行的跨设备身份是正文 bookKey，只写一条 audiobook 墓碑');
      expect(
        await db.getSyncDeletionTombstonesOfType(
          SyncTombstoneKind.srtbook.dbValue,
        ),
        isEmpty,
      );
    });

    test('持久根里的明文 audio_root 目录归受管文件账本回收（不在这里删），持久根外不碰', () async {
      final Directory plain = Directory(
        p.join(docs.path, 'audiobooks', 'synced-plain'),
      )..createSync(recursive: true);
      final Directory outside = Directory(p.join(tmp.path, 'user-music'))
        ..createSync(recursive: true);
      await insertAudiobook(bookKey: 'S', audioRoot: plain.path);
      await insertPairedRow('S', audioRoot: outside.path);

      await repo.deleteAudiobookIdentity(audiobookIdForBook('S'));

      expect(
        plain.existsSync(),
        isTrue,
        reason: '删行触发器释放账本引用，由回收器 ManagedFileKeeper 删',
      );
      expect(outside.existsSync(), isTrue);
      expect(Directory(p.join(docs.path, 'audiobooks')).existsSync(), isTrue);
    });

    test('独立字幕书：按 uid 删，只对没有正文的写 srtbook 墓碑', () async {
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_1',
          title: 'solo',
          srtPath: rootRegistry.toStored(p.join(tmp.path, 'solo.srt')),
          importedAt: 1,
        ),
      );
      await insertCue('srtbook_1');

      await repo.deleteAudiobookIdentity(
        audiobookIdForStandaloneSrt('srtbook_1'),
        propagateDeletion: true,
      );

      expect(await db.getSrtBookByUid('srtbook_1'), isNull);
      expect(await identityCount(), 0);
      expect(
        (await db.getSyncDeletionTombstonesOfType(
          SyncTombstoneKind.srtbook.dbValue,
        )).map((SyncDeletionTombstoneRow r) => r.itemKey),
        <String>['srtbook_1'],
      );
      expect(await tombstones(), isEmpty);
    });

    test('勾选框判据与删除范围同源：两行登记分叉时，只有 audiobooks 行登记了原件也算', () async {
      // 删除确认框据 identityHasLocalFiles 决定摆不摆「同时删除本地文件」。以前调用方
      // 只拿某一行（工作台拿 audiobooks 行、书架卡拿配对行）的音频列表判，两行登记分叉
      // 时会出现「勾了就会删的原件，勾选框却不给」。
      final File original = File(p.join(tmp.path, 'orig-D.mp3'))
        ..writeAsStringSync('1');
      await insertAudiobook(bookKey: 'D', audioPaths: <String>[original.path]);
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: '${kEpubBackedSrtUidPrefix}D',
          title: 'D',
          srtPath: rootRegistry.toStored(p.join(tmp.path, 'D.srt')),
          importedAt: 1,
          bookKey: const Value<String>('D'),
        ),
      );

      expect(await repo.identityHasLocalFiles(audiobookIdForBook('D')), isTrue);
      final LocalFileDeleteReport report = await repo.deleteAudiobookIdentity(
        audiobookIdForBook('D'),
        deleteLocalFiles: true,
      );
      expect(report.removedSet, <String>{original.path});
      expect(original.existsSync(), isFalse);
    });

    test('勾选框判据：只剩配对行时看配对行登记；身份不存在 / 只有持久目录副本时为 false', () async {
      await insertPairedRow('Q');
      expect(await repo.identityHasLocalFiles(audiobookIdForBook('Q')), isTrue);

      final Directory persist = await AudiobookStorage.ensurePersistDir('R');
      final File copy = File(p.join(persist.path, 'copy.mp3'))
        ..writeAsStringSync('1');
      await insertAudiobook(bookKey: 'R', audioPaths: <String>[copy.path]);
      expect(
        await repo.identityHasLocalFiles(audiobookIdForBook('R')),
        isFalse,
      );
      expect(
        await repo.identityHasLocalFiles(audiobookIdForBook('missing')),
        isFalse,
      );
    });

    test('身份不存在：什么都不做', () async {
      final LocalFileDeleteReport report = await repo.deleteAudiobookIdentity(
        audiobookIdForBook('missing'),
        propagateDeletion: true,
      );
      expect(report.isEmpty, isTrue);
      expect(await tombstones(), isEmpty);
    });
  });
}
