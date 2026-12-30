// `library.removed.list` / `library.removed.restore`（反馈 XuYRmdvJOi）：列出与恢复用户从库里
// 移除、文件还在来源里的条目。钉住：只列文件还在的、私密来源只计数；恢复撤掉标记；撤销放回，
// 期间已重新导入的不动；只读库拒写。
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_dismissal_ops.dart';

void main() {
  late FushiDatabase db;
  late List<FushiOp> ops;
  bool readonly = false;

  setUp(() {
    readonly = false;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    ops = buildLibraryRemovedOps(
      LibraryRemovedOpMount.app,
      database: () => db,
      writeGate: OpGates.fake(readonly: () => readonly).writes,
    );
  });
  tearDown(() => db.close());

  Future<int> source({bool private = false}) => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: 'Books',
      mediaKind: 'book',
      rootPath: private ? '/private' : '/books',
      isPrivate: Value<bool>(private),
      createdAt: 1,
    ),
  );

  Future<void> mark(int id, String rel, {String state = 'present'}) => db
      .into(db.sourceEntries)
      .insert(
        SourceEntriesCompanion.insert(
          sourceId: id,
          relPath: rel,
          entryRole: kSourceEntryDismissedRole,
          mediaType: 'book',
          mediaUid: Value<String?>('uid-$rel'),
          contentFp: const Value<String?>('fp'),
          state: Value<String>(state),
          firstMissingAt: const Value<int?>(5),
        ),
      );

  Future<Map<Object?, Object?>> call(
    OpSpec spec, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) async {
    final CtlRoute route = ops.firstWhere((FushiOp o) => o.id == spec.id).route;
    return (await route.invoke(
          CtlCall(
            method: route.method,
            path: route.pattern,
            params: const <String, String>{},
            query: route.method == 'GET'
                ? <String, String>{
                    for (final MapEntry<String, Object?> e in args.entries)
                      e.key: '${e.value}',
                  }
                : const <String, String>{},
            body: route.method == 'GET' ? const <String, Object?>{} : args,
          ),
        ))!
        as Map<Object?, Object?>;
  }

  test('列出：文件不在的不列，私密来源只计数', () async {
    final int books = await source();
    final int secret = await source(private: true);
    await mark(books, 'a.epub');
    await mark(books, 'gone.epub', state: 'missing');
    await mark(secret, 'secret.epub');
    final Map<Object?, Object?> all = await call(LibraryRemovedOps.list);
    final List<Object?> items = all['items']! as List<Object?>;
    expect(items, hasLength(1));
    expect((items.single! as Map<String, Object?>)['entries'], <String>[
      'a.epub',
    ]);
    expect((items.single! as Map<String, Object?>)['title'], 'a');
    expect(all['privateHidden'], 1);
    expect(
      call(LibraryRemovedOps.list, <String, Object?>{'source': 999}),
      throwsA(isA<CtlFailure>()),
    );
  });

  test('恢复撤掉标记；撤销放回，已重新导入的不动', () async {
    final int books = await source();
    await mark(books, 'a.epub');
    await mark(books, 'b.epub');
    final FushiOp op = ops.firstWhere(
      (FushiOp o) => o.id == LibraryRemovedOps.restore.id,
    );
    final Map<String, Object?> args = <String, Object?>{
      'source': books,
      'entries': <String>['a.epub', 'b.epub'],
    };
    final OpArgs parsed = op.parse(
      CtlCall(
        method: 'POST',
        path: op.route.pattern,
        params: const <String, String>{},
        body: args,
      ),
    );
    final Map<String, Object?> before = await op.undo!.capture!(parsed);
    final Object? result = await call(LibraryRemovedOps.restore, args);
    expect(await db.dismissedSourceEntries(books), isEmpty);
    // b 在撤销之前已经被扫描重新导入。
    await db
        .into(db.sourceEntries)
        .insert(
          SourceEntriesCompanion.insert(
            sourceId: books,
            relPath: 'b.epub',
            entryRole: 'primary',
            mediaType: 'book',
            mediaUid: const Value<String?>('new'),
          ),
        );
    final OpUndoRecord record = op.undo!.record(parsed, before, result);
    expect(
      (await op.undo!.revert(record.payload)).status,
      OpUndoStatus.partial,
    );
    expect(
      (await db.dismissedSourceEntries(
        books,
      )).map((SourceEntryRow r) => r.relPath),
      <String>['a.epub'],
    );
  });

  test('撤销 library.removed.restore：没动过放回原样，全都重新导入了就不动', () async {
    final int books = await source();
    final FushiOp op = ops.firstWhere(
      (FushiOp o) => o.id == 'library.removed.restore',
    );
    final Map<String, Object?> args = <String, Object?>{
      'source': books,
      'entries': <String>['a.epub'],
    };
    Future<Map<String, Object?>> restoreAll() async {
      final OpArgs parsed = op.parse(
        CtlCall(
          method: 'POST',
          path: op.route.pattern,
          params: const <String, String>{},
          body: args,
        ),
      );
      final Map<String, Object?> before = await op.undo!.capture!(parsed);
      final Object? result = await call(LibraryRemovedOps.restore, args);
      expect(await db.dismissedSourceEntries(books), isEmpty);
      return op.undo!.record(parsed, before, result).payload;
    }

    await mark(books, 'a.epub');
    final SourceEntryRow original = (await db.dismissedSourceEntries(
      books,
    )).single;
    expect(
      (await op.undo!.revert(await restoreAll())).status,
      OpUndoStatus.done,
    );
    expect((await db.dismissedSourceEntries(books)).single, original);

    final Map<String, Object?> payload = await restoreAll();
    await db
        .into(db.sourceEntries)
        .insert(
          SourceEntriesCompanion.insert(
            sourceId: books,
            relPath: 'a.epub',
            entryRole: 'primary',
            mediaType: 'book',
            mediaUid: const Value<String?>('new'),
          ),
        );
    expect((await op.undo!.revert(payload)).status, OpUndoStatus.superseded);
    expect(await db.dismissedSourceEntries(books), isEmpty);
  });

  test('只读库不能恢复', () async {
    final int books = await source();
    await mark(books, 'a.epub');
    readonly = true;
    await expectLater(
      call(LibraryRemovedOps.restore, <String, Object?>{
        'source': books,
        'entries': <String>['a.epub'],
      }),
      throwsA(anything),
    );
    expect(await db.dismissedSourceEntries(books), hasLength(1));
  });
}
