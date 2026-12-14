import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_progress_resolver.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart'
    show RegisterSyncAction;
import 'package:test/test.dart';

/// 云文件箱进度的三方判定（[decideFileBoxProgress]，寄存器内核同一份规则）。
void main() {
  group('decideFileBoxProgress', () {
    RegisterSyncAction d(int? local, int? remote, int? base) =>
        decideFileBoxProgress(local: local, remote: remote, base: base);

    test('both null -> synced', () {
      expect(d(null, null, null), RegisterSyncAction.synced);
    });
    test('only remote -> import (single side)', () {
      expect(
        fileBoxDirectionOf(d(null, 100, null)),
        SyncDirection.importFromTtu,
      );
    });
    test('only local -> export (single side)', () {
      expect(fileBoxDirectionOf(d(100, null, null)), SyncDirection.exportToTtu);
    });
    test('local 0 is a value, not absence -> export when remote is null', () {
      expect(d(0, null, null), RegisterSyncAction.pushLocal);
    });
    test('local==remote -> synced', () {
      expect(d(100, 100, 50), RegisterSyncAction.synced);
      expect(fileBoxDirectionOf(d(100, 100, 50)), SyncDirection.synced);
    });
    test('local==base, remote moved -> import (remote single-side)', () {
      expect(fileBoxDirectionOf(d(50, 100, 50)), SyncDirection.importFromTtu);
    });
    test('remote==base, local moved -> export (local single-side)', () {
      expect(fileBoxDirectionOf(d(100, 50, 50)), SyncDirection.exportToTtu);
    });
    test('both moved off base, differ -> CONFLICT', () {
      expect(d(120, 100, 50), RegisterSyncAction.conflict);
    });
    test('no base, differ -> CONFLICT (legacy bootstrap)', () {
      expect(d(120, 100, null), RegisterSyncAction.conflict);
    });
    test('no base, equal -> synced', () {
      expect(d(100, 100, null), RegisterSyncAction.synced);
    });
  });
}
