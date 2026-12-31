// 弹窗没弹出来时用例会一直等，别占着测试槽。
@Timeout(Duration(seconds: 60))
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/agent/ai_agent_skills.dart';
import 'package:fushi/src/ai/agent/ai_agent_toolbox.dart';
import 'package:fushi/src/ai/ai_feature_title.dart';
import 'package:fushi/src/ai/mcp/ai_api_confirm.dart';
import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart';
import 'package:fushi/src/ai/mcp/external_ai_confirm.dart';
import 'package:fushi/src/ops/ctl_ai_route_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/ai_route_test_kit.dart';

class _UiContext extends OpContext {
  _UiContext(this.nav)
    : super(ref: UnusedRef(), focusMainWindow: () async => focused++);

  static int focused = 0;
  final GlobalKey<NavigatorState>? nav;

  @override
  NavigatorState? get navigator => nav?.currentState;
}

/// 「以后都用 API」的确认：只认用户在 app 弹窗里点的。
void main() {
  final AiAgentRoutes all = const AiAgentRoutes().withFallback(AiRoute.api);
  AiRouteApiRequest request(AiAgentRoutes after, {bool needed = true}) =>
      AiRouteApiRequest(
        origin: CtlCallOrigin.cli,
        grant: AiRouteApiGrant.of(const AiAgentRoutes(), after),
        stillNeeded: () => needed,
      );

  Future<GlobalKey<NavigatorState>> pumpApp(WidgetTester tester) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    _UiContext.focused = 0;
    return nav;
  }

  Finder approve() => find.text(t.ai_agent_route_confirm_approve);
  Finder decline() => find.text(t.ai_agent_route_confirm_decline);
  // 走完兜底计时器，别留悬挂的 Timer。
  Future<void> drain(WidgetTester tester) =>
      tester.pump(kExternalAiConfirmTimeout + const Duration(seconds: 2));

  testWidgets('写明是谁要的、管哪些功能；停顿过后点同意才算同意', (WidgetTester tester) async {
    final GlobalKey<NavigatorState> nav = await pumpApp(tester);
    AiRouteApiAnswer? answer;
    unawaited(
      confirmAiRouteApi(
        _UiContext(nav),
        request(all.withFeature(AiFeature.mangaAudio, AiRoute.api)),
      ).then((AiRouteApiAnswer a) => answer = a),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(_UiContext.focused, 1);
    expect(
      find.text(t.ai_agent_route_confirm_body(client: 'fushi_cli')),
      findsOneWidget,
    );
    expect(find.text(t.ai_agent_route_all), findsOneWidget);
    expect(find.text(aiFeatureTitle(AiFeature.mangaAudio)), findsOneWidget);
    expect(answer, isNull);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await tester.tap(approve());
    await tester.pumpAndSettle();
    expect(answer, AiRouteApiAnswer.approved);
    await drain(tester);
  });

  testWidgets('点不允许', (WidgetTester tester) async {
    final GlobalKey<NavigatorState> nav = await pumpApp(tester);
    AiRouteApiAnswer? answer;
    unawaited(
      confirmAiRouteApi(
        _UiContext(nav),
        request(all),
      ).then((AiRouteApiAnswer a) => answer = a),
    );
    await tester.pumpAndSettle();
    await tester.tap(decline());
    await tester.pumpAndSettle();
    expect(answer, AiRouteApiAnswer.declined);
    await drain(tester);
  });

  testWidgets('没人回答：到点自己关掉，按没人回答处理，被别的页面盖住也一样', (WidgetTester tester) async {
    final GlobalKey<NavigatorState> nav = await pumpApp(tester);
    AiRouteApiAnswer? answer;
    unawaited(
      confirmAiRouteApi(
        _UiContext(nav),
        request(all),
      ).then((AiRouteApiAnswer a) => answer = a),
    );
    await tester.pumpAndSettle();
    unawaited(
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Text('covering page')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(kExternalAiConfirmTimeout);
    await tester.pumpAndSettle();
    expect(answer, AiRouteApiAnswer.expired);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(approve(), findsNothing, reason: '结论已定的弹窗不能还留着能点');
    await drain(tester);
  });

  test('前一次调用的 zone 已经不转了，后面的确认照样轮得到', () async {
    // 前一个弹窗在一个从此不再派发微任务的 zone 里答完。
    final List<void Function()> stuck = <void Function()>[];
    bool dead = false;
    await runZoned(
      () => enqueueExternalAiConfirm(
        const McpCancellation.never(),
        () async => AiMcpConfirmOutcome.approved,
      ),
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask:
            (Zone self, ZoneDelegate parent, Zone zone, void Function() f) =>
                dead ? stuck.add(f) : parent.scheduleMicrotask(zone, f),
      ),
    );
    await pumpEventQueue();
    dead = true;
    expect(
      await enqueueExternalAiConfirm(
        const McpCancellation.never(),
        () async => AiMcpConfirmOutcome.declined,
      ),
      AiMcpConfirmOutcome.declined,
    );
    expect(stuck, isEmpty);
  });

  testWidgets('没有窗口就是弹不出来；轮到时已经定下的不再问', (WidgetTester tester) async {
    expect(
      await confirmAiRouteApi(_UiContext(null), request(all)),
      AiRouteApiAnswer.unavailable,
    );
    final GlobalKey<NavigatorState> nav = await pumpApp(tester);
    expect(
      await confirmAiRouteApi(_UiContext(nav), request(all, needed: false)),
      AiRouteApiAnswer.approved,
    );
    expect(_UiContext.focused, 0);
  });

  test('经 MCP：没同意就报错且不写；执行与撤销途中都认得出客户端', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    AiAgentRoutes routes = const AiAgentRoutes();
    final List<String> clients = <String>[];
    AiRouteApiAnswer answer = AiRouteApiAnswer.declined;
    final List<FushiOp> ops = buildAiRouteOpsFor(
      host: AiAgentRouteHost(
        read: () => routes,
        write: (AiAgentRoutes next) async => routes = next,
        confirmApi: (AiRouteApiRequest r) async {
          clients.add(
            '${r.origin.name}/${AiMcpToolHost.currentCall!.client.label}',
          );
          return answer;
        },
        providerOf: (_) => null,
        isAiEnabled: () => true,
        ops: () => const <String>{},
      ),
    );
    final AiMcpToolHost host = AiMcpToolHost(
      toolbox: () => AiAgentToolbox(
        invoker: OpInvoker(
          OpCatalog.build(<CtlRoute>[
            for (final FushiOp op in ops) op.route,
          ], const <OpDescription>[]),
        ),
        database: db,
        skills: const <AiAgentAppSkill>[],
        origin: CtlCallOrigin.mcp,
      ),
      confirm: (_) async => AiMcpConfirmOutcome.declined,
      isReady: () => true,
    );
    const McpCallContext call = McpCallContext(
      sessionId: 's1',
      client: McpClientInfo(name: 'Codex'),
    );
    Future<McpToolResult> set(String route) => host.callTool(
      'settings__ai__route__set',
      <String, Object?>{'route': route},
      call,
    );
    String actionId(McpToolResult r) =>
        (r.toJson()['structuredContent']! as Map<String, Object?>)['actionId']!
            as String;

    final McpToolResult refused = await set('api');
    expect(refused.errorCode, kAiRouteNotConfirmedCode);
    expect(routes.isEmpty, isTrue);

    answer = AiRouteApiAnswer.approved;
    final McpToolResult done = await set('api');
    expect(done.errorCode, isNull);
    expect(routes.fallback, AiRoute.api);
    expect(
      (await db.getAiAgentAction(int.parse(actionId(done))))!.confirmation,
      'user',
    );

    final McpToolResult agent = await set('agent');
    answer = AiRouteApiAnswer.declined;
    final McpToolResult undo = await host.callTool(
      kAiMcpUndoTool,
      <String, Object?>{'actionId': actionId(agent)},
      call,
    );
    expect(undo.errorCode, 'undo_failed');
    expect(routes.fallback, AiRoute.agent);
    expect(clients, <String>['mcp/Codex', 'mcp/Codex', 'mcp/Codex']);
  });
}
