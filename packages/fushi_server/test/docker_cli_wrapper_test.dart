/// 镜像里的 `/usr/local/bin/fushi_server`（`docker/fushi_server.sh`）：不改当前目录，配置路径显式给。
///
/// 拿仓库里那份脚本跑，只把 `/config` 与发布包里的程序两个容器路径换成临时目录，程序换成打印收到什么的桩。
@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String config;
  late String media;
  late String wrapper;

  setUp(() {
    // resolveSymbolicLinksSync：macOS 的临时目录经 /private 转一道，`pwd` 报的是真实路径。
    tmp = Directory(
      Directory.systemTemp
          .createTempSync('fushi_wrapper_')
          .resolveSymbolicLinksSync(),
    );
    config = p.join(tmp.path, 'config');
    media = p.join(tmp.path, 'media');
    Directory(config).createSync();
    Directory(media).createSync();
    final String stub = p.join(tmp.path, 'stub.sh');
    File(stub).writeAsStringSync(
      '#!/bin/sh\n'
      r'printf "%s\n" "$PWD" "${FUSHI_LANGUAGE-unset}" "$@"'
      '\n',
    );
    wrapper = p.join(tmp.path, 'wrapper.sh');
    final String script = File('docker/fushi_server.sh').readAsStringSync();
    expect(script, contains('/opt/fushi_server/bin/fushi_server'));
    expect(script, contains('/config'));
    File(wrapper).writeAsStringSync(
      script
          .replaceAll('/opt/fushi_server/bin/fushi_server', stub)
          .replaceAll('/config', config),
    );
    Process.runSync('chmod', <String>['+x', stub]);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  /// 在 [media] 里跑包装脚本：程序看到的（当前目录，FUSHI_LANGUAGE，参数）。
  (String, String, List<String>) run(
    List<String> args, {
    Map<String, String> env = const <String, String>{},
  }) {
    final ProcessResult r = Process.runSync(
      'sh',
      <String>[wrapper, ...args],
      workingDirectory: media,
      environment: env,
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final List<String> lines = const LineSplitter().convert('${r.stdout}');
    return (lines[0], lines[1], lines.sublist(2));
  }

  /// 包装脚本交出去的参数，真正的命令行会用哪份配置。
  String configUsed(List<String> args) =>
      buildFushiServerCliParser().parse(run(args).$3)['config'] as String;

  test('当前目录原样交给程序（相对路径按用户所在目录补全），参数不改（BUG-6486）', () {
    final (String cwd, _, List<String> args) = run(<String>[
      'ctl',
      'lib',
      'add',
      './a b',
    ]);
    expect(cwd, media);
    expect(args.sublist(args.length - 4), <String>[
      'ctl',
      'lib',
      'add',
      './a b',
    ]);
    final ArgResults parsed = buildFushiServerCliParser().parse(args);
    expect(parsed.command!.name, 'ctl');
  });

  test('没给 -c / --config 时用 /config/fushi_server.yaml；给了的照用户的', () {
    final String standard = p.join(config, 'fushi_server.yaml');
    expect(configUsed(<String>[]), standard);
    expect(configUsed(<String>['--help']), standard);
    expect(configUsed(<String>['ctl', 'status']), standard);
    expect(configUsed(<String>['status']), standard);
    for (final List<String> own in <List<String>>[
      <String>['-c', 'x.yaml', 'ctl', 'status'],
      <String>['-cx.yaml', 'ctl', 'status'],
      <String>['--config', 'x.yaml', 'ctl', 'status'],
      <String>['--config=x.yaml', 'ctl', 'status'],
      <String>['ctl', 'status', '-c', 'x.yaml'],
      <String>['ctl', '--config=x.yaml', 'status'],
      <String>['status', '--config', 'x.yaml'],
    ]) {
      expect(configUsed(own), 'x.yaml', reason: '$own');
    }
  });

  test('FUSHI_LANGUAGE 不交给程序，FUSHI_CLI_LANGUAGE 照旧顶替它', () {
    expect(
      run(<String>['status'], env: <String, String>{'FUSHI_LANGUAGE': 'zh'}).$2,
      'unset',
    );
    expect(
      run(
        <String>['status'],
        env: <String, String>{
          'FUSHI_LANGUAGE': 'en',
          'FUSHI_CLI_LANGUAGE': 'zh',
        },
      ).$2,
      'zh',
    );
  });
}
