## BUG-6162 · popup-audio-url-cache-stale
- **报告**：2026-12-14（用户：Windows 上在「管理音频来源 › 本地库 › 来源顺序」改了子来源顺序和开关，设置已保存，但查词发音不变）
- **真实性**：✅ 真 bug。设置链路本身是通的：关闭对话框 → `AppModel.setLocalAudioDbSources` → `LocalAudioManager.setSourcesFor` → `setEntries` 持久化并把只含启用源、按优先级排好的 `sourceOrder` 推给 `TtsChannel`；桌面 `LocalAudioDb.queryMeta` 和 Android `TtsChannelHandler` 都按这个 order 过滤和排序。根因在弹窗 JS：`fushi/assets/popup/popup.js:192` 的 `audioUrls` 是页面级全局缓存，按「词条下标 + 请求键」命中，以前从来不清。查词弹窗的 WebView 是热槽，跨查词不重载，所以同一个词再查时会按同一下标、同一个键命中上一轮解析出来的 URL，跳过宿主，新的来源顺序 / 开关就永远轮不到这个词。改远端音频源列表也是同一个症状。所有平台（Windows / macOS / iOS / Android / 浏览器扩展）共用这份 popup.js。
- **[x] ① 已修复** — `resetAudioUrlCache()`，在 `window.renderPopup` 换代时调用：播放缓存只活在当前这一轮查词结果里，本轮内的重播和制卡回落照旧复用，下一轮查词重新问宿主。三份 popup.js 镜像同步。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/popup_asset_behavior_test.js` 的 `testNewLookupRenderDropsWordAudioCache`：同一个词先解析一次，同一轮内重播命中缓存；`renderPopup` 换代后再解析，必须再问宿主一次。修复前这条红（`must re-resolve ...`），修复后绿。由 `popup_mine_audio_fresh_resolve_static_test.dart` 用 node 驱动进 CI。
- **备注**：
