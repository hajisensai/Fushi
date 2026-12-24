# fushi_lints

仓库自己的 analyzer 插件（`analysis_server_plugin`，Dart 3.10 起的官方插件机制）。把「纯语法 / 纯 import / 纯调用形状」的代码不变式写成 lint 规则，随 `flutter analyze` / `dart analyze` 与 IDE 一起报，取代 `fushi/test` 下读源码文本的守卫测试。

## 怎么生效

- 挂载点：`fushi/analysis_options.yaml` 与 `packages/{fushi_anki,fushi_audio,fushi_cli,fushi_compute,fushi_core,fushi_corpus,fushi_dictionary,fushi_engine,fushi_ffi_view,fushi_music,fushi_p2p,fushi_rwkv,fushi_server,fushi_srs,fushi_torrent,fushi_web_core}/analysis_options.yaml`（全部纯 Dart 包；Flutter 插件包没挂） 顶层的 `plugins: fushi_lints: path: ../…/fushi_lints`。规则一律 `registerWarningRule`，挂上插件即全部生效，不用逐条打开。
- 分析服务器会把本包当路径依赖装进 `~/.dartServer/.plugin_manager/<hash>/`（Windows 在 `%LOCALAPPDATA%\.dartServer`）：为启用的插件生成一个合成包、自己跑 pub 求解、编成 AOT（官方说明：`analysis_server_plugin` 的 `doc/using_plugins.md`）。这次求解跟任何 lock 都无关，**需要能访问 pub.dev 或本机 pub 缓存里已有对应版本**。
- 每个挂载点还带 `plugins: dependency_overrides: analysis_server_plugin: path: …/third_party/analysis_server_plugin`：上游插件服务端收到配置后会把 `dart analyze <文件>` 的范围放大成整个工作区（BUG-6161），而且每个库解析两遍、多记一份细粒度依赖（BUG-6470，`flutter analyze` 的内存大头），这里换成只改这三处的副本。门拒绝不带这一段的挂载点；升级 `analysis_server_plugin` 时按 `third_party/analysis_server_plugin/PATCHES.md` 同步副本（`test/plugin_server_override_test.dart` 会先红；补丁丢了 `test/plugin_server_resolves_once_test.dart` 红）。
- **本包不是根 pub workspace 的成员**（2026-11-29）：没有 `resolution: workspace`，有自己入库的 `pubspec.lock`。插件的依赖本来就由分析服务器单独求解；留在 workspace 里只会把它要的 `analyzer` 大版本和应用侧代码生成器（`fushi_core` 钉的 `drift_dev` 等）绑进同一次求解，互相卡死。本包自己的解析只给门（`tool/gate.dart`）与包测试用，入口是仓库根的 `tool/pub_get_standalone.sh`——`tool/bootstrap.ps1` / `tool/bootstrap.sh` / melos 的 post 钩子 / dist worker 的 prepare / `tool/ci_gate.sh` 都调它，清单只在那一个脚本里；对齐守卫 `fushi/test/build/standalone_packages_guard_test.dart`（packages/ 下的包要么是 workspace 成员、要么登记在那里，登记了的 lock 必须入库，每个入口都得调它）。改了本包的依赖：在本目录 `dart pub get`，把 `pubspec.lock` 一起提交（CI 用 `--enforce-lockfile`，对不上就红）。
- **heavy.dart、dist worker 与 CI 的 analyze 不在分析服务器里跑这些规则**：`fushi/tool/analyze.dart` 先跑不带插件的分析器（`--no-plugins`），它退出后再由 `tool/run_rules.dart` 在自己的进程里跑全部规则（`lib/src/host/plugin_host.dart` 直接驱动同一份插件服务端副本，本包 pubspec 的 `dependency_overrides` 指向它），两份诊断合成一份输出。插件在分析服务器里另有一份完整的分析，同时在内存里时峰值是两份之和。每个挂了插件的被分析文件都要收到规则的回报，少一个或规则崩了就没有结论（退 70），不会显示成「没有问题」。`run_rules.dart` 编成可执行文件按插件内容在本机缓存（`fushi/tool/test_flow/lints_host_store.dart`），所有 checkout 共用。IDE 与直接敲的 `flutter analyze` / `dart analyze` 照旧走分析服务器。
- **分析服务器装不上插件时分析器不报错、只是没有插件诊断，`analyze` 照样 `No issues found`**。所以「analyze 绿」本身不能证明规则在跑，由下面的门证明。
- 规则的开关只有插件注册表这一处，放行只有账本这一处；别的途径（ignore 注释、`analysis_options.yaml`、exclude）门都会拒。
- 改了规则后 IDE 要重启 Dart Analysis Server 才会加载新代码。
- `analysis_server_plugin` 的版本由当前 SDK 的分析服务器决定（Dart 3.14 生成的入口写的是 `^0.3.21-dev`）；它和 `analyzer_testing` 都把 `analyzer` 钉成精确版本，升级 Flutter 时三者一起挪（与 workspace 里 build_runner 一族用哪个 `analyzer` 无关）。

