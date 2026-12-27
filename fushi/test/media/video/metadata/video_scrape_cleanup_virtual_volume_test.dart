// 虚拟盘（resolveSymbolicLinks 报 1005）上的清理边界（BUG-6876）。单独成文件是因为只有
// 带 `@TestOn('windows')` 的文件才会被 CI 的 Windows job 执行。
@TestOn('windows')
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/metadata/video_scrape_cleanup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart';
import 'package:path/path.dart' as p;

import '../../../helpers/unresolvable_directory.dart';

void main() {
  // 删除封面后要驱逐解码缓存，需要 PaintingBinding。
  TestWidgetsFlutterBinding.ensureInitialized();
  late FushiDatabase database;
  late Directory temporary;
  late Directory source;
  late Directory covers;
  late int sourceId;
  final List<int> bytes = '<movie/>'.codeUnits;

  setUp(() async {
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    temporary = await Directory.systemTemp.createTemp('cleanup_volume_');
    source = await Directory(p.join(temporary.path, 'media')).create();
    covers = await Directory(p.join(temporary.path, 'covers')).create();
    sourceId = await database.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Local videos',
        mediaKind: 'video',
        rootPath: source.path,
        createdAt: 1,
      ),
    );
  });

  tearDown(() async {
    await database.close();
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  Future<void> insertArtifact(String path) =>
      database.upsertVideoSidecarArtifact(
        VideoSidecarArtifactsCompanion.insert(
          sourceId: Value<int?>(sourceId),
          artifactKind: 'nfo',
          path: rootRegistry.toStored(path),
          sha256: sha256.convert(bytes).toString(),
          fileSize: Value<int?>(bytes.length),
          generatorVersion: 'test',
          writePolicy: 'missingOnly',
          createdAt: 100,
          updatedAt: 100,
        ),
      );

  Future<VideoScrapeCleanupResult> clearWithError(String directory) =>
      withDirectoryResolutionError(
        directory,
        1005,
        () => VideoScrapeCleanupService(
          database: database,
          coversDirectory: covers,
        ).clearAll(),
      );

  test('来源根报 1005 时删除自己的生成物，用户改过的仍受保护', () async {
    final Directory season = await Directory(
      p.join(source.path, '劇集'),
    ).create();
    final File rootNfo = File(p.join(source.path, 'movie.nfo'));
    final File seasonNfo = File(p.join(season.path, 'season.nfo'));
    final File edited = File(p.join(season.path, 'edited.nfo'));
    for (final File file in <File>[rootNfo, seasonNfo, edited]) {
      await file.writeAsBytes(bytes);
      await insertArtifact(file.path);
    }
    await edited.writeAsString('user edited');

    final VideoScrapeCleanupResult result = await clearWithError(source.path);

    expect(result.deletedGeneratedFiles, 2);
    expect(result.protectedGeneratedFiles, 1);
    expect(await rootNfo.exists(), isFalse);
    expect(await seasonNfo.exists(), isFalse);
    expect(await edited.readAsString(), 'user edited');
  });

  test('来源根报 1005 时父目录是越界联接，仍受保护', () async {
    // 与来源根同前缀，同时钉住不能只比字符串前缀。
    final Directory outside = await Directory('${source.path}-other').create();
    final File outsideNfo = File(p.join(outside.path, 'movie.nfo'));
    await outsideNfo.writeAsBytes(bytes);
    final String junction = p.join(source.path, 'linked');
    final ProcessResult created = await Process.run('cmd', <String>[
      '/d',
      '/c',
      'mklink',
      '/J',
      junction,
      outside.path,
    ]);
    expect(created.exitCode, 0, reason: '${created.stdout}${created.stderr}');
    await insertArtifact(p.join(junction, 'movie.nfo'));

    final VideoScrapeCleanupResult result = await clearWithError(source.path);

    expect(result.deletedGeneratedFiles, 0);
    expect(result.protectedGeneratedFiles, 1);
    expect(await outsideNfo.readAsBytes(), bytes);
  });

  test('封面目录报 1005 时删除自动刮削的兼容封面', () async {
    final File cover = File(p.join(covers.path, 'auto.jpg'));
    await cover.writeAsBytes(bytes);
    await database.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'auto',
        title: 'auto',
        videoPath: rootRegistry.toStored(p.join(source.path, 'auto.mkv')),
        coverPath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(cover.path),
        ),
      ),
    );
    await CoverMetaStore(covers).set(
      'auto',
      CoverMeta(
        origin: CoverOrigin.autoScraped,
        contentSha256: sha256.convert(bytes).toString(),
      ),
    );

    final VideoScrapeCleanupResult result = await clearWithError(covers.path);

    expect(result.deletedLegacyCoverFiles, 1);
    expect(await cover.exists(), isFalse);
  });
}
