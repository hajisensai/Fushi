/// 用真 headless Chrome 跑 WebUI 的测试共用的环境判定与跑手入口。Chrome 由
/// `tool/reader_pitch_headless/cdp_client.mjs` 起（与 app 的阅读器测试同一份驱动）。
library;

import 'dart:convert';
import 'dart:io';

final String _cdpClient = File(
  '../../tool/reader_pitch_headless/cdp_client.mjs',
).absolute.uri.toString();

/// 本机没有 node / Chrome 时的跳过原因；CI 上一律返回 null（缺依赖就让用例红，不静默跳过）。
String? webUiBrowserSkipReason() {
  if (Platform.environment['CI'] == 'true') return null;
  try {
    final ProcessResult r = Process.runSync('node', <String>[
      '-e',
      'import(process.argv[1]).then((m)=>process.exit(m.resolveChrome()?0:77))',
      _cdpClient,
    ]);
    return r.exitCode == 0 ? null : 'headless Chrome not found';
  } on ProcessException {
    return 'node not found on PATH';
  }
}

/// 跑 [harness]（包内相对路径），[payload] 经 stdin 送入。
Future<({int exitCode, String stdout, String stderr})> runWebUiHarness(
  String harness,
  Object? payload,
) async {
  final Process process = await Process.start('node', <String>[harness]);
  final Future<String> stdout = process.stdout.transform(utf8.decoder).join();
  final Future<String> stderr = process.stderr.transform(utf8.decoder).join();
  process.stdin.write(jsonEncode(payload));
  await process.stdin.close();
  return (
    exitCode: await process.exitCode,
    stdout: await stdout,
    stderr: await stderr,
  );
}
