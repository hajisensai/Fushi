## BUG-6315 · 捐赠上传 / 撤回 / 关掉内容期间离开捐赠页，服务端成功了本机状态却没落地
- **报告**：2026-12-22（#5376 审查报告里的编号 6245；修复思路取自 #5421）
- **真实性**：✅ 真 bug（沿代码路径确认，新增用例在旧代码上变红）。`fushi/lib/src/srs/donation/srs_donation_page.dart` 的 `_turnContentOff` / `_donate` / `_withdraw` 在网络 `await` 之后才 `ref.read(...)` 写状态与偏好；页面这时已销毁的话 `WidgetRef` 抛 `StateError`：服务端的内容文件已删、本机仍记「包含」，下次捐赠又会带上。与 BUG-5599 是同一处。
- **[x] ① 已修复** — 三段写流程移进非 autoDispose 的 `SrsDonationStatusNotifier`（`turnContentOff` / `donate` / `withdraw`），首个 `await` 前取完依赖，页面只管显示。写流程因此能活过页面，途中可能切 profile：落地前核对捐赠身份仍是当前 profile 的，不是就不写（否则上一个 profile 的「包含」同意会记到新 profile 头上）。
  同类一并处理：`srs_import_entry.dart` / `srs_word_audio_backfill_dialog.dart` / `srsSetRwkvModelSize` 多次 `await` 之间改用根容器，后台导入入口不再收 `WidgetRef`；复习历史页改存储位置 / 加密 / 改设备名时先取好运行时，离开页面也照样触发随后的同步；牌组列表删除牌组同样从根容器取数。
- **[x] ② 已加自动化测试** — `fushi/test/srs/donation/srs_donation_widgets_test.dart`「异步操作中途退出捐赠页仍完成状态与偏好落盘」一组（关掉内容 / 上传 / 撤回中途退出，以及离开后切 profile 不串写）。
- **备注**：复习历史页、牌组列表与导入入口的同类改动没有单独的用例。
