// 拍板台 1DaVBFXQEIa / 1DaVBFXQEIb / 1DaVBFXQEIc（反馈 1DaVBFXQEI）：
// - 来源「引用原地」：有声书音频留在来源文件夹，库里记原件路径；已复制的副本重扫时换成
//   引用原件，cue 与播放进度不动；
// - 原件变了只标记（成员行 `state = changed`，记下的指纹不换），用户手动「从原件刷新」
//   才重建，书 ID / 进度保留；
// - 受管内容和原件都拿不到的书在状况表里标「不可用」并给出原因。

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/source_library/book_source_condition.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:path/path.dart' as p;

FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

ArchiveFile _textFile(String name, String content) {
  final List<int> bytes = utf8.encode(content);
  return ArchiveFile(name, bytes.length, bytes);
}

const String _containerXml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>';

/// 标题 [title]、[chapters] 章的最小 EPUB（章文件 `c<i>.xhtml`）。
void _writeEpub(String path, String title, {int chapters = 1}) {
  final StringBuffer manifest = StringBuffer();
  final StringBuffer spine = StringBuffer();
  final List<ArchiveFile> files = <ArchiveFile>[
    _textFile('META-INF/container.xml', _containerXml),
  ];
  for (int i = 0; i < chapters; i++) {
    manifest.write(
      '<item id="c$i" href="c$i.xhtml" media-type="application/xhtml+xml"/>',
    );
    spine.write('<itemref idref="c$i"/>');
    files.add(
      _textFile(
        'OEBPS/c$i.xhtml',
        '<?xml version="1.0" encoding="UTF-8"?>'
            '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C</title>'
            '</head><body><p>hello</p><p>Chapter $i text.</p></body></html>',
      ),
    );
  }
  files.add(
    _textFile(
      'OEBPS/content.opf',
      '<?xml version="1.0" encoding="UTF-8"?>'
          '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
          'unique-identifier="book-id">'
          '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '<dc:title>$title</dc:title></metadata>'
          '<manifest>$manifest</manifest><spine>$spine</spine></package>',
    ),
  );
  final Archive archive = Archive();
  for (final ArchiveFile f in files) {
    archive.addFile(f);
  }
  File(
    path,
  ).writeAsBytesSync(Uint8List.fromList(ZipEncoder().encode(archive)!));
}

const String _srt = '1\n00:00:01,000 --> 00:00:02,000\nhello\n';

/// 网络书来源替身：一个远端 EPUB（[remotePath]），内容取本地夹具 [fixture]；列目录按
/// 夹具的字节数 + [modifiedAt] 给出元数据（与真传输同口径的内容指纹），并数下载次数。
class _RemoteOneBookFs implements SourceFileSystem {
  _RemoteOneBookFs(this.remotePath, this.fixture);

  final String remotePath;
  final String fixture;
  int modifiedAt = 1000;
  int downloads = 0;

  @override
  bool get isLocal => false;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async => <SourceFileEntry>[
    SourceFileEntry(
      name: p.url.basename(remotePath),
      path: remotePath,
      isDirectory: false,
      sizeBytes: File(fixture).lengthSync(),
      modifiedAt: modifiedAt,
    ),
  ];

