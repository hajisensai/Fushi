# Fushi Layout 试用绑定

来源为 [hajisensai/fushi-layout #229](https://github.com/hajisensai/fushi-layout/pull/229) 的 `bindings/flutter/lib`，版本 `a908ca48bf2cdc8aa2e0543f966e6b6a8736d58c`，经 [Fushi #5423](https://github.com/hajisensai/Fushi/pull/5423) 引入。九份 Dart 文件引入时已逐个核对上游 Git blob，按本仓库工具格式化，并在本地接入章内位置恢复。绑定源文件使用 MPL 2.0，参见 LICENSE。

EPUB 和查词弹窗各自默认使用 WebView。桌面试用需要可信来源、协议匹配的 `fl_view_host`（Windows 为 `fl_view_host.exe`），仅从应用可执行文件所在目录读取。仓库不含预编译宿主。宿主缺失时保留 WebView，关闭试用也可切回。视觉小说和歌词模式保持原有路径。
