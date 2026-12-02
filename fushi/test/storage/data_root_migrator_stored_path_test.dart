import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import '../helpers/app_prefs_host_context.dart';

/// 数据根迁移 / 换下载根 / 散书合并的库内改写（第 3 批 D2）：库里存逻辑路径，改写在库内形态上
/// 做、不经根注册表——调用时登记的还是旧根，按本机路径绕一圈会把受管根值改坏（受管根值退化
/// 成 `fushi-ext:`，新根嵌在旧根里时重启后双重前缀）。
void main() {
  const String home = '/home/u/Documents';

  group('DocumentsPathRebaser.rebaseStored', () {
    final DocumentsPathRebaser shared = DocumentsPathRebaser(
      oldRoot: home,
      newRoot: '$home/Fushi/data',
      scopeTopLevelNames: AppPaths.fushiOwnedDocumentsEntries,
      storedRoot: StorageRootId.documents,
    );

    test('documents 根下搬走的值原样（随根表解析），不搬的值落原处的外部路径', () {
      final StoredPath owned = StoredPath.inRoot(
        StorageRootId.documents,
        'video_covers/v1.jpg',
      );
      expect(shared.rebaseStored(owned), owned);
      expect(
        shared.rebaseStored(
          StoredPath.inRoot(StorageRootId.documents, 'Movies/x.mkv'),
        ),
        StoredPath.external(p.joinAll(<String>[home, 'Movies', 'x.mkv'])),
      );
      // 根本身：只有整树搬移才随根走。
      expect(
        shared.rebaseStored(StoredPath.inRoot(StorageRootId.documents, '')),
        StoredPath.external(home),
      );
    });

    test('旧根作用域里的外部路径收编进新根（随根解析）；作用域外、别的根、来源、URI 原样；幂等', () {
      final StoredPath inScope = StoredPath.external(
        '$home/video_covers/old.jpg',
      );
      final StoredPath once = shared.rebaseStored(inScope);
      expect(
        once,
        StoredPath.inRoot(StorageRootId.documents, 'video_covers/old.jpg'),
      );
      expect(shared.rebaseStored(once), once);
      for (final StoredPath untouched in <StoredPath>[
        StoredPath.external('$home/thesis.docx'),
        StoredPath.external('/mnt/ext/a.mkv'),
        StoredPath.inRoot(StorageRootId.support, 'custom_fonts/a.ttf'),
        StoredPath.inSource(3, 'Anime/x.mkv'),
        StoredPath.uri('https://example.com/a.jpg'),
      ]) {
        expect(shared.rebaseStored(untouched), untouched);
      }
    });

    test('整树搬移：documents 根下的值全部原样', () {
      const DocumentsPathRebaser whole = DocumentsPathRebaser(
        oldRoot: '/old/docs',
        newRoot: '/new/docs',
        scopeTopLevelNames: null,
        storedRoot: StorageRootId.documents,
      );
      final StoredPath any = StoredPath.inRoot(
        StorageRootId.documents,
        'anything/deep/x',
      );
      expect(whole.rebaseStored(any), any);
      expect(
        whole.rebaseStored(StoredPath.inRoot(StorageRootId.documents, '')),
        StoredPath.inRoot(StorageRootId.documents, ''),
      );
    });

    test('散书合并：落选根下合并的值只把根改成 documents，没合并的留在落选根', () {
      const DocumentsPathRebaser merge = DocumentsPathRebaser(
        oldRoot: '/storage/emulated/0/Fushi',
        newRoot: '/storage/emulated/0/Android/data/app/files',
        scopeTopLevelNames: <String>{'fushi_books'},
        storedRoot: StorageRootId.androidAltDocuments,
        newStoredRoot: StorageRootId.documents,
      );
      expect(
        merge.rebaseStored(
          StoredPath.inRoot(StorageRootId.androidAltDocuments, 'fushi_books/a'),
        ),
        StoredPath.inRoot(StorageRootId.documents, 'fushi_books/a'),
      );
      final StoredPath stays = StoredPath.inRoot(
        StorageRootId.androidAltDocuments,
        'other/x',
      );
      expect(merge.rebaseStored(stays), stays);
    });
  });

  group('数据根迁移改写全库（登记的是旧根）', () {
    late Directory tmp;
    late String oldDocs;
    late String support;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fushi_dr_stored_');
      oldDocs = p.join(tmp.path, 'old', 'docs');
      support = p.join(tmp.path, 'support');
      Directory(support).createSync(recursive: true);
      rootRegistry.reset();
      rootRegistry.registerRoots(
        StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: oldDocs,
          StorageRootId.support: support,
        }),
      );
    });

    tearDown(() {
      rootRegistry.reset();
      rootRegistry.registerRoots(StorageRootTable.none);
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Future<void> seed() async {
      final FushiDatabase db = FushiDatabase.forTestingDirectory(
        support,
        hostContext: appPrefsTestHostContext(),
      );
      try {
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/V1',
            title: 'V1',
            videoPath: rootRegistry.toStored(
              p.join(oldDocs, 'Movies', 'x.mkv'),
            ),
            coverPath: Value<StoredPath?>(
              rootRegistry.toStored(p.join(oldDocs, 'video_covers', 'v1.jpg')),
            ),
          ),
        );
        await db.setPref(
          'local_audio_db_path',
          p.join(support, 'local_audio', 'a.db'),
        );
      } finally {
        await db.close();
      }
    }

    Future<_Raw> raw() async {
      final FushiDatabase db = FushiDatabase.forTestingDirectory(
        support,
        hostContext: appPrefsTestHostContext(),
      );
      try {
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

    for (final bool nested in <bool>[false, true]) {
      test(
        nested ? '新根嵌在旧根里：受管根值逐字节不变，重启后按新根解析' : '新根与旧根并列：受管根值逐字节不变，重启后按新根解析',
        () async {
          await seed();
          final _Raw before = await raw();
          expect(before.cover, 'fushi-root://documents/video_covers/v1.jpg');
          expect(before.video, 'fushi-root://documents/Movies/x.mkv');
          expect(
            before.pref,
            contains('fushi-root://support/local_audio/a.db'),
          );

          final String newDocs = nested
              ? p.join(oldDocs, 'Fushi', 'data')
              : p.join(tmp.path, 'new', 'docs');
          await const DataRootMigrator().rebaseDatabasePathsForTesting(
            dbDirectory: support,
            oldDocumentsRoot: oldDocs,
            newDocumentsRoot: newDocs,
            newSupportRoot: support,
            documentsScopeEntries: AppPaths.fushiOwnedDocumentsEntries,
          );
          final _Raw after = await raw();
          expect(after.cover, before.cover);
          expect(after.pref, before.pref);
          // 共享 Documents 里不属于 Fushi 的文件不搬：落原处的外部路径。
          expect(
            after.video,
            'fushi-ext:${p.join(oldDocs, 'Movies', 'x.mkv')}',
          );

          // 重启：宿主按新根登记。
          rootRegistry.registerRoots(
            StorageRootTable(<StorageRootId, String>{
              StorageRootId.documents: newDocs,
              StorageRootId.support: support,
            }),
          );
          expect(
            rootRegistry.resolve(StoredPath.parse(after.cover)),
            p.join(newDocs, 'video_covers', 'v1.jpg'),
          );
          expect(
            rootRegistry.resolve(StoredPath.parse(after.video)),
            p.join(oldDocs, 'Movies', 'x.mkv'),
          );

          // 同一改写再跑一次是空操作。
          await const DataRootMigrator().rebaseDatabasePathsForTesting(
            dbDirectory: support,
            oldDocumentsRoot: oldDocs,
            newDocumentsRoot: newDocs,
            newSupportRoot: support,
            documentsScopeEntries: AppPaths.fushiOwnedDocumentsEntries,
          );
          final _Raw again = await raw();
          expect(again.cover, after.cover);
          expect(again.video, after.video);
          expect(again.pref, after.pref);
        },
      );
    }
  });
}

typedef _Raw = ({String video, String cover, String? pref});
