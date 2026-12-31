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

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    host = aiAgentRouteHostFor(
      prefs: () => prefs,
      database: () => db,
      ops: () => ops.keys.toSet(),
    );
    ops = <String, FushiOp>{
      for (final FushiOp op in buildAiRouteOpsFor(host: host)) op.id: op,
    };
  });
  tearDown(() => db.close());

  Future<Map<String, Object?>> run(
    String id, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) async {
    final FushiOp op = ops[id]!;
    return (await op.route.invoke(
          CtlCall(
            method: op.route.method,
            path: op.route.pattern,
            body: args,
            origin: CtlCallOrigin.mcp,
          ),
        ))!
        as Map<String, Object?>;
  }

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

  test('外部 AI 声明的选择不记成「经你确认」：app 没弹过确认', () async {
    for (final CtlCallOrigin origin in CtlCallOrigin.values.where(
      (CtlCallOrigin o) => o.isExternalAi,
    )) {
      await host.remember(
        AiRouteChoice(
          op: 'tts.manga.annotate',
          origin: origin,
          features: const <String>['mangaAudio'],
          route: AiRoute.api,
          scope: AiRouteScope.all,
        ),
      );
    }
    final List<AiAgentActionRow> rows = await db
        .select(db.aiAgentActions)
        .get();
    expect(rows, hasLength(2));
    expect(rows.map((AiAgentActionRow r) => r.confirmation).toSet(), <String>{
      AiActionConfirmation.auto.dbValue,
    });
  });
}
