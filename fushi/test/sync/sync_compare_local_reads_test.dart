import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_compare_dialog.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_core/fushi_core.dart';

/// 对比弹窗的本机侧（进度 / 有声书断点 / 位置基线）整批读：书再多查询数也不变，
/// 每本书拿到的仍是自己那一份。
final class _Selects extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    count++;
    return super.runSelect(executor, statement, args);
  }
}

/// 空的文件箱：只看本机读取。
class _EmptyBackend implements SyncBackend {
  @override
  Future<String> findOrCreateRootFolder() async => 'root';
  @override
  String? get cachedRootFolderId => null;
  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) {}
  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async =>
      const <SyncFileRef>[];
  @override
  void cacheBookFolderIds(List<SyncFileRef> folders) {}
  @override
  Map<String, String> get cachedFolderIds => const <String, String>{};
  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('对比清单的查询数与书数无关', () async {
    Future<({int selects, List<SyncCompareEntry> entries})> load(int n) async {
      final _Selects selects = _Selects();
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory().interceptWith(selects),
      );
      addTearDown(db.close);
      for (int i = 0; i < n; i++) {
        await db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: 'k$i',
            title: 'Book $i',
            epubPath: '/tmp/$i.epub',
            extractDir: rootRegistry.toStored('/tmp/$i'),
            chapterCount: 1,
            chaptersJson: '[{"href":"a","characters":100}]',
            importedAt: 1,
            uid: Value<String>('uid-$i'),
          ),
        );
        await db.putBookPosition(
          BookPosition(
            bookUid: 'uid-$i',
            sectionIndex: 0,
            normCharOffset: 0,
            charOffset: 0,
            updatedAt: 1000 + i,
          ),
        );
        await AudiobookStateStore(db).recordLocalPosition('k$i', 5000 + i);
      }
      selects.count = 0;
      final List<SyncCompareEntry> entries = await fetchCompareDataForTest(
        db,
        _EmptyBackend(),
      );
      return (selects: selects.count, entries: entries);
    }

    final ({List<SyncCompareEntry> entries, int selects}) small = await load(2);
    final ({List<SyncCompareEntry> entries, int selects}) large = await load(
      40,
    );
    expect(large.selects, small.selects);
    expect(large.entries, hasLength(40));
    for (final SyncCompareEntry e in large.entries) {
      final int i = int.parse(e.title.split(' ').last);
      expect(e.localUpdatedAt, 1000 + i);
      expect(e.localAudioPosMs, 5000 + i);
    }
  });
}
