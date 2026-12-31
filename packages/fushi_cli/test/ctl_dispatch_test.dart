import 'dart:convert';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

class _Transport implements CtlTransport {
  final List<String> calls = <String>[];
  Object? response;
  CtlException? failure;

  @override
  Future<Object?> call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    calls.add('$method $path');
    if (failure case final CtlException error) throw error;
    return response;
  }

  @override
  void close() => fail('命令不能关闭调用方持有的连接');
}

const CtlCommandGroup _group = CtlCommandGroup(
  name: 'libraries',
  aliases: <String>['lib'],
  summary: '库',
  summaryEn: 'Libraries',
  defaultCommand: 'ls',
  commands: <CtlCommandSpec>[
    CtlCommandSpec(
      name: 'ls',
      aliases: <String>['list'],
      summary: '列出',
      summaryEn: 'List',
      fixed: CtlRequestSpec.get('/libraries'),
      localizedRender: _render,
    ),
    CtlCommandSpec(
      name: 'contents',
      summary: '内容',
      summaryEn: 'Contents',
      fixed: CtlRequestSpec.get('/contents'),
    ),
    CtlCommandSpec(
      name: 'contents rm',
      summary: '移除',
      summaryEn: 'Remove',
      usage: '<键>',
      serverUsage: '<标识>',
      usageEn: '<id>',
      build: _remove,
    ),
  ],
);

CtlRequestSpec _remove(CtlCommandContext context) =>
    CtlRequestSpec.delete('/contents/${context.positional(0, 'id')}');

String _render(Object? data, CtlTranslate translate) =>
    translate('结果', 'Result');

