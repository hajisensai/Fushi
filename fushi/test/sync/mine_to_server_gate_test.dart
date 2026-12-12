// #4911：设置同步把手机上开着的「制卡到已配对设备」带到当互联主机的电脑上，电脑的卡全往外
// 转、报「连不上互联服务端」，开关却因为本机是主机而藏着、关不掉。
//
// 两层根因各钉一处：
// 1. 开关是设备角色，登记成设备本地（不同步、不随 Profile、备份导入不覆盖）；
// 2. 开关显隐与制卡是否真的转发读同一个判据（[mineToServerApplies]），看不见的开关不起作用。
//    判据就是互联 client 角色（interconnect_role.dart；主机与 client 可并存，拍板台
//    review-interconnect-role-single-source 选 B）：一台只当主机、没配过别的 host 的电脑不转发。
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

    Future<void> pairHost() => sync.setFushiClientUrls(<FushiClientUrl>[
      FushiClientUrl(url: 'https://192.168.1.7:8443'),
    ]);

    test(
      '#4911: a host with no paired host of its own ignores a stale switch',
      () async {
        await sync.setInterconnectEnabled(true);
        await sync.setServerEnabled(true);
        expect(prefs.mineToServerSwitch, isTrue);
        expect(mineToServerApplies(withSync, prefs), isFalse);
        expect(mineToServerForwards(withSync, prefs), isFalse);
      },
    );

    test('a paired client with the switch on forwards', () async {
      await sync.setInterconnectEnabled(true);
      await pairHost();
      expect(mineToServerForwards(withSync, prefs), isTrue);
    });

    test(
      'a host that is also paired to another host forwards (roles coexist)',
      () async {
        await sync.setInterconnectEnabled(true);
        await sync.setServerEnabled(true);
        await pairHost();
        expect(mineToServerForwards(withSync, prefs), isTrue);
      },
    );

    test('interconnect on but no paired host: nowhere to forward', () async {
      await sync.setInterconnectEnabled(true);
      expect(mineToServerApplies(withSync, prefs), isFalse);
    });

    test('interconnect off or the sync module hidden: no forwarding', () async {
      await pairHost();
      expect(mineToServerForwards(withSync, prefs), isFalse);
      await sync.setInterconnectEnabled(true);
      expect(mineToServerForwards(withoutSync, prefs), isFalse);
    });

    test('switch off never forwards', () async {
      await sync.setInterconnectEnabled(true);
      await pairHost();
      await prefs.setMineToServer(false);
      expect(mineToServerForwards(withSync, prefs), isFalse);
    });

    test('SyncRepository writes reach the cache and its key listeners '
        '(mineToServerForwardsProvider watches these keys)', () async {
      final List<String> changed = <String>[];
      for (final String key in <String>[
        SyncRepository.interconnectEnabledPrefKey,
        SyncRepository.fushiClientUrlsPrefKey,
      ]) {
        prefs.core.addKeyListener(key, () => changed.add(key));
      }
      await sync.setInterconnectEnabled(true);
      expect(mineToServerForwards(withSync, prefs), isFalse);
      await pairHost();
      expect(mineToServerForwards(withSync, prefs), isTrue);
      await sync.setInterconnectEnabled(false);
      expect(mineToServerForwards(withSync, prefs), isFalse);
      expect(
        changed,
        containsAll(<String>[
          SyncRepository.interconnectEnabledPrefKey,
          SyncRepository.fushiClientUrlsPrefKey,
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
