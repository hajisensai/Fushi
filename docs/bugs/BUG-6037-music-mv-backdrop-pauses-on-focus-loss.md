## BUG-6037 · 音乐歌词页的 MV 视频背景只在窗口有焦点时显示，切到别的窗口就消失
- **报告**：2026-12-10（用户：Windows 上歌词页的 MV 背景一切到别的窗口就没了，回落成模糊封面背景）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart:449`（修前）`didChangeAppLifecycleState` 里 `_foreground = state == AppLifecycleState.resumed`，`_sync`（修前 :399-403）在非前台时 `_setVisible(false)` 并暂停 MV。桌面端窗口失焦时引擎报的是 `inactive` 而不是 `hidden`：Flutter Windows 嵌入层 `WindowsLifecycleManager::UpdateState`（`engine/src/flutter/shell/platform/windows/windows_lifecycle_manager.cc`）在「有可见窗口但都没焦点」（`WM_KILLFOCUS`）时报 `kInactive`，只有没有可见窗口（`SIZE_MINIMIZED` / `WM_SHOWWINDOW` 隐藏）才报 `kHidden`。于是「切到别的窗口」被当成进后台，MV 停掉、背景回落。
- **[x] ① 已修复**：判据改成「窗口还看得见」——新增 `musicMvBackdropRunsIn(AppLifecycleState)`：`resumed` / `inactive` 放（桌面失焦、iOS 控制中心 / 来电横幅、Android 分屏另一半拿焦点，画面都还在），`hidden`（桌面最小化 / 隐藏、移动端进后台的过渡态）/ `paused` / `detached` 停。控制器初值按绑定当前的生命周期算，状态没变（resumed ↔ inactive）时不重跑对齐。
- **[x] ② 已加自动化测试**：`fushi/test/pages/music_lyrics_mv_backdrop_test.dart` `musicMvBackdropRunsIn` 组：五种生命周期逐一断言（inactive 放、hidden / paused / detached 停）。控制器本身要 libmpv 播放器，单测里建不出来，判据抽成纯函数测。
- **备注**：同类判据 `readerVisibleForLifecycleState`（有声书，BUG-3777）也把 inactive 算可见。
