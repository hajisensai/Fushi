import 'dart:convert';
import 'dart:isolate';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

const OpParam _key = OpParam.string(
  'key',
  description: 'Thing key.',
  required: true,
  inPath: true,
);
const OpParam _limit = OpParam.integer('limit', description: 'Max rows.');
const OpParam _flag = OpParam.boolean('deep', description: 'Deep.');
const OpParam _mode = OpParam.string(
  'mode',
  description: 'Mode.',
  enumValues: <String>['a', 'b'],
);
const OpParam _tags = OpParam.stringList('tags', description: 'Tags.');
const OpParam _link = OpParam.remoteUrl(
  'link',
  description: 'Fetched.',
  httpOnly: true,
);

const OpSpec _get = OpSpec(
  id: 'thing.get',
  method: 'GET',
  pattern: '/api/admin/things/:key',
  summary: 'Get a thing.',
  params: <OpParam>[_key, _limit, _flag, _mode, _tags],
);

const OpSpec _fetch = OpSpec(
  id: 'thing.fetch',
  method: 'POST',
  pattern: '/api/admin/things/:key/fetch',
  summary: 'Fetch a thing from an address.',
  risk: OpRisk.irreversible,
  params: <OpParam>[_key, _link],
);

Matcher _bad(String message) => throwsA(
  isA<CtlFailure>()
      .having((CtlFailure f) => f.status, 'status', 400)
      .having((CtlFailure f) => f.message, 'message', message),
);

const OpParam _gateParam = OpParam.userGate(
  'confirm',
  description: 'User agreed.',
);

const OpSpec _gated = OpSpec(
  id: 'thing.wipe',
  method: 'POST',
  pattern: '/api/admin/things/wipe',
  summary: 'Wipe things.',
  risk: OpRisk.irreversible,
  params: <OpParam>[_gateParam],
);

