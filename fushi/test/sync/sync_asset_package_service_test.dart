import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/dictionary/dictionary_install.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/engine_storage_sandbox.dart';

FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

ArchiveFile _textFile(String name, String content) {
  final List<int> bytes = utf8.encode(content);
  return ArchiveFile(name, bytes.length, bytes);
}

/// 把 [package] 的 manifest 按 [edit] 改写后另存为 [out]（模拟对端篡改 manifest）。
File _rewriteManifest(
  File package,
  File out,
  void Function(Map<String, Object?> manifest) edit,
) {
  final Archive source = ZipDecoder().decodeBytes(package.readAsBytesSync());
  final Archive rewritten = Archive();
  for (final ArchiveFile file in source.files) {
    if (file.name == 'manifest.json') {
      final Map<String, Object?> manifest =
          jsonDecode(utf8.decode(file.content as List<int>))
              as Map<String, Object?>;
      edit(manifest);
      rewritten.addFile(_textFile('manifest.json', jsonEncode(manifest)));
    } else if (file.isFile) {
      final List<int> bytes = file.content as List<int>;
      rewritten.addFile(ArchiveFile(file.name, bytes.length, bytes));
    }
  }
  return out..writeAsBytesSync(ZipEncoder().encode(rewritten)!);
}

/// [root] 下（递归）所有文件名为 [name] 的文件。
List<String> _filesNamed(Directory root, String name) => <String>[
  if (root.existsSync())
    for (final FileSystemEntity e in root.listSync(recursive: true))
      if (e is File && p.basename(e.path) == name) e.path,
];

