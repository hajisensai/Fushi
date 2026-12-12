import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show SrtBookRepository, decodeCuesNotSplitFiles;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/engine_storage_sandbox.dart';

/// 拍板台 pr4882b：独立字幕书「字幕没能分到各音频文件」的结论
/// （`srt_books.cues_not_split_files_json`）是这组 cue 的属性，随 cue 一起进同步包
/// （srtBook 段的 `cuesNotSplitFiles`），对端落库后书架同样看得到；旧版发来的包没有这个
/// 键 = 没记录（NULL），不报错。
FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

Map<String, Object?> _manifestOf(File package) {
  final Archive archive = ZipDecoder().decodeBytes(package.readAsBytesSync());
  final ArchiveFile manifest = archive.findFile('manifest.json')!;
  return jsonDecode(utf8.decode(manifest.content as List<int>))
      as Map<String, Object?>;
}

/// 用 [manifest] 换掉 [package] 里的 manifest.json，其余条目原样重打包。
File _repackWithManifest(
  File package,
  Map<String, Object?> manifest,
  File output,
) {
  final Archive source = ZipDecoder().decodeBytes(package.readAsBytesSync());
  final Archive out = Archive();
  final List<int> manifestBytes = utf8.encode(jsonEncode(manifest));
  out.addFile(
    ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
  );
  for (final ArchiveFile file in source.files) {
    if (!file.isFile || file.name == 'manifest.json') continue;
    final List<int> bytes = file.content as List<int>;
    out.addFile(ArchiveFile(file.name, bytes.length, bytes));
  }
  output.writeAsBytesSync(ZipEncoder().encode(out)!);
  return output;
}

void main() {
  useEngineStorageSandbox();
  late Directory temp;
  late FushiDatabase sourceDb;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi-cues-not-split-pkg-');
    sourceDb = _testDb();
    final Directory dir = Directory(p.join(temp.path, 'source'))
      ..createSync(recursive: true);
    final File subs = File(p.join(dir.path, 'subs.srt'))
      ..writeAsStringSync(
        '1\n00:00:00,000 --> 00:00:01,000\nこんにちは\n\n'
        '2\n00:00:03,000 --> 00:00:04,000\nさようなら\n',
      );
    final List<String> audio = <String>[
      for (final String name in <String>['01.mp3', 'bad.mp3'])
        (File(p.join(dir.path, name))..writeAsBytesSync(<int>[1, 2, 3])).path,
    ];
    await sourceDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srt-unsplit',
        title: 'Unsplit',
        audioPathsJson: Value<List<StoredPathElement>?>(
          rootRegistry.toStoredAll(audio),
        ),
        srtPath: rootRegistry.toStored(subs.path),
        importedAt: 9,
        bookKey: const Value(''),
      ),
    );
    // 唯一写口：整组 cue 与结论同一事务落下。
    await SrtBookRepository(sourceDb).saveCues(
      uid: 'srt-unsplit',
      cues: const [],
      cuesNotSplitFiles: const <String>['bad.mp3'],
    );
  });

  tearDown(() async {
    await sourceDb.close();
    try {
      await temp.delete(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  Future<File> export() =>
      SyncAssetPackageService(db: sourceDb).exportAudioDatabasePackage(
        srtBookUid: 'srt-unsplit',
        outputFile: File(p.join(temp.path, 'unsplit.fushiaudio')),
      );

  test('导出带 cuesNotSplitFiles，对端落库后行上同样记着', () async {
    final File package = await export();
    final Map<String, Object?> srtBook =
        _manifestOf(package)['srtBook']! as Map<String, Object?>;
    expect(srtBook['cuesNotSplitFiles'], <Object?>['bad.mp3']);

    final FushiDatabase targetDb = _testDb();
    addTearDown(targetDb.close);
    await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
      packageFile: package,
      audioDatabaseRoot: Directory(p.join(temp.path, 'target')),
    );
    final SrtBookRow row = (await targetDb.getSrtBookByUid('srt-unsplit'))!;
    expect(decodeCuesNotSplitFiles(row.cuesNotSplitFilesJson), <String>[
      'bad.mp3',
    ]);
    expect(
      (await SrtBookRepository(
        targetDb,
      ).findByUid('srt-unsplit'))!.cuesNotSplitFiles,
      <String>['bad.mp3'],
    );
  });

  test('分好的书不写这个键；旧版包（没有这个键）落成 NULL', () async {
    await SrtBookRepository(
      sourceDb,
    ).saveCues(uid: 'srt-unsplit', cues: const []);
    final File package = await export();
    final Map<String, Object?> manifest = _manifestOf(package);
    final Map<String, Object?> srtBook =
        manifest['srtBook']! as Map<String, Object?>;
    expect(srtBook.containsKey('cuesNotSplitFiles'), isFalse);

    // 旧版对端发来的包：srtBook 段没有这个键（与上面同形），坏值同样读成 NULL。
    final File legacy = _repackWithManifest(package, <String, Object?>{
      ...manifest,
      'srtBook': <String, Object?>{...srtBook, 'cuesNotSplitFiles': 'bogus'},
    }, File(p.join(temp.path, 'legacy.fushiaudio')));
    final FushiDatabase targetDb = _testDb();
    addTearDown(targetDb.close);
    await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
      packageFile: legacy,
      audioDatabaseRoot: Directory(p.join(temp.path, 'target')),
    );
    final SrtBookRow row = (await targetDb.getSrtBookByUid('srt-unsplit'))!;
    expect(row.cuesNotSplitFilesJson, isNull);
  });
}
