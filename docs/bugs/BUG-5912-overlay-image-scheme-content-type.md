## BUG-5912 · 三端桌面查词浮窗的 image:// 媒体一律按 application/octet-stream 下发，SVG 外字 / 声调图不显示
- **报告**：2026-12-07（PR #4972 审查提出，合并任务第三轮读原生代码核实）
- **真实性**：✅ 真 bug（代码路径已验证；「SVG 不显示」按浏览器对 `<img>` 不嗅探 SVG 的已知行为推断，未实机截图）。
  浮窗页面生成的 URL 是 `image://?dictionary=<enc>&path=<enc>`（`fushi/assets/popup/dict-media.js:50`），路径全在 query 里；
  Dart 侧只回字节、注释写明 Content-Type 由原生推断（`fushi/lib/src/lookup/global_lookup_controller.dart:2069-2077`）。三端各自按 URL 路径推断：
  - Windows `fushi/windows/runner/global_lookup_window.cpp:362-392`（`MediaContentTypeHeader`，调用 `:3584`）：`:371-375` 截掉 `?` 之后，剩 `image://`，无扩展名 → `:391` octet-stream；
  - macOS `fushi/macos/Runner/GlobalLookupOverlay.swift:215-227`（调用 `:191`）：`url.path` 为空 → `:226` octet-stream；
  - Linux `fushi/linux/lookup_card/card_overlay.cc:270-281`（调用 `:1499-1502`）：`webkit_uri_scheme_request_get_path` 不含 query → `:280` octet-stream。
  所以**所有** image:// 媒体都是 octet-stream；PNG / JPEG 靠嗅探大概照常显示，SVG（`dictionary_media_types.dart:31` 说是主要的外字 / 声调格式）不渲染。
  Dart 已有正确的单一实现 `DictionaryMediaRequest.contentType`（`packages/fushi_engine/lib/dictionary/dictionary_media_types.dart:101-102`），app 内 WebView 在用
  （`fushi/lib/src/pages/implementations/dictionary_webview_media.dart:451-454`），浮窗原生层没用它（同 BUG-1122「扩展名→MIME 多份副本漂移」一类）。
- **[ ] ① 未修复** — 建议修法：`getMedia` 回包改成 `{data, contentType}`（取 `request.contentType`），三端原生删掉各自推断、只透传
  （Windows `flutter_window.cpp` 回包解析 + `MediaContentTypeHeader`；macOS `GlobalLookupOverlay.swift` 回包解析与 `contentType(for:)`；
  Linux `lookup_card/main.cc` 管道协议加 `contentType`、删 `MediaContentType`）。改的是 Dart↔原生通道契约、macOS / Linux 只能 CI 编译验证，本轮没做。
- **[ ] ② 未加自动化测试** — 建议：Dart 侧 `getMedia` handler 单测断言 `image://?...&path=a.svg` 回 `image/svg+xml`；源码守卫禁止三端原生再写扩展名→MIME 推断
  （同步改 `fushi/test/lookup/global_lookup_media_resolve_test.dart:97`、`fushi/test/native/macos_global_lookup_overlay_guard_static_test.dart:200`）；实机浮窗查带 SVG 声调图的词截图。
- **备注**：未核实原生把 dictmedia 一律当 `text/css` 时字体是否受影响。
