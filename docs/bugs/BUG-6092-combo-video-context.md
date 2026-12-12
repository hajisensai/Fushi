## BUG-6092 · CLI 视频作品查询和拆分误用 EPUB 配置
- **报告**：2026-12-12（代码审查，反馈 fjpcbAnTKv）
- **真实性**：✅ 真 bug。视频与 EPUB 的字幕样式不同时，CLI 对视频 UID 执行 combo work-split 会把 EPUB 的值固化到作品层。原 fushi/lib/src/ops/ctl_profile_combo_routes.dart:29-30 只解析书籍上下文，纯视频没有有声书身份便取 EPUB，且漏读 video_books.language。profile_repository.dart:1754-1785 按这个错误的媒体和语言层复制生效值。
- **[x] ① 已修复** — 按作品键先识别视频行，视频和播放器共用 videoProfileContext，书籍继续用原有正文、漫画、字幕书和有声书身份解析。查询、拆分和恢复都读取同一个作品上下文。
- **[x] ② 已加自动化测试** — fushi/test/profile/combo_editor_test.dart 写入视频行和独立视频字幕样式，核对媒体、语言、拆分与恢复前后的来源和取值。media_type_binding_video_guard_test.dart 检查 CLI 和播放页接线。
- **备注**：既有作品曾手动设置还是误拆分无法区分，保留已有独立值。受影响的作品可对该项恢复继承。
