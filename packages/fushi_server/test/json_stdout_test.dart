/// `--json` 的 stdout 契约：进程 stdout 只有最终那一个 JSON 文档，可被 `jsonDecode`。
///
/// 回归来源：`audiobook align … --json` 的 stdout 混进
/// `[sentenceAudioHighlight] matcher …`——对齐匹配跑在 `Isolate.run` 的后台 isolate
/// 里，那里的 `fushiDebugPrint` 是 fushi_core 缺省的 `print`（根 isolate 的装配点带
/// 不过 isolate 边界），直接写 fd 1。进程内的 `CommandHarness` 只捕获 `CommandIo`，
/// 看不见 fd 1，所以这里必须起真进程。
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart' show commandChainWantsJson;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/compiled_script.dart';

/// fd 级隔离只在 POSIX 上做（见 json_stdout_isolation.dart 库注释）。
final bool _posix = Platform.isLinux || Platform.isMacOS;

Object? _decodeWholeStdout(ProcessResult r) => jsonDecode(r.stdout as String);

void main() {
  // 子进程脚本在 setUpAll 里编成 kernel 快照一次（见 support/compiled_script.dart）。
  final CompiledDartScript noiseCli = compiledDartScript(
    p.join('test', 'support', 'json_noise_cli.dart'),
  );

  test('commandChainWantsJson：任一层带 --json 都算', () {
    final ArgParser parser = ArgParser();
    parser.addCommand('audiobook').addCommand('align').addFlag('json');
    parser.addCommand('dict').addFlag('json');
    expect(
      commandChainWantsJson(
        parser.parse(<String>['audiobook', 'align', '--json']),
      ),
      isTrue,
    );
    expect(
      commandChainWantsJson(parser.parse(<String>['audiobook', 'align'])),
      isFalse,
    );
    expect(
      commandChainWantsJson(parser.parse(<String>['dict', '--json', 'ls'])),
      isTrue,
    );
  });

  test('隔离下后台 isolate / 根 isolate 的 print 都改道 stderr，stdout 只剩 JSON', () async {
    final ProcessResult r = await noiseCli.run(const <String>[]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(_decodeWholeStdout(r), <String, Object?>{
      'ok': true,
    }, reason: 'stdout=${r.stdout}');
    expect(r.stderr as String, contains('noise from background isolate'));
    expect(r.stderr as String, contains('noise from root isolate print'));
  }, skip: _posix ? false : 'fd 级隔离只在 POSIX 上做');
}
