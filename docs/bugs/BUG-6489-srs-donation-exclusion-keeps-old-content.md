## BUG-6489 · 捐赠排除名单改了，服务器上的旧词与查词数据仍含被排除的牌组 / 卡
- **报告**：2026-12-24（PR #5376 月度审查，拍板 `review5376-donation`：名单一变就删掉服务端旧内容，下次按新名单重传）
- **真实性**：✅ 真 bug。改排除名单只写本机，服务端已有的那份密文不动，直到下次手动更新捐赠：
  - 牌组：`fushi/lib/src/srs/donation/srs_donation_page.dart:253` 只写偏好。
  - 逐卡：`fushi/lib/src/pages/implementations/srs/srs_browse_page.dart:1509` 只写复习库；撤销、`srs_donation_page.dart:799` 清空名单同样。
  - 同类：`fushi/lib/src/srs/donation/srs_donation_flow.dart:90` 上传前核对名单时用的是导出那一刻的牌组名单，导出途中改的牌组看不出来。
- **[x] ① 已修复** — `fushi/lib/src/srs/donation/srs_donation_exclusions.dart` 成为改名单的唯一写入口：先落一条待办，再写名单，再调已有的 `DELETE /v1/srs-donations/:id/content`。离线 / 出错 / 被杀时待办留着，启动、回到前台、查捐赠状态时补删；与上传排队，不会删掉刚按新名单传上去的那份。上传前的核对改成现读牌组名单。捐赠页说明「还没删掉、会自动补删」并给重试，删掉后说明更新捐赠时按新名单重传。Worker 没有改动。
- **[x] ② 已加自动化测试** — `fushi/test/srs/donation/srs_donation_exclusions_test.dart`（含唯一写入口守卫）、`srs_donation_widgets_test.dart` 里带 BUG-6489 的用例。
- **备注**：名单随复习库同步到别的设备时，由改名单的那台设备负责删除。
