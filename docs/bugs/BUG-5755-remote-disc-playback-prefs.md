## BUG-5755 · 远端光盘起播不读按条目记的音量 / 倍速；各起播入口各抄一段页面偏好读取、各漏一块
- **报告**：2026-12-02（PR #4779 复审发现，集成方拍板「当 bug 修，与其它起播路径共用同一个读取入口」）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/video_fushi_page.dart` 的 `_initRemoteDisc` 直接 `_applyLoad`，没有任何 `_readPersistedVolume()` / `_readPersistedSpeed()`，`_applyLoad` 拿的是字段初值（音量 100、倍速 1.0），用户在这张光盘上调过的音量 / 倍速一重进就丢；字幕样式、asbplayer 配置、控件布局、自定义动作、fit、HDR 也全按默认。同一类：本地（`_initVideo`）、远端（`_initRemote`）、网页（`web_source.part.dart` `_initWebSource`）各自抄了一段读取，且各漏一块——远端与网页不读「窗口跟随视频比例」，网页不读 HDR 输出（远端漏 fit / HDR 的上一次就是 BUG-2691）。
- **[x] ① 已修复**：新增唯一读取入口 `_restorePagePlaybackPreferences()`（倍速、音量、字幕样式、asbplayer、控件布局、沉浸布局、自定义动作、窗口比例锁、fit、HDR），四个起播入口（含 `_initRemoteDisc`）都只调它，原来的四段复制删掉。
- **[x] ② 已加自动化测试**：`fushi/test/media/video/video_volume_persist_static_test.dart` 按 AST 钉住：`_readPersistedVolume` / `_readPersistedSpeed` 只在这个入口里调；起播入口（`_initVideo` 及它分流出去的每个 `_init*`，加网页的 `_initWebSource`）里每一处起播调用（`_applyLoad` / `_loadSingle` / `_openRemoteEpisode` / `loadWeb`）之前都已调过它。去掉 `_initRemoteDisc` 里那一句会红。
- **备注**：光盘播放中途选标题（`disc_menu.part.dart` 改 `_discBookUid`）不重读音量，那是播放中换身份、读了音量会跳变，不在本 bug 范围。
