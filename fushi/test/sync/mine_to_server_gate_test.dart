// #4911：设置同步把手机上开着的「制卡到已配对设备」带到当互联主机的电脑上，电脑的卡全往外
// 转、报「连不上互联服务端」，开关却因为本机是主机而藏着、关不掉。
//
// 两层根因各钉一处：
// 1. 开关是设备角色，登记成设备本地（不同步、不随 Profile、备份导入不覆盖）；
// 2. 开关显隐与制卡是否真的转发读同一个判据（[mineToServerApplies]），看不见的开关不起作用。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/sync/mine_to_server_gate.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  group('mineToServerAppliesFor', () {
    test(
      'only a visible, enabled, non-hosting interconnect client applies',
      () {
        for (final bool visible in <bool>[false, true]) {
          for (final bool enabled in <bool>[false, true]) {
            for (final bool server in <bool>[false, true]) {
              final bool expected = visible && enabled && !server;
              expect(
                mineToServerAppliesFor(
                  interconnectModuleVisible: visible,
                  interconnectEnabled: enabled,
                  serverEnabled: server,
                ),
                expected,
                reason: 'visible=$visible enabled=$enabled server=$server',
              );
            }
          }
        }
      },
    );

    test('a stale host flag with interconnect off does not count as hosting, '
        'but interconnect off still does not apply', () {
      expect(
        mineToServerAppliesFor(
          interconnectModuleVisible: true,
          interconnectEnabled: false,
          serverEnabled: true,
        ),
        isFalse,
      );
    });
  });

  group('mineToServerForwards on a real preference cache', () {
    late FushiDatabase db;
    late PreferencesRepository prefs;
    late SyncRepository sync;
    const ModuleVisibility withSync = ModuleVisibility(<ModuleId>{
      ModuleId.sync,
    });
    const ModuleVisibility withoutSync = ModuleVisibility(<ModuleId>{});

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      sync = SyncRepository(db);
      // 现场：同步带来的 true 已经落在这台设备上。
      await prefs.setMineToServer(true);
    });

    tearDown(() => db.close());

    test('#4911: the interconnect host ignores a stale switch', () async {
      await sync.setInterconnectEnabled(true);
      await sync.setServerEnabled(true);
      expect(prefs.mineToServerSwitch, isTrue);
      expect(mineToServerApplies(withSync, prefs), isFalse);
      expect(mineToServerForwards(withSync, prefs), isFalse);
    });

    test('a paired client with the switch on forwards', () async {
      await sync.setInterconnectEnabled(true);
      expect(mineToServerForwards(withSync, prefs), isTrue);
    });

    test('interconnect off or the sync module hidden: no forwarding', () async {
      expect(mineToServerForwards(withSync, prefs), isFalse);
      await sync.setInterconnectEnabled(true);
      expect(mineToServerForwards(withoutSync, prefs), isFalse);
    });

    test('switch off never forwards', () async {
      await sync.setInterconnectEnabled(true);
      await prefs.setMineToServer(false);
      expect(mineToServerForwards(withSync, prefs), isFalse);
    });

    test('SyncRepository writes reach the cache and its key listeners '
        '(mineToServerForwardsProvider watches these keys)', () async {
      final List<String> changed = <String>[];
      for (final String key in <String>[
        SyncRepository.interconnectEnabledPrefKey,
        SyncRepository.serverEnabledPrefKey,
      ]) {
        prefs.core.addKeyListener(key, () => changed.add(key));
      }
      await sync.setInterconnectEnabled(true);
      expect(mineToServerForwards(withSync, prefs), isTrue);
      await sync.setServerEnabled(true);
      expect(mineToServerForwards(withSync, prefs), isFalse);
      expect(
        changed,
        containsAll(<String>[
          SyncRepository.interconnectEnabledPrefKey,
          SyncRepository.serverEnabledPrefKey,
        ]),
      );
    });
  });

  group('the switch is a device role, not a portable setting', () {
    for (final String key in <String>[
      PreferencesRepository.mineToServerKey,
      PreferencesRepository.mineToServerTargetsKey,
    ]) {
      test(key, () {
        expect(PortableSettingsPolicy.isPortable(key), isFalse);
        expect(kFushiPrefRegistry.has(key, PrefTrait.unsyncable), isTrue);
        expect(kFushiPrefRegistry.has(key, PrefTrait.deviceLocal), isTrue);
        expect(kFushiPrefRegistry.has(key, PrefTrait.outsideProfile), isTrue);
        expect(SyncRepository.deviceLocalPrefKeys.contains(key), isTrue);
      });
    }
  });
}
