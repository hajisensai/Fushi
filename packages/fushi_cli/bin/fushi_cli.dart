import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_net_trust/fushi_net_trust.dart' show ensureAppTlsTrust;

Future<void> main(List<String> args) async {
  // 出站 TLS 认随包 Mozilla 根（BUG-5994），与 app / fushi_server 的进程入口一致。
  ensureAppTlsTrust();
  exitCode = await runFushiCli(args);
}
