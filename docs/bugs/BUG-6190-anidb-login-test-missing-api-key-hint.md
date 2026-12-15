## BUG-6190 · anidb-login-test-missing-api-key-hint
- **报告**：2026-12-14（用户：设置 › AniDB 填了用户名、密码，客户端名称 / 版本按说明留空，点「测试 AniDB 登录」弹「未测试：请先填写用户名、密码及已注册的客户端名称/版本」）
- **真实性**：✅ 真 bug。真正缺的是 UDP API Key（`packages/fushi_engine/lib/media/video/metadata/anidb_udp_file_client.dart` `AnidbUdpConfig.isAvailable` 要求 `apiKey.isNotEmpty`），而 `fushi/lib/src/media/video/video_settings_actions.dart` `verifyAniDbLogin` 对任何不完整都抛同一句固定文案：漏了 API Key，还让人去填本该留空的客户端（留空走随包身份 `resolveAniDbAppClient`）。另 API Key 栏说明「自行设定」不够直白，用户不知道 Key 是自己定的、在哪设。
- **[x] ① 已修复** — `AnidbUdpConfig.credentialGaps` 按设置页顺序列出用户侧缺项（`isAvailable` 改为由它派生，单一判据）；`aniDbLoginMissingMessage` 逐项点名缺的栏位，自定义客户端不合法才提客户端。API Key 栏说明改为写明「Key 由你自己设定」+ `anidb.net/user/setting → Account → UDP API Key`。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/metadata/anidb_login_missing_message_test.dart`：只缺 Key 时只点名 Key、不提客户端；空配置按顺序列出三项；自定义客户端缺版本报客户端；配齐无缺项。
- **备注**：其它语言的新提示暂用英文回落，API Key 说明的非中英译文保留旧版（内容仍正确，只是没有网址）。