## 账本：`lib/src/ledger/`

规则的放行面只有一份真相——每条规则一个 `RuleLedger`（`lib/src/ledger/<规则>.dart`，汇总在 `ledgers.dart`）：

- `scope`：作用域，每条要么是以 `/` 结尾的目录（管它下面全部文件），要么是一个 `.dart` 文件的完整路径（只管它自己），与 `uncounted` 同一套匹配；
- `kinds`：规则管的全部 kind（不可枚举写 null）；
- `allowances`：现存违规的精确豁免 `Allowance(仓库相对路径, kind, 个数, 理由)`；
- `uncounted`：kind → 不计数的位置（设计系统包装目录这类本职就要构造原控件的「组件实现层」）。每条要么是以 `/` 结尾的目录（盖住它下面全部文件），要么是一个 `.dart` 文件的完整路径（只盖它自己）；不做裸前缀匹配，别的形状门直接红。

规则类（`lib/src/rules/`）只持有账本、写命中逻辑，作用域 / 豁免 / kind 不另写一份。**这个目录只许 import `dart:` 库和目录内的文件**：门要把基线提交里的它原样取出来、不装任何依赖地单独跑（`tool/dump_ledger.dart`）。仓库里不存任何由账本派生的数据文件（以前的 `allowance_budget.json` 已删：派生文件要和源码逐字节一致，两条各自正确的 PR 合并后会对不上）。

## 门：`tool/gate.dart`

```
dart run packages/fushi_lints/tool/gate.dart --base=<提交> [--only=<包目录>] [--no-sentinel]
```

