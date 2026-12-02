import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import '../helpers/app_prefs_host_context.dart';

/// 数据根迁移只搬文件、库不改写（第 3 批 D2-app）：库里存逻辑路径，根换位置后按新根登记即可。
///
/// 老安装扁平布局的 documents 根是共享的用户 Documents，迁移只搬 Fushi 自有顶层项；根表给
/// documents 登记自有项作用域（`AppDatabaseHostContexts.liveRoots`），用户自己放在那里的文件
/// 写库时就存原处的外部路径——所以迁移后不需要任何一行改写，也不会有「文件留在原处、行跟着
/// 根走」的分家。
void main() {
  late Directory tmp;
  late String oldDocs;
  late String support;

  StorageRootTable sharedRoots(String documents) => StorageRootTable(
    <StorageRootId, String>{
      StorageRootId.documents: documents,
      StorageRootId.support: support,
    },
    scopes: <StorageRootId, Set<String>>{
      StorageRootId.documents: AppPaths.fushiOwnedDocumentsEntries,
    },
  );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_dr_stored_');
    oldDocs = p.join(tmp.path, 'old', 'docs');
    support = p.join(tmp.path, 'support');
    Directory(support).createSync(recursive: true);
    rootRegistry.reset();
    rootRegistry.registerRoots(sharedRoots(oldDocs));
  });

  tearDown(() {
    rootRegistry.reset();
    rootRegistry.registerRoots(StorageRootTable.none);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<({String video, String cover, String? pref})> seedAndReadRaw() async {
    final FushiDatabase db = FushiDatabase.forTestingDirectory(
      support,
      hostContext: appPrefsTestHostContext(),
    );
    try {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/V1',
          title: 'V1',
          videoPath: rootRegistry.toStored(p.join(oldDocs, 'Movies', 'x.mkv')),
          coverPath: Value<StoredPath?>(
            rootRegistry.toStored(p.join(oldDocs, 'video_covers', 'v1.jpg')),
          ),
        ),
      );
      await db.setPref(
        'local_audio_db_path',
        p.join(support, 'local_audio', 'a.db'),
      );
      final QueryRow row = await db
          .customSelect(
            'SELECT video_path, cover_path FROM video_books '
            "WHERE book_uid = 'video/V1'",
          )
          .getSingle();
      return (
        video: row.read<String>('video_path'),
        cover: row.read<String>('cover_path'),
        pref: await db.getPref('local_audio_db_path'),
      );
    } finally {
      await db.close();
    }
  }

  test('共享 Documents 里不属于 Fushi 的文件写库即外部路径；自有项随根', () async {
    final ({String video, String cover, String? pref}) raw =
        await seedAndReadRaw();
    expect(raw.cover, 'fushi-root://documents/video_covers/v1.jpg');
    expect(raw.video, 'fushi-ext:${p.join(oldDocs, 'Movies', 'x.mkv')}');
    expect(raw.pref, contains('fushi-root://support/local_audio/a.db'));
  });

  for (final bool nested in <bool>[false, true]) {
    test(
      nested ? '新根嵌在旧根里：库不改写，按新根登记后各归其位' : '新根与旧根并列：库不改写，按新根登记后各归其位',
      () async {
        final ({String video, String cover, String? pref}) raw =
            await seedAndReadRaw();
        final String newDocs = nested
            ? p.join(oldDocs, 'Fushi', 'data')
            : p.join(tmp.path, 'new', 'docs');
        // 迁移到 Fushi 专属根：不再有作用域。
        rootRegistry.registerRoots(
          StorageRootTable(<StorageRootId, String>{
            StorageRootId.documents: newDocs,
            StorageRootId.support: support,
          }),
        );
        expect(
          rootRegistry.resolve(StoredPath.parse(raw.cover)),
          p.join(newDocs, 'video_covers', 'v1.jpg'),
        );
        expect(
          rootRegistry.resolve(StoredPath.parse(raw.video)),
          p.join(oldDocs, 'Movies', 'x.mkv'),
        );
      },
    );
  }
}
