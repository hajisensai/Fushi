import 'dart:io';

import 'package:fushi_core/scratch_root.dart' show claimScratchSession;
import 'package:fushi_net_trust/fushi_net_trust.dart' show ensureAppTlsTrust;
import 'package:fushi_server/src/cli.dart';

Future<void> main(List<String> args) async {
  // stderr 只是诊断：重定向到写满的盘、管道对端退出时的写失败落在 `done` 上，没人接就让
  // 整个进程以 255 退出。写失败一次后 SDK 就不再往那里写，直到重启。
  stderr.done.ignore();
  // 每个子命令（serve、离线的 scan / import / dict …）都是一个进程：先锁住专属临时根下
  // 本进程的会话目录，同机的桌面 app 清缓存 / 回收残留时不会动它的在途文件（D5；
  // analyzer 规则 fushi_process_entry_claims_scratch_session）。
  claimScratchSession();
  // 出站 TLS 认随包 Mozilla 根（BUG-5994）：精简容器没装 ca-certificates、Windows 本机存储
  // 缺根时，同步 / 刮削 / 模型下载照样能握手。
  ensureAppTlsTrust();
  exitCode = await runFushiServerCli(args, ownsStdout: true);
}
