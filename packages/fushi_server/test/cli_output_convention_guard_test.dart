/// 守卫：`fushi_server` 参数表里的每一个 `--json` 都由共享的 [addJsonFlag] 挂出。
///
/// 全仓 CLI 输出约定（退出码表、`--json` 登记 / 读取、JSON 渲染、输出通道）只在
/// `fushi_cli` 的 `lib/src/cli_output.dart` 定义一次；源码层判据（扫每个 CLI 包的 lib/ 与
/// bin/）与约定本身的行为测试在 `packages/fushi_cli/test/cli_output_convention_guard_test.dart`。
/// 本文件只做那份守卫做不到的一层：`fushi_cli` 不能反向依赖服务端，走不到
/// [buildFushiServerCliParser]，所以服务端参数表的行为层判据在这里——递归走遍每一层命令，
/// 凡登记了 `json` 的，必须与 [addJsonFlag] 挂出来的那一个完全一致（flag、不可取反、
/// help 同一份），任何命令绕过 [addJsonFlag] 自己挂 `--json`，文案或形态一不同就红。
/// 另外钉服务端入口的退出码类型是 [ExitCode]（编译期断言，同 fushi_cli 那份）。
library;

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:test/test.dart';

void main() {
  test('进程入口的退出码类型是 ExitCode（编译期断言：表外的值传不上来）', () {
    final Future<ExitCode> Function(List<String> args) entry =
        runFushiServerCli;
    expect(entry, isNotNull);
  });

  test('全部命令的 --json 都由 addJsonFlag 挂出（形态与文案同一份）', () {
    final List<String> registered = <String>[];
    final List<String> drift = jsonFlagDrift(
      buildFushiServerCliParser(),
      registered: registered,
    );
    // 规模哨兵：subs / video / leaderboard / import / ocr / ctl / sync … 都挂了 --json。
    expect(registered.length, greaterThanOrEqualTo(40), reason: '实测 50 左右');
    expect(drift, isEmpty, reason: '这些命令没走 addJsonFlag');
  });
}
