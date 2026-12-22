# iOS 商店受限能力的代码拆分

起因：App Store 2.5.19 拒审（build 32563，2026-12-01）——受限能力只在运行时藏了入口，实现仍编进 iOS
二进制。所有者 2026-12-22 拍板（拍板台 `design-ios-store-code-split`）：受限实现**不进 iOS 二进制**。
不许用改名、混淆、加密字符串躲扫描。

## 结构

| 文件 | 作用 |
|---|---|
| `fushi/lib/app_main.dart` | app 主体 `runFushiApp`，两个根库共用 |
| `fushi/lib/main.dart` | iOS 以外的根库：先 `installRestrictedFeatures()` 再启动 |
| `fushi/lib/main_ios.dart` | iOS 根库：不 import 任何受限实现。Runner 构建阶段 `ios/check_flutter_target.sh` 拦别的入口 |
| `fushi/lib/src/restricted/restricted_slot.dart` | `RestrictedSlot<T>`：公共代码只持有接口，实现由登记装入 |
| `fushi/lib/src/restricted/<域>_feature.dart` | 该域的窄接口 + 槽（公共代码可 import） |
| `fushi/lib/src/restricted/full/<域>_install.dart` | 该域的实现与安装函数，由 `install_restricted_features.dart` 调用（公共代码**不许** import） |

## 规则

1. 受限目录清单与「已清零 / 待拆」基线在 `fushi/test/build/ios_import_graph_guard_test.dart`：从
   `main_ios.dart` 遍历 import / export / part，碰到受限文件即红。基线只减不增。
2. 判据不变：界面仍先问 `StoreRestrictedCapability.isAvailable`，过了门才取槽；公共代码不写 `Platform.isIOS`。
3. iOS 仍需要的东西（用户自配服务器 OPDS / AList / Kavita / Audiobookshelf / 媒体服务器、互联下载、字幕搜索与
   补全、旧库里来自受限源的条目的读取 / 展示 / 删除）留在公共侧：把中性模型与逻辑**移出**受限目录，不在 iOS 上砍掉功能。
4. 接口按「公共代码要做什么」命名、粗粒度；不把受限类型漏进签名，也不照抄实现的全部方法。
5. DB 表、偏好键、磁盘目录、wire key 一律不动。
6. 独立入口（`popup_main.dart` 等）用到受限能力时自己调 `installRestrictedFeatures()`。

## 下载域

- `models/download_center.dart` 的 `DownloadCenter` 是公共基类（保活、按需字幕供应商、读任务记录）；`DownloadCenterHost`
  是它的完整实现，由 `downloadsFeature.createDownloadCenter` 建。受限代码与测试用 `downloadCenter.full` 取完整类型，公共代码不许。
- 三个槽：`downloads_feature.dart`（数据层与宿主）、`downloads_ui_feature.dart`（页面 / 对话框 / 设置分类）、
  `downloads_ops_feature.dart`（操作路由与设置正文）。
- iOS 上宿主步骤 `n1/legacy_plans_final` 是 `AbsentHostStep`：跳过、不记账本，旧计划文件原样留着。它**不能**写成
  `PendingHostStep`——登记位已是 implemented，执行器会在构造期抛错，app 每次启动都初始化失败。

## Dart 之外

| 内容 | 怎么不进 iOS 包 |
|---|---|
| 资源 | `fushi/pubspec.yaml` 的条目写 `platforms:`（不含 `ios`）；iOS 上的公共代码不许读这些资源 |
| 原生代码 | cargo feature：`native/fushi_ios_umbrella` 依赖时关掉。不编的绑定文件 / 源码目录登记在 `native/crates.json` 的 `platforms.ios.without`，`verify_abi.sh --ios` 据此核对「该有的都在、不该有的不在」。`NativeFn` 整域一次性查符号，所以只在部分平台有的符号要单独一个 Dart 库 |
| 文案 | iOS 构建用 `gen_i18n.dart --entry=lib/main_ios.dart`：只留可达代码点名的 key，漏了就编译失败。本地跑过之后不带 `--entry` 再跑一次即恢复全量 |
| 产物 | `tool/ios_store_scan.py <ipa>` 在传 TestFlight 之前扫成品包：受限库 URI（取自守卫的 `kRestrictedPaths`）、域名与符号、资源路径，命中即失败。加规则要写理由，并确认它在拆分前的包上真能命中 |