`--base` 与 `--no-base` 必须给一个（漏传直接退出 64）。CI 每条 PR 都跑（`main.yml` 的 build job，不看 `packages/` 有没有改动；只改服务端的 PR 由 `server-gate.yml` 跑 `--only=packages/fushi_server`），合并 / 直推到 `develop`、`main` 的 push 由 `release.yml` 的 checks 再跑一次。入口是 `tool/ci_gate.sh`，基线由 `tool/resolve_base.sh` 定（PR 的 base、push 的 before，都没有时取 origin 上 `develop` 的尖端）。**`resolve_base.sh` 不改变仓库的浅 / 深状态**：基线提交本地已有就不取；缺就交给仓库根的 `tool/git_fetch_commit.sh`——全仓「在已有仓库里按需补一个提交」的**唯一实现**：完整克隆（开发者本机，`.git` 是主 checkout 与全部 worktree 共用的）里不带浅取参数地取，只有仓库本来就是浅克隆（CI）时才只取那一个提交，取完再量一次浅 / 深状态；取不到就报错退出。在完整克隆里带 `--depth` 的 fetch 会写 `.git/shallow` 把历史截断（2026-11-28 真的截断过一次），行为由 `test/resolve_base_test.dart` 在真 git 仓库上守，全仓由 `fushi/test/tools/shallow_fetch_guard.dart` 守（纯 dart:io；单测在 `fushi/test/tools/shallow_fetch_guard_test.dart`）。那条守卫按行判、不解析命令结构：扫 `git ls-files` 的全部被追踪文件（只排除 `.claude/` 以外的 Markdown），任何一行出现浅取参数（`--depth` / `--deepen` / `--shallow-*` / `--unshallow` / `--update-shallow`，含前缀缩写与 `=值` 形态）或直接碰 `.git/shallow`，除了共享实现里恰好 1 行，都必须在守卫的 `reviewedLines` 里逐行登记（文件 + 原文 + 次数 + 理由），并把同一个文件里的 `reviewedTotal` 改成新的合计（它必须恰好等于登记总次数，不是配额——用处是让登记的增减在 diff 里多一处显眼的数字，评审看这两处）。唯一的词法放行：`--depth` / `--deepen` 必须带取值，后面紧跟 `==` `!=` `<` `>` `;` `)` `]` `?` `&&` `||` 的是同名变量的前置自减（`--depth == 0`、`--depth;`），不命中；后面跟逗号的照样命中（`[fetch, --depth, 1]` 是真参数）。此外没有豁免：`git clone --depth`（理由写克隆进哪个新目录）、别的工具的同名参数（ostree / codesign）、整行注释都一样要登记。因为扫的是全仓，任何文件被改都要跑它：CI 上 `.github/workflows/history-guard.yml` 的 `no-old-history` job 对每条 PR / 每次推送无条件跑 `dart fushi/test/tools/shallow_fetch_guard.dart`（不带路径过滤），本地预检与 `main.yml` 快门靠测试文件声明的触发 glob `**` 选中；两处都由那份测试钉住。别处要这个能力就调 `bash tool/git_fetch_commit.sh <远端> <SHA>`，不要自己写带 `--depth` 的 fetch。五项检查，任何一项不过都非零退出：

1. **账本结构**：规则与账一一对应且是同一个对象；每条豁免的文件存在、在作用域内、额度为正、带理由、kind 归规则管、不重复；作用域前缀属于某个现存的包（包改名 / 挪走后账本没跟就红，否则规则在新位置上静默失效）；不计数的位置是「以 `/` 结尾的现存目录」或「现存的 `.dart` 文件」、在作用域内。
2. **放行只走账本**：
   - 作用域内被分析的源文件里不许有能压掉插件诊断的注释：`// ignore:` / `// ignore_for_file:` 写 `fushi_lints/<名字>`、写插件的诊断名、或 `type=lint`（按类型整批压，会连插件诊断一起压掉——要压别的 lint 就写出它的名字）。用的是分析服务器过滤插件诊断的同一个解析器（analyzer 的 `IgnoreInfo`）。
   - 挂载点的 `analysis_options.yaml`：`plugins: fushi_lints:` 下只许有 `path`（且指向本包），文件任何位置不许出现插件的诊断名（`analyzer: errors:`、`linter: rules:`、`diagnostics:` 都算，不管值是什么），不许 `include` 仓库里的文件（第三方 `package:lints/…` 不限）。
3. **规则看得见它该看的文件**：规则作用域内有文件的包必须挂了插件；挂了插件的包必须有文件在作用域内；`lib/` / `bin/` 下不许有嵌套的 `analysis_options.yaml` 或 `pubspec.yaml`；`analyzer: exclude:` 挡住作用域内文件的模式必须登记在 `allowedScopeExcludes`（`lib/src/gate/repo_checks.dart`），被它挡住的每个文件还要过对应的证明——生成文件头几行带 generated 标记，密钥桩没有 import、顶层只有 `const`（手写文件起名 `foo.g.dart` 不放行）。
4. **只减不增**：门把当前账本按「基线求值」的同一条路隔离跑一遍（依赖了 `package:` 当场红），再用 git 取出 `--base` 提交里的账本源码求值，两边比四样：
   - 已经在管的 kind，全仓豁免总额不许变大（调大数字、给新文件加一行都算；文件改名 / 拆分、把一处存量从 A 挪到 B 不改变总额）；
   - 在管的 kind 不许消失或改名，「凡命中都管」不许改成只管列出来的；
   - 作用域前缀不许收窄（目录已不存在的除外）；
   - 基线里已经存在的文件 / 目录不许新划成不计数（新建的包装文件、改名后的目录不受影响）。
   新规则、或规则新纳入的 kind 带着盘点出来的存量进来不算放宽。规则整条删除只在它管的目录也没了时放行。确实要放宽规则是拍板事项，门没有留开关。
