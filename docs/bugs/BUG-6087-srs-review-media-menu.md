## BUG-6087 · 复习卡面原生右键菜单缩放失效，封面和视频无法直接查看及复制
- **报告**：2026-12-12（反馈 H8Uu3pVmMR，拍板台 EpFPm7M2Eh）
- **真实性**：✅ 真 bug。截图中的下载、播放速度、画中画是 Chromium 视频控件的原生弹窗。原 fushi/lib/src/pages/implementations/srs/srs_card_face.dart:3057、3125 只禁用了桌面浏览器右键，图片只处理普通点击。srs_review_page.dart:2497 还会把媒体右键当成切换顶栏。srs_fushi_card_view.dart:2723 与 srs_html_card_view.dart:879 原先无复制入口，链接会独占点按。
- **[x] ① 已修复** — 原生、HTML 与 WebView 卡面使用同一套宿主图片菜单，复制从实际图源解码。桌面视频更多菜单交给宿主，按视口比例定位，播放操作绑定原视频。媒体右键优先认领。复习页的分派计划在 universal 后声明鼠标菜单层，卡面触发器可直接解析菜单绑定。
- **[x] ② 已加自动化测试** — fushi/test/srs/srs_media_actions_test.dart、srs_card_image_size_test.dart、fushi/test/webview/webview_bridge_capability_test.dart。
- **备注**：尚需 Windows 真机核对 WebView2 控件和原生剪贴板。
