import 'dart:io';

import 'package:fushi_core/scratch_root.dart' show claimScratchSession;
import 'package:fushi_server/src/cli.dart';

Future<void> main(List<String> args) async {
  // 每个子命令（serve、离线的 scan / import / dict …）都是一个进程：先在专属临时根的
  // 进程会话上持进程锁，同机的桌面 app 清缓存 / 回收残留时不会动它的在途文件（D5；
  // analyzer 规则 fushi_process_entry_claims_scratch_session）。
  claimScratchSession();
  exitCode = await runFushiServerCli(args);
}
