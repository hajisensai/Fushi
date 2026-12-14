import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

// BUG-4991：「旧版残留」清理在互联 host 运行时被拒——存储页按钮禁用之外，控制通道 `rm`
// 走的 deleteStorageEntry 也是同一道闸（所有者的 deleteBlock，执行端再判一次）。

StorageEntryUsage _legacy({
  required bool Function() hostRunning,
  required List<String> pruned,
}) => StorageEntryUsage(
  id: InterconnectSyncDataOwner.kLegacyEntryId,
  label: 'legacy',
  bytes: 4096,
  paths: const <String>['/data/sync-data'],
  owner: InterconnectSyncDataOwner(
    prune: (String dir) async {
      pruned.add(dir);
      return const <String>['Book A'];
    },
    hostRunning: ObservedCondition(
      isActive: hostRunning,
      changes: ChangeNotifier(),
    ),
  ),
  deletability: StorageEntryDeletability.confirm,
  itemCount: 1,
);

void main() {
  test('host 运行中：不调清理原语，回报原因', () async {
    final List<String> pruned = <String>[];
    final StorageEntryDeleteOutcome out = await deleteStorageEntry(
      _legacy(hostRunning: () => true, pruned: pruned),
    );
    expect(pruned, isEmpty);
    expect(out.changed, isFalse);
    expect(out.failure, t.storage_entry_interconnect_legacy_host_running);
  });

  test('host 停着：照常清理', () async {
    final List<String> pruned = <String>[];
    final StorageEntryDeleteOutcome out = await deleteStorageEntry(
      _legacy(hostRunning: () => false, pruned: pruned),
    );
    expect(pruned, <String>['/data/sync-data']);
    expect(out.changed, isTrue);
    expect(out.failure, isNull);
  });
}
