## BUG-5617 · 移动端 AnkiConnect 强制要求 API key，却从不问插件要不要、对不对
- **报告**：2026-11-28（Discord：iPad 用户不想买 AnkiMobile，改连电脑上的 AnkiConnect，卡在「API key 无效」；另一用户回「随便填 1234 就行」）
- **真实性**：✅ 真 bug。
  - 移动端开启「改用 AnkiConnect」的门槛是客户端自定的「key 非空」：`packages/fushi_anki/lib/src/anki_models.dart:468`（改前）
    `ankiConnectUsableOnMobile => useAnkiConnectOnMobile && ankiConnectApiKey.trim().isNotEmpty`，设置页
    `fushi/lib/src/pages/implementations/anki_settings_page.dart:1816`（改前）据此拒绝打开开关。
  - 但要不要 key 只由插件配置决定：AnkiConnect 默认 `apiKey: null`，根本不校验；请求层
    `ankiconnect_service.dart` 也只在 key 非空时才带 `key`。于是插件没设 key 时，用户被逼着随手填一串没人看的数字
    （社区口口相传「填 1234」）；插件设了 key 时，填错也照样放行，要到第一次制卡才报 `valid api key must be provided`。
    这道门既不提供安全性，也不告诉用户该填什么。
  - 连带的 BUG-1608 机制（清空 key 时自动关开关、启动期把「开着但 key 空」改回 false）都建立在这条错误判据上。
- **[x] ① 已修复**
  - 判据交还给插件：新增 `AnkiConnectService.probe()` → `AnkiConnectProbeOk / ApiKeyRejected / Failed`（`checkConnection` 改由它派生，
    错误文案常量 `kAnkiConnectApiKeyError`）。设置页打开开关前用当前 host / port / key 探测，不过就不开，并按原因提示
    （`anki_connect_mobile_api_key_rejected` 指向插件配置里的 `apiKey`；`anki_connect_mobile_unreachable` 带连接错误）。
  - 删掉 `ankiConnectUsableOnMobile`：运行时后端直接跟开关走；`setUseAnkiConnectOnMobile` 去掉 `apiKey` 参数；启动期存量修复、
    清空 key 时的自动关开关、以及 `anki_connect_mobile_api_key_required` / `anki_connect_mobile_disabled_key_cleared` 文案一并删除。
  - `anki_connect_api_key_hint` / `anki_connect_use_on_mobile_hint` 改写为「插件设了 apiKey 才填同一个值，没设留空」。
- **[x] ② 已加自动化测试**
  - `packages/fushi_anki/test/ankiconnect_service_test.dart`：probe 四态（接受 / 插件拒绝 key / 其它插件错误 / 传输失败）。
  - `fushi/test/platform/mobile_anki_backend_selection_test.dart`：key 为空时持久化选择照样恢复且不改写存储；源码守卫断言开关处理走
    `.probe()` 与 `mobileAnkiConnectProbeMessage(`，且不再出现 `ankiConnectApiKey.trim().isEmpty`；拒绝理由映射三态。
- **备注**：未在 iPad 真机上连局域网 AnkiConnect 复测，本机没有 iOS 真机链路。