void main() {
  group('OpArgs.parse（所有调用面同一个口径：进实现之前全部校验完）', () {
    CtlCall get(Map<String, String> query, {Map<String, Object?>? body}) =>
        CtlCall(
          method: 'GET',
          path: '/api/admin/things/k',
          params: const <String, String>{'key': 'k'},
          query: query,
          body: body ?? const <String, Object?>{},
        );
    OpArgs parse(CtlCall call) => OpArgs.parse(_get, call, typedHandler: true);

    test('GET 的 query 值按声明类型转换；body 优先于 query', () {
      final OpArgs args = parse(
        const CtlCall(
          method: 'GET',
          path: '/api/admin/things/k%201',
          params: <String, String>{'key': 'k 1'},
          query: <String, String>{
            'limit': '12',
            'deep': 'yes',
            'mode': 'b',
            'tags': ' x ',
          },
        ),
      );
      expect(args.requiredText(_key), 'k 1');
      expect(args.integer(_limit), 12);
      expect(args.boolean(_flag), isTrue);
      expect(args.text(_mode), 'b');
      expect(args.strings(_tags), <String>['x']);
      final OpArgs bodyFirst = parse(
        get(
          <String, String>{'limit': '1'},
          body: <String, Object?>{'limit': 2},
        ),
      );
      expect(bodyFirst.integer(_limit), 2);
    });

    test('类型 / 枚举 / 必填 / 未知参数在 parse 当场 400；小数不截断', () {
      expect(
        () => parse(get(<String, String>{'limit': 'x'})),
        _bad('limit 必须是整数'),
      );
      expect(
        () => parse(
          get(const <String, String>{}, body: <String, Object?>{'limit': 1.5}),
        ),
        _bad('limit 必须是整数'),
      );
      expect(
        () => parse(get(<String, String>{'limit': '1.5'})),
        _bad('limit 必须是整数'),
      );
      // 2.0 是整数。
      expect(
        parse(
          get(const <String, String>{}, body: <String, Object?>{'limit': 2.0}),
        ).integer(_limit),
        2,
      );
      expect(
        () => parse(get(<String, String>{'mode': 'c'})),
        _bad('mode 只能是 a / b'),
      );
      expect(
        () => parse(const CtlCall(method: 'GET', path: '/api/admin/things/')),
        _bad('key 缺失'),
      );
      expect(
        () => parse(get(<String, String>{'extra': '1'})),
        _bad('未知参数：extra'),
      );
    });

    test('字符串参数空白 = 没给：可选的读成 null，必填的在 parse 回「缺失」', () {
      final OpArgs blank = parse(get(<String, String>{'mode': '  '}));
      expect(blank.text(_mode), isNull);
      expect(
        () => parse(
          const CtlCall(
            method: 'GET',
            path: '/api/admin/things/%20',
            params: <String, String>{'key': ' '},
          ),
        ),
        _bad('key 缺失'),
      );
    });

    test('旧路径的实现自己读 body：空白照旧按枚举判、必填的空白不在这里拒', () {
      OpArgs legacy(CtlCall call) =>
          OpArgs.parse(_get, call, typedHandler: false);
      expect(
        () => legacy(get(<String, String>{'mode': '  '})),
        _bad('mode 只能是 a / b'),
      );
      expect(
        legacy(
          const CtlCall(
            method: 'GET',
            path: '/api/admin/things/%20',
            params: <String, String>{'key': ' '},
          ),
        ).params['key'],
        ' ',
      );
    });

    test('数字下限在 parse 查', () {
      const OpParam positive = OpParam.integer(
        'limit',
        description: 'n',
        min: 1,
      );
      const OpParam nonNegative = OpParam.integer(
        'offset',
        description: 'n',
        min: 0,
      );
      const OpParam atLeastFive = OpParam.integer(
        'size',
        description: 'n',
        min: 5,
      );
      const OpSpec spec = OpSpec(
        id: 'thing.page',
        method: 'GET',
        pattern: '/api/admin/page',
        summary: 'Page.',
        params: <OpParam>[positive, nonNegative, atLeastFive],
      );
      OpArgs page(Map<String, Object?> body) => OpArgs.parse(
        spec,
        CtlCall(method: 'GET', path: '/api/admin/page', body: body),
        typedHandler: true,
      );
      expect(() => page(<String, Object?>{'limit': 0}), _bad('limit 必须为正'));
      expect(() => page(<String, Object?>{'offset': -1}), _bad('offset 不能为负'));
      expect(() => page(<String, Object?>{'size': 4}), _bad('size 不能小于 5'));
      // 非有限数（HTTP body 里的 1e999 解出来是 Infinity）是参数错误，不是内部错误。
      expect(
        () => page(<String, Object?>{'limit': double.infinity}),
        _bad('limit 必须是整数'),
      );
      expect(
        () => page(<String, Object?>{'limit': double.nan}),
        _bad('limit 必须是整数'),
      );
      expect(
        () => page(<String, Object?>{'limit': jsonDecode('1e999')}),
        _bad('limit 必须是整数'),
      );
      expect(
        () => coerceOpParam(
          const OpParam.number('ratio', description: 'r'),
          double.infinity,
        ),
        _bad('ratio 必须是数字'),
      );
      final OpArgs ok = page(<String, Object?>{
        'limit': 1,
        'offset': 0,
        'size': 5,
      });
      expect(ok.integer(positive), 1);
      expect(ok.integer(nonNegative), 0);
      expect(
        () => validateOpSpec(
          const OpSpec(
            id: 'thing.bad',
            method: 'GET',
            pattern: '/api/admin/bad',
            summary: 'Bad.',
            params: <OpParam>[
              OpParam('name', OpParamType.string, description: 'n', min: 1),
            ],
          ),
        ),
        throwsArgumentError,
      );
    });

    test('httpOnly 在 parse 查，文案一律带参数名；空白是没给', () {
      OpArgs fetch(Object? link) => OpArgs.parse(
        _fetch,
        CtlCall(
          method: 'POST',
          path: '/api/admin/things/k/fetch',
          params: const <String, String>{'key': 'k'},
          body: <String, Object?>{'link': link},
        ),
        typedHandler: true,
      );
      expect(
        () => fetch(' file:///etc/passwd '),
        _bad('link 只认 http(s) 地址：file:///etc/passwd'),
      );
      expect(fetch('  ').text(_link), isNull);
      expect(fetch(' https://a.example/x ').text(_link), 'https://a.example/x');
    });

    test('取值传了别的操作的参数对象 / 类型不对 / 读法不对是编程错误', () {
      final OpArgs args = OpArgs.direct(
        _get,
        pathArgs: const <String, String>{'key': 'k'},
      );
      expect(() => args.text(_link), throwsStateError);
      expect(() => args.integer(_mode), throwsStateError);
      // 非必填参数不许用 requiredText 读（那会把「没给」变成实现里的空指针）。
      expect(() => args.requiredText(_mode), throwsStateError);
      // 表态参数实现读不到。
      expect(
        () => OpArgs.direct(
          _gated,
          body: const <String, Object?>{'confirm': true},
        ).boolean(_gateParam),
        throwsStateError,
      );
    });
  });

  group('表态参数由分发器在调实现之前判（FushiOp.run）', () {
    CtlCall call({bool? confirm}) => CtlCall(
      method: 'POST',
      path: '/api/admin/things/wipe',
      body: <String, Object?>{'confirm': ?confirm},
    );
    CtlFailure refusal() =>
        const CtlFailure(400, 'consent_required', 'ask the user');
    final Matcher refused = throwsA(
      isA<CtlFailure>().having(
        (CtlFailure f) => f.code,
        'code',
        'consent_required',
      ),
    );

    test('需要表态而没给：HTTP 与进程内都在调实现之前拒绝，实现没被执行', () async {
      int ran = 0;
      final FushiOp op = _gated.bind(
        handler: (OpArgs args) async => ++ran,
        gates: <OpParam, OpGateRule>{_gateParam: OpGateRule(refusal: refusal)},
      );
      await expectLater(op.route.invoke(call()), refused);
      await expectLater(op.route.invoke(call(confirm: false)), refused);
      final OpInvoker invoker = OpInvoker(
        OpCatalog.build(<CtlRoute>[op.route], const <OpDescription>[]),
      );
      await expectLater(
        invoker.invoke('thing.wipe', const <String, Object?>{}),
        refused,
      );
      expect(ran, 0);
      expect(await op.route.invoke(call(confirm: true)), 1);
      final OpInvocation invoked = await invoker.invoke(
        'thing.wipe',
        const <String, Object?>{},
        grantedGates: const <String>{'confirm'},
      );
      expect(invoked.result, 2);
    });

    test('规则说不需要（已有长期同意）时不看表态参数；表态后先做完 onGranted 再调实现', () async {
      bool standing = false;
      final List<String> order = <String>[];
      final FushiOp op = _gated.bind(
        handler: (OpArgs args) async {
          order.add('run');
          return 'done';
        },
        gates: <OpParam, OpGateRule>{
          _gateParam: OpGateRule(
            needed: () => !standing,
            refusal: refusal,
            onGranted: () async {
              order.add('granted');
              standing = true;
            },
          ),
        },
      );
      await expectLater(op.route.invoke(call()), refused);
      expect(order, isEmpty);
      expect(await op.route.invoke(call(confirm: true)), 'done');
      expect(order, <String>['granted', 'run']);
      // 同意已记下：之后不带表态参数也放行，不再记一次。
      expect(await op.route.invoke(call()), 'done');
      expect(order, <String>['granted', 'run', 'run']);
    });

    test('参数错误的 400 先于表态拒绝', () async {
      final FushiOp op = _gated.bind(
        handler: (OpArgs args) async => null,
        gates: <OpParam, OpGateRule>{_gateParam: OpGateRule(refusal: refusal)},
      );
      await expectLater(
        op.route.invoke(
          const CtlCall(
            method: 'POST',
            path: '/api/admin/things/wipe',
            body: <String, Object?>{'stray': 1},
          ),
        ),
        _bad('未知参数：stray'),
      );
    });

    test('每个表态参数都要有规则；规则不能挂在别的参数上（构造时炸）', () {
      expect(
        () => _gated.bind(handler: (OpArgs args) async => null),
        throwsArgumentError,
      );
      expect(
        () => _get.bind(
          handler: (OpArgs args) async => null,
          gates: <OpParam, OpGateRule>{_flag: OpGateRule(refusal: refusal)},
        ),
        throwsArgumentError,
      );
    });

    test('按别的操作的声明解析的参数不许拿来执行', () async {
      final FushiOp op = _gated.bind(
        handler: (OpArgs args) async => null,
        gates: <OpParam, OpGateRule>{_gateParam: OpGateRule(refusal: refusal)},
      );
      await expectLater(
        op.run(
          OpArgs.direct(_get, pathArgs: const <String, String>{'key': 'k'}),
        ),
        throwsStateError,
      );
    });
  });

  group('longRunning 必须带 taskStatus（构造期，app 与服务端目录同一条）', () {
    const OpSpec job = OpSpec(
      id: 'thing.rebuild',
      method: 'POST',
      pattern: '/api/admin/things/rebuild',
      summary: 'Rebuild things in the background.',
      risk: OpRisk.irreversible,
      longRunning: true,
    );
    Future<OpTaskStatus> status(String taskId) async =>
        const OpTaskStatus(terminal: true, succeeded: true);

    test('OpSpec 来路', () {
      expect(
        () => job.bind(handler: (OpArgs args) async => null),
        throwsArgumentError,
      );
      expect(
        job
            .bind(handler: (OpArgs args) async => null, taskStatus: status)
            .longRunning,
        isTrue,
      );
    });

    test('旧描述来路', () {
      final CtlRoute route = CtlRoute.post(
        '/api/admin/things/rebuild',
        (CtlCall call) async => null,
      );
      OpDescription describe({
        Future<OpTaskStatus> Function(String taskId)? taskStatus,
      }) => OpDescription(
        id: 'thing.rebuild',
        method: 'POST',
        pattern: '/api/admin/things/rebuild',
        summary: 'Rebuild things in the background.',
        risk: OpRisk.irreversible,
        longRunning: true,
        taskStatus: taskStatus,
      );
      expect(() => describe().bind(route), throwsArgumentError);
      expect(describe(taskStatus: status).bind(route).longRunning, isTrue);
    });
  });

  group('OpTaskWatcher', () {
    const OpSpec job = OpSpec(
      id: 'thing.rebuild',
      method: 'POST',
      pattern: '/api/admin/things/rebuild',
      summary: 'Rebuild things in the background.',
      risk: OpRisk.irreversible,
      longRunning: true,
    );

    test('按结果里的任务 id 轮询到结束再通知一次；没有任务 id 不盯', () async {
      int reads = 0;
      final FushiOp op = job.bind(
        handler: (OpArgs args) async => null,
        taskStatus: (String taskId) async {
          reads++;
          if (reads == 1) throw StateError('transient');
          return OpTaskStatus(
            terminal: reads >= 3,
            succeeded: true,
            summary: 'job $taskId',
          );
        },
      );
      final OpTaskWatcher watcher = OpTaskWatcher(
        opOf: (String _) => null,
        pollInterval: const Duration(milliseconds: 1),
      );
      final List<String> finished = <String>[];
      watcher.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add('$sessionId $opId $taskId ${status.summary}');
      expect(watcher.track('s1', op, const <String, Object?>{}), isNull);
      expect(
        watcher.track('s1', op, const <String, Object?>{'jobId': 'j7'}),
        'j7',
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(finished, <String>['s1 thing.rebuild j7 job j7']);
      expect(reads, 3);
    });

    test('状态路由报 404 当失败结束；dispose 后不再通知', () async {
      final FushiOp gone = job.bind(
        handler: (OpArgs args) async => null,
        taskStatus: (String taskId) async =>
            throw CtlFailure.notFound('job $taskId is gone'),
      );
      final OpTaskWatcher watcher = OpTaskWatcher(
        opOf: (String _) => null,
        pollInterval: const Duration(milliseconds: 1),
      );
      final List<OpTaskStatus> finished = <OpTaskStatus>[];
      watcher.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add(status);
      watcher.track('s1', gone, const <String, Object?>{'taskId': 't1'});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(finished.single.terminal, isTrue);
      expect(finished.single.succeeded, isFalse);
      expect(finished.single.summary, 'job t1 is gone');
      watcher.dispose();
      watcher.track('s1', gone, const <String, Object?>{'taskId': 't2'});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(finished, hasLength(1));
    });

    test('rewatch：按存档里的 (会话, 操作, 任务) 立刻读一次；结束 / 404 / 操作已不在目录都有终态', () async {
      final Map<String, OpTaskStatus?> table = <String, OpTaskStatus?>{
        'done': const OpTaskStatus(
          terminal: true,
          succeeded: true,
          summary: 'finished while nobody watched',
        ),
        'gone': null,
      };
      final FushiOp op = job.bind(
        handler: (OpArgs args) async => null,
        taskStatus: (String taskId) async =>
            table[taskId] ?? (throw CtlFailure.notFound('no task $taskId')),
      );
      // 轮询间隔一小时：能通知就说明第一次读数不等间隔。
      final OpTaskWatcher watcher = OpTaskWatcher(
        opOf: (String id) => id == op.id ? op : null,
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(watcher.dispose);
      final List<String> finished = <String>[];
      watcher.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add(
                '$sessionId $opId $taskId ${status.succeeded} '
                '${status.summary}',
              );
      watcher.rewatch('s1', 'thing.rebuild', 'done');
      expect(finished, isEmpty, reason: '通知一律异步发出');
      watcher.rewatch('s1', 'thing.rebuild', 'gone');
      watcher.rewatch('s1', 'thing.removed', 't9');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(finished, <String>[
        's1 thing.rebuild done true finished while nobody watched',
        's1 thing.rebuild gone false no task gone',
        's1 thing.removed t9 false '
            'operation thing.removed can no longer report task t9',
      ]);
      expect(watcher.watchCount, 0);
    });

    test('同一场会话的同一个任务只有一条轮询；release 只停那一场，之后能重新盯', () async {
      final Map<String, int> reads = <String, int>{};
      bool terminal = false;
      final FushiOp op = job.bind(
        handler: (OpArgs args) async => null,
        taskStatus: (String taskId) async {
          reads[taskId] = (reads[taskId] ?? 0) + 1;
          return OpTaskStatus(terminal: terminal, succeeded: true);
        },
      );
      final OpTaskWatcher watcher = OpTaskWatcher(
        opOf: (String id) => id == op.id ? op : null,
        pollInterval: const Duration(milliseconds: 20),
      );
      addTearDown(watcher.dispose);
      final List<String> finished = <String>[];
      watcher.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add('$sessionId $taskId');

      // 正常盯着时又 rewatch（续接两次也是这条）：不开第二条轮询。
      watcher.track('s1', op, const <String, Object?>{'taskId': 'a'});
      watcher.rewatch('s1', op.id, 'a');
      watcher.rewatch('s1', op.id, 'a');
      watcher.track('s1', op, const <String, Object?>{'taskId': 'a'});
      // 另一场会话的同名任务是另一条。
      watcher.rewatch('s2', op.id, 'b');
      expect(watcher.watchCount, 2);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reads, <String, int>{
        'b': 1,
      }, reason: 'a 那条是 track 起的，先等一拍；多出来的 rewatch 没有立刻读');

      // s1 离开内存：它的轮询停下，s2 的照常。
      watcher.release('s1');
      expect(watcher.watchCount, 1);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(reads['a'], isNull, reason: 'release 之后不再读状态');
      expect(reads['b'], greaterThan(1));

      // 读回来重新盯：立刻读一次，任务结束后只通知一次。
      terminal = true;
      watcher.rewatch('s1', op.id, 'a');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(reads['a'], 1);
      expect(finished..sort(), <String>['s1 a', 's2 b']);
      expect(watcher.watchCount, 0);

      // dispose 之后：既不盯也不通知。
      watcher.dispose();
      final int before = reads['a']!;
      watcher.rewatch('s1', op.id, 'a');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(reads['a'], before);
      expect(finished, hasLength(2));
    });

    test('同一场会话里两个操作的同名任务各有一条轮询（任务 id 只在各自的登记表里唯一）', () async {
      // 同一本书的标注与生成：任务 id 都是书的键，状态读的是两张表。
      const OpSpec other = OpSpec(
        id: 'thing.render',
        method: 'POST',
        pattern: '/api/admin/things/render',
        summary: 'Render things in the background.',
        risk: OpRisk.irreversible,
        longRunning: true,
      );
      final List<String> reads = <String>[];
      final Set<String> finishedOps = <String>{};
      FushiOp bind(OpSpec spec) => spec.bind(
        handler: (OpArgs args) async => null,
        taskStatus: (String taskId) async {
          reads.add('${spec.id} $taskId');
          return OpTaskStatus(
            terminal: finishedOps.contains(spec.id),
            succeeded: true,
            summary: '${spec.id} finished',
          );
        },
      );
      final FushiOp rebuild = bind(job);
      final FushiOp render = bind(other);
      final OpTaskWatcher watcher = OpTaskWatcher(
        opOf: (String id) =>
            <String, FushiOp>{rebuild.id: rebuild, render.id: render}[id],
        pollInterval: const Duration(milliseconds: 5),
      );
      addTearDown(watcher.dispose);
      final List<String> finished = <String>[];
      watcher.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add('$opId $taskId ${status.summary}');

      const Map<String, Object?> result = <String, Object?>{'taskId': 'book:1'};
      watcher.track('s1', rebuild, result);
      watcher.track('s1', render, result);
      expect(watcher.watchCount, 2);
      // 续接时也是按（操作, 任务）认：两条都已在盯，不多开。
      watcher.rewatch('s1', rebuild.id, 'book:1');
      watcher.rewatch('s1', render.id, 'book:1');
      expect(watcher.watchCount, 2);

      finishedOps.add(render.id);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(finished, <String>['thing.render book:1 thing.render finished']);
      expect(watcher.watchCount, 1, reason: '另一个操作的同名任务还在盯');
      expect(reads, contains('thing.rebuild book:1'));

      finishedOps.add(rebuild.id);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(finished, <String>[
        'thing.render book:1 thing.render finished',
        'thing.rebuild book:1 thing.rebuild finished',
      ]);
      expect(watcher.watchCount, 0);
    });

    test('盯满 maxWatch 还没结束：按超时结束并通知一次（带最后一次读数），不静默停盯', () async {
      DateTime now = DateTime.utc(2026, 11, 29);
      int reads = 0;
      final FushiOp op = job.bind(
        handler: (OpArgs args) async => null,
        taskStatus: (String taskId) async {
          reads++;
          // 每读一次过去 40 分钟。
          now = now.add(const Duration(minutes: 40));
          return const OpTaskStatus(
            terminal: false,
            summary: 'rebuild 12/90',
            data: <String, Object?>{'done': 12},
          );
        },
      );
      final OpTaskWatcher watcher = OpTaskWatcher(
        opOf: (String id) => id == op.id ? op : null,
        clock: () => now,
        pollInterval: const Duration(milliseconds: 1),
        maxWatch: const Duration(hours: 2),
      );
      addTearDown(watcher.dispose);
      final List<OpTaskStatus> finished = <OpTaskStatus>[];
      watcher.onFinished =
          (String sessionId, String opId, String taskId, OpTaskStatus status) =>
              finished.add(status);
      watcher.track('s1', op, const <String, Object?>{'taskId': 'slow'});
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(reads, 3, reason: '40 分钟一次，2 小时内读 3 次');
      expect(finished, hasLength(1));
      expect(finished.single.terminal, isTrue);
      expect(finished.single.succeeded, isFalse);
      expect(
        finished.single.summary,
        'task slow was still running after 120 min; stopped watching it '
        '(last status: rebuild 12/90)',
      );
      expect(finished.single.data, <String, Object?>{'done': 12});
      expect(watcher.watchCount, 0);

      // 超时前会话离开内存：不通知（下次续接重新盯）。
      now = DateTime.utc(2026, 11, 29);
      watcher.track('s2', op, const <String, Object?>{'taskId': 'slow'});
      watcher.release('s2');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(finished, hasLength(1));
    });
  });

  group('ProcessLocalId / ProcessLocalTable（进程内对象对外发的 id）', () {
    test('带本进程的纪元；同一进程里不重号，前缀只是种类', () {
      final ProcessLocalTable<String> tasks = ProcessLocalTable<String>('t');
      final String a = tasks.put('a').value;
      final String b = tasks.put('b').value;
      final String c = ProcessLocalTable<String>('vj').put('c').value;
      expect(<String>{a, b, c}, hasLength(3));
      expect(processLocalEpoch, matches(RegExp(r'^[0-9a-z]{8}$')));
      expect(a, startsWith('t-$processLocalEpoch-'));
      expect(c, startsWith('vj-$processLocalEpoch-'));
      // 各登记表共用一条序号：不同种类之间也不重。
      expect(
        <String>{a, b, c}.map((String id) => id.split('-').last).toSet(),
        hasLength(3),
      );
    });

    test('ProcessLocalId：按值相等，matches 认进程外带回来的字符串（两端空白不算）', () {
      final ProcessLocalTable<String> works = ProcessLocalTable<String>('vw');
      final ProcessLocalId id = works.put('a');
      expect(id.toString(), id.value);
      expect(id.matches(' ${id.value} '), isTrue);
      expect(id.matches('vw1'), isFalse);
      expect(id == works.put('b'), isFalse);
      expect(<ProcessLocalId>{id, id}, hasLength(1));
    });

    test('ProcessLocalTable：登记时发号，按字符串取回；别的表 / 旧形状的 id 查不到', () {
      final ProcessLocalTable<String> table = ProcessLocalTable<String>(
        'r',
        capacity: 2,
      );
      final ProcessLocalId a = table.put('a');
      final ProcessLocalId b = table.put('b');
      expect(a.value, startsWith('r-$processLocalEpoch-'));
      expect(table[' ${a.value} '], 'a');
      final ProcessLocalId c = table.put('c');
      expect(table[a.value], isNull, reason: '超出容量丢最早登记的');
      expect(table[b.value], 'b');
      expect(table.length, 2);
      expect(table.values, <String>['b', 'c']);
      expect(table.take(b.value), 'b');
      expect(table[b.value], isNull, reason: '取走的回执不能再取第二次');
      // 把自己的 id 记在身上的对象：id 由表发，造对象时拿到。
      final ProcessLocalTable<({ProcessLocalId id, String name})> jobs =
          ProcessLocalTable<({ProcessLocalId id, String name})>('job');
      final ({ProcessLocalId id, String name}) job = jobs.add(
        (ProcessLocalId id) => (id: id, name: 'scan'),
      );
      expect(job.id.value, startsWith('job-$processLocalEpoch-'));
      expect(jobs[job.id.value], job);
      expect(table[job.id.value], isNull, reason: '别的表发的 id');
      // 重启后的新表（= 另一张空表）：旧 id、计数器时代的 id、没登记过的 id 都查不到，
      // 不会落到新表的第一条上。
      final ProcessLocalTable<String> restarted = ProcessLocalTable<String>(
        'r',
      );
      final ProcessLocalId first = restarted.put('other');
      expect(restarted['r1'], isNull);
      expect(restarted[a.value], isNull);
      expect(restarted[c.value], isNull);
      expect(restarted.remove(a), isFalse);
      expect(restarted.remove(first), isTrue);
      expect(restarted.length, 0);
    });

    test('淘汰策略在表上：在跑的不计不淘汰、按时间过期、每条可换种类前缀、按身份取 id', () {
      // 任务表：已结束的最多留 2 条，在跑的不计数、不淘汰；结束后 prune 才清。
      final ProcessLocalTable<List<String>> tasks =
          ProcessLocalTable<List<String>>(
            'task',
            capacity: 2,
            evictable: (List<String> task) => task.first == 'done',
          );
      final List<String> running = <String>['running'];
      final ProcessLocalId runningId = tasks.put(running);
      final List<ProcessLocalId> finished = <ProcessLocalId>[
        for (int i = 0; i < 3; i++) tasks.put(<String>['done']),
      ];
      expect(tasks[runningId.value], same(running));
      expect(tasks[finished[0].value], isNull, reason: '已结束的超出 2 条，丢最早的');
      expect(tasks.length, 3);
      running[0] = 'done';
      expect(tasks.length, 3, reason: '可淘汰性变了要持有方调 prune');
      tasks.prune();
      expect(tasks.length, 2);
      expect(tasks[runningId.value], isNull, reason: '它结束了，又是最早登记的');
      expect(tasks[finished[1].value], isNotNull);
      tasks.removeWhere((List<String> task) => task.first == 'done');
      expect(tasks.length, 0);

      // 按时间过期：登记满 maxAge 的条目查不到，也不计入 length / values。
      DateTime now = DateTime.utc(2026, 11, 29, 12);
      final ProcessLocalTable<String> results = ProcessLocalTable<String>(
        'r',
        maxAge: const Duration(minutes: 30),
        clock: () => now,
      );
      final ProcessLocalId old = results.put('old');
      now = now.add(const Duration(minutes: 20));
      final ProcessLocalId fresh = results.put('fresh');
      now = now.add(const Duration(minutes: 11));
      expect(results[old.value], isNull, reason: '31 分钟前登记的过期了');
      expect(results[fresh.value], 'fresh');
      expect(results.values, <String>['fresh']);
      expect(results.take(old.value), isNull);
      now = now.add(const Duration(minutes: 30));
      expect(results.length, 0);

      // 每条可以换种类前缀（一张任务表里放几种任务），纪元与序号照旧。
      final ProcessLocalId attach = results.put('x', kind: 'attach');
      expect(attach.value, startsWith('attach-$processLocalEpoch-'));
      expect(results[attach.value], 'x');

      // 按身份取 id：同一个对象多次问到同一个 id，另一个对象是另一个 id。
      final ProcessLocalTable<Object> pending = ProcessLocalTable<Object>(
        'sc',
        capacity: 2,
      );
      final Object first = Object();
      final Object second = Object();
      final ProcessLocalId firstId = pending.idOf(first);
      expect(pending.idOf(first), firstId);
      expect(pending.idOf(second), isNot(firstId));
      expect(pending[firstId.value], same(first));
      pending.idOf(Object());
      expect(pending[firstId.value], isNull, reason: '超出容量的旧项对不上了');
      expect(pending.idOf(first), isNot(firstId), reason: '再问是重新登记的新 id');
    });

    test('另一个进程（isolate）的纪元不同：旧进程发出的 id 在新进程里造不出来', () async {
      final String other = await Isolate.run(() => processLocalEpoch);
      expect(other, isNot(processLocalEpoch));
    });
  });

  group('构造期约束', () {
    FushiOp bind(OpSpec spec) =>
        spec.bind(handler: (OpArgs args) async => null);

    test('remoteUrl 参数的操作必须先确认', () {
      const OpSpec bad = OpSpec(
        id: 'thing.peek',
        method: 'GET',
        pattern: '/api/admin/peek',
        summary: 'Peek.',
        params: <OpParam>[_link],
      );
      expect(() => bind(bad), throwsArgumentError);
      expect(bind(_fetch).spec.needsConfirmation, isTrue);
    });

    test('writePath 参数（调用方指定的本机写出位置）的操作必须先确认', () {
      const OpParam to = OpParam.writePath(
        'to',
        description: 'Where to write.',
      );
      OpSpec export({bool confirm = false}) => OpSpec(
        id: 'thing.export',
        method: 'POST',
        pattern: '/api/admin/export',
        summary: 'Export.',
        risk: OpRisk.write,
        confirm: confirm,
        params: const <OpParam>[to],
      );
      expect(() => validateOpSpec(export()), throwsArgumentError);
      expect(() => validateOpSpec(export(confirm: true)), returnsNormally);
      expect(export(confirm: true).needsConfirmation, isTrue);
    });

    test('execTarget 参数（决定 app 之后启动什么程序）的操作必须先确认', () {
      OpSpec link({bool confirm = false}) => OpSpec(
        id: 'thing.link',
        method: 'POST',
        pattern: '/api/admin/link',
        summary: 'Link.',
        risk: OpRisk.write,
        confirm: confirm,
        params: const <OpParam>[
          OpParam.execTarget('dir', description: 'Absolute program folder.'),
        ],
      );
      expect(() => validateOpSpec(link()), throwsArgumentError);
      expect(() => validateOpSpec(link(confirm: true)), returnsNormally);
    });

    test('程序 / 命令 / 启动参数类名字留在 plain：拒（BUG-6457）', () {
      OpSpec withParam(OpParam param) => OpSpec(
        id: 'thing.set',
        method: 'POST',
        pattern: '/api/admin/set',
        summary: 'Set.',
        risk: OpRisk.write,
        params: <OpParam>[param],
      );
      for (final String name in <String>[
        'command',
        'launchArgs',
        'program',
        'mpvConf',
        'startScript',
      ]) {
        expect(
          () =>
              validateOpSpec(withParam(OpParam.string(name, description: 'x'))),
          throwsArgumentError,
          reason: name,
        );
      }
      for (final String name in <String>['conflict', 'describe', 'scripted']) {
        expect(
          () =>
              validateOpSpec(withParam(OpParam.string(name, description: 'x'))),
          returnsNormally,
          reason: name,
        );
      }
    });

    test('网络共享路径的各种写法都认得出，本机路径放行', () {
      for (final String share in <String>[
        r'\\nas\share',
        '//nas/share',
        r'  \/nas\share',
        r'\\?\UNC\nas\share',
        r'\??\UNC\nas\share',
      ]) {
        expect(networkShareNotForModel(share), isNotNull, reason: share);
      }
      for (final String local in <String>[
        r'D:\Games\a.exe',
        '/opt/game/run',
        '-fullscreen --lang=ja',
      ]) {
        expect(networkShareNotForModel(local), isNull, reason: local);
      }
    });

    test('旧名与别的参数的正式名 / 旧名撞名：bind 抛错', () {
      OpSpec withParams(List<OpParam> params) => OpSpec(
        id: 'thing.peek',
        method: 'GET',
        pattern: '/api/admin/peek',
        summary: 'Peek.',
        params: params,
      );
      expect(
        () => bind(
          withParams(<OpParam>[
            OpParam.string('a', description: 'x', legacyNames: <String>['b']),
            OpParam.string('b', description: 'x'),
          ]),
        ),
        throwsArgumentError,
      );
      expect(
        () => bind(
          withParams(<OpParam>[
            OpParam.string('a', description: 'x', legacyNames: <String>['old']),
            OpParam.string('b', description: 'x', legacyNames: <String>['old']),
          ]),
        ),
        throwsArgumentError,
      );
      expect(
        () => bind(
          withParams(<OpParam>[
            OpParam.string('a', description: 'x', legacyNames: <String>['a']),
          ]),
        ),
        throwsArgumentError,
      );
      expect(
        bind(
          withParams(<OpParam>[
            OpParam.string('a', description: 'x', legacyNames: <String>['old']),
            OpParam.string('b', description: 'x'),
          ]),
        ).spec.params.length,
        2,
      );
    });

    test('撞名在每个登记入口与每次解析都拒绝：bindRoute / bindRaw / OpArgs.parse', () {
      const List<OpParam> clashing = <OpParam>[
        OpParam.string('a', description: 'x', legacyNames: <String>['b']),
        OpParam.string('b', description: 'x'),
      ];
      const OpSpec json = OpSpec(
        id: 'thing.peek',
        method: 'GET',
        pattern: '/api/admin/peek',
        summary: 'Peek.',
        params: clashing,
      );
      const OpSpec raw = OpSpec.raw(
        id: 'thing.raw',
        method: 'GET',
        pattern: '/api/admin/raw',
        summary: 'Raw.',
        params: clashing,
      );
      expect(
        () => json.bindRoute((CtlCall call) async => null),
        throwsArgumentError,
      );
      expect(
        () => raw.bindRaw(
          (shelf.Request request, Map<String, String> params) async =>
              throw StateError('unused'),
        ),
        throwsArgumentError,
      );
      // 绕过登记直接解析也建不出静默覆盖的映射：索引只有 opParamsByWireName 一处。
      expect(
        () => OpArgs.parse(
          json,
          CtlCall(
            method: 'GET',
            path: '/api/admin/peek',
            body: const <String, Object?>{'b': 'v'},
          ),
          typedHandler: true,
        ),
        throwsArgumentError,
      );
      // 旧名撞到 inPath 参数的正式名同样算撞名。
      expect(
        () => opParamsByWireName(
          const OpSpec(
            id: 'thing.get',
            method: 'GET',
            pattern: '/api/admin/things/:id',
            summary: 'Get.',
            params: <OpParam>[
              OpParam.string('id', description: 'x', inPath: true),
              OpParam.string(
                'q',
                description: 'x',
                legacyNames: <String>['id'],
              ),
            ],
          ),
        ),
        throwsArgumentError,
      );
    });

    test('名字是地址类的参数必须显式选语义角色（默认拒绝）', () {
      for (final String name in <String>[
        'url',
        'coverUrl',
        'link',
        'links',
        'endpoint',
        'magnet',
        'href',
        'host',
        'serverAddress',
      ]) {
        expect(
          () => bind(
            OpSpec(
              id: 'thing.peek',
              method: 'GET',
              pattern: '/api/admin/peek',
              summary: 'Peek.',
              params: <OpParam>[OpParam.string(name, description: 'x')],
            ),
          ),
          throwsArgumentError,
          reason: name,
        );
        expect(
          () => bind(
            OpSpec(
              id: 'thing.peek',
              method: 'GET',
              pattern: '/api/admin/peek',
              summary: 'Peek.',
              params: <OpParam>[OpParam.stringList(name, description: 'x')],
            ),
          ),
          throwsArgumentError,
          reason: '$name（数组）',
        );
        // 选了角色就行：不请求的地址不必确认。
        for (final OpParam ok in <OpParam>[
          OpParam.fixedHostUrl(name, description: 'x'),
          OpParam.storedAddress(name, description: 'x'),
          OpParam.entityRef(name, description: 'x'),
        ]) {
          bind(
            OpSpec(
              id: 'thing.peek',
              method: 'GET',
              pattern: '/api/admin/peek',
              summary: 'Peek.',
              params: <OpParam>[ok],
            ),
          );
        }
      }
      // 旧描述（OpDescription）走同一组校验。
      expect(
        () => const OpDescription(
          id: 'thing.peek',
          method: 'GET',
          pattern: '/api/admin/peek',
          summary: 'Peek.',
          params: <OpParam>[OpParam.string('url', description: 'x')],
        ).bind(CtlRoute.get('/api/admin/peek', (CtlCall c) async => null)),
        throwsArgumentError,
      );
      // 名字不是地址类、或类型装不下地址的不管。
      bind(
        const OpSpec(
          id: 'thing.peek',
          method: 'GET',
          pattern: '/api/admin/peek',
          summary: 'Peek.',
          params: <OpParam>[
            OpParam.string('hostess', description: 'x'),
            OpParam.boolean('followLinks', description: 'x'),
          ],
        ),
      );
    });

    test('名字 / 说明是本机路径类的参数必须显式选语义角色（默认拒绝）', () {
      OpSpec export(OpParam p, {bool confirm = false}) => OpSpec(
        id: 'thing.export',
        method: 'POST',
        pattern: '/api/admin/export',
        summary: 'Export.',
        risk: OpRisk.write,
        confirm: confirm,
        params: <OpParam>[p],
      );
      for (final String name in <String>[
        'to',
        'out',
        'output',
        'dest',
        'path',
        'paths',
        'dir',
        'directory',
        'folder',
        'file',
        'files',
        'workdir',
        'moveTo',
        'exportTo',
        'savePath',
        'exePath',
        'outputDir',
        'targetFolder',
      ]) {
        expect(
          () => validateOpSpec(export(OpParam.string(name, description: 'x'))),
          throwsArgumentError,
          reason: name,
        );
        expect(
          () => validateOpSpec(
            export(OpParam.stringList(name, description: 'x')),
          ),
          throwsArgumentError,
          reason: '$name（数组）',
        );
        // 往那里写：选了 writePath 还必须先确认，漏不掉。
        expect(
          () =>
              validateOpSpec(export(OpParam.writePath(name, description: 'x'))),
          throwsArgumentError,
          reason: '$name（writePath 未确认）',
        );
        // 选了角色就行：只读 / 限定在根内 / 不是路径的不必确认。
        for (final OpParam ok in <OpParam>[
          OpParam.readPath(name, description: 'x'),
          OpParam.readPath(
            name,
            description: 'x',
            type: OpParamType.stringList,
          ),
          OpParam.scopedPath(name, description: 'x'),
          OpParam.entityRef(name, description: 'x'),
        ]) {
          validateOpSpec(export(ok));
        }
        validateOpSpec(
          export(OpParam.writePath(name, description: 'x'), confirm: true),
        );
      }
      // 名字不像路径、说明里写了 absolute path 的同样要选。
      expect(
        () => validateOpSpec(
          export(
            const OpParam.string(
              'manifest',
              description: 'Absolute path of the manifest.json.',
            ),
          ),
        ),
        throwsArgumentError,
      );
      // 旧描述（OpDescription）走同一组校验。
      expect(
        () => const OpDescription(
          id: 'thing.export',
          method: 'POST',
          pattern: '/api/admin/export',
          summary: 'Export.',
          risk: OpRisk.irreversible,
          params: <OpParam>[OpParam.string('output', description: 'x')],
        ).bind(CtlRoute.post('/api/admin/export', (CtlCall c) async => null)),
        throwsArgumentError,
      );
      // 整词 / 驼峰末词才算；类型装不下路径、取值限定在枚举里的不管。
      validateOpSpec(export(const OpParam.string('profile', description: 'x')));
      validateOpSpec(export(const OpParam.string('into', description: 'x')));
      validateOpSpec(
        export(const OpParam.boolean('deleteFiles', description: 'x')),
      );
      validateOpSpec(
        export(const OpParam.integer('migrateTo', description: 'x')),
      );
      validateOpSpec(
        export(
          const OpParam.string(
            'to',
            description: 'x',
            enumValues: <String>['a', 'b'],
          ),
        ),
      );
      // 路径角色只能挂在装得下路径的类型上。
      expect(
        () => validateOpSpec(
          export(
            const OpParam(
              'dir',
              OpParamType.integer,
              description: 'x',
              role: OpParamRole.readPath,
            ),
          ),
        ),
        throwsArgumentError,
      );
    });

    test('id 是「装第三方代码」形状的操作必须声明 installsCode', () {
      for (final String id in <String>[
        'online.extension.install',
        'online.extension.install-from-url',
        'online.extension.update',
        'online.repo.add',
        'music.plugin.install',
        'music.plugin.import',
      ]) {
        expect(
          () => bind(
            OpSpec(
              id: id,
              method: 'POST',
              pattern: '/api/admin/install',
              summary: 'Install.',
              risk: OpRisk.irreversible,
            ),
          ),
          throwsArgumentError,
          reason: id,
        );
        bind(
          OpSpec(
            id: id,
            method: 'POST',
            pattern: '/api/admin/install',
            summary: 'Install.',
            risk: OpRisk.irreversible,
            installsCode: true,
          ),
        );
      }
      // 列表 / 卸载 / 启停不装新代码。
      for (final String id in <String>[
        'online.extension.list',
        'online.extension.remove',
        'online.repo.remove',
        'music.plugin.enable',
      ]) {
        bind(
          OpSpec(
            id: id,
            method: 'POST',
            pattern: '/api/admin/x',
            summary: 'X.',
            risk: OpRisk.irreversible,
          ),
        );
      }
    });

    test('装扩展必须先确认', () {
      const OpSpec bad = OpSpec(
        id: 'thing.install',
        method: 'POST',
        pattern: '/api/admin/install',
        summary: 'Install.',
        risk: OpRisk.irreversible,
        installsCode: true,
      );
      expect(bind(bad).spec.needsConfirmation, isTrue);
      const OpSpec unconfirmed = OpSpec(
        id: 'thing.install',
        method: 'POST',
        pattern: '/api/admin/install',
        summary: 'Install.',
        risk: OpRisk.write,
        installsCode: true,
      );
      expect(
        () => unconfirmed.bind(
          handler: (OpArgs args) async => null,
          undo: OpUndo(
            record: (OpArgs c, Map<String, Object?> b, Object? r) =>
                const OpUndoRecord(payload: <String, Object?>{}),
            ownedFields: const <String>{'value'},
            restore: ConditionalRestore(
              (Map<String, Object?> p, Set<String> fields) async =>
                  const OpUndoOutcome.done(),
            ),
          ),
        ),
        throwsArgumentError,
      );
    });

    test('inPath 与模式不一致 / 写操作不可撤销 / 坏 id 都在构造时炸', () {
      expect(
        () => bind(
          const OpSpec(
            id: 'thing.get',
            method: 'GET',
            pattern: '/api/admin/things/:id',
            summary: 'Get.',
            params: <OpParam>[_key],
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => bind(
          const OpSpec(
            id: 'thing.set',
            method: 'PUT',
            pattern: '/api/admin/x',
            summary: 'Set.',
            risk: OpRisk.write,
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => bind(
          const OpSpec(
            id: 'thing_get',
            method: 'GET',
            pattern: '/api/admin/x',
            summary: 'Get.',
          ),
        ),
        throwsArgumentError,
      );
    });

    test('语义角色不进线上 schema', () {
      expect(_link.toJsonSchema(), <String, Object?>{
        'type': 'string',
        'description': 'Fetched.',
      });
      expect(_link.toJson(), <String, Object?>{
        'name': 'link',
        'type': 'string',
        'description': 'Fetched.',
      });
    });
  });

  group('派生路由与调用器', () {
    test('HTTP 直连经派生路由按声明解析后调同一个实现', () async {
      final List<OpArgs> seen = <OpArgs>[];
      final FushiOp op = _get.bind(
        handler: (OpArgs args) async {
          seen.add(args);
          return <String, Object?>{'limit': args.integer(_limit)};
        },
      );
      expect(op.route.op, same(op));
      expect(op.route.method, 'GET');
      expect(op.route.pattern, '/api/admin/things/:key');
      final Object? result = await op.route.invoke(
        const CtlCall(
          method: 'GET',
          path: '/api/admin/things/k',
          params: <String, String>{'key': 'k'},
          query: <String, String>{'limit': '3'},
        ),
      );
      expect(result, <String, Object?>{'limit': 3});
      // HTTP 直连与进程内同一口径：未声明的参数 400。
      await expectLater(
        op.route.invoke(
          const CtlCall(
            method: 'GET',
            path: '/api/admin/things/k',
            params: <String, String>{'key': 'k'},
            query: <String, String>{'limit': '3', 'stray': 'x'},
          ),
        ),
        _bad('未知参数：stray'),
      );
      final OpCatalog catalog = OpCatalog.build(<CtlRoute>[
        op.route,
      ], const <OpDescription>[]);
      expect(catalog['thing.get'], same(op));
      final OpInvocation invoked = await OpInvoker(
        catalog,
      ).invoke('thing.get', <String, Object?>{'key': 'k', 'limit': 4});
      expect(invoked.result, <String, Object?>{'limit': 4});
      expect(
        () => OpInvoker(
          catalog,
        ).invoke('thing.get', <String, Object?>{'key': 'k', 'stray': 1}),
        throwsA(isA<CtlFailure>()),
      );
    });

    test('必填的 spread 参数：传了对象就铺进 body 顶层并执行，不传才报缺失（BUG-5616）', () async {
      // 与 video.subtitle.glossary.set 同形：旧描述 + 手写路由按动态键名读 body。
      final List<Map<String, Object?>> bodies = <Map<String, Object?>>[];
      final OpCatalog catalog = OpCatalog.build(
        <CtlRoute>[
          CtlRoute.put('/api/admin/table', (CtlCall call) async {
            bodies.add(call.body);
            return null;
          }),
        ],
        <OpDescription>[
          OpDescription(
            id: 'thing.table.set',
            method: 'PUT',
            pattern: '/api/admin/table',
            summary: 'Replace the table.',
            risk: OpRisk.write,
            params: const <OpParam>[
              OpParam.string('scope', description: 'Scope.'),
              OpParam.object(
                'table',
                description: 'The full new table.',
                required: true,
                spread: true,
              ),
            ],
            undo: OpUndo(
              record: (OpArgs c, Map<String, Object?> b, Object? r) =>
                  const OpUndoRecord(payload: <String, Object?>{}),
              ownedFields: const <String>{'value'},
              restore: ConditionalRestore(
                (Map<String, Object?> p, Set<String> fields) async =>
                    const OpUndoOutcome.done(),
              ),
            ),
          ),
        ],
      );
      final OpInvoker invoker = OpInvoker(catalog);
      await invoker.invoke('thing.table.set', <String, Object?>{
        'scope': 's',
        'table': <String, Object?>{
          'entries': <Object?>[1, 2],
        },
      }, caller: OpCaller.model);
      expect(bodies.single, <String, Object?>{
        'scope': 's',
        'entries': <Object?>[1, 2],
      });
      await expectLater(
        invoker.invoke('thing.table.set', <String, Object?>{'scope': 's'}),
        _bad('table 缺失'),
      );
      await expectLater(
        invoker.invoke('thing.table.set', <String, Object?>{
          'table': <String, Object?>{'scope': 'x'},
        }),
        _bad('table.scope 与参数重名'),
      );
      expect(bodies, hasLength(1));
    });

    test('旧描述挂不到 OpSpec 派生的路由上（一个操作只声明一次）', () {
      final FushiOp op = _get.bind(handler: (OpArgs args) async => null);
      expect(
        () => OpCatalog.build(
          <CtlRoute>[op.route],
          const <OpDescription>[
            OpDescription(
              id: 'thing.again',
              method: 'GET',
              pattern: '/api/admin/things/:key',
              summary: 'Again.',
              params: <OpParam>[_key],
            ),
          ],
        ),
        throwsStateError,
      );
    });

    test('CLI 请求从声明拼：GET 进 query、POST 进 body，null 不带', () {
      final CtlRequestSpec get = CtlRequestSpec.op(
        _get,
        pathArgs: const <String, String>{'key': 'a/b'},
        args: const <String, Object?>{'limit': 5, 'mode': null},
      );
      expect(get.method, 'GET');
      expect(get.path, '/api/admin/things/a%2Fb');
      expect(get.query, <String, String>{'limit': '5'});
      final CtlRequestSpec post = CtlRequestSpec.op(
        _fetch,
        pathArgs: const <String, String>{'key': 'k'},
        args: const <String, Object?>{'link': 'https://x/'},
      );
      expect(post.method, 'POST');
      expect(post.path, '/api/admin/things/k/fetch');
      expect(post.body, <String, Object?>{'link': 'https://x/'});
    });
  });
}
