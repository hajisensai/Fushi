# Flutter SDK 框架补丁

`<frameworkVersion>/*.patch` 是相对 Flutter SDK 根目录的 unified diff（`-p1`），**只打进本 checkout 的 Flutter SDK 条目，
从不改安装版 SDK**（拍板台 design-flutter-sdk-per-patchset，2026-12-06）。两类：

- 框架 Dart 源码（`packages/flutter/...`）：编进 app 快照，改它就能改变发出去的 app，不需要重编引擎；
- SDK 启动脚本（`bin/flutter.bat`、`bin/internal/shared.{bat,sh}`）：条目里每一次 `flutter` / `dart` 怎么管理这份 SDK（0004）。

补丁只许修改 SDK 已跟踪的文件（新增 / 删除文件直接报错）。

## 机制：按补丁集内容寻址的 SDK 条目

`ci/apply-patches.sh`（bootstrap / setup_worktree / dist prepare / 各 CI job 都经它）调
`fushi/tool/flutter_sdk_store.dart ensure`：

- 条目 = 全机 store（`%LOCALAPPDATA%\fushi\flutter-sdk` / `~/.cache/fushi/flutter-sdk`，`FUSHI_FLUTTER_SDK_STORE`
  可覆盖）里的 `<版本>-<哈希>`，哈希覆盖「安装版 SDK 的 git HEAD + 本目录补丁集（文件名与 LF 内容）+ Windows 上
  `ci/patches/flutter-engine/<版本>/artifacts.json`」。框架源码是安装版 SDK 的 `git worktree`（共享对象，几 MB；
  安装版不是 git checkout 时整份拷贝跟踪树），补丁按序打在它上面；`bin/cache` 的 `dart-sdk` / `artifacts` / `pkg`
  硬链接到 store 里该安装版的缓存快照（同盘硬链、跨盘拷一次），顶层 stamp / 工具快照是独立副本（启动脚本会原地改写它们）；
  Windows 上补丁引擎装进条目自己的 `artifacts/engine/windows-x64*`。条目在每 key 一把锁下建好、最后写
  `bin/cache/fushi-sdk-entry.json` 才算完整，之后**不再修改**；建到一半失败就整个删掉。
- 补丁集一变就是新条目，旧条目留给还在用它的 checkout；同一补丁集全机只建一次（实测本机首建约 20 秒，跨盘拷缓存快照
  + 下载引擎约 2 分钟，之后秒回）。安装版 SDK 的工作区、`bin/cache`、引擎一个字节都不动，只有它的 `.git` 多出 worktree 登记。
- checkout 把自己的条目记在 `.dart_tool/fushi_flutter_root`（纯文本，不用 junction：BUG-5805）。用到 flutter / dart 的
  入口都按它走：`test_flow/flutter_sdk_executables.dart`（heavy.dart 每次先 `ensure`，sched 本机 runner、pre_push、
  flutter_test_failures 等）、`tool/flutter_sdk_env.{sh,ps1}`（bootstrap、`pub_get_standalone.sh`、dist worker
  的 `wp_use_sdk_entry`、`run_windows_itest.ps1`、服务端打包脚本）；pub get 之后 `package_config.json` 的
  `flutterRoot` 也是条目（git 钩子、IDE、Android `local.properties`、Xcode 生成配置都从这里取）。CI 里 `ensure` 经
  `$GITHUB_ENV` / `$GITHUB_PATH` 把后续步骤切到条目。
- 回收与 patched_pub 同一套：checkout 在 store 的 `refs/` 登记；没有已登记 checkout 记录它、闲置 14 天的条目被删并从安装版
  `git worktree prune`，没有条目再用的缓存快照 / 引擎随之回收；文件被占用（正在跑的 dart.exe）的留到下次。
- 调用方带着 git 的仓库局部变量（钩子 / 合并驱动 / `rebase --exec`）时，所有访问安装版 SDK 的 git 命令先按
  `git rev-parse --local-env-vars` 清掉它们（BUG-5789）。
