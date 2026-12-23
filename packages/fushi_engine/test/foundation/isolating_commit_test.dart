// 按块提交：坏的那条不拖垮整块，已提交的留着。
import 'package:drift/drift.dart' show ApplyInterceptor;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/isolating_commit.dart';
import 'package:test/test.dart';

import '../support/query_counter.dart';

void main() {
  group('commitIsolatingFailures', () {
    test('没有坏条目就一次提交；坏的对半拆出来，结果保持原序', () async {
      final List<List<int>> commits = <List<int>>[];
      Future<List<String>> run(Set<int> bad) {
        commits.clear();
        return commitIsolatingFailures<int, String>(
          <int>[for (int i = 0; i < 8; i++) i],
          commit: (List<int> part) async {
            commits.add(part);
            if (part.any(bad.contains)) throw StateError('bad');
            return <String>[for (final int i in part) 'ok$i'];
          },
          onFailed: (int item, Object error, StackTrace _) => 'failed$item',
        );
      }

      await run(const <int>{});
      expect(commits, hasLength(1));
      expect(await run(<int>{5}), <String>[
        for (int i = 0; i < 8; i++) i == 5 ? 'failed5' : 'ok$i',
      ]);
      expect(commits, hasLength(7), reason: '8 → 4+4 → 2+2 → 1+1');
    });

    test('库要关了：不拆、不记成坏条目，原样抛出', () async {
      int attempts = 0;
      await expectLater(
        commitIsolatingFailures<int, int>(
          <int>[1, 2, 3],
          commit: (List<int> _) async {
            attempts++;
            throw const DatabaseWorkCancelledException('t');
          },
          onFailed: (int item, Object _, StackTrace _) => item,
        ),
        throwsA(isA<DatabaseWorkCancelledException>()),
      );
      expect(attempts, 1);
    });
  });

  test('commitInBlocks：按块提交；抛出的那个撤销，它前面的留着，后面的不跑', () async {
    final QueryCounter counter = QueryCounter();
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    addTearDown(db.close);
    Future<List<String>> commit(List<int> block) => db.transaction(() async {
      await db.createMediaCollections(<MediaCollectionDraft>[
        for (final int i in block) MediaCollectionDraft('c$i'),
      ]);
      if (block.contains(7)) throw StateError('bad');
      return <String>[for (final int i in block) 'c$i'];
    });

    await db.getAllMediaCollections();
    counter.reset();
    expect(
      await commitInBlocks(<int>[0, 1, 2, 3, 4], commit: commit, blockSize: 2),
      <String>['c0', 'c1', 'c2', 'c3', 'c4'],
    );
    expect(counter.commits, 3);
    await expectLater(
      commitInBlocks(<int>[5, 6, 7, 8], commit: commit, blockSize: 4),
      throwsStateError,
    );
    expect(
      (await db.getAllMediaCollections()).map((MediaCollectionRow c) => c.name),
      <String>['c0', 'c1', 'c2', 'c3', 'c4', 'c5', 'c6'],
    );
  });
}
