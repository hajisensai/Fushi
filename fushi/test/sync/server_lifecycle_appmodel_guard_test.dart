import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';

import 'sync_orchestrator_source_corpus.dart';
import 'sync_settings_schema_source_corpus.dart';
import '../support/app_host_test_assembly.dart';

FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

/// BUG-085: the Fushi LAN sync server must be owned app-wide by AppModel, not
/// by the sync-settings page widget — leaving the page must not kill the host.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FushiSyncServerController behavior', () {
    test('startIfEnabled does not bind when hosting is disabled', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      // A fresh DB has hosting disabled → the controller must short-circuit
      // BEFORE constructing the server, so the (throwing) lookup factory proves
      // it never tried to bind.
      final FushiSyncServerController controller = FushiSyncServerController(
        navigatorKey: GlobalKey<NavigatorState>(),
        database: () => db,
        syncDataDir: () => Directory.systemTemp.path,
        services: partialAppHostServices(
          remoteLookupServiceFactory: () =>
              throw StateError('must not build the server while disabled'),
        ),
      );

      addTearDown(controller.dispose);
      expect(controller.isRunning, isFalse);
      expect(controller.boundPort, isNull);

      final FushiServerStartOutcome outcome = await controller.startIfEnabled();

      expect(outcome, isA<FushiServerStarted>());
      expect(
        controller.isRunning,
        isFalse,
        reason: 'disabled hosting must never bind a socket',
      );
    });
  });

  group('hosting follows the derived interconnect role '
      '(review-interconnect-role-single-source)', () {
    test('a stale host flag under a switched-off interconnect never binds; '
        'switching interconnect on brings the host up', () async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      // 互联总开关关着，旧的主机开关还开着（现场）。
      await repo.setServerEnabled(true);
      int builds = 0;
      final FushiSyncServerController controller = FushiSyncServerController(
        navigatorKey: GlobalKey<NavigatorState>(),
        database: () => db,
        syncDataDir: () => Directory.systemTemp.path,
        services: partialAppHostServices(
          remoteLookupServiceFactory: () {
            builds++;
            // 运行期起服务失败（Exception）：控制器记日志、不崩；编程错误（Error）不该被它吞。
            throw Exception('start attempted');
          },
        ),
      );
      addTearDown(controller.dispose);

      expect(await controller.startIfEnabled(), isA<FushiServerStarted>());
      expect(builds, 0, reason: '互联关着：主机服务一步都不该起');

      // 打开互联总开关：控制器跟着角色走，去起主机服务（这里的工厂会抛，证明它试了）。
      await repo.setInterconnectEnabled(true);
      await pumpEventQueue(times: 200);
      expect(builds, greaterThan(0), reason: '互联打开后，主机角色成立就该起服务');
    });
  });

  group('source guards: controller wires library service (Task-6)', () {
    test('controller forwards libraryService into FushiSyncServer', () {
      final String src = File(
        'lib/src/sync/fushi_server_controller.dart',
      ).readAsStringSync();
      expect(
        src.contains('library: services.libraryFactory.map('),
        isTrue,
        reason:
            'controller 必须把库服务的模块表填进 FushiHostAssembly.library，否则 host 端点恒 404',
      );
    });

    test('AppModel wires LocalLibraryHostService into the controller', () {
      final String src = File(
        'lib/src/sync/sync_host_assembly.dart',
      ).readAsStringSync();
      expect(
        src.contains('LocalLibraryHostService'),
        isTrue,
        reason: 'AppModel 必须构造并注入 LocalLibraryHostService',
      );
      expect(
        src.contains('libraryFactory: HostProvided<AppLibraryHost>('),
        isTrue,
        reason:
            'AppModel 必须把库服务的模块表交给 controller（AppHostServices.libraryFactory）',
      );
    });

    test('AppModel passes live subtitle languages into the host, not a fixed '
        'Japanese code', () {
      final String src = File(
        'lib/src/sync/sync_host_assembly.dart',
      ).readAsStringSync();
      final int factory = src.indexOf(
        '(LibraryHostDependencies hostDependencies) => LocalLibraryHostService(',
      );
      expect(factory, greaterThanOrEqualTo(0));
      final int removeLocalAudio = src.indexOf(
        'removeLocalAudioEntry:',
        factory,
      );
      expect(removeLocalAudio, greaterThan(factory));
      // 实参与闭包体之间容忍 dart format 折行。
      for (final String arg in <String>[
        r'videoSubtitleExplicitLanguage:\s*\(\)\s*=>\s*_prefs\.jimakuDefaultLanguage\b',
        r'videoDefaultContentLanguage:\s*\(\)\s*=>\s*_context\.defaultContentLanguage\b',
      ]) {
        final int at = src.indexOf(RegExp(arg), factory);
        expect(at, greaterThan(factory), reason: '生产 host service 要接 $arg');
        expect(at, lessThan(removeLocalAudio), reason: '$arg 必须在 host 构造里');
      }
      // 每个视频按自己的语言挑 sidecar：不许再把全库钉死成日语（BUG：字幕自动
      // 加载硬编码日语）。
      expect(src.contains('videoSubtitleLangCode: JapaneseLanguage'), isFalse);
    });
  });

  group(
    'source guards: AppModel wires audio params into host service (T3.4)',
    () {
      test('AppModel 传现读的 localAudioEntries: 到 LocalLibraryHostService', () {
        final String src = File(
          'lib/src/sync/sync_host_assembly.dart',
        ).readAsStringSync();
        // BUG-2815：必须是现读的 provider，不是互联启动时的快照。
        expect(
          src.contains('localAudioEntries: () => _localAudio.entries'),
          isTrue,
          reason: 'AppModel 必须把现读的本地音频清单传给 LocalLibraryHostService',
        );
      });

      test('AppModel 传 audioDatabaseRoot: 到 LocalLibraryHostService', () {
        final String src = File(
          'lib/src/sync/sync_host_assembly.dart',
        ).readAsStringSync();
        expect(
          src.contains('audioDatabaseRoot:'),
          isTrue,
          reason: 'AppModel 必须把 audioDatabaseRoot 传给 LocalLibraryHostService',
        );
      });

      test('AppModel 传 onLocalAudioImported: 到 LocalLibraryHostService', () {
        final String src = File(
          'lib/src/sync/sync_host_assembly.dart',
        ).readAsStringSync();
        expect(
          src.contains('onLocalAudioImported:'),
          isTrue,
          reason:
              'AppModel 必须把 onLocalAudioImported 传给 LocalLibraryHostService',
        );
      });

      test('AppModel 传 removeLocalAudioEntry: 到 LocalLibraryHostService', () {
        final String src = File(
          'lib/src/sync/sync_host_assembly.dart',
        ).readAsStringSync();
        expect(
          src.contains('removeLocalAudioEntry:'),
          isTrue,
          reason:
              'AppModel 必须传 removeLocalAudioEntry 使 host deleteLocalAudio 真正生效',
        );
      });

      test('orchestrator 互联分支分流：本地音频经 syncLocalAudioSources，有声书仍在 run()', () {
        // B2 拆分后 _sync*Live 定义在 sync_orchestrator/*.part.dart，调用点在主库。
        final String src = readSyncOrchestratorSource();
        expect(
          src.contains('_syncLocalAudioLive('),
          isTrue,
          reason: 'orchestrator 必须有 _syncLocalAudioLive live 分流方法',
        );
        expect(
          src.contains('_syncAudiobooksLive('),
          isTrue,
          reason: 'orchestrator 必须有 _syncAudiobooksLive live 分流方法',
        );
        // 本地音频源数据库不在自动 sweep 里：它没有同步开关，只由 syncLocalAudioSources
        // 驱动（设置页的显式上传 / 下载动作）。分派不再是 `if (互联)`：
        // syncLocalAudioSources 只点名种类（SyncKindId.localAudio），由同步计划按通道
        // 选阶段——互联 → localAudioLive（live 端点），云 → localAudioCloud 暂存。
        expect(
          RegExp(
            r'syncLocalAudioSources\([\s\S]{0,400}?runKinds\([\s\S]{0,120}?'
            r'SyncKindId\.localAudio,',
          ).hasMatch(src),
          isTrue,
          reason: 'syncLocalAudioSources 必须经同步计划按种类分派',
        );
        expect(
          RegExp(
            r'SyncStageId\.localAudioLive => _SyncStageSpec\([\s\S]{0,300}?'
            r'_syncLocalAudioLive\(s\.report, _liveHost',
          ).hasMatch(src),
          isTrue,
          reason: '互联通道的本地音频阶段必须调用 _syncLocalAudioLive',
        );
        // 负向：`if (syncLocalAudio` 一旦复活就意味着本地音频又被开关门控着塞回了
        // 自动 sweep —— 正是这次改动要消灭的东西（用户要的是显式上传 / 下载）。
        expect(
          src.contains('if (syncLocalAudio'),
          isFalse,
          reason: '本地音频不得再由开关门控进自动 sweep',
        );
        // 有声书文件是开关驱动的种类：互联通道的阶段走 live 方法，不走云的 packages
        // 方法。钉的是这个分流，不是那一行的逐字写法。
        expect(
          RegExp(
            r'SyncStageId\.audiobookFilesLive => _SyncStageSpec\([\s\S]{0,300}?'
            r'_syncAudiobooksLive\(s\.report, _liveHost',
          ).hasMatch(src),
          isTrue,
          reason: '互联通道的有声书阶段必须调用 _syncAudiobooksLive',
        );
      });
    },
  );

  group('source guards: server lifecycle owned by AppModel (BUG-085)', () {
    test('the sync-settings page no longer owns or stops the server', () {
      // TODO-585: schema 拆成主库 + 5 个 part；读合并语料，让 server-ownership
      // 的负向（isNot）守卫覆盖全部 part——否则把 _server?.stop() 塞进某个 part
      // 就能绕过守卫；正向 appModel.syncServerController 现住 interconnect.part.dart。
      final String schema = readSyncSettingsSchemaSource();
      // Ownership moved out of the widget: it must not declare its own server /
      // broadcast fields, nor stop them (its dispose used to kill the host).
      expect(
        schema,
        isNot(contains('FushiSyncServer? _server')),
        reason: 'the settings widget must not own the server instance',
      );
      expect(
        schema,
        isNot(contains('_server?.stop()')),
        reason: 'leaving the settings page must not stop the host',
      );
      expect(
        schema,
        isNot(contains('_broadcast?.stop()')),
        reason: 'leaving the settings page must not stop LAN broadcast',
      );
      // It now drives the app-level controller instead.
      expect(
        schema,
        contains('appModel.syncHost.syncServerController'),
        reason: 'the widget must delegate to the app-level controller',
      );
    });

    test('AppModel owns the controller and starts it on launch', () {
      // F7：控制器由互联域装配（AppModel 整会话持有的 syncHost）懒建一份，AppModel 启动时开。
      final String assembly = File(
        'lib/src/sync/sync_host_assembly.dart',
      ).readAsStringSync();
      expect(
        assembly,
        matches(
          RegExp(
            r'FushiSyncServerController get syncServerController =>\s*'
            r'_syncServerController \?\?= _buildSyncServerController\(\);',
          ),
        ),
        reason: 'the sync host assembly must own one server controller',
      );
      final String appModel = File(
        'lib/src/models/app_model.dart',
      ).readAsStringSync();
      expect(
        appModel,
        matches(
          RegExp(
            r'late final SyncHostAssembly syncHost\s*=\s*createSyncHost\(\)',
          ),
        ),
        reason: 'AppModel must own the sync host for the session',
      );
      // Same #2472 re-wrap: `syncServerController\n    .startIfEnabled()`.
      expect(
        appModel,
        matches(RegExp(r'syncServerController\s*\.startIfEnabled\(\)')),
        reason: 'the host must start app-wide on launch when enabled',
      );
    });

    test('controller stop only persists disabled when explicitly asked', () {
      final String controller = File(
        'lib/src/sync/fushi_server_controller.dart',
      ).readAsStringSync();
      // An app-exit/transient stop must leave serverEnabled untouched so the
      // next launch restores hosting; only a user toggle-off persists disabled.
      expect(
        controller,
        contains('stop({bool persistDisabled = false})'),
        reason: 'stop must default to NOT clearing the enabled flag',
      );
      expect(
        controller,
        contains('if (persistDisabled) await _repo.setServerEnabled(false)'),
        reason: 'enabled flag is only cleared on an explicit user toggle-off',
      );
    });
  });
}