void main() {
  group('Dictionary sync packages', () {
    test('round trip carries metadata and resource files', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-dict-package-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final FushiDatabase sourceDb = _testDb();
      final FushiDatabase targetDb = _testDb();
      addTearDown(sourceDb.close);
      addTearDown(targetDb.close);

      final Directory sourceResources = Directory(
        p.join(temp.path, 'source-dictionaries'),
      );
      final Directory targetResources = Directory(
        p.join(temp.path, 'target-dictionaries'),
      );
      await Directory(
        p.join(sourceResources.path, 'JMdict', 'media'),
      ).create(recursive: true);
      await File(
        p.join(sourceResources.path, 'JMdict', 'blobs.bin'),
      ).writeAsString('dictionary index');
      await File(
        p.join(sourceResources.path, 'JMdict', 'media', 'pitch.png'),
      ).writeAsString('image bytes');

      await sourceDb.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: 'JMdict',
          formatKey: 'yomichan',
          order: 7,
          type: const Value('term'),
          metadataJson: const Value('{"version":"2026"}'),
          hiddenLanguagesJson: const Value('["en"]'),
          collapsedLanguagesJson: const Value('["ja"]'),
        ),
      );

      final SyncAssetPackageService service = SyncAssetPackageService(
        db: sourceDb,
      );
      final File package = await service.exportDictionaryPackage(
        dictionaryName: 'JMdict',
        dictionaryResourceRoot: sourceResources,
        outputFile: File(p.join(temp.path, 'jmdict.hibiki-dictionary.zip')),
      );

      final Archive archive = ZipDecoder().decodeBytes(
        await package.readAsBytes(),
      );
      expect(archive.findFile('manifest.json'), isNotNull);
      expect(archive.findFile('resources/blobs.bin'), isNotNull);
      expect(archive.findFile('resources/media/pitch.png'), isNotNull);

      final SyncAssetPackageService targetService = SyncAssetPackageService(
        db: targetDb,
      );
      await targetService.importDictionaryPackage(
        packageFile: package,
        dictionaryResourceRoot: targetResources,
      );

      final DictionaryMetaRow imported =
          (await targetDb.getAllDictionaryMetadata()).single;
      expect(imported.name, 'JMdict');
      expect(imported.formatKey, 'yomichan');
      expect(imported.order, 7);
      expect(imported.type, 'term');
      // 包里的元数据原样进库，另加本机这次安装的标记。
      expect(jsonDecode(imported.metadataJson), <String, Object?>{
        'version': '2026',
        DictionaryInstall.stampKey: isNotEmpty,
      });
      expect(imported.hiddenLanguagesJson, '["en"]');
      expect(imported.collapsedLanguagesJson, '["ja"]');
      expect(
        await File(
          p.join(targetResources.path, 'JMdict', 'blobs.bin'),
        ).readAsString(),
        'dictionary index',
      );
      expect(
        await File(
          p.join(targetResources.path, 'JMdict', 'media', 'pitch.png'),
        ).readAsString(),
        'image bytes',
      );
    });

    test('重新导入同名词典不吞掉本机的改名与内容语言', () async {
      // 钉的是 `upsertDictionaryMeta` 的 **absent 语义**：它走 drift 的
      // `insertOnConflictUpdate`，companion 里没列到的列在冲突更新时保持原值。
      // 导入端因此**只列 manifest 带的列**，用户设置列（display_name 改名、
      // language_override 内容语言）留 absent 就自动保住了。
      //
      // 这条守卫防的是有人把它改成 `InsertMode.replace`、或"顺手"把两列补成
      // 显式 `Value(null)`——两者都会让「同步一下，词典名字变回那个又长又带
      // 日期的原名」。
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-dict-package-preserve-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final FushiDatabase sourceDb = _testDb();
      final FushiDatabase targetDb = _testDb();
      addTearDown(sourceDb.close);
      addTearDown(targetDb.close);

      final Directory sourceResources = Directory(
        p.join(temp.path, 'source-dictionaries'),
      );
      final Directory targetResources = Directory(
        p.join(temp.path, 'target-dictionaries'),
      );
      await Directory(
        p.join(sourceResources.path, 'JMdict'),
      ).create(recursive: true);
      await File(
        p.join(sourceResources.path, 'JMdict', 'blobs.bin'),
      ).writeAsString('dictionary index');

      // 导出端：一本没改过名的词典。
      await sourceDb.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: 'JMdict',
          formatKey: 'yomichan',
          order: 1,
        ),
      );
      final File package = await SyncAssetPackageService(db: sourceDb)
          .exportDictionaryPackage(
            dictionaryName: 'JMdict',
            dictionaryResourceRoot: sourceResources,
            outputFile: File(p.join(temp.path, 'jmdict.hibiki-dictionary.zip')),
          );

      // 本机：同名词典已经在，且用户改过名、指定过内容语言。
      await targetDb.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: 'JMdict',
          formatKey: 'yomichan',
          order: 3,
          displayName: const Value<String?>('日汉大辞典'),
          languageOverride: const Value<String?>('ja'),
        ),
      );

      await SyncAssetPackageService(db: targetDb).importDictionaryPackage(
        packageFile: package,
        dictionaryResourceRoot: targetResources,
      );

      final DictionaryMetaRow row =
          (await targetDb.getAllDictionaryMetadata()).single;
      expect(row.displayName, '日汉大辞典', reason: '用户的改名属于本机设置，重新导入不能把它冲掉');
      expect(row.languageOverride, 'ja', reason: '手动指定的内容语言同理');
      // 位置也是本机设置：词典换新版走的就是这条同名导入（反馈 ZHr8nhs8vF），包里那个
      // order 是对端自己的排法，不能把用户排好的顺序打乱。
      expect(row.order, 3);
    });

    test('新装词典的用户设置列是 null——没有旧行可继承时不凭空造值', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-dict-package-fresh-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final FushiDatabase sourceDb = _testDb();
      final FushiDatabase targetDb = _testDb();
      addTearDown(sourceDb.close);
      addTearDown(targetDb.close);

      final Directory sourceResources = Directory(
        p.join(temp.path, 'source-dictionaries'),
      );
      await Directory(
        p.join(sourceResources.path, 'JMdict'),
      ).create(recursive: true);
      await File(
        p.join(sourceResources.path, 'JMdict', 'blobs.bin'),
      ).writeAsString('x');
      await sourceDb.upsertDictionaryMeta(
        DictionaryMetadataCompanion.insert(
          name: 'JMdict',
          formatKey: 'yomichan',
          order: 1,
        ),
      );
      final File package = await SyncAssetPackageService(db: sourceDb)
          .exportDictionaryPackage(
            dictionaryName: 'JMdict',
            dictionaryResourceRoot: sourceResources,
            outputFile: File(p.join(temp.path, 'jmdict.hibiki-dictionary.zip')),
          );

      await SyncAssetPackageService(db: targetDb).importDictionaryPackage(
        packageFile: package,
        dictionaryResourceRoot: Directory(
          p.join(temp.path, 'target-dictionaries'),
        ),
      );

      final DictionaryMetaRow row =
          (await targetDb.getAllDictionaryMetadata()).single;
      expect(row.displayName, isNull);
      expect(row.languageOverride, isNull);
    });

    test('import rejects dictionary package path traversal', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-dict-traversal-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final FushiDatabase db = _testDb();
      addTearDown(db.close);

      final Archive archive = Archive()
        ..addFile(
          _textFile(
            'manifest.json',
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'kind': 'dictionary',
              'dictionary': <String, Object?>{
                'name': 'Bad',
                'formatKey': 'yomichan',
                'order': 0,
                'type': 'term',
                'metadataJson': '{}',
                'hiddenLanguagesJson': '[]',
                'collapsedLanguagesJson': '[]',
              },
            }),
          ),
        )
        ..addFile(_textFile('resources/../evil.txt', 'owned'));
      final File package = File(p.join(temp.path, 'bad.zip'))
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);

      await expectLater(
        SyncAssetPackageService(db: db).importDictionaryPackage(
          packageFile: package,
          dictionaryResourceRoot: Directory(p.join(temp.path, 'dicts')),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(File(p.join(temp.path, 'evil.txt')).existsSync(), isFalse);
    });

    // BUG-3748：manifest 的词典名直接拼进落地根目录，资源条目本身干净也能写出界。
    for (final String evilName in <String>[
      '../escaped',
      r'..\escaped',
      '..',
      'sub/dir',
      '/abs',
      r'C:\abs',
    ]) {
      test(
        'rejects dictionary name "$evilName" that escapes the root',
        () async {
          final Directory temp = await Directory.systemTemp.createTemp(
            'fushi-dict-package-name-',
          );
          addTearDown(() => temp.delete(recursive: true));
          final FushiDatabase db = _testDb();
          addTearDown(db.close);

          final Archive archive = Archive()
            ..addFile(
              _textFile(
                'manifest.json',
                jsonEncode(<String, Object?>{
                  'schemaVersion': 1,
                  'kind': 'dictionary',
                  'dictionary': <String, Object?>{
                    'name': evilName,
                    'formatKey': 'yomichan',
                    'order': 0,
                    'type': 'term',
                    'metadataJson': '{}',
                    'hiddenLanguagesJson': '[]',
                    'collapsedLanguagesJson': '[]',
                  },
                }),
              ),
            )
            ..addFile(_textFile('resources/payload.txt', 'owned'));
          final File package = File(p.join(temp.path, 'bad-name.zip'))
            ..writeAsBytesSync(ZipEncoder().encode(archive)!);
          final Directory root = Directory(p.join(temp.path, 'dicts', 'inner'));

          await expectLater(
            SyncAssetPackageService(db: db).importDictionaryPackage(
              packageFile: package,
              dictionaryResourceRoot: root,
            ),
            throwsA(isA<FormatException>()),
          );
          expect(
            File(
              p.join(temp.path, 'dicts', 'escaped', 'payload.txt'),
            ).existsSync(),
            isFalse,
          );
          expect(await db.getAllDictionaryMetadata(), isEmpty);
        },
      );
    }
  });

  group('Audio database sync packages', () {
    useEngineStorageSandbox();

    test('round trip rewrites paths and restores cues', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-audio-package-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final FushiDatabase sourceDb = _testDb();
      final FushiDatabase targetDb = _testDb();
      addTearDown(sourceDb.close);
      addTearDown(targetDb.close);

      final Directory sourceAudio = Directory(
        p.join(temp.path, 'source-audio'),
      );
      await sourceAudio.create(recursive: true);
      final File track = File(p.join(sourceAudio.path, 'track01.m4b'))
        ..writeAsStringSync('audio bytes');
      final File alignment = File(p.join(sourceAudio.path, 'align.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhello\n');
      final File cover = File(p.join(sourceAudio.path, 'cover.jpg'))
        ..writeAsStringSync('cover bytes');

      await sourceDb.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'ttu-42',
          audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[track.path]),
          ),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(alignment.path),
          healthKindRaw: const Value('healthy'),
          matchRatePct: const Value(98),
          healthMeasuredAt: Value(DateTime.utc(2026, 6)),
          healthReason: const Value('ok'),
        ),
      );
      await sourceDb.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_epub_ttu-42',
          title: 'Standalone',
          author: const Value('Author'),
          audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
          audioPathsJson: Value<List<StoredPath>?>(
            rootRegistry.toStoredAll(<String>[track.path]),
          ),
          srtPath: rootRegistry.toStored(alignment.path),
          coverPath: Value(rootRegistry.toStored(cover.path)),
          importedAt: 1234,
          bookKey: const Value('ttu-42'),
        ),
      );
      await sourceDb.replaceCuesForBook('ttu-42', <AudioCuesCompanion>[
        AudioCuesCompanion.insert(
          bookKey: 'ttu-42',
          chapterHref: 'chapter.xhtml',
          sentenceIndex: 3,
          textFragmentId: 'frag-3',
          cueText: 'hello',
          startMs: 0,
          endMs: 1000,
          audioFileIndex: 0,
        ),
      ]);

      final File package = await SyncAssetPackageService(db: sourceDb)
          .exportAudioDatabasePackage(
            bookKey: 'ttu-42',
            srtBookUid: 'srtbook_epub_ttu-42',
            outputFile: File(p.join(temp.path, 'audio.hibiki-audio-db.zip')),
          );

      final Directory targetAudio = Directory(
        p.join(temp.path, 'target-audio'),
      );
      await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
        packageFile: package,
        audioDatabaseRoot: targetAudio,
      );

      final AudiobookRow audiobook = (await targetDb.getAudiobookByBookKey(
        'ttu-42',
      ))!;
      final String installed = p.dirname(
        rootRegistry.localPathOrEmpty(audiobook.alignmentPath),
      );
      expect(p.dirname(installed), p.join(targetAudio.path, 'ttu-42'));
      expect(
        rootRegistry.resolveNullable(audiobook.alignmentPath),
        p.join(installed, 'align.srt'),
      );
      expect(
        rootRegistry.resolveNullable(audiobook.audioRoot),
        p.join(targetAudio.path, 'ttu-42'),
      );
      expect(
        rootRegistry.localPathsOrEmpty(audiobook.audioPathsJson!),
        <String>[p.join(installed, 'track01.m4b')],
      );
      expect(
        await File(
          rootRegistry.localPathOrEmpty(audiobook.alignmentPath),
        ).readAsString(),
        contains('hello'),
      );
      expect(
        await File(p.join(installed, 'track01.m4b')).readAsString(),
        'audio bytes',
      );

      final List<AudioCueRow> cues = await targetDb.getCuesForBook('ttu-42');
      expect(cues, hasLength(1));
      expect(cues.single.chapterHref, 'chapter.xhtml');
      expect(cues.single.cueText, 'hello');

      final SrtBookRow srt = (await targetDb.getSrtBookByUid(
        'srtbook_epub_ttu-42',
      ))!;
      expect(
        rootRegistry.resolveNullable(srt.srtPath),
        p.join(installed, 'align.srt'),
      );
      expect(
        rootRegistry.resolveNullable(srt.coverPath),
        p.join(installed, 'cover.jpg'),
      );
    });

    test(
      'standalone (pure SRT) audiobook round trips without an Audiobooks row',
      () async {
        // 纯 SRT（standalone）有声书：SrtBooks 行 bookKey 为空、无 Audiobooks 行，
        // 身份=uid、cue 走 uid 命名空间。导出无 audiobook 段、导入不造孤儿 Audiobooks 行。
        final Directory temp = await Directory.systemTemp.createTemp(
          'fushi-audio-standalone-',
        );
        addTearDown(() => temp.delete(recursive: true));
        final FushiDatabase sourceDb = _testDb();
        final FushiDatabase targetDb = _testDb();
        addTearDown(sourceDb.close);
        addTearDown(targetDb.close);

        final Directory sourceAudio = Directory(
          p.join(temp.path, 'source-audio'),
        );
        await sourceAudio.create(recursive: true);
        final File track = File(p.join(sourceAudio.path, 'voice.mp3'))
          ..writeAsStringSync('standalone audio bytes');
        final File subs = File(p.join(sourceAudio.path, 'subs.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nこんにちは\n');
        final File cover = File(p.join(sourceAudio.path, 'cover.png'))
          ..writeAsStringSync('cover bytes');

        // 无 Audiobooks 行；SrtBooks 行 bookKey 空。
        await sourceDb.upsertSrtBook(
          SrtBooksCompanion.insert(
            uid: 'srt-standalone-1',
            title: 'Standalone SRT',
            author: const Value('Voice Author'),
            audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
            audioPathsJson: Value<List<StoredPath>?>(
              rootRegistry.toStoredAll(<String>[track.path]),
            ),
            srtPath: rootRegistry.toStored(subs.path),
            coverPath: Value(rootRegistry.toStored(cover.path)),
            importedAt: 4242,
            bookKey: const Value(''),
          ),
        );
        // cue 走 uid 命名空间（SrtBook cue 键）。
        await sourceDb
            .replaceCuesForBook('srt-standalone-1', <AudioCuesCompanion>[
              AudioCuesCompanion.insert(
                bookKey: 'srt-standalone-1',
                chapterHref: 'srt',
                sentenceIndex: 0,
                textFragmentId: 'frag-0',
                cueText: 'こんにちは',
                startMs: 0,
                endMs: 1000,
                audioFileIndex: 0,
              ),
            ]);

        // 不传 bookKey：从 SrtBook 派生（空）→ 纯 SRT 分支。
        final File package = await SyncAssetPackageService(db: sourceDb)
            .exportAudioDatabasePackage(
              srtBookUid: 'srt-standalone-1',
              outputFile: File(p.join(temp.path, 'standalone.fushiaudio')),
            );

        // manifest 的 audiobook 段必须为 null（无 Audiobooks 行）。
        final Archive archive = ZipDecoder().decodeBytes(
          package.readAsBytesSync(),
        );
        final ArchiveFile manifestFile = archive.findFile('manifest.json')!;
        final Map<String, Object?> manifest =
            (jsonDecode(utf8.decode(manifestFile.content as List<int>))
                as Map<String, Object?>);
        expect(manifest['audiobook'], isNull, reason: '纯 SRT 包不带 audiobook 段');

        final Directory targetAudio = Directory(
          p.join(temp.path, 'target-audio'),
        );
        // 纯 SRT 的身份恒为 uid、两端相同：调用方认定的是另一本就拒绝，什么都不写。
        await expectLater(
          SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
            packageFile: package,
            audioDatabaseRoot: targetAudio,
            bookKeyOverride: 'another-book',
          ),
          throwsFormatException,
        );
        expect(await targetDb.getSrtBookByUid('srt-standalone-1'), isNull);
        expect(await targetDb.getAllAudiobooks(), isEmpty);

        await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
          packageFile: package,
          audioDatabaseRoot: targetAudio,
          bookKeyOverride: 'srt-standalone-1',
        );

        // 关键：不得造出任何 Audiobooks 行。
        expect(
          await targetDb.getAllAudiobooks(),
          isEmpty,
          reason: '纯 SRT 导入不得造孤儿 Audiobooks 行',
        );

        final SrtBookRow srt = (await targetDb.getSrtBookByUid(
          'srt-standalone-1',
        ))!;
        // BUG-4197：bookKey 指向收端按 cue 生成的正文，不是 uid。
        expect(srt.bookKey, isNotEmpty);
        expect(srt.bookKey, isNot('srt-standalone-1'));
        expect(await targetDb.getEpubBook(srt.bookKey), isNotNull);
        expect(srt.title, 'Standalone SRT');
        // 持久目录键 = uid；这一版装在它下面自己的版本目录里。
        final String installed = p.dirname(
          rootRegistry.localPathOrEmpty(srt.srtPath),
        );
        expect(
          p.dirname(installed),
          p.join(targetAudio.path, 'srt-standalone-1'),
        );
        expect(
          rootRegistry.resolveNullable(srt.srtPath),
          p.join(installed, 'subs.srt'),
        );
        expect(
          rootRegistry.resolveNullable(srt.coverPath),
          p.join(installed, 'cover.png'),
        );
        expect(rootRegistry.localPathsOrEmpty(srt.audioPathsJson!), <String>[
          p.join(installed, 'voice.mp3'),
        ]);
        expect(
          await File(p.join(installed, 'voice.mp3')).readAsString(),
          'standalone audio bytes',
        );

        // cue 落在 uid 命名空间。
        final List<AudioCueRow> cues = await targetDb.getCuesForBook(
          'srt-standalone-1',
        );
        expect(cues, hasLength(1));
        expect(cues.single.cueText, 'こんにちは');
      },
    );

    test(
      'large audio file survives STORE export + streaming import intact',
      () async {
        // 行为级证明 STORE 导出 + rawContent 流式导入对大文件往返字节一致。
        // 用 >2MB（3MB）的伪随机内容，走过 archive 的分块 CRC / writeInputStream
        // 流式路径（小文件走不到），断言导入后磁盘字节与源完全一致。
        final Directory temp = await Directory.systemTemp.createTemp(
          'fushi-audio-large-',
        );
        addTearDown(() => temp.delete(recursive: true));
        final FushiDatabase sourceDb = _testDb();
        final FushiDatabase targetDb = _testDb();
        addTearDown(sourceDb.close);
        addTearDown(targetDb.close);

        final Directory sourceAudio = Directory(
          p.join(temp.path, 'source-audio'),
        );
        await sourceAudio.create(recursive: true);

        // 3 MB 伪随机字节（可重复种子），覆盖 0..255 全字节值。
        const int sizeBytes = 3 * 1024 * 1024;
        final Uint8List big = Uint8List(sizeBytes);
        int state = 0x1234567;
        for (int i = 0; i < sizeBytes; i++) {
          state = (state * 1103515245 + 12345) & 0x7fffffff;
          big[i] = state & 0xff;
        }
        final File track = File(p.join(sourceAudio.path, 'big.m4b'))
          ..writeAsBytesSync(big);
        final File alignment = File(p.join(sourceAudio.path, 'align.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhello\n');

        await sourceDb.upsertAudiobook(
          AudiobooksCompanion.insert(
            bookKey: 'ttu-big',
            audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
            audioPathsJson: Value<List<StoredPath>?>(
              rootRegistry.toStoredAll(<String>[track.path]),
            ),
            alignmentFormat: 'srt',
            alignmentPath: rootRegistry.toStored(alignment.path),
          ),
        );
        await sourceDb.upsertSrtBook(
          SrtBooksCompanion.insert(
            uid: 'srtbook_epub_ttu-big',
            title: 'Big',
            audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
            audioPathsJson: Value<List<StoredPath>?>(
              rootRegistry.toStoredAll(<String>[track.path]),
            ),
            srtPath: rootRegistry.toStored(alignment.path),
            importedAt: 1,
            bookKey: const Value('ttu-big'),
          ),
        );
        await sourceDb.replaceCuesForBook('ttu-big', <AudioCuesCompanion>[
          AudioCuesCompanion.insert(
            bookKey: 'ttu-big',
            chapterHref: 'chapter.xhtml',
            sentenceIndex: 0,
            textFragmentId: 'frag-0',
            cueText: 'hello',
            startMs: 0,
            endMs: 1000,
            audioFileIndex: 0,
          ),
        ]);

        final File package = await SyncAssetPackageService(db: sourceDb)
            .exportAudioDatabasePackage(
              bookKey: 'ttu-big',
              srtBookUid: 'srtbook_epub_ttu-big',
              outputFile: File(p.join(temp.path, 'big.hibiki-audio-db.zip')),
            );

        final Directory targetAudio = Directory(
          p.join(temp.path, 'target-audio'),
        );
        await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
          packageFile: package,
          audioDatabaseRoot: targetAudio,
        );

        final File restored = File(
          rootRegistry
              .localPathsOrEmpty(
                (await targetDb.getAudiobookByBookKey(
                  'ttu-big',
                ))!.audioPathsJson!,
              )
              .single,
        );
        expect(restored.existsSync(), isTrue);
        final Uint8List restoredBytes = restored.readAsBytesSync();
        expect(restoredBytes.length, sizeBytes);
        expect(
          _sha256Hex(restoredBytes),
          _sha256Hex(big),
          reason: '大文件 STORE 往返后字节哈希必须一致',
        );
      },
    );

    // PR#2490 审查：有声书包的持久目录名（standalone 的 uid / srt-backed 的
    // bookKey）只过 safeWindowsFileName、不拒 `..`——对端把它写成 `..` 能把整包
    // 解压到数据根的上一级，`...` 在 Windows 上剥掉段尾点后就是数据根本身。
    for (final String evil in <String>['..', '...', '. .', '.', '']) {
      test(
        'standalone package rejects uid "$evil" escaping the data root',
        () async {
          final Directory temp = await Directory.systemTemp.createTemp(
            'fushi-audio-evil-uid-',
          );
          addTearDown(() => temp.delete(recursive: true));
          final FushiDatabase sourceDb = _testDb();
          final FushiDatabase targetDb = _testDb();
          addTearDown(sourceDb.close);
          addTearDown(targetDb.close);

          final Directory sourceAudio = Directory(p.join(temp.path, 'src'));
          await sourceAudio.create(recursive: true);
          final File track = File(p.join(sourceAudio.path, 'voice.mp3'))
            ..writeAsStringSync('audio');
          final File subs = File(p.join(sourceAudio.path, 'subs.srt'))
            ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');
          await sourceDb.upsertSrtBook(
            SrtBooksCompanion.insert(
              uid: 'srt-ok',
              title: 'T',
              audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
              audioPathsJson: Value<List<StoredPath>?>(
                rootRegistry.toStoredAll(<String>[track.path]),
              ),
              srtPath: rootRegistry.toStored(subs.path),
              importedAt: 1,
              bookKey: const Value(''),
            ),
          );
          final File clean = await SyncAssetPackageService(db: sourceDb)
              .exportAudioDatabasePackage(
                srtBookUid: 'srt-ok',
                outputFile: File(p.join(temp.path, 'clean.zip')),
              );
          final File evilPackage = _rewriteManifest(
            clean,
            File(p.join(temp.path, 'evil.zip')),
            (Map<String, Object?> m) =>
                (m['srtBook']! as Map<String, Object?>)['uid'] = evil,
          );

          final Directory dataRoot = Directory(p.join(temp.path, 'data'));
          final Directory audioRoot = Directory(p.join(dataRoot.path, 'audio'));
          await expectLater(
            SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
              packageFile: evilPackage,
              audioDatabaseRoot: audioRoot,
            ),
            throwsA(isA<FormatException>()),
          );
          expect(_filesNamed(dataRoot, 'voice.mp3'), isEmpty);
          expect(await targetDb.getSrtBookByUid(evil), isNull);
        },
      );

      test(
        'srt-backed package rejects bookKey "$evil" escaping the data root',
        () async {
          final Directory temp = await Directory.systemTemp.createTemp(
            'fushi-audio-evil-key-',
          );
          addTearDown(() => temp.delete(recursive: true));
          final FushiDatabase sourceDb = _testDb();
          final FushiDatabase targetDb = _testDb();
          addTearDown(sourceDb.close);
          addTearDown(targetDb.close);

          final Directory sourceAudio = Directory(p.join(temp.path, 'src'));
          await sourceAudio.create(recursive: true);
          final File track = File(p.join(sourceAudio.path, 'track01.m4b'))
            ..writeAsStringSync('audio');
          final File alignment = File(p.join(sourceAudio.path, 'align.srt'))
            ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');
          await sourceDb.upsertAudiobook(
            AudiobooksCompanion.insert(
              bookKey: 'key-ok',
              audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
              audioPathsJson: Value<List<StoredPath>?>(
                rootRegistry.toStoredAll(<String>[track.path]),
              ),
              alignmentFormat: 'srt',
              alignmentPath: rootRegistry.toStored(alignment.path),
            ),
          );
          await sourceDb.upsertSrtBook(
            SrtBooksCompanion.insert(
              uid: 'srtbook_epub_key-ok',
              title: 'T',
              audioRoot: Value(rootRegistry.toStored(sourceAudio.path)),
              audioPathsJson: Value<List<StoredPath>?>(
                rootRegistry.toStoredAll(<String>[track.path]),
              ),
              srtPath: rootRegistry.toStored(alignment.path),
              importedAt: 1,
              bookKey: const Value('key-ok'),
            ),
          );
          final File clean = await SyncAssetPackageService(db: sourceDb)
              .exportAudioDatabasePackage(
                bookKey: 'key-ok',
                srtBookUid: 'srtbook_epub_key-ok',
                outputFile: File(p.join(temp.path, 'clean.zip')),
              );
          final File evilPackage = _rewriteManifest(
            clean,
            File(p.join(temp.path, 'evil.zip')),
            (Map<String, Object?> m) {
              (m['audiobook']! as Map<String, Object?>)['bookKey'] = evil;
              (m['srtBook']! as Map<String, Object?>)['bookKey'] = evil;
            },
          );

          final Directory dataRoot = Directory(p.join(temp.path, 'data'));
          final Directory audioRoot = Directory(p.join(dataRoot.path, 'audio'));
          await expectLater(
            SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
              packageFile: evilPackage,
              audioDatabaseRoot: audioRoot,
            ),
            throwsA(isA<FormatException>()),
          );
          expect(_filesNamed(dataRoot, 'track01.m4b'), isEmpty);
          expect(await targetDb.getAllAudiobooks(), isEmpty);
        },
      );
    }
  });

  group('Local audio sync packages', () {
    test(
      'round trip carries config and restores db bytes (>2MB STORE)',
      () async {
        final Directory temp = await Directory.systemTemp.createTemp(
          'fushi-local-audio-package-',
        );
        addTearDown(() => temp.delete(recursive: true));
        final FushiDatabase sourceDb = _testDb();
        final FushiDatabase targetDb = _testDb();
        addTearDown(sourceDb.close);
        addTearDown(targetDb.close);

        // 3 MB 伪随机 .db（覆盖全字节值），确保走 STORE 流式分块路径而非整入内存。
        const int sizeBytes = 3 * 1024 * 1024;
        final Uint8List big = Uint8List(sizeBytes);
        int state = 0x0abcdef;
        for (int i = 0; i < sizeBytes; i++) {
          state = (state * 1103515245 + 12345) & 0x7fffffff;
          big[i] = state & 0xff;
        }
        final File dbFile = File(p.join(temp.path, 'local_audio_42.db'))
          ..writeAsBytesSync(big);

        final SyncAssetPackageService service = SyncAssetPackageService(
          db: sourceDb,
        );
        final File package = await service.exportLocalAudioPackage(
          displayName: 'NHK Audio',
          enabled: true,
          sources: const <LocalAudioSourcePref>[
            LocalAudioSourcePref(name: 'nhk16', enabled: true),
            LocalAudioSourcePref(name: 'forvo', enabled: false),
          ],
          dbFile: dbFile,
          outputFile: File(p.join(temp.path, 'nhk.fushiaudiolib')),
        );

        // STORE 验证：包内资源条目压缩方式必须是 STORE（compressionType==0）。
        final Archive archive = ZipDecoder().decodeBytes(
          await package.readAsBytes(),
        );
        final ArchiveFile? resource = archive.findFile(
          'resources/local_audio_42.db',
        );
        expect(resource, isNotNull);
        expect(
          resource!.compressionType,
          ArchiveFile.STORE,
          reason: '大 DB 必须 STORE，不能 deflate（会整文件入内存 OOM）',
        );

        final Directory staging = Directory(p.join(temp.path, 'staging'))
          ..createSync();
        final LocalAudioPackageContents contents =
            await SyncAssetPackageService(db: targetDb).importLocalAudioPackage(
              packageFile: package,
              stagingDir: staging,
            );

        expect(contents.displayName, 'NHK Audio');
        expect(contents.enabled, isTrue);
        expect(contents.sources.length, 2);
        expect(contents.sources[0].name, 'nhk16');
        expect(contents.sources[0].enabled, isTrue);
        expect(contents.sources[1].name, 'forvo');
        expect(contents.sources[1].enabled, isFalse);

        expect(contents.dbFile.existsSync(), isTrue);
        final Uint8List restored = contents.dbFile.readAsBytesSync();
        expect(restored.length, sizeBytes);
        expect(
          _sha256Hex(restored),
          _sha256Hex(big),
          reason: '大 DB STORE 往返后字节哈希必须一致',
        );
      },
    );

    // BUG-3748：dbFileName 来自对端 manifest，`../x.db` 会让导入方把暂存目录外的
    // 任意文件当成音频库接管。
    test('rejects dbFileName that points outside the staging dir', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-local-audio-package-name-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final FushiDatabase db = _testDb();
      addTearDown(db.close);

      final Archive archive = Archive()
        ..addFile(
          _textFile(
            'manifest.json',
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'kind': 'localAudio',
              'localAudio': <String, Object?>{
                'displayName': 'Evil',
                'enabled': true,
                'dbFileName': '../outside.db',
                'sources': <Object?>[],
              },
            }),
          ),
        )
        ..addFile(_textFile('resources/local_audio_1.db', 'db'));
      final File package = File(p.join(temp.path, 'evil.fushiaudiolib'))
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);
      final Directory staging = Directory(p.join(temp.path, 'staging'))
        ..createSync();

      await expectLater(
        SyncAssetPackageService(
          db: db,
        ).importLocalAudioPackage(packageFile: package, stagingDir: staging),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

String _sha256Hex(List<int> bytes) => crypto.sha256.convert(bytes).toString();
