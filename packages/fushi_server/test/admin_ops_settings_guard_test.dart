// 远端 AI 助手的 `server.settings.set` 只许改 [kServerAgentSettingKeys]：
// `/api/admin/settings` 同一个端点还收凭据（TMDB / AI / qBittorrent 的 key 与密码）和
// 要重启的项（端口、监听地址…）。
//
// 一道闸：操作的参数表。模型给的参数先按声明校验（未声明的键 400 `未知参数`），交给
// 整份设置端点的只有声明过的参数（[OpArgs.declaredValues]）——没有第二份白名单，
// 也就没有两份悄悄分叉的可能。声明的参数必须与 [kServerAgentSettingKeys] 逐项一致。
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/shelf_admin_invoke.dart';

const String kSecret = 'agent-guard-secret-value';

void main() {
  late List<String> forwarded;
  late CtlRoute route;

  setUp(() {
    forwarded = <String>[];
    route = buildServerAdminOps(
      () => shelfAdminInvoke((shelf.Request request) async {
        forwarded.add(await request.readAsString());
        return shelf.Response.ok(
          '{}',
          headers: const <String, String>{'Content-Type': 'application/json'},
        );
      }),
    ).firstWhere((FushiOp op) => op.id == 'server.settings.set').route;
  });

  Future<Object?> invoke(Map<String, Object?> body) => route.invoke(
    CtlCall(
      method: 'PUT',
      path: '/api/admin/settings',
      body: body,
      fromModel: true,
    ),
  );

  test('凭据 / 要重启的项一律 400、不转发、消息不带值', () async {
    for (final Map<String, Object?> body in <Map<String, Object?>>[
      <String, Object?>{'tmdbApiKey': kSecret},
      <String, Object?>{
        'subtitleLanguage': 'en',
        'ai': <String, Object?>{'apiKey': kSecret},
      },
      <String, Object?>{
        'qbittorrent': <String, Object?>{'password': kSecret},
      },
      <String, Object?>{'port': 1},
      <String, Object?>{'bind': '0.0.0.0'},
    ]) {
      await expectLater(
        invoke(body),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 400)
              .having(
                (CtlFailure f) => f.message ?? '',
                'message',
                isNot(contains(kSecret)),
              ),
        ),
        reason: '$body',
      );
    }
    expect(forwarded, isEmpty);
  });

  test('模型经 OpInvoker 调用：凭据 / 要重启的项 400、不转发', () async {
    final OpInvoker invoker = OpInvoker(
      buildServerAdminOpCatalog(
        () => shelfAdminInvoke((shelf.Request request) async {
          forwarded.add(await request.readAsString());
          return shelf.Response.ok(
            '{}',
            headers: const <String, String>{'Content-Type': 'application/json'},
          );
        }),
        downloads: () => null,
        jobs: () => null,
        dictionaries: () => null,
        database: () => throw StateError('unused'),
      ),
    );
    for (final Map<String, Object?> args in <Map<String, Object?>>[
      <String, Object?>{'tmdbApiKey': kSecret},
      <String, Object?>{
        'subtitleLanguage': 'en',
        'ai': <String, Object?>{'apiKey': kSecret},
      },
      <String, Object?>{'port': 1},
    ]) {
      await expectLater(
        invoker.invoke('server.settings.set', args, caller: OpCaller.model),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 400)
              .having(
                (CtlFailure f) => f.message ?? '',
                'message',
                isNot(contains(kSecret)),
              ),
        ),
        reason: '$args',
      );
    }
    expect(forwarded, isEmpty);
    await invoker.invoke('server.settings.set', <String, Object?>{
      'scanPrune': true,
    }, caller: OpCaller.model);
    expect(forwarded, hasLength(1));
  });

  test('server.settings.set 声明的参数与白名单逐项一致', () {
    expect(
      ServerOps.settingsSet.params.map((OpParam p) => p.name).toSet(),
      kServerAgentSettingKeys.toSet(),
    );
  });

  test('白名单里的每一项照常交给设置端点，且只交声明过的键', () async {
    for (final OpParam param in ServerOps.settingsSet.params) {
      forwarded.clear();
      await invoke(<String, Object?>{
        param.name: param.type == OpParamType.boolean ? true : 'x',
      });
      expect(forwarded, hasLength(1), reason: param.name);
      expect((jsonDecode(forwarded.single) as Map).keys, <String>[
        param.name,
      ], reason: param.name);
    }
  });
}
