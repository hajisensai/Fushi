// 书的读完集只由数据库驱动（PR #4684 集成修正）：`completedEpubBookKeysProvider`
// 是 `epub_books.completed_at` 的 drift watch 流。此前它是一次性 FutureProvider，
// 书架菜单 / 批量 / 关书各自手动失效，ctl / AI ops 走 `setBooksFinished` 的调用方
// 根本不失效——合集详情页与首页「继续」停在旧值。书架页 build 里的 listen 订着这条
// 流同步读完集并通知合集详情页重算，所以「流在任何写口写库后都推新值」就是合集页
// 刷新的契约。这里走真实 ctl 路径（`LibraryCtlShelf.setCompleted`）写库，不做任何
// invalidate，断言 provider 收到新值。
import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_shelf.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/test_platform_services.dart';

Future<void> _insertBook(FushiDatabase db, String key) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: key,
      title: key,
      epubPath: '/tmp/$key.epub',
      extractDir: rootRegistry.toStored('/tmp/$key'),
      chapterCount: 1,
      chaptersJson: '[]',
      importedAt: 1,
    ),
  );
}

/// 等 provider 推出满足 [test] 的值；超时说明写库后流没有推新值。
Future<Set<String>> _nextMatching(
  ProviderContainer container,
  bool Function(Set<String> keys) test,
) {
  final Completer<Set<String>> done = Completer<Set<String>>();
  final ProviderSubscription<AsyncValue<Set<String>>> sub = container
      .listen<AsyncValue<Set<String>>>(completedEpubBookKeysProvider, (
        _,
        AsyncValue<Set<String>> next,
      ) {
        final Set<String>? keys = next.valueOrNull;
        if (keys != null && test(keys) && !done.isCompleted) {
          done.complete(keys);
        }
      }, fireImmediately: true);
  return done.future
      .timeout(const Duration(seconds: 5))
      .whenComplete(sub.close);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late ProviderContainer container;
  late LibraryCtlShelf shelf;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final AppModel app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db);
    container = ProviderContainer(
      overrides: [appProvider.overrideWith((Ref ref) => app)],
    );
    shelf = LibraryCtlShelf(
      db: db,
      galgameRepo: GalgameRepository(db),
      finishTracking: LibraryFinishTracking.none,
    );
    await _insertBook(db, 'A');
    await _insertBook(db, 'B');
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('ctl 标记 / 取消读完后读完集 provider 自动推新值（不靠 invalidate）', () async {
    expect(
      await _nextMatching(container, (Set<String> k) => k.isEmpty),
      isEmpty,
    );

    await shelf.setCompleted(
      const LibraryCtlKey(LibraryCtlStore.book, 'A'),
      completed: true,
    );
    expect(
      await _nextMatching(container, (Set<String> k) => k.contains('A')),
      <String>{'A'},
    );

    await shelf.setCompleted(
      const LibraryCtlKey(LibraryCtlStore.book, 'A'),
      completed: false,
    );
    expect(
      await _nextMatching(container, (Set<String> k) => k.isEmpty),
      isEmpty,
    );
  });

  test('直接走 setBooksFinished（书架批量 / 伴屏 / AI ops 的共同写口）同样推新值', () async {
    await _nextMatching(container, (Set<String> k) => k.isEmpty);
    await setBooksFinished(
      db: db,
      tracking: LibraryFinishTracking.none,
      bookKeys: const <String>['A', 'B'],
      finished: true,
    );
    expect(
      await _nextMatching(container, (Set<String> k) => k.length == 2),
      <String>{'A', 'B'},
    );
  });
}
