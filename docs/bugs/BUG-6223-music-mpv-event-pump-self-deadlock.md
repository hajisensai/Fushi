## BUG-6223 · 音乐自动切歌后 mpv 事件泵自锁、播放永久静默卡死
- **报告**：2026-12-16（用户：Windows 本机，音乐独占输出开、交叉淡入关）
- **现象**：自动切到下一首后播放永久停住：界面停在 0:00，之后所有打开 / 设属性 / 读属性都不返回，
  按播放无反应，日志里什么都没有。
- **真实性**：✅ 真 bug。根因：
  - `ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/core/initializer_native_callable.dart`
    `_callback`：事件泵在每个 player 的锁里串行 `mpv_wait_event` → `await _handler(event)`，处理完一条才取下一条
    （事件内存只在下一次取事件前有效）。
  - `ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart` `_handler` 的
    `MPV_FORMAT_STRING` 分支（`observePropertyChanges`，BUG-3315 补丁）直接 `await fn.call(value)`；同函数
    `FORMAT_NONE` 分支（BUG-3507）早已改走 `_observerChain`，STRING 分支漏了。
  - `fushi/lib/src/media/music/mpv_music_output_backend.dart` `_ensureInitialised` 把 `_syncPausedDevice`
    挂在 `current-ao` / `current-tracks/audio/id` 上；暂停意图 + 独占 + 有 mpv 项时它
    `await native.getPropertyAsync('aid')`，回复 `MPV_EVENT_GET_PROPERTY_REPLY` 只能由被它堵住的同一个泵取出 → 自锁。
    泵死后 `on_load` 钩子永不放行，`_player.open` 持静态 `NativePlayer.lock` 永等命令回复，引擎 `_resolving` 恒真，
    `play()` 静默返回；静态锁还让其它 player 的加锁操作全排在后面。
  - 同一泵里 `duration` 事件还 `await FallbackBitrateHandler.calculateBitrate`（本地文件 exists + length I/O）；
    缓存按 `Media.normalizeURI(uri)` 查、按原始 uri 存，永远不命中，每首都读一次文件。
- **[x] ① 已修复** — 机制层：`_handler` 不再 await 任何监听器、回复或文件 I/O。两种观测的监听器统一经
  `_enqueueObserverCall` 挂到保序的 `_observerChain`（事件时拷贝值、按事件顺序、退订 / 替换后跳过、dispose 后不跑、
  读或监听器抛异常只打印不断链），监听器里可以 await 读写 / 命令；回退码率改由 `_resolveFallbackBitrate` 在泵外算、
  同 key 只算一次、结果回来时仍是当前媒体才发布，缓存两侧统一用归一化 key。`_handler` 余下唯一的 await 是
  `idle-active` 时的 `await future`（`_create` 那时已收齐回复，余下的辅助 isolate 注册钩子 / NativeReferenceHolder
  不等事件循环、不跑用户代码；保留它是为了让紧随的事件不被当成「初始化前」丢掉，PATCHES.md BUG-6223 写明）。
  同类盘点：app 里 `observePropertyChanges` 调用方共 4 处（音乐后端 3 个属性、原盘菜单 2 处、图形字幕时间 1 处、
  SRS 卡片视频片段 1 处），upstream `observeProperty` 在 app 里已无调用方；修机制后它们都不再可能堵泵，原盘菜单
  里过时的「不能 await，否则堵死事件循环」注释改成按新契约说明。PATCHES.md 原「回调里不许 await 异步请求」的约定
  （把责任压给调用方）改为由补丁保证。
- **[x] ② 已加自动化测试** — `fushi/test/third_party/media_kit_observer_listener_await_test.dart`（真 libmpv：
  比值订阅监听器里 await `getPropertyAsync` + `setProperty` 能完成、另一属性的事件照常到达、监听器按事件顺序、
  抛异常的监听器不断链；用修复前的 real.dart 跑同一测试超时判红）；源码守卫
  `fushi/test/third_party/media_kit_event_loop_never_waits_guard_test.dart`（`_callback` 只 await 处理函数、
  `_handler` 只 await `future`、监听器只在 `_enqueueObserverCall` 里调用、回退码率不在泵里算且缓存同 key）。
- **备注**：未在用户的独占输出设备上复测原始失败路径（自动切歌 + 独占）；真 libmpv 测试覆盖的是同一机制
  （监听器内 await 回复）。
