## BUG-6479 · 浏览器扩展：YouTube 直播聊天 / 聊天回放里查不了词；弹出式聊天被当成视频页
- **报告**：2026-12-25（反馈 Hy6kYN81-V：扫描直播聊天要像扫描评论区一样，卡片里绝不能带视频的音频和字幕）
- **真实性**：✅ 真 bug。
  - 聊天栏是同源 iframe（`/live_chat`、`/live_chat_replay`）。`tools/browser-extension/manifest.json` 的主脚本组
    没有 `all_frames`，只进顶层页；子 frame 的按需注入闸门 `tools/browser-extension/frame-gate.js:19`（修复前）
    只放行 `about:` 页面，所以聊天里悬停查词没有任何反应。
  - 同类：聊天页网址可带 `v` 参数（弹出式聊天窗口 `/live_chat?is_popout=1&v=…` 是顶层页，主脚本本来就在里面），
    `tools/browser-extension/subtitle-providers.js:10` / `:19`（修复前）按域名和 `v` 认成视频页：请求那个视频的字幕、
    剪辑来源为 `queue`。`tools/browser-extension/youtube-bridge.js:37` 同样会替它取字幕轨。
  - 例句：一行聊天的时间 / 用户名 / 正文全是行内元素，按渲染块取句（BUG-6393）分不开。
- **[x] ① 已修复** — `frame-gate.js` 的放行条件收成一处 `frameKind`：about: 对话框或 YouTube 聊天页，仍等查词手势
  才注入；聊天里触发键设为「无需按键」时悬停即唤起，触屏第一次触摸唤起。`fushiIsYoutubeLiveChat` 在站点 / 视频身份
  处就把聊天页判成非视频页，剪辑来源、字幕、批量队列随之全空。`content.js` 的例句取整条消息（`#message`，
  普通 emoji 用 alt 还原，自定义表情略过）。子 frame 没有标题时 `documentTitle` 用所在页面的标题，与评论区一致。
- **[x] ② 已加自动化测试** — `tools/browser-extension/embedded-frame-lookup.test.js`（闸门与站点判据用同一组网址）、
  `page-sentence.test.js`（聊天制卡请求只有词条、例句、标题）、`youtube-bridge-backoff.test.js`（聊天页零取轨请求）。
- **备注**：用真 Chromium 加载扩展、假服务端接收请求复测：真实直播的聊天 iframe 和弹出式聊天窗口都能查词、制卡，
  修复前的扩展在同一直播的 iframe 里零查词请求。回放页因 YouTube 要求登录才能播放，聊天消息加载不出来，
  只在真实的 `/live_chat_replay` frame 里放一条模拟消息验过。