  @override
  Future<List<String>> listSiblingNames(String filePath) async => <String>[
    p.url.basename(remotePath),
  ];

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    downloads++;
    final String dest = p.join(destDir, p.url.basename(filePath));
    File(fixture).copySync(dest);
    return dest;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late Directory pp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('srcref_src_');
    pp = Directory.systemTemp.createTempSync('srcref_pp_');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pp.path,
    );
    EpubStorage.debugBaseDirectoryOverride = pp.path;
  });
  tearDown(() {
    EpubStorage.debugBaseDirectoryOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    for (final Directory d in <Directory>[tmp, pp]) {
      try {
        if (d.existsSync()) d.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<SourceLibraryRow> addSource(
    FushiDatabase db, {
    bool referenceInPlace = false,
  }) async {
    final int sid = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Books',
        mediaKind: 'book',
        rootPath: tmp.path,
        createdAt: 1000,
      ),
    );
    if (referenceInPlace) {
      await db.updateMediaSourceConfigJson(
        sid,
        configWithSourceReferenceInPlace(null, true),
      );
    }
    return (await db.getMediaSourceById(sid))!;
  }

  Future<SourceScanSummary> scan(
    WidgetTester tester,
    FushiDatabase db,
    SourceLibraryRow source,
  ) async => (await tester.runAsync(() async {
    final SourceLibraryRow fresh = (await db.getMediaSourceById(source.id))!;
    return SourceLibraryScanner(db, transcribeAudiobook: null).scan(fresh);
  }))!;

  Future<void> savePosition(FushiDatabase db, String uid) => db.putBookPosition(
    BookPosition(
      bookUid: uid,
      sectionIndex: 42,
      normCharOffset: 0,
      charOffset: 7,
      updatedAt: 1,
    ),
  );

  Future<String> entryState(FushiDatabase db, int sourceId, String rel) async =>
      (await SourceEntryStore(db).entryAt(sourceId, rel))!.state;

  Future<String?> entrySignature(
    FushiDatabase db,
    int sourceId,
    String rel,
  ) async => (await SourceEntryStore(db).entryAt(sourceId, rel))!.unitSignature;

  bool containerExists(EpubBookRow row) => File(
    p.join(
      rootRegistry.localPathOrEmpty(row.extractDir),
      'META-INF',
      'container.xml',
    ),
  ).existsSync();

  group('configJson 的「引用原地」开关', () {
    test('写入 / 读出 / 关掉时删键，其余键保留', () {
      final String? on = configWithSourceReferenceInPlace(
        '{"host":"nas"}',
        true,
      );
      expect(sourceReferenceInPlaceFromConfig(on), true);
      expect(decodeSourceConfig(on).string('host'), 'nas');
      final String? off = configWithSourceReferenceInPlace(on, false);
      expect(sourceReferenceInPlaceFromConfig(off), false);
      expect(
        decodeSourceConfig(off).containsKey(kSourceConfigReferenceInPlaceKey),
        false,
      );
      expect(configWithSourceReferenceInPlace(null, false), isNull);
    });

    test('只对本地、非 iOS 书签来源生效', () {
      final String? on = configWithSourceReferenceInPlace(null, true);
      expect(
        sourceReferencesAudioInPlace(transport: 'local', configJson: on),
        true,
      );
      expect(
        sourceReferencesAudioInPlace(transport: 'webdav', configJson: on),
        false,
      );
      expect(
        sourceReferencesAudioInPlace(
          transport: 'local',
          configJson: configWithSourceBookmark(on, 'Ym9va21hcms='),
        ),
        false,
      );
      expect(
        sourceReferencesAudioInPlace(transport: 'local', configJson: null),
        false,
      );
    });

    test('要转码才能播的音频（AIFF）不引用', () {
      expect(
        AudiobookStorage.canReferenceInPlace(<String>['/s/a.mp3', '/s/b.m4b']),
        true,
      );
      expect(
        AudiobookStorage.canReferenceInPlace(<String>['/s/a.mp3', '/s/b.AIFF']),
        false,
      );
    });
  });

  group('引用原地（1DaVBFXQEIa）', () {
    testWidgets('开着：新挂的有声书音频记来源原件路径，持久目录里不留音频副本', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeEpub(p.join(tmp.path, 'book.epub'), 'RefNovel');
      File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
      final String original = p.join(tmp.path, 'book.mp3');
      File(original).writeAsStringSync('fake-mp3-bytes');
      final SourceLibraryRow source = await addSource(
        db,
        referenceInPlace: true,
      );

      final SourceScanSummary summary = await scan(tester, db, source);

      expect(summary.error, isNull);
      expect(summary.attachedAudiobookCount, 1);
      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      final Audiobook ab = (await AudiobookRepository(
        db,
      ).registrationForBook(book.bookKey))!;
      expect(ab.audioPaths, hasLength(1));
      expect(p.equals(ab.audioPaths!.single, original), true);
      final Directory persist =
          await tester.runAsync(
                () => AudiobookStorage.persistDirOf(book.bookKey),
              )
              as Directory;
      expect(
        persist.existsSync()
            ? persist
                  .listSync(recursive: true)
                  .whereType<File>()
                  .where((File f) => f.path.endsWith('.mp3'))
                  .toList()
            : const <File>[],
        isEmpty,
        reason: '引用原地：音频不复制进数据目录',
      );
      expect(
        File(ab.alignmentPath).existsSync(),
        true,
        reason: '字幕副本仍在数据目录里（对齐输入）',
      );
      expect(containerExists(book), true, reason: 'EPUB 解包目录照旧在数据目录里');
    });

    testWidgets('关着（默认）：音频照旧复制进持久目录', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeEpub(p.join(tmp.path, 'book.epub'), 'CopyNovel');
      File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
      final String original = p.join(tmp.path, 'book.mp3');
      File(original).writeAsStringSync('fake-mp3-bytes');
      final SourceLibraryRow source = await addSource(db);

      await scan(tester, db, source);

      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      final Audiobook ab = (await AudiobookRepository(
        db,
      ).registrationForBook(book.bookKey))!;
      expect(p.equals(ab.audioPaths!.single, original), false);
      expect(File(ab.audioPaths!.single).existsSync(), true);
    });

    testWidgets('已复制的有声书：打开开关后重扫换成引用原件，副本删掉，cue 与播放进度不动', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeEpub(p.join(tmp.path, 'book.epub'), 'ConvertNovel');
      File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
      final String original = p.join(tmp.path, 'book.mp3');
      File(original).writeAsStringSync('fake-mp3-bytes');
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);

      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      final AudiobookRepository repo = AudiobookRepository(db);
      final Audiobook copied = (await repo.registrationForBook(book.bookKey))!;
      final String copy = copied.audioPaths!.single;
      expect(File(copy).existsSync(), true);
      final int cueCount = (await db.getCuesForBook(book.bookKey)).length;
      await repo.updatePositionMs(bookKey: book.bookKey, positionMs: 1500);

      await db.updateMediaSourceConfigJson(
        source.id,
        configWithSourceReferenceInPlace(source.configJson, true),
      );
      final SourceScanSummary summary = await scan(tester, db, source);

      expect(summary.error, isNull);
      expect(summary.audiobookReferencedCount, 1);
      final Audiobook referenced = (await repo.registrationForBook(
        book.bookKey,
      ))!;
      expect(p.equals(referenced.audioPaths!.single, original), true);
      expect(File(copy).existsSync(), false, reason: '双份里的副本收回');
      expect(File(original).readAsStringSync(), 'fake-mp3-bytes');
      expect((await db.getCuesForBook(book.bookKey)).length, cueCount);
      expect(
        await repo.readPositionMs(book.bookKey),
        1500,
        reason: '换的是存放位置不是录音：播放进度保留',
      );

      // 幂等：再扫一轮什么都不换。
      final SourceScanSummary again = await scan(tester, db, source);
      expect(again.audiobookReferencedCount, 0);
      expect(again.error, isNull);
    });

    testWidgets('副本与原件不等长（不是同一份录音）→ 不换', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeEpub(p.join(tmp.path, 'book.epub'), 'KeepNovel');
      File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
      final String original = p.join(tmp.path, 'book.mp3');
      File(original).writeAsStringSync('fake-mp3-bytes');
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);
      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      final AudiobookRepository repo = AudiobookRepository(db);
      final String copy = (await repo.registrationForBook(
        book.bookKey,
      ))!.audioPaths!.single;

      File(original).writeAsStringSync('another-recording-with-other-length');
      await db.updateMediaSourceConfigJson(
        source.id,
        configWithSourceReferenceInPlace(source.configJson, true),
      );
      final SourceScanSummary summary = await scan(tester, db, source);

      expect(summary.audiobookReferencedCount, 0);
      expect(
        (await repo.registrationForBook(book.bookKey))!.audioPaths!.single,
        copy,
      );
      expect(File(copy).existsSync(), true);
    });

    testWidgets('引用的原件不在了 → 配对行进「音频文件丢失」集合，正文不受影响', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      _writeEpub(p.join(tmp.path, 'book.epub'), 'OfflineAudio');
      File(p.join(tmp.path, 'book.srt')).writeAsStringSync(_srt);
      final String original = p.join(tmp.path, 'book.mp3');
      File(original).writeAsStringSync('fake-mp3-bytes');
      final SourceLibraryRow source = await addSource(
        db,
        referenceInPlace: true,
      );
      await scan(tester, db, source);
      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      final SrtBookRepository srt = SrtBookRepository(db);
      expect(await tester.runAsync(srt.probeMissingAudioUids), isEmpty);

      File(original).deleteSync();

      expect(
        await tester.runAsync(srt.probeMissingAudioUids),
        hasLength(1),
        reason: '书架已有的「音频文件丢失」判定认得出引用的原件不在了',
      );
      expect(
        await tester.runAsync(() => loadBookSourceConditions(db)),
        isEmpty,
        reason: '正文的受管内容还在：书照常能读',
      );
      expect(containerExists(book), true);
    });
  });

  group('原件变了只标记，手动刷新（1DaVBFXQEIb）', () {
    testWidgets('原件换过、受管内容完好 → 不刷新内容，标「原件已变更」，记下的指纹不换', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'novel.epub');
      _writeEpub(path, 'MarkNovel');
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);
      final EpubBookRow before = (await db.getAllEpubBooks()).single;
      await savePosition(db, before.uid);
      final String? signature = await entrySignature(
        db,
        source.id,
        'novel.epub',
      );
      expect(signature, isNotNull);
      expect(await entryState(db, source.id, 'novel.epub'), 'present');

      _writeEpub(path, 'MarkNovel', chapters: 3);
      final SourceScanSummary summary = await scan(tester, db, source);

      expect(summary.error, isNull, reason: '原件变了不是扫描失败');
      expect(summary.sourceChangedBookCount, 1);
      final EpubBookRow row = (await db.getAllEpubBooks()).single;
      expect(row.uid, before.uid);
      expect(row.chapterCount, 1, reason: '不自动刷新：库里还是旧内容');
      expect(await entryState(db, source.id, 'novel.epub'), 'changed');
      expect(
        await entrySignature(db, source.id, 'novel.epub'),
        signature,
        reason: '记下的指纹始终是库里内容对应的那份原件',
      );
      final Map<String, BookSourceCondition> conditions = (await tester
          .runAsync(() => loadBookSourceConditions(db)))!;
      expect(conditions[row.bookKey]!.changedSourceId, source.id);
      expect(conditions[row.bookKey]!.unavailable, isNull);

      // 标记不是一次性的：再扫一轮（原件没再动）仍然标着。
      final SourceScanSummary again = await scan(tester, db, source);
      expect(again.sourceChangedBookCount, 1);
      expect(await entryState(db, source.id, 'novel.epub'), 'changed');
    });

    testWidgets('手动刷新：按原条目重建，书 ID 与进度保留，标记撤掉，结构变了如实报告', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'novel.epub');
      _writeEpub(path, 'RefreshNovel');
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);
      final EpubBookRow before = (await db.getAllEpubBooks()).single;
      await savePosition(db, before.uid);
      _writeEpub(path, 'RefreshNovel 改订版', chapters: 3);
      expect((await scan(tester, db, source)).sourceChangedBookCount, 1);
      expect((await db.getAllEpubBooks()).single.title, 'RefreshNovel');

      final BookSourceRefresh? refreshed = await tester
          .runAsync<BookSourceRefresh?>(
            () => SourceLibraryScanner(
              db,
              transcribeAudiobook: null,
            ).refreshBookFromSource(source, before.uid),
          );

      expect(refreshed, isNotNull);
      expect(refreshed!.bookKey, before.bookKey);
      expect(refreshed.structureChanged, true);
      expect(refreshed.hasAudiobook, false);
      final EpubBookRow row = (await db.getAllEpubBooks()).single;
      expect(row.uid, before.uid);
      expect(row.bookKey, before.bookKey);
      expect(row.title, before.title, reason: '原始标题派生主键，不可改写');
      expect(refreshed.previousTitle, 'RefreshNovel');
      expect(refreshed.sourceTitle, 'RefreshNovel 改订版');
      expect(refreshed.shouldUpdateTitle(null), isTrue);
      expect(refreshed.shouldUpdateTitle('我的书名'), isFalse);
      expect(row.chapterCount, 3);
      expect(containerExists(row), true);
      expect((await db.getBookPosition(row.uid))?.sectionIndex, 42);
      expect(await entryState(db, source.id, 'novel.epub'), 'present');
      expect(
        await tester.runAsync(() => loadBookSourceConditions(db)),
        isEmpty,
      );

      // 刷新后的指纹就是现在这份：重扫不再标，也没有可再刷新的。
      final SourceScanSummary again = await scan(tester, db, source);
      expect(again.sourceChangedBookCount, 0);
      expect(await entryState(db, source.id, 'novel.epub'), 'present');
      expect(
        await tester.runAsync(
          () => SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).refreshBookFromSource(source, before.uid),
        ),
        isNull,
      );

      _writeEpub(path, 'RefreshNovel 二版', chapters: 4);
      await scan(tester, db, source);
      final BookSourceRefresh? next = await tester.runAsync<BookSourceRefresh?>(
        () => SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).refreshBookFromSource(source, before.uid),
      );
      expect(next!.previousTitle, refreshed.sourceTitle);
      expect(next.sourceTitle, 'RefreshNovel 二版');
      expect(next.shouldUpdateTitle(refreshed.sourceTitle), isTrue);
      expect(next.shouldUpdateTitle('我的书名'), isFalse);
    });

    testWidgets('原件只是修改时刻变了（内容相同）→ 标记；刷新报告结构没变', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'novel.epub');
      _writeEpub(path, 'TouchNovel');
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);
      final EpubBookRow before = (await db.getAllEpubBooks()).single;

      File(
        path,
      ).setLastModifiedSync(DateTime.now().add(const Duration(minutes: 5)));
      final SourceScanSummary summary = await scan(tester, db, source);
      expect(summary.sourceChangedBookCount, 1);

      final BookSourceRefresh? refreshed = await tester
          .runAsync<BookSourceRefresh?>(
            () => SourceLibraryScanner(
              db,
              transcribeAudiobook: null,
            ).refreshBookFromSource(source, before.uid),
          );
      expect(refreshed!.structureChanged, false);
      expect(await entryState(db, source.id, 'novel.epub'), 'present');
    });

    testWidgets('网络来源：标着变更的书后续扫描不再整本重新下载，标记照旧', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String fixture = p.join(tmp.path, 'fixture.epub');
      _writeEpub(fixture, 'RemoteNovel');
      final _RemoteOneBookFs fs = _RemoteOneBookFs(
        '/srv/books/novel.epub',
        fixture,
      );
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote books',
          mediaKind: 'book',
          rootPath: '/srv/books',
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      Future<SourceScanSummary> scanRemote() async => (await tester.runAsync(
        () => SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs),
      ))!;

      expect((await scanRemote()).error, isNull);
      expect(fs.downloads, 1);
      final EpubBookRow before = (await db.getAllEpubBooks()).single;

      _writeEpub(fixture, 'RemoteNovel Revised', chapters: 3);
      fs.modifiedAt = 2000;
      final SourceScanSummary changed = await scanRemote();
      expect(changed.sourceChangedBookCount, 1);
      expect(fs.downloads, 1, reason: '首次变更也按来源路径认领，无需下载判断书名');
      expect(await entryState(db, sid, 'novel.epub'), 'changed');

      final SourceScanSummary again = await scanRemote();
      expect(again.sourceChangedBookCount, 1);
      expect(fs.downloads, 1, reason: '已标着变更：凭标记认领，不再每轮整本重新下载');
      expect(await entryState(db, sid, 'novel.epub'), 'changed');
      final EpubBookRow row = (await db.getAllEpubBooks()).single;
      expect(row.uid, before.uid);
      expect(row.chapterCount, 1, reason: '只标记、不自动刷新');
    });

    testWidgets('标着变更的原件换回入库时那份 → 标记自己撤掉', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'novel.epub');
      _writeEpub(path, 'RevertNovel');
      // 整秒的修改时刻：`setLastModifiedSync` 只有毫秒精度，换回去时才能逐位相同。
      final DateTime importedAt = DateTime(2026, 1, 1, 12);
      File(path).setLastModifiedSync(importedAt);
      final List<int> importedBytes = File(path).readAsBytesSync();
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);

      _writeEpub(path, 'RevertNovel', chapters: 2);
      await scan(tester, db, source);
      expect(await entryState(db, source.id, 'novel.epub'), 'changed');

      File(path).writeAsBytesSync(importedBytes);
      File(path).setLastModifiedSync(importedAt);
      final SourceScanSummary summary = await scan(tester, db, source);

      expect(summary.sourceChangedBookCount, 0);
      expect(await entryState(db, source.id, 'novel.epub'), 'present');
    });

    testWidgets('标着变更的原件随后从来源消失 → 成员行转缺失，不再算变更', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'novel.epub');
      _writeEpub(path, 'GoneNovel');
      _writeEpub(p.join(tmp.path, 'other.epub'), 'OtherNovel');
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);
      _writeEpub(path, 'GoneNovel', chapters: 2);
      await scan(tester, db, source);
      expect(await entryState(db, source.id, 'novel.epub'), 'changed');

      File(path).deleteSync();
      await scan(tester, db, source);

      expect(await entryState(db, source.id, 'novel.epub'), 'missing');
      expect(
        await tester.runAsync(() => loadBookSourceConditions(db)),
        isEmpty,
        reason: '受管内容还在：书照常能打开，不标不可用',
      );
    });
  });

  group('不可用（1DaVBFXQEIc）', () {
    testWidgets('受管内容丢了：按原件拿不拿得到分原因', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String path = p.join(tmp.path, 'novel.epub');
      _writeEpub(path, 'LostNovel');
      final SourceLibraryRow source = await addSource(db);
      await scan(tester, db, source);
      final EpubBookRow book = (await db.getAllEpubBooks()).single;
      Future<BookUnavailableReason?> reason({
        bool Function(String path)? exists,
      }) async => (await tester.runAsync(
        () => loadBookSourceConditions(db, exists: exists),
      ))![book.bookKey]?.unavailable;

      expect(await reason(), isNull, reason: '内容完好：不在状况表里');

      Directory(
        rootRegistry.localPathOrEmpty(book.extractDir),
      ).deleteSync(recursive: true);
      expect(
        await reason(),
        BookUnavailableReason.needsRescan,
        reason: '原件还在来源里：重新扫描即可重建',
      );

      File(path).deleteSync();
      expect(await reason(), BookUnavailableReason.originalMissing);

      expect(
        await reason(exists: (String probed) => !p.equals(probed, tmp.path)),
        BookUnavailableReason.sourceOffline,
        reason: '来源根目录读不到（盘没挂上）',
      );

      // 来源行没了（书行上记的来源已不存在）：只能重新导入。
      await db.deleteMediaSource(source.id);
      expect(await db.getAllEpubBooks(), hasLength(1));
      expect(await reason(), BookUnavailableReason.needsReimport);
    });
  });
}
