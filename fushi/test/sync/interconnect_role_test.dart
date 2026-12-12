// 拍板台 review-interconnect-role-single-source（选 B：主机与 client 可并存）：互联角色只有一个
// 派生判据，设置页（偏好缓存）与同步层（库）读到的是同一个答案。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/sync/interconnect_role.dart';
import 'package:fushi/src/sync/sync_module_gate.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/sync_backend_type.dart';

final Map<String, SettingApplicability> _roleApplicabilities =
    <String, SettingApplicability>{
      'client': kInterconnectClientApplicability,
      'remoteDebug': kInterconnectRemoteDebugApplicability,
      'cloudAutoSync': kCloudAutoSyncApplicability,
      'manualSync': kManualSyncApplicability,
    };

void main() {
  group('InterconnectRoles.derive', () {
    test('host and client are independent; the master switch gates both', () {
      for (final bool on in <bool>[false, true]) {
        for (final bool server in <bool>[false, true]) {
          for (final bool paired in <bool>[false, true]) {
            final InterconnectRoles roles = InterconnectRoles.derive(
              interconnectEnabled: on,
              serverEnabled: server,
              hasPairedHost: paired,
            );
            final String why = 'on=$on server=$server paired=$paired';
            expect(roles.hosting, on && server, reason: why);
            expect(roles.client, on && paired, reason: why);
            expect(roles.any, on && (server || paired), reason: why);
          }
        }
      }
    });
  });

  group('SyncRoleFacts', () {
    InterconnectRoles roles({bool hosting = false, bool client = false}) =>
        InterconnectRoles.derive(
          interconnectEnabled: hosting || client,
          serverEnabled: hosting,
          hasPairedHost: client,
        );

    test('a cloud backend keeps its slot regardless of the interconnect role '
        '(BUG-1088)', () {
      for (final bool hosting in <bool>[false, true]) {
        final SyncRoleFacts facts = SyncRoleFacts(
          roles: roles(hosting: hosting),
          cloudSyncEnabled: true,
          backendType: SyncBackendType.webDav,
        );
        expect(facts.cloudChannelRuns, isTrue);
        expect(facts.hostServesOnly, isFalse);
      }
    });

    test('backend = interconnect: the slot is a client round', () {
      final SyncRoleFacts hostOnly = SyncRoleFacts(
        roles: roles(hosting: true),
        cloudSyncEnabled: true,
        backendType: SyncBackendType.fushiServer,
      );
      expect(hostOnly.cloudChannelRuns, isFalse);
      expect(hostOnly.hostServesOnly, isTrue, reason: 'BUG-084：只当主机没有出站');

      final SyncRoleFacts both = SyncRoleFacts(
        roles: roles(hosting: true, client: true),
        cloudSyncEnabled: true,
        backendType: SyncBackendType.fushiServer,
      );
      expect(both.cloudChannelRuns, isTrue, reason: '同时连着别的 host：照样同步');
      expect(both.hostServesOnly, isFalse);

      final SyncRoleFacts off = SyncRoleFacts(
        roles: roles(),
        cloudSyncEnabled: true,
        backendType: SyncBackendType.fushiServer,
      );
      expect(off.cloudChannelRuns, isFalse, reason: '互联关着一条互联链路都不跑');
      expect(off.hostServesOnly, isFalse);
    });

    test('the cloud master switch turns the slot off', () {
      final SyncRoleFacts facts = SyncRoleFacts(
        roles: roles(client: true),
        cloudSyncEnabled: false,
        backendType: SyncBackendType.googleDrive,
      );
      expect(facts.cloudChannelRuns, isFalse);
      expect(facts.interconnectChannelRuns, isTrue);
    });
  });

  group('settings page (preference cache) and sync layer (database) agree', () {
    late FushiDatabase db;
    late PreferencesRepository prefs;
    late SyncRepository sync;

    setUp(() async {
      resetSyncModuleGateForTest();
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      sync = SyncRepository(db);
    });

    tearDown(() async {
      prefs.dispose();
      await db.close();
    });

    test(
      'every role combination: same roles, same applicability answers',
      () async {
        final SettingApplicabilityInputs pageInputs =
            SettingApplicabilityInputs(
              modules: ModuleVisibility(ModuleId.values.toSet()),
              prefs: prefs,
            );
        for (final bool on in <bool>[false, true]) {
          for (final bool server in <bool>[false, true]) {
            for (final bool paired in <bool>[false, true]) {
              for (final bool cloud in <bool>[false, true]) {
                for (final SyncBackendType backend in <SyncBackendType>[
                  SyncBackendType.webDav,
                  SyncBackendType.fushiServer,
                ]) {
                  await sync.setInterconnectEnabled(on);
                  await sync.setServerEnabled(server);
                  await sync.setFushiClientUrls(<FushiClientUrl>[
                    if (paired) FushiClientUrl(url: 'https://192.168.1.7:8443'),
                  ]);
                  await sync.setCloudSyncEnabled(cloud);
                  await sync.setBackendType(backend);
                  final String why =
                      'on=$on server=$server paired=$paired cloud=$cloud '
                      'backend=${backend.name}';

                  final InterconnectRoles fromCache = interconnectRolesOf(
                    prefs,
                  );
                  expect(
                    fromCache,
                    InterconnectRoles.derive(
                      interconnectEnabled: on,
                      serverEnabled: server,
                      hasPairedHost: paired,
                    ),
                    reason: why,
                  );
                  expect(
                    await loadInterconnectRoles(sync),
                    fromCache,
                    reason: why,
                  );

                  final SettingApplicabilityInputs syncInputs =
                      await loadSyncApplicabilityInputs(sync);
                  _roleApplicabilities.forEach((
                    String name,
                    SettingApplicability a,
                  ) {
                    expect(
                      a.applies(syncInputs),
                      a.applies(pageInputs),
                      reason: '$name $why',
                    );
                  });
                }
              }
            }
          }
        }
      },
    );

    test('the role applicabilities only read the sync module '
        '(so the sync layer module view is exact for them)', () async {
      await sync.setInterconnectEnabled(true);
      await sync.setServerEnabled(true);
      await sync.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: 'https://192.168.1.7:8443'),
      ]);
      SettingApplicabilityInputs withModules(Set<ModuleId> modules) =>
          SettingApplicabilityInputs(
            modules: ModuleVisibility(modules),
            prefs: prefs,
          );
      _roleApplicabilities.forEach((String name, SettingApplicability a) {
        expect(
          a.applies(withModules(<ModuleId>{ModuleId.sync})),
          a.applies(withModules(ModuleId.values.toSet())),
          reason: '$name must not depend on modules other than sync',
        );
        expect(
          a.applies(withModules(<ModuleId>{})),
          isFalse,
          reason: '$name: sync module hidden → never applies',
        );
      });
    });

    test('the sync layer view follows the sync module gate', () async {
      await sync.setInterconnectEnabled(true);
      await sync.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: 'https://192.168.1.7:8443'),
      ]);
      expect(
        kInterconnectClientApplicability.applies(
          await loadSyncApplicabilityInputs(sync),
        ),
        isTrue,
      );
      syncModuleGate.setOpen(false);
      addTearDown(resetSyncModuleGateForTest);
      expect(
        kInterconnectClientApplicability.applies(
          await loadSyncApplicabilityInputs(sync),
        ),
        isFalse,
      );
    });

    test(
      'interconnectRolePrefRows covers exactly interconnectRolePrefKeys',
      () async {
        await sync.setInterconnectEnabled(true);
        await sync.setServerEnabled(true);
        await sync.setFushiClientUrls(<FushiClientUrl>[
          FushiClientUrl(url: 'https://192.168.1.7:8443'),
        ]);
        await sync.setCloudSyncEnabled(false);
        await sync.setBackendType(SyncBackendType.fushiServer);
        expect(
          (await sync.interconnectRolePrefRows()).keys.toSet(),
          SyncRepository.interconnectRolePrefKeys.toSet(),
        );
      },
    );
  });
}
