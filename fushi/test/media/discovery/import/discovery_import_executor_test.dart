import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:test/test.dart';

import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_archive_extractor.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_executor.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/utils/archive/archive_passwords.dart';

import '../../../../../packages/fushi_engine/test/support/minimal_rar5.dart';

DiscoveryDomainImporters _recordingImporters(List<String> log) {
  return DiscoveryDomainImporters(
    importEpub: (String path) async {
      log.add('epub:$path');
      return 'key-epub';
    },
    importText: (String path) async {
      log.add('text:$path');
      return 'key-text';
    },
    importPdf: (String path) async {
      log.add('pdf:$path');
      return 'key-pdf';
    },
    importAudiobook: (AlignAudiobookPlan plan) async {
      log.add(
        'audiobook:${plan.contentPath}+${plan.subtitlePath}'
        '+${plan.audioPaths.length}',
      );
      return 'key-audiobook';
    },
    importSubtitleAudiobook: (SubtitleAudiobookPlan plan) async {
      log.add('subtitle-book:${plan.subtitlePath}+${plan.audioPaths.length}');
      return 'key-subtitle-book';
    },
    transcribeAudiobook: (TranscribeAudiobookPlan plan) async {
      log.add('transcribe:${plan.contentPath}+${plan.audioPaths.length}');
      return const DiscoveryImportOutcome(summary: 'queued', deferred: true);
    },
    importMangaArchive: (String path) async {
      log.add('manga:$path');
      return 'key-manga';
    },
    importMangaPdf: (String path) async {
      log.add('manga-pdf:$path');
      return 'key-manga-pdf';
    },
    registerGameExes: (List<String> exePaths) async {
      log.add('game:${exePaths.join(',')}');
      return exePaths.length;
    },
  );
}

