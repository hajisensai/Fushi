## BUG-5725 · source-review-mining-draft-device-undetermined
- **报告**：2026-12-01（用户：PR #4726 复审发现 1 的剩余半边）
- **真实性**：✅ 真 bug。来源回看的草稿清单（`fushi/lib/src/anki/source_review_draft_store.dart` `_encode` / `_decode`）只用 `peerUrl == null` 表示「设备」，把两种状态混成一种：本机读到原卡后取消预览留下的制卡草稿（设备 = 本机），与 `SourceReviewSession.mine` 读原卡失败（对端离线、Anki 没开，`fushi/lib/src/anki/source_review_session.dart` `mine` 里 `retain()`）留下的制卡草稿（设备未定）。续写入口 `_requireDraftDevice` 因此只能让「没记设备的制卡草稿」由这次读取定下设备：配置从本机 Anki 换成经已配对设备转发后，本机制卡草稿续写时会落到已配对设备上的同出处笔记。记了已配对设备的草稿、修改草稿两条路径已严格校验（PR #4726）。
- **[ ] ① 未修复** — 根本方案：草稿清单显式记设备状态（本机 / 已配对设备 + 身份 / 未定），`mine` 读原卡失败时记「未定」，续写时只有「未定」能由这次读取定下设备并落盘，其余一律严格比对。属于改持久化格式，归架构重构第 3 批。
- **[ ] ② 未加自动化测试** — 第 3 批改格式时在 `fushi/test/anki/source_review_session_test.dart` 补「本机制卡草稿经转发链续写：保留草稿、不写入」。
- **备注**：PR #4726 已把续草稿收成唯一入口校验（`_requireDraftDevice`），续写不再改写草稿里的设备。
