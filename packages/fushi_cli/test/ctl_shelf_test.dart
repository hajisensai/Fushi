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
    Map<String, String> params,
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
  params: <OpParam>[_id],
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
        origin: CtlCallOrigin.cli,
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
      // shelf 自己就拒收坏转义的 URI，直接验匹配器：字面前缀对上了、参数段的转义
      // 是坏的——那是一条坏请求（分发层交给 presenter.failure），不是「没有这条路由」。
      expect(
        () => routes.first.match('/api/admin/things/%E0'),
        throwsFormatException,
      );
      expect(
        () => routes.first.match('/api/admin/things/%zz'),
        throwsArgumentError,
      );
    });

    test('HTTP 多给的未声明参数告警不拒绝：照常执行、回包头列出被忽略的键；'
        '进程内调用照旧 400', () async {
      final FushiOp op = _write.bind(
        handler: (OpArgs args) async => <String, Object?>{
          'note': args.text(_note),
        },
        gates: <OpParam, OpGateRule>{
          _agree: OpGateRule(
            refusal: () =>
                const CtlFailure(400, 'consent_required', 'ask the user'),
          ),
        },
      );
      final shelf.Response r =
          await CtlShelfDispatcher(
            origin: CtlCallOrigin.cli,
            routes: () => <CtlRoute>[op.route],
            presenter: const _Presenter(),
          ).handle(
            _req(
              'POST',
              '/api/admin/things/note',
              body: '{"note":"hi","confirm":true,"stray":1,"other":2}',
            ),
          );
      expect(r.statusCode, 200);
      expect(await r.readAsString(), '{"note":"hi"}');
      expect(r.headers[kCtlIgnoredParamsHeader], 'stray,other');
      // 失败的回包同样带上（参数错误先于实现）。
      final shelf.Response bad =
          await CtlShelfDispatcher(
            origin: CtlCallOrigin.cli,
            routes: () => <CtlRoute>[op.route],
            presenter: const _Presenter(),
          ).handle(
            _req(
              'POST',
              '/api/admin/things/note',
              body: '{"note":"hi","count":"x","stray":1}',
            ),
          );
      expect(bad.statusCode, 400);
      expect(bad.headers[kCtlIgnoredParamsHeader], 'stray');
      // 进程内（撤销 / 组合 / admin invoke）：调用方是本仓代码，写错参数名立刻 400。
      expect(
        () => OpArgs.direct(_write, body: <String, Object?>{'stray': 1}),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.message,
            'message',
            '未知参数：stray',
          ),
        ),
      );
    });

    test('参数旧名（legacyNames）：HTTP / 进程内直连等于给了新名，新旧同给 400；'
        '模型只认新名、schema 里没有旧名', () async {
      const OpParam renamed = OpParam.string(
        'target',
        description: 'Target.',
        required: true,
        legacyNames: <String>['magnet'],
      );
      const OpSpec spec = OpSpec(
        id: 'thing.add',
        method: 'POST',
        pattern: '/api/admin/things/add',
        summary: 'Add a thing.',
        risk: OpRisk.irreversible,
        params: <OpParam>[renamed],
      );
      final FushiOp op = spec.bind(
        handler: (OpArgs args) async => <String, Object?>{
          'target': args.requiredText(renamed),
          'declared': args.declaredValues,
        },
      );
      final shelf.Response r = await CtlShelfDispatcher(
        origin: CtlCallOrigin.cli,
        routes: () => <CtlRoute>[op.route],
        presenter: const _Presenter(),
      ).handle(_req('POST', '/api/admin/things/add', body: '{"magnet":"m"}'));
      expect(r.statusCode, 200);
      expect(
        await r.readAsString(),
        '{"target":"m","declared":{"target":"m"}}',
      );
      expect(r.headers[kCtlIgnoredParamsHeader], isNull);
      expect(
        () => OpArgs.direct(
          spec,
          body: <String, Object?>{'magnet': 'm', 'target': 't'},
        ),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.message,
            'message',
            'give either target or magnet (legacy alias), not both',
          ),
        ),
      );
      expect(
        () => OpInvoker(
          OpCatalog(<FushiOp>[op]),
        ).buildCall(op, <String, Object?>{'magnet': 'm'}),
        throwsA(isA<CtlFailure>()),
      );
      expect(jsonEncode(op.spec.toJson()), isNot(contains('magnet')));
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
      // 原始路由没有 JSON 入口，JSON 路由没有原始入口。
      await expectLater(
        routes.first.invoke(const CtlCall(method: 'GET', path: '/x')),
        throwsStateError,
      );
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

    test('门在路由的唯一入口里：撤销 / 组合直接调 op.run、route.invoke 也过门', () async {
      bool enabled = false;
      int ran = 0;
      final FushiOp op = _get.bind(
        handler: (OpArgs args) async => ++ran,
        availability: () => enabled
            ? const OpAvailability.available()
            : const OpAvailability.unavailable('module_disabled', 'things'),
      );
      final Matcher refused = throwsA(
        isA<CtlFailure>().having(
          (CtlFailure f) => f.message,
          'message',
          'module_disabled: things',
        ),
      );
      final OpArgs args = OpArgs.direct(
        _get,
        pathArgs: const <String, String>{'id': 'x'},
      );
      await expectLater(op.run(args), refused);
      await expectLater(
        op.route.invoke(
          const CtlCall(
            method: 'GET',
            path: '/api/admin/things/x',
            params: <String, String>{'id': 'x'},
          ),
        ),
        refused,
      );
      expect(ran, 0);
      // 未就绪同理：进程内入口与 HTTP 同一道门。
      enabled = true;
      await expectLater(
        op.run(args, ready: false),
        throwsA(isA<CtlNotReady>()),
      );
      expect(ran, 0);
      expect(await op.run(args), 1);
    });

    test('旧路径：可用性在描述挂到路由上那一刻就生效，不依赖有没有人取过目录', () async {
      bool enabled = false;
      int ran = 0;
      final CtlRoute route = CtlRoute.get(
        '/api/admin/legacy',
        (CtlCall call) async => ++ran,
      );
      OpCatalog.build(
        <CtlRoute>[route],
        <OpDescription>[
          OpDescription(
            id: 'legacy.get',
            method: 'GET',
            pattern: '/api/admin/legacy',
            summary: 'Legacy read.',
            availability: () => enabled
                ? const OpAvailability.available()
                : const OpAvailability.unavailable('module_disabled', 'old'),
          ),
        ],
      );
      // 只走 HTTP，不碰 /api/admin/ops*。
      expect(
        await send(<CtlRoute>[route], _req('GET', '/api/admin/legacy')),
        '422 rejected|module_disabled: old',
      );
      expect(ran, 0);
      enabled = true;
      expect(
        await send(<CtlRoute>[route], _req('GET', '/api/admin/legacy')),
        '200 1',
      );
    });

    test('按调用参数判的可用性：在参数解析之后、处理器之前', () async {
      int ran = 0;
      final FushiOp op = _get.bind(
        handler: (OpArgs args) async => ++ran,
        availabilityFor: (CtlCall call) => call.params['id'] == 'off'
            ? const OpAvailability.unavailable('module_disabled', 'kind')
            : const OpAvailability.available(),
      );
      final List<CtlRoute> routes = <CtlRoute>[op.route];
      expect(
        await send(routes, _req('GET', '/api/admin/things/off')),
        '422 rejected|module_disabled: kind',
      );
      expect(ran, 0);
      expect(await send(routes, _req('GET', '/api/admin/things/on')), '200 1');
      // 建路由时声明过的不许再接一份。
      final CtlRoute declared = CtlRoute.get(
        '/api/admin/declared',
        (CtlCall call) async => null,
        availability: () => const OpAvailability.available(),
      );
      expect(
        () => declared.bindAvailability(() => const OpAvailability.available()),
        throwsStateError,
      );
    });

    test('宿主异常翻译接在路由上：所有调用面拿到同一条 CtlFailure', () async {
      final CtlRoute route =
          CtlRoute.post(
            '/api/admin/write',
            (CtlCall call) async =>
                throw const FormatException('readonly store'),
          )..bindFailureTranslator(
            (Object error) => error is FormatException
                ? const CtlFailure(409, 'readonly', 'storage is read-only')
                : null,
          );
      expect(
        await send(<CtlRoute>[route], _req('POST', '/api/admin/write')),
        '409 readonly|storage is read-only',
      );
      await expectLater(
        route.invoke(const CtlCall(method: 'POST', path: '/api/admin/write')),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.code,
            'code',
            'readonly',
          ),
        ),
      );
    });

    test('各层的异常翻译并列：按接上的顺序问，第一个认得的为准；门与声明不受影响', () async {
      Object? thrown;
      CtlFailure? subsystem(Object error) => error is FormatException
          ? const CtlFailure(409, 'conflict', 'store closed')
          : null;
      CtlFailure? host(Object error) =>
          error is StateError || error is FormatException
          ? const CtlFailure(422, 'rejected', 'read-only')
          : null;
      bool open = true;
      final CtlRoute route =
          CtlRoute.post(
              '/api/admin/layered',
              (CtlCall call) async =>
                  Error.throwWithStackTrace(thrown!, StackTrace.current),
              availability: () => open
                  ? const OpAvailability.available()
                  : const OpAvailability.unavailable(
                      'off',
                      'module off',
                      'module off',
                      (status: 403, error: 'module_off'),
                    ),
            )
            ..bindFailureTranslator(subsystem)
            ..bindFailureTranslator(host)
            // 同一个翻译重复接只算一次。
            ..bindFailureTranslator(subsystem);
      expect(route.translatesWith(subsystem), isTrue);
      expect(route.translatesWith(host), isTrue);
      expect(route.translatesWith((Object _) => null), isFalse);
      const CtlCall call = CtlCall(method: 'POST', path: '/api/admin/layered');
      Matcher code(String c) => throwsA(
        isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', c),
      );
      thrown = const FormatException('closed');
      await expectLater(route.invoke(call), code('conflict'));
      thrown = StateError('readonly');
      await expectLater(route.invoke(call), code('rejected'));
      thrown = ArgumentError('other');
      await expectLater(route.invoke(call), throwsA(isA<ArgumentError>()));
      // 接翻译不重建路由：可用性门照样在。
      open = false;
      await expectLater(route.invoke(call), code('module_off'));
    });

    test('路径怎么对由路由的 paths 声明定：span 按字面，尾斜杠、连续斜杠不等于原路径', () {
      Future<Object?> echo(CtlCall call) async => call.params['id'];
      final CtlRoute loose = CtlRoute.get('/api/admin/things', echo);
      expect(loose.match('/api/admin/things/'), isNotNull);
      final CtlRoute list = CtlRoute(
        'GET',
        '/api/admin/things',
        echo,
        paths: CtlPathStyle.span,
      );
      expect(list.match('/api/admin/things/'), isNull);
      expect(list.match('/api/admin//things'), isNull);
      expect(list.match('/api/admin/things'), isNotNull);
      final CtlRoute one = CtlRoute(
        'GET',
        '/api/admin/things/:id',
        echo,
        paths: CtlPathStyle.span,
      );
      expect(one.match('/api/admin/things/a%20b')?['id'], 'a b');
      // 参数是字面前后缀之间的整段（可以带斜杠），与服务端 admin 表历来的切法一致。
      expect(one.match('/api/admin/things/a/b')?['id'], 'a/b');
      final CtlRoute raw = CtlRoute(
        'DELETE',
        '/api/admin/things/:id',
        echo,
        paths: CtlPathStyle.spanRaw,
      );
      expect(raw.match('/api/admin/things/a%20b')?['id'], 'a%20b');
    });

    test('不可用的两种回包从同一份 OpAvailability 派生：HTTP 直连按短码查表，调用器一律 422', () async {
      const OpAvailability platform = OpAvailability.unavailable(
        'platform_unsupported',
        'windows only',
        '只支持 Windows',
      );
      expect(platform.toDirectFailure().status, 501);
      expect(platform.toDirectFailure().code, 'unsupported');
      expect(platform.toDirectFailure().message, '只支持 Windows');
      expect(platform.toInvokerFailure().status, 422);
      expect(
        platform.toInvokerFailure().message,
        'platform_unsupported: windows only',
      );
      const OpAvailability search = OpAvailability.unavailable(
        'web_search_off',
        'off',
        '已关闭',
      );
      expect(search.toDirectFailure().code, 'web_search_off');
      expect(search.toDirectFailure().status, 422);

      // 参数错误先于不看参数的门（HTTP 直连面）；调用器面上门先于参数。
      final CtlRoute route = CtlRoute.post(
        '/api/admin/gated',
        (CtlCall call) async => 'ran',
        prepare: (CtlCall call) => call.optBool('ok') == true
            ? call
            : throw const CtlFailure.badRequest('ok missing'),
        availability: () => platform,
      );
      const CtlCall bad = CtlCall(method: 'POST', path: '/api/admin/gated');
      await expectLater(
        route.invoke(bad),
        throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 400)),
      );
      await expectLater(
        route.invoke(bad, face: CtlFace.invoker),
        throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 422)),
      );

      // 只列清单的门：HTTP 直连面连求值都不求值（调一次就抛），清单与调用器照常按它判。
      int listingCalls = 0;
      final CtlRoute listed = CtlRoute.get(
        '/api/admin/listed',
        (CtlCall call) async => 'ran',
        listingAvailability: () {
          listingCalls++;
          return const OpAvailability.unavailable('store_restricted', 'dl');
        },
      );
      const CtlCall get = CtlCall(method: 'GET', path: '/api/admin/listed');
      expect(await listed.invoke(get), 'ran');
      expect(listingCalls, 0, reason: '直连面不求值只列清单的门');
      expect(listed.listedAvailability().code, 'store_restricted');
      await expectLater(
        listed.invoke(get, face: CtlFace.invoker),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.message,
            'message',
            'store_restricted: dl',
          ),
        ),
      );
      expect(listingCalls, 2);

      // 两类门都声明时：不看参数的那道先判（清单 / 调用器回它的短码），只列清单的那道
      // 在直连面上照样不调。
      final CtlRoute both = CtlRoute.get(
        '/api/admin/both',
        (CtlCall call) async => 'ran',
        availability: () => const OpAvailability.unavailable('module_disabled'),
        listingAvailability: () => throw StateError('不该在这里被求值'),
      );
      expect(both.listedAvailability().code, 'module_disabled');
      await expectLater(
        both.invoke(const CtlCall(method: 'GET', path: '/api/admin/both')),
        throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 422)),
      );

      // 按调用判的门可以是异步的（查库才知道归哪个模块）。
      final CtlRoute later = CtlRoute.get(
        '/api/admin/later',
        (CtlCall call) async => 'ran',
        availabilityFor: (CtlCall call) async =>
            const OpAvailability.unavailable(
              'module_disabled',
              'manga',
              '漫画模块已关闭',
            ),
      );
      await expectLater(
        later.invoke(const CtlCall(method: 'GET', path: '/api/admin/later')),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.message,
            'message',
            '漫画模块已关闭',
          ),
        ),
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
        await op.route.invoke(call(const <String, Object?>{'count': 1})),
        1,
      );
      // 模型调、这次的参数不需要表态。
      expect(
        await op.route.invoke(
          call(const <String, Object?>{'note': 'n'}, fromModel: true),
        ),
        2,
      );
      // 模型调、需要表态而没给。
      await expectLater(
        op.route.invoke(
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