Future<File> _writeZip(
  Directory dir,
  String name,
  Map<String, String> entries,
) async {
  final Archive archive = Archive();
  entries.forEach((String path, String content) {
    final List<int> bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  });
  final File out = File('${dir.path}${Platform.pathSeparator}$name');
  await out.writeAsBytes(ZipEncoder().encode(archive)!);
  return out;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('discovery_import_test');
  });

  tearDown(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  test('下载任务带随附字幕：音频 + 字幕一并分类成字幕书（不白跑转录）', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      subtitleLangCode: 'ja',
    );
    final File mp3 = File('${tempDir.path}${Platform.pathSeparator}e1.mp3')
      ..writeAsStringSync('a');
    final File srt = File('${tempDir.path}${Platform.pathSeparator}e1.srt')
      ..writeAsStringSync('s');
    final DiscoveryDownloadTask task = DiscoveryDownloadTask.forTesting(
      item: const DiscoveryResourceItem(
        sourceId: 's',
        title: 't',
        id: 'i',
        kind: DiscoveryMediaKind.audiobook,
        payloadKind: DiscoveryPayloadKind.httpFile,
      ),
    )..companionPaths = <String>[srt.path];

    await executor.importDownload(task, mp3);
    expect(log.single, startsWith('subtitle-book:'));
  });

  test('单文件 epub 直接走 epub 导入', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      subtitleLangCode: 'ja',
    );
    final File epub = File('${tempDir.path}${Platform.pathSeparator}a.epub');
    await epub.writeAsString('x');

    final DiscoveryImportOutcome outcome = await executor.importFile(
      DiscoveryMediaKind.novel,
      epub,
    );
    expect(outcome.importedCount, 1);
    expect(outcome.summary, 'key-epub');
    expect(log.single, 'epub:${epub.path}');
  });

  test('zip 小说包:内置解码解压(带目录)后逐本导入', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      // 强制走内置 zip 解码路径(不依赖本机 7-Zip)。
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final File zip = await _writeZip(tempDir, 'books.zip', <String, String>{
      'vol1/a.epub': 'a',
      'vol1/b.txt': 'b',
      'cover.jpg': 'ignored',
    });

    final DiscoveryImportOutcome outcome = await executor.importFile(
      DiscoveryMediaKind.novel,
      zip,
    );
    expect(outcome.importedCount, 2);
    expect(log, hasLength(2));
    expect(log[0], startsWith('epub:'));
    expect(log[1], startsWith('text:'));
    // 解出的文件真实落盘在压缩包旁的同名目录。
    expect(
      File(
        '${tempDir.path}${Platform.pathSeparator}books'
        '${Platform.pathSeparator}vol1${Platform.pathSeparator}a.epub',
      ).existsSync(),
      isTrue,
    );
  });

  test('多包同体积时按路径定二:解哪个包与调用方清单顺序无关', () async {
    // 两个 zip 的条目名等长、内容等长 → 字节数完全相同，只比体积必然平局，
    // 平局落回输入顺序就会「同一份下载物两次解出不同的书」。
    final File a = await _writeZip(tempDir, 'aaa.zip', <String, String>{
      'a.epub': 'x',
    });
    final File z = await _writeZip(tempDir, 'zzz.zip', <String, String>{
      'b.epub': 'x',
    });
    expect(a.lengthSync(), z.lengthSync(), reason: '前提：体积必须平局');

    for (final List<String> input in <List<String>>[
      <String>[a.path, z.path],
      <String>[z.path, a.path],
    ]) {
      final List<String> log = <String>[];
      final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
        importers: _recordingImporters(log),
        extractor: DiscoveryArchiveExtractor(),
        subtitleLangCode: 'ja',
      );
      await executor.importPaths(DiscoveryMediaKind.novel, input);
      expect(log, hasLength(1), reason: input.join(','));
      expect(log.single, endsWith('a.epub'), reason: input.join(','));
    }
  });

  test('zip 有声书包:齐料 → 对齐导入', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final File zip = await _writeZip(tempDir, 'ab.zip', <String, String>{
      'book.epub': 'e',
      'book.srt': 's',
      '01.mp3': 'm',
      '02.mp3': 'm',
    });

    final DiscoveryImportOutcome outcome = await executor.importFile(
      DiscoveryMediaKind.audiobook,
      zip,
    );
    expect(outcome.importedCount, 1);
    expect(log.single, contains('audiobook:'));
    expect(log.single, contains('+2'));
  });

  test('zip 游戏包:挑主 exe 登记', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final File zip = await _writeZip(tempDir, 'game.zip', <String, String>{
      'game/atri.exe': 'gamegamegame',
      'game/unins000.exe': 'u',
      'game/data.xp3': 'd',
    });

    final DiscoveryImportOutcome outcome = await executor.importFile(
      DiscoveryMediaKind.game,
      zip,
    );
    expect(outcome.importedCount, 1);
    expect(log.single, startsWith('game:'));
    expect(log.single, contains('atri.exe'));
    expect(log.single, isNot(contains('unins')));
  });

  test('rar 游戏包由原生库解开（不需要外部工具）:挑主 exe 登记', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final File archive = File('${tempDir.path}${Platform.pathSeparator}x.rar');
    await archive.writeAsBytes(
      buildStoredRar5(<String, List<int>>{
        'game/atri.exe': utf8.encode('gamegamegame'),
        'game/unins000.exe': utf8.encode('u'),
        'game/data.xp3': utf8.encode('d'),
      }),
    );

    final DiscoveryImportOutcome outcome = await executor.importFile(
      DiscoveryMediaKind.game,
      archive,
    );
    expect(outcome.importedCount, 1);
    expect(log.single, startsWith('game:'));
    expect(log.single, contains('atri.exe'));
    expect(log.single, isNot(contains('unins')));
  });

  test('坏 rar（只有魔数）按解压失败', () async {
    final File archive = File('${tempDir.path}${Platform.pathSeparator}p.rar');
    await archive.writeAsBytes(<int>[
      0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00, //
    ]);

    await expectLater(
      DiscoveryArchiveExtractor().extract(
        archive.path,
        intoDir: '${tempDir.path}/out',
      ),
      throwsA(
        isA<DiscoveryImportBlockedException>().having(
          (DiscoveryImportBlockedException e) => e.blocker,
          'blocker',
          DiscoveryImportBlocker.archiveExtractionFailed,
        ),
      ),
    );
  });

  for (final String fixture in <String>[
    'header_encrypted.rar',
    'rar4_password.rar',
  ]) {
    test('rar $fixture 加密且没有口令来源 → archivePasswordRequired', () async {
      final File archive = File(
        '${tempDir.path}${Platform.pathSeparator}$fixture',
      );
      File(
        '../packages/fushi_compute/test/fixtures/archive/rar/$fixture',
      ).copySync(archive.path);
      await expectLater(
        DiscoveryArchiveExtractor(
          passwords: const StoredOnlyArchivePasswords(),
        ).extract(archive.path, intoDir: '${tempDir.path}/out'),
        throwsA(
          isA<DiscoveryImportBlockedException>().having(
            (DiscoveryImportBlockedException e) => e.blocker,
            'blocker',
            DiscoveryImportBlocker.archivePasswordRequired,
          ),
        ),
      );
    });
  }

  for (final String fixture in <String>['header_encrypted.7z', 'aes256.zip']) {
    test('加密 $fixture：经口令来源解开后照常分类入库', () async {
      final File archive = File(
        '${tempDir.path}${Platform.pathSeparator}$fixture',
      );
      File(
        '../packages/fushi_compute/test/fixtures/archive/$fixture',
      ).copySync(archive.path);
      final List<String> log = <String>[];
      final _OnePassword passwords = _OnePassword('fushi-pw');
      final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
        importers: _recordingImporters(log),
        extractor: DiscoveryArchiveExtractor(passwords: passwords),
        subtitleLangCode: 'ja',
      );
      final DiscoveryImportOutcome outcome = await executor.importFile(
        DiscoveryMediaKind.novel,
        archive,
      );
      expect(passwords.asked, 1);
      expect(outcome.importedCount, 1);
      expect(log.single, startsWith('text:'));
      expect(log.single, endsWith('读我.txt'));

      // 取消口令对话框 → 稳定原因码，不是「解压失败」。
      await expectLater(
        DiscoveryImportExecutor(
          importers: _recordingImporters(<String>[]),
          extractor: DiscoveryArchiveExtractor(passwords: _OnePassword(null)),
          subtitleLangCode: 'ja',
        ).importFile(DiscoveryMediaKind.novel, archive),
        throwsA(
          isA<DiscoveryImportBlockedException>().having(
            (DiscoveryImportBlockedException e) => e.blocker,
            'blocker',
            DiscoveryImportBlocker.archivePasswordRequired,
          ),
        ),
      );
    });
  }

  test('一包多本里有几本失败：其余照样导入，最后抛第一个失败，逐本回报结果（BUG-6850）', () async {
    final List<String> log = <String>[];
    final DiscoveryDomainImporters base = _recordingImporters(log);
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: DiscoveryDomainImporters(
        importEpub: (String path) async {
          if (path.contains('bad')) throw FormatException(path);
          return base.importEpub(path);
        },
        importText: base.importText,
        importPdf: base.importPdf,
        importAudiobook: base.importAudiobook,
        importSubtitleAudiobook: base.importSubtitleAudiobook,
        transcribeAudiobook: base.transcribeAudiobook,
        importMangaArchive: base.importMangaArchive,
        importMangaPdf: base.importMangaPdf,
        registerGameExes: base.registerGameExes,
      ),
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final Map<String, String> entries = <String, String>{
      for (final String name in <String>['1', '2bad', '3', '4bad', '5'])
        '$name.epub': 'x',
    };
    final Map<String, bool> results = <String, bool>{};
    await expectLater(
      executor.importFile(
        DiscoveryMediaKind.novel,
        await _writeZip(tempDir, 'pack.zip', entries),
        onPackItem:
            (
              String path,
              DiscoveryImportOutcome? outcome,
              Object? error,
              StackTrace? _,
            ) => results[path.split(RegExp(r'[/\\]')).last] = error == null,
      ),
      throwsA(
        isA<FormatException>().having(
          (FormatException e) => e.message,
          'message',
          contains('2bad'),
        ),
      ),
    );
    expect(log, hasLength(3));
    expect(results, <String, bool>{
      '1.epub': true,
      '2bad.epub': false,
      '3.epub': true,
      '4bad.epub': false,
      '5.epub': true,
    });
  });

  test('恶意 zip(条目带 ..)被拒', () async {
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(<String>[]),
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final File zip = await _writeZip(tempDir, 'evil.zip', <String, String>{
      '../evil.txt': 'x',
    });

    expect(
      () => executor.importFile(DiscoveryMediaKind.novel, zip),
      throwsA(isA<DiscoveryImportBlockedException>()),
    );
  });

  test('importPaths:目录直接分类出 exe 则不解压', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final DiscoveryImportOutcome outcome = await executor.importPaths(
      DiscoveryMediaKind.game,
      <String>['/dl/Pack/game.exe', '/dl/Pack/data.xp3'],
    );
    expect(outcome.importedCount, 1);
    expect(log.single, contains('game.exe'));
  });

  test('importPaths:目录分类不出但含压缩包 → 解开最大包并入清单重分类', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      extractor: DiscoveryArchiveExtractor(),
      subtitleLangCode: 'ja',
    );
    final File zip = await _writeZip(tempDir, 'inner.zip', <String, String>{
      'game/atri.exe': 'gamegame',
    });
    final File readme = File('${tempDir.path}${Platform.pathSeparator}re.txt');
    await readme.writeAsString('readme');

    final DiscoveryImportOutcome outcome = await executor.importPaths(
      DiscoveryMediaKind.game,
      <String>[readme.path, zip.path],
    );
    expect(outcome.importedCount, 1);
    expect(log.single, contains('atri.exe'));
  });

  test('域认不出的下载物按 unknownFileType 挡下', () async {
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(<String>[]),
      subtitleLangCode: 'ja',
    );
    final File file = File('${tempDir.path}${Platform.pathSeparator}x.bin');
    await file.writeAsString('x');

    expect(
      () => executor.importFile(DiscoveryMediaKind.novel, file),
      throwsA(
        isA<DiscoveryImportBlockedException>().having(
          (DiscoveryImportBlockedException e) => e.blocker,
          'blocker',
          DiscoveryImportBlocker.unknownFileType,
        ),
      ),
    );
  });

  group('有声书缺料分流', () {
    Future<File> touch(String name) async {
      final File f = File('${tempDir.path}${Platform.pathSeparator}$name');
      await f.writeAsString(name);
      return f;
    }

    test('字幕 + 音频、无正文 → 独立字幕书', () async {
      final List<String> log = <String>[];
      final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
        importers: _recordingImporters(log),
        subtitleLangCode: 'ja',
      );
      final File srt = await touch('book.srt');
      final File mp3 = await touch('01.mp3');
      final DiscoveryImportOutcome outcome = await executor.importPaths(
        DiscoveryMediaKind.audiobook,
        <String>[srt.path, mp3.path],
      );
      expect(outcome.importedCount, 1);
      expect(outcome.deferred, isFalse);
      expect(log.single, startsWith('subtitle-book:'));
    });

    test('只有音频 → 转录端口,结果按 deferred 带回', () async {
      final List<String> log = <String>[];
      final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
        importers: _recordingImporters(log),
        subtitleLangCode: 'ja',
      );
      final File a = await touch('Part 10.mp3');
      final File b = await touch('Part 2.mp3');
      final DiscoveryImportOutcome outcome = await executor.importPaths(
        DiscoveryMediaKind.audiobook,
        <String>[a.path, b.path],
      );
      expect(outcome.importedCount, 0);
      expect(outcome.deferred, isTrue);
      expect(log.single, 'transcribe:null+2');
    });

    test('音频 + 装着字幕/正文的压缩包 → 先解压再分类,不白跑转录', () async {
      final List<String> log = <String>[];
      final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
        importers: _recordingImporters(log),
        extractor: DiscoveryArchiveExtractor(),
        subtitleLangCode: 'ja',
      );
      final File mp3 = await touch('01.mp3');
      final File zip = await _writeZip(tempDir, 'extras.zip', <String, String>{
        'book.epub': 'epub',
        'book.srt': '1\n00:00:00,000 --> 00:00:01,000\nx\n',
      });
      await executor.importPaths(DiscoveryMediaKind.audiobook, <String>[
        mp3.path,
        zip.path,
      ]);
      expect(log.single, startsWith('audiobook:'));
    });
  });

  test('EPUB / PDF：默认归书，选了当漫画导入才进漫画', () async {
    final List<String> log = <String>[];
    final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
      importers: _recordingImporters(log),
      subtitleLangCode: 'ja',
    );
    for (final String name in <String>['a.epub', 'b.PDF']) {
      final File file = File('${tempDir.path}${Platform.pathSeparator}$name')
        ..writeAsStringSync('x');
      final DiscoveryResourceItem item = DiscoveryResourceItem(
        sourceId: 's',
        id: name,
        title: name,
        kind: DiscoveryMediaKind.novel,
        payloadKind: DiscoveryPayloadKind.httpFile,
        mangaOption: discoveryMangaOptionFor(name),
      );
      for (final DiscoveryResourceItem chosen in <DiscoveryResourceItem>[
        item,
        item.asManga(),
      ]) {
        await executor.importDownload(
          DiscoveryDownloadTask.forTesting(item: chosen),
          file,
        );
      }
    }
    expect(
      log.map((String e) => e.replaceAll(tempDir.path, '').split(':').first),
      <String>['epub', 'manga', 'pdf', 'manga-pdf'],
    );
  });

  test('只有 EPUB / PDF 给出当漫画导入的选择', () {
    expect(
      <String>['a.epub', 'a.pdf', 'a.cbz', 'a.txt', 'a.m4b', 'a'].map(
        (String name) =>
            discoveryMangaOptionFor(name) == DiscoveryMangaOption.offered,
      ),
      <bool>[true, true, false, false, false, false],
    );
  });
}

/// 每次都答同一个口令（null = 取消）的口令来源。
final class _OnePassword implements ArchivePasswordProvider {
  _OnePassword(this.password);

  final String? password;
  int asked = 0;

  @override
  Future<ArchivePasswordAnswer?> ask(ArchivePasswordRequest request) async {
    asked++;
    final String? value = password;
    return value == null ? null : ArchivePasswordAnswer(value);
  }

  @override
  Future<void> forget(String fingerprint) async {}

  @override
  Future<void> remember(String fingerprint, String password) async {}

  @override
  Future<String?> remembered(String fingerprint) async => null;
}
