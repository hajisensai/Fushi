import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/driven_reader_page.dart';

/// 开书恢复还没落定时，别的写者（媒体服务器 / 互联）落下更远的位置：那一刻不能跳，但也不能
/// 丢——丢了的话翻一页就拿旧章的位置盖掉它，再推回服务器。
void main() {
  for (final ReaderViewMode mode in ReaderViewMode.values) {
    testWidgets('恢复期落地的位置：恢复完跟过去，之后翻页从那里接着（${mode.name}）', (
      WidgetTester tester,
    ) async {
      final DrivenReaderPage reader = await DrivenReaderPage.pump(
        tester,
        viewMode: mode,
        seed: (FushiDatabase db, PreferencesRepository _) =>
            db.upsertReaderPosition(
              const ReaderPositionsCompanion(
                bookUid: Value<String>('u'),
                sectionIndex: Value<int>(1),
                normCharOffset: Value<int>(4100),
                updatedAt: Value<int>(1000),
              ),
            ),
      );
      await tester.runAsync(
        () => ReaderProgressStore(reader.db).commit(
          const AdoptedProgressWrite(
            bookUid: 'u',
            sectionIndex: 3,
            normCharOffset: 0,
            charAnchor: ReaderCharAnchor.none,
            sourceStamp: 2000,
            guard: DecidedAgainst(1000),
          ),
        ),
      );
      await reader.settle();
      await reader.completeRestore();
      await reader.settle(rounds: 6);
      await reader.completeRestore();
      await reader.scrollTo(200);
      await reader.settle(rounds: 12);
      await reader.close();
      await tester.runAsync(ExitFlushRegistry.instance.flushAll);
      final ReaderPositionRow at = (await tester.runAsync<ReaderPositionRow?>(
        () => reader.db.getReaderPosition('u'),
      ))!;
      expect(at.sectionIndex, 3);
      expect(at.updatedAt, greaterThan(2000), reason: '前提：翻的那页落了库');
    });
  }

  testWidgets('按存档恢复的开书：先等进度同步把服务器的位置取回来再恢复', (WidgetTester tester) async {
    final List<String> asked = <String>[];
    final DrivenReaderPage reader = await DrivenReaderPage.pump(
      tester,
      seed: (FushiDatabase db, PreferencesRepository _) async {
        final ReaderProgressStore store = ReaderProgressStore(db);
        store.refreshBeforeOpening = (String uid) async {
          asked.add(uid);
          await store.commit(
            AdoptedProgressWrite(
              bookUid: uid,
              sectionIndex: 3,
              normCharOffset: 0,
              charAnchor: ReaderCharAnchor.none,
              sourceStamp: 2000,
              guard: const DecidedAgainst(0),
            ),
          );
        };
      },
    );
    await reader.completeRestore();
    await reader.scrollTo(200);
    await reader.settle(rounds: 12);
    await reader.close();
    await tester.runAsync(ExitFlushRegistry.instance.flushAll);
    final ReaderPositionRow at = (await tester.runAsync<ReaderPositionRow?>(
      () => reader.db.getReaderPosition('u'),
    ))!;
    expect(asked, <String>['u']);
    expect(at.sectionIndex, 3);
  });
}
