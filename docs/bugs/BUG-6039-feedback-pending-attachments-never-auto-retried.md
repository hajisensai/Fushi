## BUG-6039 · feedback-pending-attachments-never-auto-retried
- **报告**：2026-12-10（用户：维护者，拍板台 9XCCWWj6qw「截图丢了，保留期调高一点」）
- **真实性**：✅ 真 bug。反馈 #9XCCWWj6qw（2026-12-03 12:15Z，Windows）`meta.screenshots=1`、`logs_attached=true`，服务端附件列表为空。本机 `error_log.txt`：12-03 20:16（UTC+8）`feedback.upload_screenshot` / `feedback.upload_log` 均为 `ClientException: Connection closed before full header was received`（`attachments/s0`、`attachments/log`），字节按设计进了待传区；12-09 23:19 详情页手动「重试上传」两次都是 `403 attach_window_closed`，按永久拒收丢弃了本机字节。根因两处：
  - `fushi/lib/src/feedback/feedback_service.dart`（修前 `retryPending` 唯一调用方是 `feedback_detail_page.dart:198` 的手动按钮）：待传附件**从不自动补传**，用户不进详情页点重试就一直躺着。同一台机器 `<数据根>/support/feedback/pending/` 下另有 30 条反馈的待传附件（2026-10-13 起），全部已过补传窗口、再也传不上去。
  - `services/leaderboard/contract/feedback_wire.js:32` `attachWindowMs = 24 * HOUR`：补传窗口只有一天，几天没开 app / 没点重试就永久丢失（BUG-4784、BUG-4797 也撞过这个窗口）。
  - 不是结案后附件保留期（`feedback.js` `attachmentRetentionMs`）的问题：该条至今未结案，`purgeFeedbackAttachments` 只清已结案行。
- **[x] ① 已修复** — `FeedbackService.refresh` 进度查询成功后 `_resumePendingUploads` 给每条有待传附件、没有附件操作在跑、没撞每日额度的本机回执排一次 `retryPending`（不 await，与手动重试 / 追加截图同一条 `_serialAttach` 链）；窗口是否已过交服务端判，403 照旧丢本机字节，不再留传不上去的待传区。补传窗口 `attachWindowMs` 24 小时 → 7 天（契约单一来源，重新生成 `feedback_wire.g.dart`；视频创建 30 天才清，不冲突）。详情页「被拒收或已过期」提示里写死的「24 小时」改成从 `FeedbackLimits.attachWindow.inDays` 传入。
- **[x] ② 已加自动化测试** — `fushi/test/feedback/feedback_attachment_retry_test.dart`：断网提交 → 重启 → 刷新成功后自动补传截图与日志；刷新失败不补传；窗口已过（403）自动补传后丢弃待传。
- **备注**：同 PR 的「结案后保留期 90 → 180 天」是维护者另行要求的保留策略调整，与本条丢图无关。