void main() {
  late _Transport transport;
  late StringBuffer out;
  late StringBuffer err;

  setUp(() {
    final String previous = outputLanguage;
    addTearDown(() => outputLanguage = previous);
    outputLanguage = 'en';
    transport = _Transport();
    out = StringBuffer();
    err = StringBuffer();
  });

  Future<ExitCode> execute(
    CtlCommandSpec spec, {
    bool server = true,
    bool json = false,
    List<String> args = const <String>[],
    Object? Function(Object?)? filter,
  }) => runCtlCommand(
    spec: spec,
    context: CtlCommandContext(
      ArgParser().parse(args),
      surface: server ? CtlSurface.server : CtlSurface.desktop,
      err: err,
    ),
    io: CommandIo(json: json, out: out, err: err),
    connect: () async => transport,
    filter: filter,
  );

  test('平铺参数按最长动词匹配，别名与默认动作来自同一份登记', () {
    expect(findCtlGroup(const <CtlCommandGroup>[_group], 'lib'), same(_group));
    expect(_group.resolve(<String>[])!.spec, same(_group.find('list')));
    expect(_group.resolve(<String>['unknown']), isNull);
    final resolved = _group.resolve(<String>['contents', 'rm', 'key'])!;
    expect(resolved.rest, <String>['key']);
    expect(resolved.spec.name, 'contents rm');
    expect(_group.resolve(<String>['contents rm']), isNull);
    expect(_group.resolve(<String>['contents'])!.spec.name, 'contents');
  });

  test('离线帮助和人读输出用同一份声明，桌面端维持中文', () async {
    const List<CtlCommandGroup> groups = <CtlCommandGroup>[_group];
    final String en = ctlCommandList(groups);
    expect(en, contains('libraries [ls]'));
    expect(en, contains('contents rm <id>'));
    expect(en, contains('Remove'));
    expect(en, contains('lib=libraries'));
    expect(ctlCommandList(groups, server: false), contains('contents rm <键>'));
    final CtlCommandSpec spec = _group.find('ls')!;
    expect(await execute(spec), kExitOk);
    expect(await execute(spec, server: false), kExitOk);
    outputLanguage = 'zh';
    expect(ctlCommandList(groups), contains('contents rm <标识>'));
    expect(await execute(spec), kExitOk);
    expect('$out', 'Result\n结果\n结果\n');
  });

  test('桌面域别名与动词别名同时出现在解析器和分发中', () async {
    expect(
      await runFushiCli(
        <String>['lib', 'list', '--help'],
        groups: const <CtlCommandGroup>[_group],
        environment: const <String, String>{},
        appInstallRoots: const <String>[],
        out: out,
        err: err,
      ),
      kExitOk,
    );
    expect('$out', contains('fushi_cli libraries ls'));
  });

  test('缺参在连接前失败，--json 仍输出统一失败文档', () async {
    final ExitCode code = await runCtlCommand(
      spec: _group.find('contents rm')!,
      context: CtlCommandContext(
        ArgParser().parse(<String>[]),
        surface: CtlSurface.server,
      ),
      io: CommandIo(out: out, err: err, json: true),
      connect: () => fail('不得连接服务端'),
      usage: 'contents rm <id>',
    );
    expect(code, kExitUsage);
    expect('$err', contains('Missing argument <id>'));
    expect(jsonDecode('$out'), containsPair('exitCode', 64));
  });

  test('多给的位置参数在连接前失败：普通请求、固定请求、多请求动作都一样（BUG-6840）', () async {
    final CtlCommandSpec action = CtlCommandSpec(
      name: 'get',
      summary: '',
      run: (CtlCommandContext c, CtlConnect connect, CommandIo io) async {
        final String id = c.positional(0, 'id');
        await (await connect()).call('GET', '/$id');
        return kExitOk;
      },
    );
    final CtlCommandSpec variadic = CtlCommandSpec(
      name: 'put',
      summary: '',
      build: (CtlCommandContext c) =>
          CtlRequestSpec.post('/${c.rest.join('+')}'),
    );
    for (final bool server in <bool>[true, false]) {
      expect(
        await execute(_group.find('ls')!, server: server, args: <String>['x']),
        kExitUsage,
      );
      expect(
        await execute(action, server: server, args: <String>['a', 'b']),
        kExitUsage,
      );
    }
    expect(err.toString(), contains('多余的参数：b'));
    expect(transport.calls, isEmpty);
    expect(await execute(action, args: <String>['a']), kExitOk);
    expect(await execute(variadic, args: <String>['a', 'b']), kExitOk);
    expect(transport.calls, <String>['GET /a', 'POST /a+b']);
  });

  test('桌面端 backup received-delete：id 是空的不当成「删整台」', () {
    final CtlCommandSpec spec = findCtlGroup(
      kCtlCommandGroups,
      'backup',
    )!.find('received-delete')!;
    final ArgParser parser = ArgParser();
    spec.configure!(parser);
    CtlRequestSpec build(List<String> args) =>
        spec.request(CtlCommandContext(parser.parse(args)));
    expect(
      () => build(<String>['phone', '', '--yes']),
      throwsA(isA<CtlUsageError>()),
    );
    expect(build(<String>['phone', 'b1', '--yes']), isNotNull);
  });

  test('两端只按短码映射，HTTP 状态只作诊断，服务端保留 response', () async {
    const Map<String, int> expected = <String, int>{
      'usage': 64,
      'unreachable': 69,
      'not_ready': 75,
      'conflict': 75,
      'unauthorized': 77,
      'unknown': 1,
    };
    for (final bool server in <bool>[false, true]) {
      for (final MapEntry<String, int> entry in expected.entries) {
        err.clear();
        out.clear();
        const Map<String, Object?> body = <String, Object?>{'id': '9'};
        transport.failure = CtlException(
          entry.key,
          statusCode: 400,
          body: body,
        );
        expect(
          await execute(_group.find('ls')!, server: server, json: true),
          entry.value,
        );
        expect('$err', isNotEmpty);
        expect(jsonDecode('$out'), <String, Object?>{
          'ok': false,
          'exitCode': entry.value,
          'error': '$err'.trimRight(),
          if (server) 'response': body,
        });
      }
    }
  });

  test('过滤后输出 JSON，仍按原始响应的 ok 字段返回失败', () async {
    transport.response = <String, Object?>{'ok': false};
    expect(
      await execute(
        _group.find('ls')!,
        json: true,
        filter: (Object? value) => <int>[1],
      ),
      kExitFailure,
    );
    expect(jsonDecode('$out'), <int>[1]);
    expect('$err', isEmpty);
  });

  test('批量写操作：全成 0、部分成 11、全败 1，在线与离线同一套', () async {
    Future<int> online({required int done, required int failed}) async {
      transport.response = ctlBatchOutcome(
        <String, Object?>{'n': done},
        done: done,
        failed: failed,
      );
      return execute(_group.find('ls')!, json: true);
    }

    for (final (int done, int failed, int code) in <(int, int, int)>[
      (2, 0, kExitOk),
      (0, 0, kExitOk),
      (1, 1, kExitPartial),
      (0, 2, kExitFailure),
    ]) {
      expect(await online(done: done, failed: failed), code);
      expect(batchExitCode(done: done, failed: failed), code);
    }
    expect(kExitPartial, 11);
    expect(writeOutcomeExitCode(null), kExitOk);
    // 没做成的盖过部分成功。
    expect(
      writeOutcomeExitCode(<String, Object?>{'ok': false, 'partial': true}),
      kExitFailure,
    );
  });

  test('条件命令只执行一条分支，异步传输失败同样走共享错误出口', () async {
    final CtlCommandSpec spec = CtlCommandSpec(
      name: 'logs',
      summary: '日志',
      fixed: const CtlRequestSpec.get('/recent'),
      runWhen: (CtlCommandContext context) => context.rest.isNotEmpty,
      run: (CtlCommandContext context, CtlConnect connect, CommandIo io) async {
        await (await connect()).call('GET', '/follow');
        return kExitOk;
      },
    );
    expect(await execute(spec), kExitOk);
    transport.failure = const CtlException('unreachable');
    expect(await execute(spec, args: <String>['follow']), kExitUnavailable);
    expect(transport.calls, <String>['GET /recent', 'GET /follow']);
  });

  test('多请求动作先校验参数再连接：参数错不连接（桌面端不拉起 app）', () async {
    final CtlCommandSpec spec = CtlCommandSpec(
      name: 'upload',
      summary: '上传',
      run: (CtlCommandContext context, CtlConnect connect, CommandIo io) async {
        context.positional(0, 'file');
        await (await connect()).call('PUT', '/upload');
        return kExitOk;
      },
    );
    final ExitCode code = await runCtlCommand(
      spec: spec,
      context: CtlCommandContext(ArgParser().parse(<String>[]), err: err),
      io: CommandIo(out: out, err: err),
      connect: () => fail('参数错时不得连接'),
    );
    expect(code, kExitUsage);
    expect('$err', contains('缺少参数 <file>'));
    expect(await execute(spec, args: <String>['a.bin']), kExitOk);
    expect(transport.calls, <String>['PUT /upload']);
  });
}
