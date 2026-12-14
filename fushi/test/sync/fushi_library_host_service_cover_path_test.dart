import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../support/app_host_test_assembly.dart';

/// [LocalLibraryHostService.videoCoverPath] / [bookCoverPath] 单行直查行为
/// （BUG-937 封面 O(N²) 根修的服务层）：结果必须与 listVideos()/listBooks()
/// 清单里对应条目的 coverPath 一致，但只做单行 DB 查询 + stat。
LocalLibraryHostService _makeService({
  required FushiDatabase db,
  required Directory tmp,
}) {
  final Directory dictRoot = Directory(p.join(tmp.path, 'dicts'))
    ..createSync(recursive: true);
  return partialLibraryHost(
    database: () => db,
    dictionaryResourceRoot: dictRoot,
    refreshDictionaryCache: () async {},
    runExclusive: (Future<void> Function() body) => body(),
    videoSubtitleExplicitLanguage: () => 'ja',
  );
}

void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('hbk_cover_path_test');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  group('videoCoverPath', () {
    test('已有封面 → 返回磁盘路径，与 listVideos 一致', () async {
      final File cover = File(p.join(tmp.path, 'c.jpg'))
        ..writeAsBytesSync(<int>[1]);
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/a',
          title: 'A',
          videoPath: rootRegistry.toStored(p.join(tmp.path, 'a.mp4')),
          coverPath: Value(rootRegistry.toStored(cover.path)),
        ),
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      expect(await svc.videoCoverPath('video/a'), cover.path);
      final RemoteVideoInfo listed = (await svc.listVideos()).singleWhere(
        (RemoteVideoInfo v) => v.id == 'video/a',
      );
      expect(listed.coverPath, cover.path, reason: '单查与清单必须同源同值');
    });

    test('封面文件不存在 / 未知 id → null', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/gone',
          title: 'Gone',
          videoPath: rootRegistry.toStored(p.join(tmp.path, 'g.mp4')),
          coverPath: Value(
            rootRegistry.toStored(p.join(tmp.path, 'missing.jpg')),
          ),
        ),
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      expect(await svc.videoCoverPath('video/gone'), isNull);
      expect(await svc.videoCoverPath('video/unknown'), isNull);
    });
  });

  group('bookCoverPath', () {
    test('按 bookKey 直查；title 兜底；未知 → null', () async {
      final Directory extract = Directory(p.join(tmp.path, 'book'))
        ..createSync(recursive: true);
      File(p.join(extract.path, 'cover.jpg')).writeAsBytesSync(<int>[2]);
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'book-key-1',
          title: 'Book Title',
          epubPath: p.join(extract.path, 'original.epub'),
          extractDir: rootRegistry.toStored(extract.path),
          chapterCount: 1,
          chaptersJson: '["ch1"]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final String expected = p.join(extract.path, 'cover.jpg');
      expect(await svc.bookCoverPath('book-key-1'), expected);
      expect(
        await svc.bookCoverPath('Book Title'),
        expected,
        reason: '旧 client 用 title 当 downloadId 的兼容路径',
      );
      expect(await svc.bookCoverPath('nope'), isNull);
    });
  });
}
