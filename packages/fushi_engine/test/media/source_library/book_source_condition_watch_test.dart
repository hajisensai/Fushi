// 书架状况表的活表 [watchBookSourceConditions]：连续入库时按变更增量重探、合并触发；
// 任何会改变结论的写入之后都能刷新；取消订阅后不留动静。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/book_source_condition.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/poll_until.dart';

void main() {
  late FushiDatabase db;
  late Directory temp;
  late List<String> probes;
  late List<Map<String, BookSourceCondition>> emitted;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    temp = Directory.systemTemp.createTempSync('fushi_conditions_');
    probes = <String>[];
    emitted = <Map<String, BookSourceCondition>>[];
  });
  tearDown(() async {
    await db.close();
    temp.deleteSync(recursive: true);
  });

  Future<void> until(bool Function() condition) =>
      pollUntil(condition, reason: '状况表刷新到位');

  void writeContent(String key) =>
      File(p.join(temp.path, key, 'META-INF', 'container.xml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('<container/>');

  Future<void> addBook(String key, {bool content = true}) async {
    if (content) writeContent(key);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: '$key.epub',
        extractDir: rootRegistry.toStored(p.join(temp.path, key)),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1000,
      ),
    );
  }

  StreamSubscription<Map<String, BookSourceCondition>> watch({
    Duration interval = const Duration(milliseconds: 40),
    Duration quietGap = const Duration(minutes: 1),
  }) => watchBookSourceConditions(
    db,
    interval: interval,
    quietGap: quietGap,
    onProbe: probes.add,
  ).listen(emitted.add);

  test('连续入库 N 本：探盘次数随新书数线性，不是「新书 × 书库」', () async {
    const int existing = 30;
    const int added = 40;
    for (int i = 0; i < existing; i++) {
      await addBook('old$i');
    }
    final StreamSubscription<Object?> sub = watch();
    addTearDown(sub.cancel);
    await until(() => emitted.isNotEmpty);
    expect(probes, hasLength(existing), reason: '订阅时全量探一遍');
    // 这一串写入的第一次照旧全量重探。
    await addBook('first');
    await until(() => probes.contains('first'));
    probes.clear();

    for (int i = 0; i < added; i++) {
      await addBook('new$i');
    }
    await until(() => probes.contains('new${added - 1}'));
    expect(probes.toSet(), hasLength(probes.length), reason: '每本只探一次');
    expect(probes, hasLength(added), reason: '已在库的书一本都不重探');
    expect(emitted, hasLength(1), reason: '结论没变不重发');
  });

  test('连续写入合并触发：最后一次写入也反映得到', () async {
    await addBook('a');
    final StreamSubscription<Object?> sub = watch();
    addTearDown(sub.cancel);
    await until(() => emitted.isNotEmpty);
    for (int i = 0; i < 20; i++) {
      await addBook('b$i');
    }
    await addBook('lost', content: false);
    await until(() => emitted.last.containsKey('lost'));
    expect(
      emitted.last['lost']!.unavailable,
      BookUnavailableReason.needsReimport,
    );
  });

  test('同键恢复正文：书行事实一字不变也会撤掉「不可用」', () async {
    await addBook('lost', content: false);
    final StreamSubscription<Object?> sub = watch();
    addTearDown(sub.cancel);
    await until(() => emitted.isNotEmpty);
    expect(emitted.single, contains('lost'));
    await addBook('other');
    await addBook('other2');
    writeContent('lost');
    await (db.update(db.epubBooks)..where((t) => t.bookKey.equals('lost')))
        .write(const EpubBooksCompanion(chapterCount: Value<int>(1)));
    await until(() => emitted.last.isEmpty);
  });

  test('成员行标「原件已变更」会刷新；删书后不留旧结论', () async {
    await addBook('a');
    final int source = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 's',
        mediaKind: 'book',
        rootPath: temp.path,
        createdAt: 1,
      ),
    );
    await (db.update(
      db.epubBooks,
    )).write(EpubBooksCompanion(sourceId: Value<int?>(source)));
    final String uid = (await db.resolveEpubBookUid('a'))!;
    final StreamSubscription<Object?> sub = watch();
    addTearDown(sub.cancel);
    await until(() => emitted.isNotEmpty);
    expect(emitted.single, isEmpty);

    await db
        .into(db.sourceEntries)
        .insert(
          SourceEntriesCompanion.insert(
            sourceId: source,
            relPath: 'a.epub',
            mediaType: 'book',
            entryRole: SourceEntryRole.primary.dbValue,
            mediaUid: Value<String?>(uid),
            state: Value<String>(SourceEntryState.changed.dbValue),
          ),
        );
    await until(() => emitted.last.containsKey('a'));
    expect(emitted.last['a']!.changedSourceId, source);

    await db.deleteEpubBook('a');
    await until(() => emitted.last.isEmpty);
  });

  test('静默之后的第一次写入全量重探：盘上被外部动过的书认得出来', () async {
    await addBook('a');
    await addBook('b');
    final StreamSubscription<Object?> sub = watch(quietGap: Duration.zero);
    addTearDown(sub.cancel);
    await until(() => emitted.isNotEmpty);
    Directory(p.join(temp.path, 'a')).deleteSync(recursive: true);
    await addBook('c');
    await until(() => emitted.last.containsKey('a'));
  });

  test('重算做到一半时取消订阅：停在当前这本，不再探下一本', () async {
    for (final String key in <String>['a', 'b', 'c']) {
      await addBook(key);
    }
    late final StreamSubscription<Object?> sub;
    final Completer<void> cancelled = Completer<void>();
    // 探到第一本的那一刻取消：重算此时必然在途，不靠时间撞。
    sub = watchBookSourceConditions(
      db,
      onProbe: (String key) {
        probes.add(key);
        if (!cancelled.isCompleted) cancelled.complete(sub.cancel());
      },
    ).listen(emitted.add);
    await cancelled.future;
    expect(probes, hasLength(1));
    // 不取消的话，剩下两本在这段时间里早就探完了。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(probes, hasLength(1));
    expect(emitted, isEmpty);
  });

  test('取消订阅：待触发的补算一并取消，之后的写入不再探盘', () async {
    await addBook('a');
    final StreamSubscription<Object?> sub = watch(
      interval: const Duration(milliseconds: 80),
    );
    await until(() => emitted.isNotEmpty);
    await addBook('b');
    await until(() => probes.contains('b'));
    await addBook('c');
    await sub.cancel();
    probes.clear();
    await addBook('d');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(probes, isEmpty);
  });
}
