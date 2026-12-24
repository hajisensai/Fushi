## BUG-6497 · wight-win 上打不开目录链接、没有 python3，两类测试只在这台机器上红
- **报告**：2026-12-25（PR #5808 的合并门）
- **真实性**：✅ 机器环境的问题，不是被测代码的。同一提交上这些用例在本机 Windows 和其它节点都通过。
  - 目录链接：`dist_plugin_junctions_test.dart` 建链接成功，随后经链接读目录得 false；`real_path_resolver_test.dart`、`irodori_redirection_guard_test.dart` 同类（errno 448）。
  - 缺程序：`update_manifest_publish_race_test.dart` 9 条，脚本退出 127（找不到 `python3`）。
- **根因**：链接这类推测是测试进程自带 Windows 的「重定向防护」（RedirectionGuard），不跟随普通用户建的链接，与 BUG-5745、BUG-5805 同源；没有在那台机器上取证（只接受固定命令，当时也连不上）。`python3` 是机器没装，或不在测试进程的 PATH 里。
- **[ ] ① 未修复** — 方向：节点能力探测（`worker_slot.sh exes`）加两项实测，「经新建链接能否读到目录」和「`python3` 能否执行」；测试按需要的能力派发，缺的节点不接这类套件。这样同类机器都不会再误红。
- **[ ] ② 未加自动化测试**
- **备注**：这类红按合并门的规则不算既有红，会让落到这台机器的那个单元判红，由托管 CI 或其它节点重跑。
