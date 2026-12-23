// 本地作品索引把已建档的作品行一次取齐；途中别的写手（在线刮削 / 别端同步 / 删视频）
// 改了作品表，后面的作品必须看到新值，不能拿旧快照当「还没建档」重写。
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_source_metadata_indexer.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 下一条读作品表的查询拿到结果之后、交还给调用方之前跑一次 [hook]。
final class _AfterWorksRead extends QueryInterceptor {
  Future<void> Function()? hook;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final List<Map<String, Object?>> rows = await super.runSelect(
      executor,
      statement,
      args,
    );
    if (statement.contains('FROM "video_metadata_works"')) {
      final Future<void> Function()? run = hook;
      hook = null;
      await run?.call();
    }
    return rows;
  }
}

void main() {
  late _AfterWorksRead reads;
  late FushiDatabase db;
  late Directory root;
  late int sourceId;

  setUp(() async {
    reads = _AfterWorksRead();
    db = FushiDatabase.forTesting(NativeDatabase.memory().interceptWith(reads));
    root = await Directory.systemTemp.createTemp('fushi-indexer-race-');
    sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'v',
        mediaKind: 'video',
        rootPath: root.path,
        createdAt: 1,
      ),
    );
    for (final String name in <String>['Alpha', 'Beta', 'Gamma']) {
      final File video = File(p.join(root.path, '$name.mkv'));
      await video.writeAsBytes(const <int>[0]);
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(name),
          title: Value<String>(name),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(video.path)),
          sourceId: Value<int?>(sourceId),
        ),
      );
    }
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  Future<bool> index() async => VideoSourceMetadataIndexer(
    db,
  ).index((await db.getMediaSourceById(sourceId))!);

  Future<void> scraped(String book) => db.upsertVideoMetadataWork(
    VideoMetadataWorksCompanion.insert(
      bookUid: Value<String?>(book),
      mediaType: 'movie',
      title: 'Scraped $book',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ),
  );

  test('取齐之后别的写手刮好了一部：不被占位资料顶掉', () async {
    // Alpha / Beta 已建档，只有 Gamma 没有：本轮自己不会先写作品表。
    await scraped('Alpha');
    await scraped('Beta');
    reads.hook = () => scraped('Gamma');
    await index();
    expect(reads.hook, isNull, reason: '钩子没触发');
    expect(
      (await db.getVideoMetadataWorkByBook('Gamma'))?.title,
      'Scraped Gamma',
    );
  });

  /// 一部剧的合集：两集正片，外加一个解不出集号、放在别的目录、在计划里另成一部的成员。
  Future<int> show() async {
    final List<String> names = <String>['Show - 01', 'Show - 02', 'Show Zeta'];
    final int collection = await db.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    for (final String name in names) {
      final File video = File(
        p.join(root.path, name.contains('-') ? 'Show' : 'Zeta', '$name.mkv'),
      );
      await video.create(recursive: true);
      await video.writeAsBytes(const <int>[0]);
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(name),
          title: Value<String>(name),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(video.path)),
          sourceId: Value<int?>(sourceId),
        ),
      );
      await db.addToCollection(collection, MediaKind.video, name);
    }
    return collection;
  }

  test('散片长成合集：成了合集一集的成员并进合集作品，自成一部的成员资料原样留着', () async {
    final int collection = await show();
    await scraped('Show - 01');
    await scraped('Show Zeta');
    await index();
    expect(await db.getVideoMetadataWorkByCollection(collection), isNotNull);
    expect(await db.getVideoMetadataWorkByBook('Show - 01'), isNull);
    expect(
      (await db.getVideoMetadataWorkByBook('Show Zeta'))?.title,
      'Scraped Show Zeta',
    );
    expect(await index(), isFalse);
  });

  test('合集带 NFO、成员是占位单片：两部都留下', () async {
    final int collection = await show();
    await File(
      p.join(root.path, 'Show', 'tvshow.nfo'),
    ).writeAsString('<tvshow><title>From NFO</title></tvshow>');
    await index();
    expect(
      (await db.getVideoMetadataWorkByCollection(collection))?.title,
      'From NFO',
    );
    expect(await db.getVideoMetadataWorkByBook('Show Zeta'), isNotNull);
    expect(await index(), isFalse);
  });

  test('没人写作品表：第二轮零写入', () async {
    expect(await index(), isTrue);
    expect(await index(), isFalse);
  });
}
