## BUG-6881 · Android 自编包的查词弹窗没有底，词条直接叠在书页上
- **报告**：2026-12-28（Android 真机试用从源码编的包）。漫画里查词，弹窗面板是透明的，词条文字压在漫画画面上。
- **真实性**：✅ 真 bug，**只影响用非 stable 通道的 Flutter SDK 编的包**。Flutter 3.50 的工具按 SDK 通道决定 HCPP（Hybrid Composition++）默认值：stable 关，master / beta 与从 git 检出、认不出通道的 SDK 开，并把 `io.flutter.embedding.android.EnableHcpp=true` 写进产物 manifest。CI 用 stable 装的 SDK，官方包里没有这一项。HCPP 把 Flutter 层里被后一个平台视图盖住的部分裁掉（引擎 `external_view_embedder_2.cc`），而查词弹窗的面板底由 Flutter 画、文字由透明的弹窗 WebView 画，叠在正文 WebView 上时底就被挖空。
  - `fushi/android/app/src/main/AndroidManifest.xml:428` 原有的 `EnableSurfaceControl=false`（BUG-535）本意就是关掉这条合成路径，但 3.50.3 的引擎和工具都已不读这个键。
- **[x] ① 已修复** — `b408510bbb`。manifest 明写 `EnableHcpp=false`，显式值优先于工具按通道给的默认；删掉不起作用的旧键。
- **[x] ② 已加自动化测试** — `fushi/test/android/manifest_surface_control_guard_test.dart`：`EnableHcpp` 必须明写 `false`，旧键不许再出现。合成结果只有真机看得见，守卫只管 manifest 契约。
- **备注**：用非 stable 通道的本地 SDK 重编 release 包，产物 manifest 里已是 `EnableHcpp=false`（修前为 `true`）；真机上弹窗恢复不透明的底。BUG-535 那台 Android 11 设备同样没有复测。
