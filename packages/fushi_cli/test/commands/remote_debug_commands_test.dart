import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_cli/src/commands/remote_debug_commands.dart'
    show renderRemoteDebugPage;
import 'package:test/test.dart';

/// `fushi_cli debug …`（拍板台 Q-VhIhw-1v）：命令 → 声明的路径与参数、人读的日志页。
CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = kCtlCommandGroups
      .singleWhere((CtlCommandGroup g) => g.name == 'debug')
      .find(command)!;
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

void main() {
  test('open --hours 走声明的路径；非正整数是用法错误', () {
    final CtlRequestSpec r = _build('open', <String>['--hours', '4']);
    expect(r.method, AppRemoteDebugOps.open.method);
    expect(r.path, AppRemoteDebugOps.open.pattern);
    expect(r.body, <String, Object?>{'hours': 4});
    expect(_build('open', <String>[]).body, <String, Object?>{'hours': 1});
    expect(
      () => _build('open', <String>['--hours', '0']),
      throwsA(isA<CtlUsageError>()),
    );
  });

  test('peer-logs 带设备 id 与游标', () {
    final CtlRequestSpec r = _build('peer-logs', <String>[
      'abc123',
      '--after',
      '7',
      '--epoch',
      'e1',
    ]);
    expect(
      r.path,
      AppRemoteDebugOps.peerLogs.fillPath(<String, String>{'peer': 'abc123'}),
    );
    final Map<String, Object?> sent = <String, Object?>{
      ...?r.query,
      ...?r.body,
    };
    expect('${sent['after']}', '7');
    expect(sent['epoch'], 'e1');
  });

  test('日志页的人读形态：丢条提示 + 每条一段', () {
    final String text = renderRemoteDebugPage(<String, Object?>{
      'dropped': 3,
      'records': <Object?>[
        <String, Object?>{
          'at': '2026-12-06T10:00:00Z',
          'kind': 'error',
          'source': 'Reader',
          'message': 'boom',
          'stack': '#0 main',
        },
      ],
    });
    expect(text, contains('3 条'));
    expect(text, contains('ERROR Reader'));
    expect(text, contains('#0 main'));
    expect(
      renderRemoteDebugPage(<String, Object?>{'records': <Object?>[]}),
      '',
    );
  });
}