5. **哨兵（插件真的加载了、规则真的在跑）**：对每个挂载点的探针文件带环境变量 `FUSHI_LINTS_SENTINEL=1` 跑一次 `tool/run_rules.dart`（一个进程，CI 的规则诊断就是它给的），再对其中一个探针起一次 `dart analyze`（确认分析服务器也装得上这份插件；它给每个点名的路径各编译一份插件，所以不全跑）。这个变量下，`fushi_lints_loaded`（`lib/src/sentinel.dart`）在每个编译单元头上报插件算出的仓库相对路径与注册表，每条规则自己在作用域内的文件上报 `<规则名>_active`。门断言：哨兵出现、路径换算对、注册表与当前源码一致、该生效的规则恰好都报了「在跑」——没加载、路径换算失效、跑的是旧编译产物、规则被任何配置关掉，都会红。每个（挂载点 × 在那里有文件可管的规则）都有探针。平时不设这个变量，什么都不报。

本机跑哨兵要用仓库钉的 SDK（Flutter 3.50 自带的 `dart`）；改了规则只想查静态项用 `--no-sentinel --base=origin/develop`。

## 加一条规则

1. 在 `lib/src/ledger/` 写它的 `RuleLedger`（作用域前缀、kind、现存违规的豁免、不计数的位置），登记进 `ledgers.dart`。
2. 在 `lib/src/rules/` 写一个 `RatchetedRule` 子类：把账本交给父类构造函数，只实现 `collect`（按 AST / element 找命中，**判静态类型或解析出的元素，不判名字字面量**）与两个诊断 code；在 `lib/src/rules.dart` 的 `fushiRules()` 里登记。
3. 在 `test/` 写 `FushiRuleTest` 子类的单测：正例、反例、豁免恰好用满、超额、过期各一条；逃逸形状（别名 / 前缀导入、typedef、tear-off、继承）各一条。
4. 作用域扩到新的包时，在那个包的 `analysis_options.yaml` 挂上插件（不挂门会红）。
5. 删掉它取代的文本守卫与只为它存在的说明，并改掉引用旧守卫的注释 / 文档。

## 豁免（棘轮）

- 豁免只写在账本里，**不用 `// ignore:` 在业务代码里铺，也不在 `analysis_options.yaml` 里关规则**（门会拒）。
- 某文件某 kind 的命中数多于登记数：这个文件该 kind 的每一处都报（新增即红）；少于登记数：在文件头报 `<规则名>_stale_allowance`，把数字调小或删行。所以 analyze 绿时，豁免总额恒等于真实存量。
- 迁走一处存量就把对应的数字调小 / 删行，不需要同步任何别的文件；两条 PR 各迁各的可以干净合并。

## 规则管不到的

单个库之外的不变式（跨文件注册一一对应、i18n 引用、YAML / CMake / pbxproj 等非 Dart 文件）不做成 lint；它们应由登记源生成，或留作文本守卫。

## 测试

先解析本包自己的依赖（`bash tool/pub_get_standalone.sh`，bootstrap 已经做过），再 `dart test`（CI 的包测试 runner 用 `flutter test` 跑同一批文件）。`test/gate_test.dart` 用合成输入逐分支校验门自身的判据。
