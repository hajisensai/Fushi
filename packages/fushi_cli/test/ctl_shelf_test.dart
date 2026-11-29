import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// 路由表的 shelf 分发器（app 控制通道与服务端 admin API 共用）与 OpSpec 的原始端点 /
/// 不进目录的端点（架构重构 C2 / C5）。
class _Presenter extends CtlShelfPresenter {
  const _Presenter();

  @override
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
  ) async {
    final String text = await request.readAsString();
    if (text.trim().isEmpty) return const <String, Object?>{};
    return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
  }

  @override
  shelf.Response reply(CtlRoute route, Object? result) => result is CtlReply
      ? shelf.Response(result.status, body: jsonEncode(result.body))
      : shelf.Response.ok(jsonEncode(result));

  @override
  shelf.Response failure(
    CtlRoute route,
    Object error,
    StackTrace stack,
    String method,
    String path,
  ) => error is CtlFailure
      ? shelf.Response(error.status, body: '${error.code}|${error.message}')
      : shelf.Response.internalServerError(body: '$error');

  @override
  shelf.Response unknownRoute(
    String method,
    String path, {
    required bool pathKnown,
  }) => shelf.Response(pathKnown ? 405 : 404, body: '$method $path');

  @override
  shelf.Response notReady(CtlRoute route) =>
      shelf.Response(409, body: 'not ready');
}

const OpParam _id = OpParam.string(
  'id',
  description: 'Thing id.',
  required: true,
  inPath: true,
);

const OpSpec _get = OpSpec(
  id: 'thing.get',
  method: 'GET',
  pattern: '/api/admin/things/:id',
  summary: 'Get a thing.',
  params: <OpParam>[_id],
);

const OpSpec _hidden = OpSpec(
  id: 'thing.secret',
  method: 'GET',
  pattern: '/api/admin/things/:id/secret',
  summary: 'Read a thing secret.',
  params: <OpParam>[_id],
  exposeToAgent: false,
);

const OpSpec _download = OpSpec.raw(
  id: 'thing.download',
  method: 'GET',
  pattern: '/api/admin/things/:id/download',
  summary: 'Download a thing.',
);

const OpSpec _proxy = OpSpec.raw(
  id: 'thing.proxy',
  method: CtlRoute.anyMethod,
  pattern: '/api/admin/proxy/*rest',
  summary: 'Proxy the rest of the path.',
);

CtlFailure? _noSecrets(String value) =>
    value.contains('secret') ? CtlFailure.badRequest('模型不许给这个值') : null;

const OpParam _note = OpParam(
  'note',
  OpParamType.string,
  description: 'Note.',
  blankIsValue: true,
  modelGuard: _noSecrets,
);
const OpParam _count = OpParam.integer('count', description: 'Count.');
const OpParam _agree = OpParam.userGate('confirm', description: 'User agreed.');

const OpSpec _write = OpSpec(
  id: 'thing.note',
  method: 'POST',
  pattern: '/api/admin/things/note',
  summary: 'Write a note.',
  risk: OpRisk.irreversible,
  params: <OpParam>[_note, _count, _agree],
);

shelf.Request _req(String method, String path, {String? body}) =>
    shelf.Request(method, Uri.parse('http://localhost$path'), body: body);

