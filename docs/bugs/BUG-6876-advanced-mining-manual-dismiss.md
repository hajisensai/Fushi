## BUG-6876 · 高级制卡提交后无法手动关闭
- **报告**：2026-12-30（用户反馈按下制卡后，提取音频、处理媒体或等待 Anki 时无法手动关窗，打断阅读）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/mining/advanced_mining/advanced_mining_dialog.dart:149-201,293-300` 的确认和取消共用忙碌锁。锁同时保护跨 WebView 回点、句子草稿和媒体会话。单纯放开退出会重新引入 BUG-2627 的回点落空，以及 BUG-2634 的阅读器排队期间丢草稿。原来 `reader_fushi_page.dart:4959` 在队列执行时才读草稿，`dictionary_popup_webview.dart:2230` 还只存一组在途选择。
- **[x] ① 已修复** — 提交时冻结编辑值及阅读器输入，独立保留每次回点和媒体会话至宿主接管。提交后可直接退出原路由，保留原有自动关闭、查重、覆写、通知及 BUG-4371 视频后台策略。旧回包不清新草稿、不关新弹窗。集成到 `develop` 时：弹窗脚本改动搬回真源 `tools/popup/src/00-core.js` 再拼装；回点标识改成一次性随机标识（`dictionary_popup_webview.dart` `_newConfirmToken`），不用进程内自增号；「同一次查词里又开了下一次高级制卡，先前那张落地不关弹窗」并进 `MineSettlement.begin(requestCurrent:)`，与 BUG-6937 的查词身份同一处判定。
- **[x] ② 已加自动化测试** — `advanced_mining_dialog_test.dart`、`advanced_mining_controller_test.dart`、`confirm_mine_round_trip_test.dart`、`mine_entry_by_index_overrides_test.dart`、`close_popup_after_mining_test.dart` 和 `popup_asset_behavior_test.js` 覆盖取消、手动退出、正常自动关闭、后台成功与失败、数据隔离、重复提交及过期回包。
- **备注**：Node 弹窗行为测试通过。Flutter 定向测试在集成分支上已跑绿（21 个文件）。待在 Android 和 Windows WebView2 上复测长时间制卡时关闭、随即查下一词以及视频续播。