- **版本不符直接失败**：目录名必须等于安装版 SDK 的 `frameworkVersion`（与 `fushi/.fvmrc` 同钉）。静默跳过框架补丁就等于把
  它修的崩溃放回来，所以升 Flutter 时必须回移或删掉这里的补丁。hunk 可以错位、不容 fuzz，打不上就失败，绝不半打。
- 补丁按 LF 写、按 LF 打，写回时**保持该文件原有的行尾**：Windows checkout 的 `.bat` 是 CR LF，LF 行尾的批处理会在
  标签 / `GOTO` 上错位。
- 回退某个补丁：删掉补丁文件再跑一次 `bash ci/apply-patches.sh`（得到不含它的新条目）。这里只放框架根因修复，优先回移上游
  （上游未合入或没有对应 PR 的，在条目里写明来历与删除条件）。

IDE（VS Code `dart.flutterSdkPath` / Android Studio 的 Flutter SDK path）指向 `.dart_tool/fushi_flutter_root` 里记的目录，
见 `docs/agent/build.md`「Flutter SDK 条目」。

## 3.50.3

- **0006（BUG-7027）**：`flutter test` 一次给了多个测试文件时，把它们编进**一份** kernel，不再每个文件各写一份整程序 kernel
  （app 的任何测试都约 430 MB，200 个文件就是 85 GB）。每个文件照旧有自己的 `flutter_tester` 进程和自己的 listener 库，
  总入口只按环境变量 `FUSHI_FLUTTER_TEST_ENTRY` 选调哪个 listener。只有一个文件、开了 VM service（覆盖率 / 调试）、集成测试、
  预编译 kernel 时不合编；合编失败就退回逐个编，只有写坏的那个文件红。`fushi/tool/test_flow/suite_reads.c` 靠同一个变量认
  进程跑的是哪个测试，两边一起改。行为测试 `flutter_test_shared_kernel_test.dart`。升 Flutter 时要回移（上游没有对应能力；
  `--experimental-faster-testing` 是把测试塞进同一个进程，隔离不同，不能代替）。
- **0007**：`flutter test --experimental-faster-testing` 编一次，再起**几个** `flutter_tester` 分着跑。环境变量
  `FUSHI_FLUTTER_TEST_GROUPS` 指一份 JSON（同时几个、每组哪些文件、每组占几个名额），输出逐行带组号；不设就和上游一样只有一个进程。另有两处对
  不分组的运行也生效：编完就关掉编译器（上游留到整个运行结束，常驻 3～4 GB）；kernel 每次运行写进自己的临时目录，同一检出里的
  两次运行不再互相覆盖。写这份 JSON、拆输出的是 `fushi/tool/test_flow/test_groups.dart`，两边一起改。行为测试
  `flutter_test_groups_test.dart`。升 Flutter 时要回移；上游给这个开关加了多进程就删。

3.50.0 → 3.50.3（2026-12-16，为修 BUG-5625 的 Linux Wayland 死锁升级）：

- **0001 删除**：3.50.3 的 `semantics.dart` / `semantics_update_test.dart` 已含 #193372（对 3.50.3 源
  `git apply --check -R 0001` 整份通过，8 个 hunk 只有行号偏移），删除条件满足。app 侧回归测试
  `semantics_update_no_orphan_nodes_test.dart` 照旧钉住契约。
- **0002 / 0003 / 0004 原样沿用**：对 3.50.3 的 LF 源按序 `git apply` 零 fuzz 可打（0002 / 0003 只有行号偏移，
  0004 改的启动脚本 3.50.0 → 3.50.3 上游没动）。核对语义：「3.50.0 + 0001～0004」与「3.50.3 + 0002～0004」打出来的
  `semantics.dart`、`semantics_update_test.dart` 与 `bin/` 下的启动脚本逐字节相同（忽略 CR），所以补丁行为不变。

## 3.50.0

