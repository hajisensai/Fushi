# fushi_lints

仓库自己的 analyzer 插件（`analysis_server_plugin`，Dart 3.10 起的官方插件机制）。把「纯语法 / 纯 import / 纯调用形状」的代码不变式写成 lint 规则，随 `flutter analyze` / `dart analyze` 与 IDE 一起报，取代 `fushi/test` 下读源码文本的守卫测试。

## 怎么生效

- 挂载点：`fushi/analysis_options.yaml` 与 `packages/{fushi_core,fushi_audio,fushi_engine,fushi_server}/analysis_options.yaml` 顶层的 `plugins: fushi_lints: path: ../…/fushi_lints`。规则一律 `registerWarningRule`，挂上插件即全部生效，不用逐条打开。
- 分析服务器会把本包当路径依赖装进 `~/.dartServer/.plugin_manager/<hash>/`（Windows 在 `%LOCALAPPDATA%\.dartServer`）并自己 `pub get`、编成 AOT（跟 workspace 的 lock 无关），**需要能访问 pub.dev 或本机 pub 缓存里已有对应版本**。
- **装不上时分析器不报错、只是没有插件诊断，`analyze` 照样 `No issues found`**。所以「analyze 绿」本身不能证明规则在跑，由下面的门证明。
- 改了规则后 IDE 要重启 Dart Analysis Server 才会加载新代码。
- `analysis_server_plugin` 的版本由当前 SDK 的分析服务器决定（Dart 3.14 生成的入口写的是 `^0.3.21-dev`）；它和 `analyzer_testing` 都把 `analyzer` 钉成精确版本，升级 Flutter 时三者一起挪，workspace 里 build_runner 一族也跟着同一个 `analyzer`。

## 门：`tool/gate.dart`

```
dart run packages/fushi_lints/tool/gate.dart [--base=<提交>] [--only=<包目录>] [--no-sentinel]
```

CI 每条 PR 都跑（`main.yml` 的 build job，不看 `packages/` 有没有改动；只改服务端的 PR 由 `server-gate.yml` 跑 `--only=packages/fushi_server`）。四项检查，任何一项不过都非零退出：

1. **哨兵（插件真的加载了）**：在每个挂载点带环境变量 `FUSHI_LINTS_SENTINEL=1` 起一次 `dart analyze`。这个变量下，规则 `fushi_lints_loaded`（`lib/src/sentinel.dart`）在每个编译单元头上报一条 info，消息里带插件算出的仓库相对路径、对该文件生效的规则、注册表里的全部规则。门断言这三样与它自己按当前源码算出来的一致——没加载、路径换算失效（规则会整条静默跳过）、分析服务器跑的是旧编译产物，都会红。平时不设这个变量，哨兵什么都不报。
2. **规则看得见它该看的文件**：规则作用域内有文件的包必须挂了插件；挂了插件的包必须有文件在作用域内；`lib/` / `bin/` 下不许有嵌套的 `analysis_options.yaml`（会顶掉 `plugins:` 段）；`analyzer: exclude:` 挡住作用域内文件的模式必须登记在 `allowedScopeExcludes`（`lib/src/gate/repo_checks.dart`，目前只有生成文件与密钥桩）。
3. **豁免表结构**：每条豁免的文件存在、在作用域内、额度为正、带理由、kind 归规则管、不重复；设计控件的实现层路径存在。
4. **豁免只减不增**：`allowance_budget.json` 是由规则源码派生的额度账本（每条规则管哪些 kind、每个 kind 全仓豁免总额），必须与源码一致（`--write-budget` 重写）；给了 `--base` 时再和那个提交里的账本比，**已经在管的 kind 总额变大就红**。新规则、或规则新纳入的 kind 带着盘点出来的存量进来不算涨。

本机跑哨兵要用仓库钉的 SDK（Flutter 3.50 自带的 `dart`）；改了规则只想查结构与账本用 `--no-sentinel`。

## 加一条规则

1. 在 `lib/src/rules/` 写一个 `RatchetedRule` 子类：`appliesTo`（作用域，按仓库相对路径）、`collect`（按 AST / element 找命中，**判静态类型或解析出的元素，不判名字字面量**）、`allowances`（现存违规的精确豁免）、`managedKinds`（规则管的全部 kind，不可枚举写 null）。
2. 在 `lib/src/rules.dart` 的 `fushiRules()` 里登记。
3. 在 `test/` 写 `FushiRuleTest` 子类的单测：正例、反例、豁免恰好用满、超额、过期各一条；逃逸形状（别名 / 前缀导入、typedef、tear-off、继承）各一条。
4. `dart run tool/gate.dart --write-budget` 更新账本，一起提交。
5. 作用域扩到新的包时，在那个包的 `analysis_options.yaml` 挂上插件（不挂门会红）。
6. 删掉它取代的文本守卫与只为它存在的说明，并改掉引用旧守卫的注释 / 文档。

## 豁免（棘轮）

- 豁免是 `Allowance(仓库相对路径, kind, 个数, 理由)`，写在规则源码里，**不用 `// ignore:` 在业务代码里铺**。
- 某文件某 kind 的命中数多于登记数：这个文件该 kind 的每一处都报（新增即红）；少于登记数：在文件头报 `<规则名>_stale_allowance`，把数字调小或删行。
- 把数字调大、或给新文件加一行来放行新违规：账本总额变大，门的 `--base` 比较会红。文件改名 / 拆分、把一处存量从 A 文件挪到 B 文件不改变总额，不受影响。
- 「组件实现层」这种本职就要构造原控件的位置（例如设计系统包装目录）不走豁免，在规则里按前缀声明，不计数。

## 规则管不到的

单个库之外的不变式（跨文件注册一一对应、i18n 引用、YAML / CMake / pbxproj 等非 Dart 文件）不做成 lint；它们应由登记源生成，或留作文本守卫。

## 测试

`dart test`（CI 的包测试 runner 用 `flutter test` 跑同一批文件）。`test/gate_test.dart` 用合成输入逐分支校验门自身的判据。