void main() {
  group('CtlShelfDispatcher', () {
    Future<String> send(
      List<CtlRoute> routes,
      shelf.Request request, {
      bool ready = true,
    }) async {
      final shelf.Response r = await CtlShelfDispatcher(
        routes: () => routes,
        presenter: const _Presenter(),
        ready: () => ready,
      ).handle(request);
      return '${r.statusCode} ${await r.readAsString()}';
    }

    test('JSON 路由：路径段 URI 解码、body 进 CtlCall、CtlReply 自带状态码', () async {
      final List<CtlRoute> routes = <CtlRoute>[
        _get.bindRoute((CtlCall call) async => call.params['id']),
        CtlRoute.post(
          '/api/admin/things',
          (CtlCall call) async => CtlReply(201, call.body),
        ),
      ];
      expect(
        await send(routes, _req('GET', '/api/admin/things/a%20b')),
        '200 "a b"',
      );
      expect(
        await send(routes, _req('POST', '/api/admin/things', body: '{"n":1}')),
        '201 {"n":1}',
      );
      // 路径对得上、方法不对；路径都对不上；坏的百分号转义不是任何 id。
      expect(
        await send(routes, _req('PUT', '/api/admin/things')),
        startsWith('405'),
      );
      expect(
        await send(routes, _req('GET', '/api/admin/nope')),
        startsWith('404'),
      );
      // shelf 自己就拒收坏转义的 URI，直接验匹配器。
      expect(routes.first.match('/api/admin/things/%E0'), isNull);
      expect(routes.first.match('/api/admin/things/%zz'), isNull);
    });

    test('原始路由：处理器自己读写 shelf；`*name` 收下剩余整段路径；anyMethod 收任何方法', () async {
      final List<CtlRoute> routes = <CtlRoute>[
        _download.bindRaw(
          (shelf.Request request, Map<String, String> params) async =>
              shelf.Response.ok('bytes of ${params['id']}'),
        ),
        _proxy.bindRaw(
          (shelf.Request request, Map<String, String> params) async =>
              shelf.Response.ok('${request.method} ${params['rest']}'),
        ),
      ];
      expect(
        await send(routes, _req('GET', '/api/admin/things/x/download')),
        '200 bytes of x',
      );
      expect(
        await send(routes, _req('DELETE', '/api/admin/proxy/a/b%20c/d')),
        '200 DELETE a/b%20c/d',
      );
      expect(routes.first.isRaw, isTrue);
      expect(() => routes.first.handler, throwsStateError);
    });

    test('处理器抛的错、未就绪都交给 presenter', () async {
      final List<CtlRoute> routes = <CtlRoute>[
        CtlRoute.get(
          '/api/admin/boom',
          (CtlCall call) async => throw CtlFailure.notFound('没有'),
        ),
        CtlRoute.get(
          '/api/admin/ping',
          (CtlCall call) async => 'pong',
          requiresReady: false,
        ),
      ];
      expect(
        await send(routes, _req('GET', '/api/admin/boom')),
        '404 not_found|没有',
      );
      expect(
        await send(routes, _req('GET', '/api/admin/boom'), ready: false),
        '409 not ready',
      );
      expect(
        await send(routes, _req('GET', '/api/admin/ping'), ready: false),
        '200 "pong"',
      );
    });

    test('可用性门由分发层执行：不可用时处理器不被调用，HTTP 与进程内同一条拒绝', () async {
      bool enabled = false;
      int ran = 0;
      final FushiOp op = _get.bind(
        handler: (OpArgs args) async => ++ran,
        availability: () => enabled
            ? const OpAvailability.available()
            : const OpAvailability.unavailable('module_disabled', 'things'),
      );
      final List<CtlRoute> routes = <CtlRoute>[op.route];
      expect(
        await send(routes, _req('GET', '/api/admin/things/x')),
        '422 rejected|module_disabled: things',
      );
      await expectLater(
        OpInvoker(
          OpCatalog(<FushiOp>[op]),
        ).invoke('thing.get', const <String, Object?>{'id': 'x'}),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 422)
              .having(
                (CtlFailure f) => f.message,
                'message',
                'module_disabled: things',
              ),
        ),
      );
      expect(ran, 0);
      enabled = true;
      expect(await send(routes, _req('GET', '/api/admin/things/x')), '200 1');
      // 一条路由只属于一个操作。
      expect(
        () => op.route.bindAvailability(() => const OpAvailability.available()),
        throwsStateError,
      );
    });
  });

  group('OpSpec 的原始端点 / 不进目录的端点', () {
    test('原始端点只能 bindRaw，JSON 端点只能 bind / bindRoute', () {
      Future<Object?> json(CtlCall call) async => null;
      Future<shelf.Response> raw(
        shelf.Request request,
        Map<String, String> params,
      ) async => shelf.Response.ok('');
      expect(() => _download.bindRoute(json), throwsArgumentError);
      expect(() => _get.bindRaw(raw), throwsArgumentError);
      expect(
        () => _download.bind(handler: (OpArgs args) async => null),
        throwsArgumentError,
      );
    });

    test('exposeToAgent: false 的端点 bind 不出操作（进不了目录），只能挂成路由', () {
      expect(
        () => _hidden.bind(handler: (OpArgs args) async => null),
        throwsArgumentError,
      );
      final CtlRoute route = _hidden.bindRoute((CtlCall call) async => null);
      expect(route.op, isNull);
      expect(
        OpCatalog.build(<CtlRoute>[route], const <OpDescription>[]).ops,
        isEmpty,
      );
    });
  });

  group('只约束模型的参数规则', () {
    CtlCall call(Map<String, Object?> body, {bool fromModel = false}) =>
        CtlCall(
          method: 'POST',
          path: '/api/admin/things/note',
          body: body,
          fromModel: fromModel,
        );

    test('blankIsValue：空字符串是一个值，交得出去', () {
      final OpArgs args = OpArgs.parse(
        _write,
        call(const <String, Object?>{'note': '', 'count': '3'}),
        typedHandler: true,
      );
      expect(args.declaredValues, <String, Object?>{'note': '', 'count': 3});
    });

    test('modelGuard：只在模型发起时判，且排在全部参数的形状校验之后', () {
      const Map<String, Object?> body = <String, Object?>{'note': 'a secret'};
      expect(
        OpArgs.parse(_write, call(body), typedHandler: true).declaredValues,
        body,
      );
      expect(
        () => OpArgs.parse(
          _write,
          call(body, fromModel: true),
          typedHandler: true,
        ),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.message,
            'message',
            '模型不许给这个值',
          ),
        ),
      );
      expect(
        () => OpArgs.parse(
          _write,
          call(const <String, Object?>{
            'note': 'a secret',
            'count': 'x',
          }, fromModel: true),
          typedHandler: true,
        ),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.message,
            'message',
            isNot('模型不许给这个值'),
          ),
        ),
      );
    });

    test('modelOnly / neededFor：用户亲手调用不查；模型调用按这次的参数判', () async {
      int ran = 0;
      final FushiOp op = _write.bind(
        handler: (OpArgs args) async => ++ran,
        gates: <OpParam, OpGateRule>{
          _agree: OpGateRule(
            refusal: () =>
                const CtlFailure(400, 'consent_required', 'ask the user'),
            modelOnly: true,
            neededFor: (OpArgs args) => args.declaredValues['count'] != null,
          ),
        },
      );
      // 用户亲手调：不查。
      expect(
        await op.route.handler(call(const <String, Object?>{'count': 1})),
        1,
      );
      // 模型调、这次的参数不需要表态。
      expect(
        await op.route.handler(
          call(const <String, Object?>{'note': 'n'}, fromModel: true),
        ),
        2,
      );
      // 模型调、需要表态而没给。
      await expectLater(
        op.route.handler(
          call(const <String, Object?>{'count': 1}, fromModel: true),
        ),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.code,
            'code',
            'consent_required',
          ),
        ),
      );
      expect(ran, 2);
    });
  });
}
