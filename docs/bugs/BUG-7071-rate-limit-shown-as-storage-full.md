## BUG-7071 · 云盘请求太频繁被限流，界面却说云端空间已满
- **报告**：2027-01-01（应用内反馈 HMa5cA315q）
- **真实性**：✅ 真 bug。`fushi/lib/src/sync/sync_error_messages.dart` `_friendlyClause` 看到错误文字里有 quota 就当空间满；OneDrive 的 429 回包、Google Drive 的每分钟请求配额也带这个词。自动备份那边另有一份分得清的判据（`cloud_backup_mirror.dart`），两处不一致。
- **[x] ① 已修复** — 两处共用 `fushi/lib/src/sync/cloud_error_text.dart`：先认限流（429、activityLimitReached、throttled、rateLimitExceeded……），再认空间满；带状态码的错误先看状态码。限流单独给一句「请求太频繁，过几分钟再试」。
- **[x] ② 已加自动化测试** — `fushi/test/sync/sync_error_messages_test.dart`「限流不说成空间满」、`fushi/test/sync/backup_folder_mirror_test.dart`。
- **备注**：状态码只认「HTTP 429」「status: 507」这类写法，消息里碰巧出现的数字不算。
