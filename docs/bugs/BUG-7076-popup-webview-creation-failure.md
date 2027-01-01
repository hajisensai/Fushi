## BUG-7076 · Windows 上网页视图建不起来时查词一片空白，没有任何提示
- **报告**：2026-12（应用内反馈 vEomZFlLOj：Windows 10 1909，所有词查到了但释义区空白；日志为 `Graphics Context is not valid`）
- **真实性**：✅ 真 bug，两处。
  - 界面：`fushi/lib/src/pages/implementations/dictionary_popup_webview.dart` 的 `onReceivedError` 只处理主框架加载失败；平台视图创建失败时合成的错误没有主框架标记，被直接忽略，弹窗永远空白、错误日志里也没有。
  - 原生：`packages/flutter_inappwebview_windows/windows/custom_platform_view/util/d3dutil.h` 建 D3D 设备时要求 `VIDEO_SUPPORT`（取帧用不到），且只在 `DXGI_ERROR_UNSUPPORTED` 时换 WARP、换了仍带这个标志；别的错误码直接判整个进程不能建网页视图，错误码也不留。
- **[x] ① 已修复** — 弹窗就地显示原因与平台错误原文，并写错误日志，下次查词重新创建；D3D 设备按「硬件+视频 → 硬件 → WARP」依次尝试，每一步失败的错误码写进原生 WGC 日志。
- **[x] ② 已加自动化测试** — `fushi/test/pages/dictionary_popup_push_dedup_test.dart`（创建失败 → 显示说明、放行弹窗层、下次查词重建）。原生部分没有单元测试。
- **备注**：没有 Windows 10 1909 机器，报告者那台机器上图形环境无效的具体错误码未知；原生改动只做了代码层推断，未在那台机器上验证能恢复显示。