3.47.6 → 3.50.0（2026-11-13）：三份补丁原样沿用，对 3.50.0 源按序 `git apply` 零冲突。#193372 于 2026-10-19
合入 `main`，但 3.50 稳定分支 2026-10-12 已切出（`compare/b304cf18b68...3.50.0` 为 diverged），3.50.0 不含它，0001 仍需带着。

### `0001-semantics-no-orphan-traversal-child.patch`（BUG-2839，3.50.3 起已删：上游自带）

回移上游 flutter/flutter #193372（修 issue #190357），改
`packages/flutter/lib/src/semantics/semantics.dart` 并带上游测试
`test/semantics/semantics_update_test.dart`。

3.44.0 时这份补丁还合并了 #186118 / #186826；二者已进 3.47.6（`gh api
repos/flutter/flutter/compare/<merge_sha>...3.47.6` 为 ahead），升级时只保留 #193372
（截至 2026-10-05 仍 open，head `c0c4d54eb5`），由 PR diff 对 3.47.6 的 LF 源重新生成，
`-F 0` 零 fuzz 可打。

修的问题：OverlayPortal 的 traversal child（Slider 数值气泡 / Tooltip / MenuAnchor /
DropdownMenu 都走它）在锚点被排除出语义树时（例如路由转场首帧 opacity 0）仍被下发，
成了引擎眼里的孤儿节点。Windows 引擎 `AXTree::Unserialize` 拒绝这份更新时已改了一半树，
又不通知 `AccessibilityBridge`，id→delegate 映射从此脱节，外部 UIA 客户端
（屏幕阅读器 / 输入法 / 触控键盘）一做命中测试或焦点查询就在 `flutter_windows.dll` 里崩。

app 侧回归测试：`fushi/test/widgets/semantics_update_no_orphan_nodes_test.dart`。

**删除条件**：Flutter 升到已包含 #193372 的版本时删掉本目录，并确认上面那条回归测试仍绿。（3.50.3 满足，已删。）

### `0002-semantics-no-merge-distinct-traversal-parents.patch`（BUG-4073）

移植上游 flutter/flutter #190344（修 issue #182444；该 PR 因作者未签 CLA 被机器人按「21 天无更新」
关闭、未合入，修法本身没有被评审否定），只改 `SemanticsConfiguration.isCompatibleWith` 一处：两份
configuration 各自锚定**不同**的 traversal parent（相邻两个 `OverlayPortal`，例如并排的两个
`Tooltip`）时不许合并。旧逻辑只拦 `traversalChildIdentifier`，`absorb` 又用 `??=` 只留第一个
`traversalParentIdentifier`，第二个锚点的身份被丢掉。`ListView` 条目的 `IndexedSemantics` 会把条目
里互不冲突的 configuration 并成一个节点，所以「列表条目里并排两个 Tooltip / OverlayPortal」必中：
第二个 overlay 子节点找不到 traversal parent，被 0001 的跳过逻辑整棵丢掉，无障碍树里没有它。

**必须与 0003 一起打**：分开之后锚点各自成节点，在 `MergeSemantics` 里就成了「被并进祖先的
traversal parent」，只打 0002 会让 `MergeSemantics(Row(Tooltip, Tooltip))` 悬停时下发孤儿节点。

### `0003-semantics-skip-children-of-merged-traversal-parent.patch`（BUG-4073）

本仓自修（上游无对应 PR）。traversal parent 自己 `isMergedIntoParent`（被并进 `MergeSemantics` /
`mergeAllDescendants` 祖先）时，它从不单独下发，graft 到它身上的 traversal child 没有任何节点在
`childrenInTraversalOrder` 里列它，却照样被下发——桌面引擎 `AXTree::Unserialize` 报
「N will not be in the tree and is not the new root」整份拒收，框架以为已发过，下一帧增量更新
撞上「Nodes left pending by the update」半应用，bridge 与 AXTree 从此失步（与 0001 同一失步模型，
崩点见 BUG-4073 / BUG-2345 / BUG-2337）。**不依赖 0002 也能触发**：`MergeSemantics` 里两个带
tooltip 的 `IconButton`（两个 tap 动作冲突、各自成节点再被并进祖先），鼠标悬停任一个就中。

修法沿用 0001 的「缺 traversal parent 就跳过」：`_shouldSkipInHitTest` 把「traversal parent 被并进
祖先」同样视为找不到 parent（tooltip 文案本来就作为 `tooltip` 属性并进了合并节点，不丢信息）；
`isMergedIntoParent` 翻转时把这些 traversal child、它们的 hit-test parent 与未合并的后代标脏重发，
与 `sendSemanticsUpdate` 里「traversal parent 新注册」的处理一致，避免翻回未合并时子树缺数据。

补丁按序叠在 0001 / 0002 之上（由打完前序补丁的 3.47.6 LF 源生成，`-F 0` 零 fuzz）。

app 侧回归测试（0002 / 0003 共用）：`fushi/test/widgets/semantics_update_ax_tree_contract_test.dart`
逐帧按引擎 `AccessibilityBridge` 两步提交 + `AXTree::Unserialize` 的判定核对下发的语义更新；契约模型
在 `fushi/lib/src/utils/misc/semantics_ax_tree_contract.dart`（生产路径同一份模型做失步哨兵
`A11y.axTreeDesync`），模型自身的判定对照测试在 `fushi/test/utils/misc/semantics_ax_tree_contract_test.dart`。

**删除条件**：Flutter 升到修了 #182444 且处理了「被合并的 traversal parent」的版本时删掉 0002 / 0003，
并确认上面的回归测试仍绿。

### `0004-launcher-drop-caller-git-env.patch`（BUG-5789 / BUG-5749）

本仓自修（上游无对应 PR；上游自己在 `update_engine_version.{sh,ps1}` 里 `unset GIT_DIR` 等三个变量，
`version.dart` 里也有「cache was poisoned by an app repo's git environment」的回退，但读 HEAD 的
`shared.{bat,sh}` 与工具本身都没管）。git 在 linked worktree 里给钩子、合并驱动、`rebase --exec`、`!` 别名
导出绝对路径的 `GIT_DIR` / `GIT_WORK_TREE`；带着它们起启动脚本，`shared.bat:75` 的
`PUSHD "%FLUTTER_ROOT%" && git rev-parse HEAD`（`shared.sh:124` 的 `git -C`）读到调用方仓库的 HEAD，与
`flutter_tools.stamp` 不符 → 删 `flutter.version.json`、重建工具，app-jit 训练运行按继承来的变量把调用方仓库的
提交写成 SDK 版本（2026-12-03 本机共用 SDK 实测被写成 Fushi 提交）。

修法：`shared.bat`（在自己的 `SETLOCAL` 之后）与 `shared.sh` 的 `upgrade_flutter` 先按 git 自己的清单
（`git rev-parse --local-env-vars`）清掉仓库局部变量，读 HEAD、引擎版本、重建与训练运行都在干净环境里；
`flutter.bat` 与 `shared.sh` 的 `flutter*` 分支在起 flutter 工具前同样清掉（工具只问 FLUTTER_ROOT 的 git，
缓存缺失或可疑时会按 git 重算写回，`version.dart:85-130`）。`dart` 起的用户程序照旧拿到调用方的变量。
清单取不到时报错退出，不带着变量继续。

回归测试：`fushi/test/tools/flutter_sdk_launcher_git_env_test.dart`（临时目录里的假 SDK，用真 SDK HEAD 的启动脚本
经本目录补丁实跑，不碰本机 SDK）。条目机制本身：`fushi/test/tools/flutter_sdk_store_test.dart`、守卫
`fushi/test/build/flutter_sdk_store_guard_test.dart`。

**删除条件**：上游启动脚本与 flutter 工具自己不再受调用方 `GIT_DIR` / `GIT_WORK_TREE` 影响（读 HEAD 前清变量或
改用不受它们影响的方式）时删掉，并确认上面的回归测试对未打补丁的上游脚本仍绿。
