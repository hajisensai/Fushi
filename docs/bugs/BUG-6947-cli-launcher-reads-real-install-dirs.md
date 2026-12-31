## BUG-6947 · CLI 测试在装了 Fushi 的 macOS 上必红：启动器查找读到真实 /Applications
- **报告**：2026-12-31（PR [#6039](https://github.com/hajisensai/Fushi/pull/6039) 的测试在 self-mac 节点上每次都红，Linux / Windows 绿）
- **真实性**：✅ 真 bug（测试隔离缺口）。`packages/fushi_cli/lib/src/ctl_launcher.dart` 的 `fushiAppCandidates` 把 macOS 的 `/Applications` 写死在候选里，环境变量盖不住；`ctl_cli_test.dart` 的「找不到 app → 69」没有换掉它，在装了 Fushi 的 mac 上就真的找到 app，报「不应拉起 app：open」。Windows 的安装位置来自注入的 `LOCALAPPDATA`、Linux 没有约定安装位置，所以这两端不受影响。
- **[x] ① 已修复** — 默认安装位置收成 `defaultFushiAppInstallRoots` 一处，`fushiAppCandidates` / `locateFushiApp` / `runFushiCli` 都可传安装根整份替换；生产行为不变。`packages/fushi_cli/test` 里所有跑整条 CLI 的测试都改为显式给出。
- **[x] ② 已加自动化测试** — `ctl_cli_test.dart`「已安装的 app 只在注入的安装根里找」（默认位置摆了假 app 也不碰，换成注入的根就找到）、`ctl_paths_test.dart`「给了 installRoots 就整份替换」、守卫 `app_install_roots_guard_test.dart`（测试里漏传安装根就红）。
