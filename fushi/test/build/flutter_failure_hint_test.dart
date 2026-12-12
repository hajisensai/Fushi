// tool/flutter_failure_hint.ps1：bootstrap / setup_worktree 的 flutter 失败提示按真实原因给
// （SDK 版本缓存缺失 / 被写坏、启动锁被占、输出里真有网络错误），不再一律归到「没配代理」。
//
// 起因（PR #4771 复审）：本机早已直连，pub get / apply-patches 实际失败在共用 SDK 的
// flutter.version.json 缺失（BUG-5749 的现场残留）或启动锁被别的 worktree 占着，提示却叫人去配代理。
//
// 只在 Windows 跑：判据的唯一调用方 tool/bootstrap.ps1 是 Windows 的 bootstrap（POSIX 走
// tool/bootstrap.sh），测试直接起 powershell.exe；dist 调度按 @TestOn 把它钉到 Windows worker。
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// 在 PowerShell 里 dot-source 本仓的 flutter_failure_hint.ps1，调一次 Get-FlutterFailureHint。
String hint({required String sdk, required String output, String proxy = ''}) {
  final String script = File(
    '../tool/flutter_failure_hint.ps1',
  ).absolute.path.replaceAll("'", "''");
  final ProcessResult r = Process.runSync(
    'powershell.exe',
    <String>[
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      "[Console]::OutputEncoding = [Text.Encoding]::UTF8; . '$script'; "
          r'Get-FlutterFailureHint -Output $env:HINT_OUTPUT -SdkRoot $env:HINT_SDK '
          r"-PinnedVersion '3.50.0' -Proxy $env:HINT_PROXY -ProxySource 'test' "
          r"-ProxyHelp 'PROXY-HELP'",
    ],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
    environment: <String, String>{
      'HINT_OUTPUT': output,
      'HINT_SDK': sdk,
      'HINT_PROXY': proxy,
    },
  );
  expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
  return (r.stdout as String).trim();
}

void main() {
  late Directory sdk;
  late File versionJson;
  setUp(() {
    sdk = Directory.systemTemp.createTempSync('flutter_failure_hint_');
    Directory('${sdk.path}/bin/cache').createSync(recursive: true);
    versionJson = File('${sdk.path}/bin/cache/flutter.version.json');
  });
  tearDown(() => sdk.deleteSync(recursive: true));

  const String socketError =
      'Got socket error trying to find package meta at https://pub.dev.';

  test('版本缓存缺失：报缺失与重建命令，不提代理（哪怕输出里有网络错误）', () {
    final String text = hint(sdk: sdk.path, output: socketError);
    expect(text, contains('版本缓存缺失'));
    expect(text, contains('--version'));
    expect(text, isNot(contains('代理')));
  });

  test('版本缓存被写坏（自报 2.9.1）：报自报版本与钉定版本', () {
    versionJson.writeAsStringSync('{"frameworkVersion": "2.9.1"}');
    final String text = hint(sdk: sdk.path, output: '');
    expect(text, contains('被写坏'));
    expect(text, contains('2.9.1'));
    expect(text, contains('3.50.0'));
    expect(text, isNot(contains('代理')));
  });

  test('缓存完好、启动锁被占：报启动锁与 lockfile，不提代理', () {
    versionJson.writeAsStringSync('{"frameworkVersion": "3.50.0"}');
    final String text = hint(
      sdk: sdk.path,
      output:
          'Waiting for another flutter command to release the startup lock...',
    );
    expect(text, contains('启动锁被占'));
    expect(text, contains('lockfile'));
    expect(text, isNot(contains('代理')));
  });

  test('泛化的文件占用措辞不归到启动锁（可能是 pub cache 或任意文件被占）', () {
    versionJson.writeAsStringSync('{"frameworkVersion": "3.50.0"}');
    for (final String output in <String>[
      'FileSystemException: Cannot open file, path = C:\\pub\\cache\\x.lock '
          '(OS Error: The process cannot access the file because it is being '
          'used by another process.)',
      'Deleting lockfile failed: access denied',
    ]) {
      final String text = hint(sdk: sdk.path, output: output);
      // 判的是「归没归到启动锁」这个结论（启动锁一支的开头「启动锁被占」）；兜底文案自己
      // 会说「输出里没有启动锁」，只查「启动锁」三个字会把否定句当成误判。
      expect(text, isNot(contains('启动锁被占')), reason: output);
      expect(text, contains('原因见上方 flutter 输出'), reason: output);
    }
  });

  test('缓存完好、输出里真有网络错误：才说网络；直连给配法，经代理点名代理', () {
    versionJson.writeAsStringSync('{"frameworkVersion": "3.50.0"}');
    final String direct = hint(sdk: sdk.path, output: socketError);
    expect(direct, contains('网络错误'));
    expect(direct, contains('PROXY-HELP'));
    final String proxied = hint(
      sdk: sdk.path,
      output: socketError,
      proxy: 'http://127.0.0.1:7890',
    );
    expect(proxied, contains('http://127.0.0.1:7890'));
    expect(proxied, isNot(contains('PROXY-HELP')));
  });

  test('缓存完好、输出里没有可认的原因：指向原输出，不猜代理', () {
    versionJson.writeAsStringSync('{"frameworkVersion": "3.50.0"}');
    final String text = hint(
      sdk: sdk.path,
      output:
          'Because fushi depends on foo ^2.0.0 which doesn\'t match any versions, version solving failed.',
    );
    expect(text, contains('原因见上方'));
    expect(text, isNot(contains('代理')));
  });
}
