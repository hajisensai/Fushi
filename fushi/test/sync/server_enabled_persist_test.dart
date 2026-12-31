import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show CatchClause, MethodInvocation;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/app_host_services.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf, normalizeCode;
import '../support/app_host_test_assembly.dart';

FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

/// BUG-160: 绑定失败不能抹掉用户的持久化"想开服"意图。
///
/// 修复前：`start()` 失败路径调 `repo.setServerEnabled(false)`，下次启动开关变关。
/// 修复后：绑定失败保留意图 true，仅由用户显式关闭（`stop(persistDisabled:true)`）清除。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BUG-160: server-enabled intent persists across bind failures', () {
    test('PortInUse failure preserves serverEnabled=true', () async {
      // controller 以 allowLan=true 启动，会绑定 wildcard 地址；这里同样占用
      // wildcard 端口，避免 macOS 上 loopback-only 监听不阻止 0.0.0.0 绑定。
      final ServerSocket blocker = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        0,
        shared: false,
      );
      addTearDown(() => blocker.close());
      final int takenPort = blocker.port;

      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_ctl_persist_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);

      // 预设用户意图：想开服，使用被占用的端口。
      await repo.setServerEnabled(true);
      await repo.setServerPort(takenPort);

      // 注意：_remoteLookupServiceFactory 在 FushiSyncServer 构造时（绑定前）被调用，
      // 不是在绑定成功后。所以即使端口被占用，factory 也会被调用——使用 no-op 桩。
      final FushiSyncServerController controller = FushiSyncServerController(
        navigatorKey: GlobalKey<NavigatorState>(),
        database: () => db,
        syncDataDir: () => dir.path,
        services: partialAppHostServices(
          remoteLookupServiceFactory: () => _NoopLookupService(),
        ),
      );

      final FushiServerStartOutcome outcome = await controller.start();

      // 必须返回 PortInUse outcome（断言 start() 真的失败了）。
      expect(
        outcome,
        isA<FushiServerPortInUse>(),
        reason: '端口被占用，start() 必须返回 PortInUse',
      );
      expect((outcome as FushiServerPortInUse).port, equals(takenPort));

      // 核心断言：持久化意图必须仍为 true（修复前此处为 false）。
      expect(
        await repo.isServerEnabled(),
        isTrue,
        reason: '绑定失败不应抹掉用户的持久化开服意图',
      );

      // controller 本次未成功绑定，isRunning 应为 false。
      expect(controller.isRunning, isFalse);
    });

    test(
      'source guard: start() failure paths do NOT call setServerEnabled(false)',
      () {
        // 泛 catch 路径（非 PortInUse）在真实测试中难以可靠触发（低端口 Win 可绑）。
        final DartSource controller = DartSource.file(
          'lib/src/sync/fushi_server_controller.dart',
        );
        expect(controller.bodyCode('start'), contains('_start()'));
        final List<CatchClause> failures = nodesOf<CatchClause>(
          controller.body('_start'),
        );
        expect(
          failures.map((CatchClause c) => c.exceptionType?.toSource()),
          containsAll(<String>['SyncServerPortInUseException', 'Exception']),
        );
        // 整段启动里写这个偏好的只能是成功路径上的 `(true)`：写在 catch 里、finally 里、
        // 失败分支之后，或换成变量实参，都会抹掉用户意图。
        final List<String> writes = <String>[
          for (final String name in <String>['start', '_start'])
            for (final MethodInvocation call in nodesOf<MethodInvocation>(
              controller.body(name),
            ))
              if (call.methodName.name == 'setServerEnabled')
                normalizeCode(call.argumentList.toSource()),
        ];
        expect(writes, everyElement('(true)'), reason: '启动失败不得抹掉用户意图');
        for (final CatchClause failure in failures) {
          expect(
            nodesOf<MethodInvocation>(failure.body).where(
              (MethodInvocation call) =>
                  call.methodName.name == 'setServerEnabled',
            ),
            isEmpty,
            reason: '启动失败不得改「是否开启」',
          );
        }
      },
    );

    test('successful bind writes serverEnabled=true', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_ctl_ok_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);

      // 使用端口 0（OS 自动分配），绑定一定成功。
      await repo.setServerEnabled(true);
      await repo.setServerPort(0);

      final FushiSyncServerController controller = FushiSyncServerController(
        navigatorKey: GlobalKey<NavigatorState>(),
        database: () => db,
        syncDataDir: () => dir.path,
        services: partialAppHostServices(
          remoteLookupServiceFactory: () => _NoopLookupService(),
        ),
      );
      addTearDown(() => controller.stop());

      final FushiServerStartOutcome outcome = await controller.start();

      expect(outcome, isA<FushiServerStarted>(), reason: '端口 0 应当绑定成功');
      expect(
        await repo.isServerEnabled(),
        isTrue,
        reason: '成功路径必须保持/写入 serverEnabled=true',
      );
      expect(controller.isRunning, isTrue);
    });

    test('stop(persistDisabled:true) clears serverEnabled intent', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_ctl_stop_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);

      await repo.setServerEnabled(true);
      await repo.setServerPort(0);

      final FushiSyncServerController controller = FushiSyncServerController(
        navigatorKey: GlobalKey<NavigatorState>(),
        database: () => db,
        syncDataDir: () => dir.path,
        services: partialAppHostServices(
          remoteLookupServiceFactory: () => _NoopLookupService(),
        ),
      );

      await controller.start();
      expect(controller.isRunning, isTrue);

      // 用户显式关闭 → 应清意图。
      await controller.stop(persistDisabled: true);

      expect(
        await repo.isServerEnabled(),
        isFalse,
        reason: '用户显式关闭时 persistDisabled:true 必须清掉意图',
      );
    });

    test('stop() without persistDisabled preserves intent', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'fushi_ctl_transient_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);

      await repo.setServerEnabled(true);
      await repo.setServerPort(0);

      final FushiSyncServerController controller = FushiSyncServerController(
        navigatorKey: GlobalKey<NavigatorState>(),
        database: () => db,
        syncDataDir: () => dir.path,
        services: partialAppHostServices(
          remoteLookupServiceFactory: () => _NoopLookupService(),
        ),
      );

      await controller.start();
      expect(controller.isRunning, isTrue);

      // app 退出/瞬时停 → 不传 persistDisabled → 保留意图。
      await controller.stop();

      expect(
        await repo.isServerEnabled(),
        isTrue,
        reason: 'app 退出/瞬时停不应清掉意图，下次启动要恢复',
      );
    });
  });
}

/// 最小 no-op 查词服务桩，用于需要真实绑定的测试。
class _NoopLookupService implements FushiRemoteLookupService {
  @override
  Future<LookupOutcome> lookup(LookupQuery query) async =>
      LookupOutcome.ofResult(
        await searchDictionary(
          term: query.rawTerm,
          wildcards: query.wildcards,
          maximumTerms: query.maxTerms,
        ),
      );

  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async => null;

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async =>
      null;
}
