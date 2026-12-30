# Fushi Layout 试用绑定

来源为 [hajisensai/fushi-layout #229](https://github.com/hajisensai/fushi-layout/pull/229) 的 `bindings/flutter/lib`，版本 `a908ca48bf2cdc8aa2e0543f966e6b6a8736d58c`，经 [Fushi #5423](https://github.com/hajisensai/Fushi/pull/5423) 引入。九份 Dart 文件引入时已逐个核对上游 Git blob，按本仓库工具格式化，并在本地接入章内位置恢复。绑定源文件使用 MPL 2.0，参见 LICENSE。

EPUB 和查词弹窗各自默认使用 WebView。桌面试用需要可信来源、协议匹配的 `fl_view_host`（Windows 为 `fl_view_host.exe`），仅从应用可执行文件所在目录读取。仓库不含预编译宿主。宿主缺失时保留 WebView，关闭试用也可切回。视觉小说和歌词模式保持原有路径。

高亮解码与选区着色同步自 [fushi-layout 的高亮实现](https://github.com/hajisensai/fushi-layout/blob/c59982ef8008aa19de8a2c529c989dd7ba8c5521/bindings/flutter/lib/highlight.dart)。连续流与分页都按宿主的裁剪、变换及路径绘制，选区矩形仍用于定位。只有旧宿主未提供 `overlay` 字段时，选区才按矩形绘制。空路径表示选区被完整裁掉，不能重新涂满外接框。

在 `fushi/` 下运行两组测试。可在测试构建时通过 `FUSHI_TEST_LAYOUT_HOST` 指定可信的绝对路径，复用本机 release 可执行文件，避免往 Flutter SDK 目录复制宿主。该参数只在测试代码中读取。

```sh
dart tool/heavy.dart -- flutter test --no-pub \
  --dart-define=FUSHI_TEST_LAYOUT_HOST=/absolute/path/to/fl_view_host \
  test/reader/fushi_layout_overlay_test.dart test/reader/fushi_layout_integration_test.dart
```
