import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

class _Transport implements CtlTransport {
  final List<Map<String, Object?>?> bodies = <Map<String, Object?>?>[];

  @override
  Future<Object?> call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    bodies.add(body);
    if (body?['aiRoute'] == null) {
      throw const CtlException(
        'ai_route_required',
        statusCode: 422,
        message: 'ask',
        body: <String, Object?>{
          'details': <String, Object?>{
            'features': <Object?>[
              <String, Object?>{'feature': 'mangaAudio', 'sends': 'pages'},
            ],
          },
        },
      );
    }
    return <String, Object?>{'ok': true};
  }

  @override
  void close() {}
}

const CtlCommandSpec _spec = CtlCommandSpec(
  name: 'go',
  summary: 'go',
  build: _build,
  aiEndpoints: <String>['POST /api/admin/x/:id/go'],
);
CtlRequestSpec _build(CtlCommandContext c) =>
    const CtlRequestSpec('POST', '/api/admin/x/1/go');

void main() {
  late StringBuffer out;
  late StringBuffer err;
  late _Transport inner;
  setUp(() {
    out = StringBuffer();
    err = StringBuffer();
    inner = _Transport();
  });

  AiRouteTransport transport(
    List<String> args, {
    bool interactive = false,
    List<String> answers = const <String>[],
  }) {
    final ArgParser parser = ArgParser();
    _spec.configureParser(parser);
    final Iterator<String> lines = answers.iterator;
    return AiRouteTransport(
      inner,
      spec: _spec,
      context: CtlCommandContext(parser.parse(args)),
      io: CommandIo(out: out, err: err),
      interactive: interactive,
      readLine: () async => lines.moveNext() ? lines.current : null,
    );
  }

  Future<Object?> go(AiRouteTransport t) =>
      t.call('POST', '/api/admin/x/1/go', body: <String, Object?>{'a': 1});

  test('选项随请求带上；没用到 AI 的请求不带', () async {
    final AiRouteTransport t = transport(<String>[
      '--ai-route',
      'api',
      '--ai-route-scope',
      'feature',
    ]);
    await go(t);
    expect(inner.bodies.single, <String, Object?>{
      'a': 1,
      'aiRoute': 'api',
      'aiRouteScope': 'feature',
    });
    await expectLater(
      t.call('POST', '/api/admin/other', body: <String, Object?>{}),
      throwsA(isA<CtlException>()),
    );
    expect(inner.bodies.last, isEmpty);
  });

  test('只给范围是用法错误', () {
    expect(
      () => transport(<String>['--ai-route-scope', 'all']),
      throwsA(isA<CtlUsageError>()),
    );
  });

  test('非交互：原样交出，不问', () async {
    await expectLater(go(transport(<String>[])), throwsA(isA<CtlException>()));
    expect(inner.bodies, hasLength(1));
    expect(err.toString(), isEmpty);
  });

  test('交互式终端：列选项问，答完带着选择重发', () async {
    await go(
      transport(
        <String>[],
        interactive: true,
        answers: <String>['9', '2', '1'],
      ),
    );
    expect(inner.bodies, hasLength(2));
    expect(inner.bodies.last, <String, Object?>{
      'a': 1,
      'aiRoute': 'agent',
      'aiRouteScope': 'all',
    });
    expect(err.toString(), contains('mangaAudio'));
  });

  test('终端里没答：按没决定处理，不重发', () async {
    await expectLater(
      go(transport(<String>[], interactive: true)),
      throwsA(isA<CtlException>()),
    );
    expect(inner.bodies, hasLength(1));
  });

  test('退出码 12 是单独一格', () {
    expect(kExitChoiceRequired, 12);
  });
}
