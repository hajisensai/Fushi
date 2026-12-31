import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_ai_route_routes.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/sync/pref_redaction_policy.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_action_confirmation.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';

/// `settings.ai.route.*` 与 app 宿主：决定存在本机偏好、每次选择进操作记录、撤销按项核对。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AiAgentRouteHost host;
  late Map<String, FushiOp> ops;
  late List<AiRouteApiRequest> asked;
  late Future<AiRouteApiAnswer> Function() answer;

  setUp(() async {
    asked = <AiRouteApiRequest>[];
    answer = () async => AiRouteApiAnswer.approved;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    host = aiAgentRouteHostFor(
      prefs: () => prefs,
      database: () => db,
      ops: () => ops.keys.toSet(),
      confirmApi: (AiRouteApiRequest request) {
        asked.add(request);
        return answer();
      },
    );
    ops = <String, FushiOp>{
      for (final FushiOp op in buildAiRouteOpsFor(host: host)) op.id: op,
    };
  });
  tearDown(() => db.close());

  Future<Map<String, Object?>> run(
    String id, [
    Map<String, Object?> args = const <String, Object?>{},
    CtlCallOrigin origin = CtlCallOrigin.mcp,
  ]) async {
    final FushiOp op = ops[id]!;
    return (await op.route.invoke(
          CtlCall(
            method: op.route.method,
            path: op.route.pattern,
            body: args,
            origin: origin,
          ),
        ))!
        as Map<String, Object?>;
  }

  /// 与操作目录同一条路：执行并记下撤销凭据。
  Future<OpUndoRecord> runRecorded(String id, Map<String, Object?> args) async {
    final OpInvocation done = await OpInvoker(
      OpCatalog.build(<CtlRoute>[
        for (final FushiOp op in ops.values) op.route,
      ], const <OpDescription>[]),
    ).invoke(id, args, origin: CtlCallOrigin.cli, captureUndo: true);
    return done.undo!;
  }

  final Matcher notConfirmed = throwsA(
    isA<CtlFailure>()
        .having((CtlFailure f) => f.status, 'status', 422)
        .having((CtlFailure f) => f.code, 'code', kAiRouteNotConfirmedCode),
  );

  group('长期记住用 API 要用户在 app 里点头', () {
    const Map<String, Object?> allApi = <String, Object?>{'route': 'api'};
    const Map<String, Object?> allAgent = <String, Object?>{'route': 'agent'};

    for (final CtlCallOrigin origin in CtlCallOrigin.values) {
      if (origin == CtlCallOrigin.app) continue;
      for (final AiRouteApiAnswer no in AiRouteApiAnswer.values) {
        if (no == AiRouteApiAnswer.approved) continue;
        test('${origin.name} / ${no.name}：不写入', () async {
          answer = () async => no;
          await expectLater(
            run('settings.ai.route.set', allApi, origin),
            notConfirmed,
          );
          expect(asked.single.origin, origin);
          expect(asked.single.grant.all, isTrue);
          expect(prefs.aiAgentRoutes.isEmpty, isTrue);
        });
      }
    }

    test('只有长期用 API 才问：外部 AI 自己做、已经是 API、app 里点的都不问', () async {
      await run('settings.ai.route.set', allAgent);
      await run('settings.ai.route.clear');
      expect(asked, isEmpty);
      await run('settings.ai.route.set', allApi, CtlCallOrigin.app);
      expect(asked, isEmpty);
      expect(prefs.aiAgentRoutes.fallback, AiRoute.api);
      await run('settings.ai.route.set', allApi);
      expect(asked, isEmpty, reason: '本来就是，没有新的决定');
    });

    test('随操作带来的选择：记住要问，只这一次不问；没同意就抛、不记录', () async {
      AiRouteChoice choice(AiRouteScope scope) => AiRouteChoice(
        op: 'tts.manga.annotate',
        origin: CtlCallOrigin.cli,
        features: const <String>['mangaAudio'],
        route: AiRoute.api,
        scope: scope,
      );
      answer = () async => AiRouteApiAnswer.expired;
      await host.remember(choice(AiRouteScope.once));
      expect(asked, isEmpty);
      await expectLater(
        host.remember(choice(AiRouteScope.feature)),
        notConfirmed,
      );
      expect(asked.single.grant.all, isFalse);
      expect(asked.single.grant.features, <AiFeature>[AiFeature.mangaAudio]);
      await expectLater(host.remember(choice(AiRouteScope.all)), notConfirmed);
      expect(prefs.aiAgentRoutes.isEmpty, isTrue);
      expect(await db.select(db.aiAgentActions).get(), hasLength(1));
    });

    test('清掉单独定的「外部 AI 自己做」会跟上全部的 API：也要问', () async {
      await prefs.setAiAgentRoutes(
        const AiAgentRoutes()
            .withFallback(AiRoute.api)
            .withFeature(AiFeature.mangaOcr, AiRoute.agent),
      );
      answer = () async => AiRouteApiAnswer.declined;
      const Map<String, Object?> ocr = <String, Object?>{'feature': 'mangaOcr'};
      await expectLater(run('settings.ai.route.clear', ocr), notConfirmed);
      expect(asked.single.grant.features, <AiFeature>[AiFeature.mangaOcr]);
      expect(prefs.aiAgentRoutes.byFeature[AiFeature.mangaOcr], AiRoute.agent);
    });

    test('外部 AI 撤销回「用 API」同样要问；用户自己在 app 里撤不问', () async {
      await prefs.setAiAgentRoutes(
        const AiAgentRoutes().withFallback(AiRoute.api),
      );
      final OpUndoRecord record = await runRecorded(
        'settings.ai.route.set',
        allAgent,
      );
      expect(record.userConfirmed, isFalse);
      final OpUndo undo = ops['settings.ai.route.set']!.undo!;
      answer = () async => AiRouteApiAnswer.unavailable;
      final OpUndoOutcome refused = await AiCallContext(
        origin: CtlCallOrigin.cli,
      ).run(() => undo.revert(record.storagePayload));
      expect(refused.status, OpUndoStatus.failed);
      expect(prefs.aiAgentRoutes.fallback, AiRoute.agent);
      expect(asked, hasLength(1));

      final OpUndoOutcome mine = await undo.revert(record.storagePayload);
      expect(mine.status, OpUndoStatus.done);
      expect(prefs.aiAgentRoutes.fallback, AiRoute.api);
      expect(asked, hasLength(1));
    });

    test('等用户点的时候别处改了：按那时的现状写，撤销也只算这次的', () async {
      final Completer<AiRouteApiAnswer> user = Completer<AiRouteApiAnswer>();
      answer = () => user.future;
      final Future<OpUndoRecord> pending = runRecorded(
        'settings.ai.route.set',
        allApi,
      );
      await pumpEventQueue();
      expect(prefs.aiAgentRoutes.isEmpty, isTrue, reason: '点之前什么都不写');
      expect(asked.single.stillNeeded(), isTrue);
      await prefs.setAiAgentRoutes(
        const AiAgentRoutes().withFeature(AiFeature.mangaOcr, AiRoute.agent),
      );
      user.complete(AiRouteApiAnswer.approved);
      final OpUndoRecord record = await pending;
      expect(record.userConfirmed, isTrue);
      expect(asked.single.stillNeeded(), isFalse);
      expect(jsonDecode(prefs.aiAgentRoutes.toJson()), <String, Object?>{
        '_default': 'api',
        'mangaOcr': 'agent',
      });
      final OpUndo undo = ops['settings.ai.route.set']!.undo!;
      expect(
        (await undo.revert(record.storagePayload)).status,
        OpUndoStatus.done,
      );
      expect(jsonDecode(prefs.aiAgentRoutes.toJson()), <String, Object?>{
        'mangaOcr': 'agent',
      });
    });
  });

  test('偏好只存本机：不备份、不同步、不进 Profile', () {
    const String key = 'ai_agent_routes';
    expect(SyncRepository.deviceLocalPrefKeys.contains(key), isTrue);
    expect(PrefRedactionPolicy.isDeviceLocalOrCredential(key), isTrue);
    expect(ProfileKeys.isExcludedPref(key), isTrue);
    expect(PortableSettingsPolicy.isPortable(key), isFalse);
    expect(isKnownPreferenceKey(key), isTrue);
  });

  test('list / set / clear；不认识的功能 400', () async {
    expect((await run('settings.ai.route.list'))['all'], isNull);
    await run('settings.ai.route.set', <String, Object?>{'route': 'agent'});
    final Map<String, Object?> after = await run(
      'settings.ai.route.set',
      <String, Object?>{'route': 'api', 'feature': 'mangaAudio'},
    );
    expect(after['all'], 'agent');
    final List<Map<String, Object?>> features =
        (after['features']! as List<Object?>).cast<Map<String, Object?>>();
    expect(features, hasLength(AiFeature.values.length));
    Map<String, Object?> of(String key) =>
        features.firstWhere((Map<String, Object?> f) => f['feature'] == key);
    expect(of('mangaAudio')['route'], 'api');
    expect(of('mangaAudio')['decidedSeparately'], isTrue);
    expect(of('mangaOcr')['route'], 'agent');
    expect(jsonDecode(prefs.aiAgentRoutes.toJson()), <String, Object?>{
      '_default': 'agent',
      'mangaAudio': 'api',
    });

    await run('settings.ai.route.clear', <String, Object?>{
      'feature': 'mangaAudio',
    });
    expect(prefs.aiAgentRoutes.byFeature, isEmpty);
    await run('settings.ai.route.clear');
    expect(prefs.aiAgentRoutes.isEmpty, isTrue);
    await expectLater(
      run('settings.ai.route.set', <String, Object?>{
        'route': 'api',
        'feature': 'nope',
      }),
      throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 400)),
    );
  });

  test('撤销只放回改过的那一项；之后又改过就不放回', () async {
    final AiAgentRoutes before = host.read();
    await run('settings.ai.route.set', <String, Object?>{
      'route': 'api',
      'feature': 'mangaAudio',
    });
    final OpUndoRecord record = aiRouteUndoRecord(before, host.read());
    final OpUndo undo = ops['settings.ai.route.set']!.undo!;
    Map<String, Object?> payload() => record.storagePayload;
    // 别的功能后来定了什么不受影响。
    await prefs.setAiAgentRoutes(
      host.read().withFeature(AiFeature.mangaOcr, AiRoute.agent),
    );
    expect((await undo.revert(payload())).status, OpUndoStatus.done);
    expect(prefs.aiAgentRoutes.byFeature, <AiFeature, AiRoute>{
      AiFeature.mangaOcr: AiRoute.agent,
    });

    await prefs.setAiAgentRoutes(
      host.read().withFeature(AiFeature.mangaAudio, AiRoute.agent),
    );
    expect((await undo.revert(payload())).status, OpUndoStatus.superseded);
    expect(prefs.aiAgentRoutes.byFeature[AiFeature.mangaAudio], AiRoute.agent);
  });

  test('每次选择都进操作记录；只管这一次的没有可撤销的', () async {
    for (final AiRouteScope scope in AiRouteScope.values) {
      await host.remember(
        AiRouteChoice(
          op: 'tts.manga.annotate',
          origin: CtlCallOrigin.cli,
          features: const <String>['mangaAudio'],
          route: AiRoute.api,
          scope: scope,
        ),
      );
    }
    final List<AiAgentActionRow> rows = await db
        .select(db.aiAgentActions)
        .get();
    expect(rows, hasLength(3));
    expect(rows.map((AiAgentActionRow r) => r.opId).toSet(), <String>{
      'settings.ai.route.set',
    });
    expect(rows.map((AiAgentActionRow r) => r.undoPayloadJson != null), <bool>[
      false,
      true,
      true,
    ]);
    expect(rows.first.argsJson, contains('tts.manga.annotate'));
  });

  test('操作记录：只有 app 弹过确认的那次记成「经你确认」', () async {
    for (final (AiRoute route, AiRouteScope scope) in <(AiRoute, AiRouteScope)>[
      (AiRoute.api, AiRouteScope.once),
      (AiRoute.agent, AiRouteScope.all),
      (AiRoute.api, AiRouteScope.all),
    ]) {
      await host.remember(
        AiRouteChoice(
          op: 'tts.manga.annotate',
          origin: CtlCallOrigin.mcp,
          features: const <String>['mangaAudio'],
          route: route,
          scope: scope,
        ),
      );
    }
    final List<AiAgentActionRow> rows = await db
        .select(db.aiAgentActions)
        .get();
    expect(rows.map((AiAgentActionRow r) => r.confirmation), <String>[
      AiActionConfirmation.auto.dbValue,
      AiActionConfirmation.auto.dbValue,
      AiActionConfirmation.user.dbValue,
    ]);
  });
}
