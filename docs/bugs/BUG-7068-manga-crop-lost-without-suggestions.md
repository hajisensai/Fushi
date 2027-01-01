## BUG-7068 · 高级制卡里裁了漫画页，卡片仍是整页
- **报告**：2026-12-24（反馈 aYZU5t3gm2）
- **真实性**：✅ 真 bug。`fushi/lib/src/mining/advanced_mining/advanced_mining_controller.dart` 的裁剪页号只存在预选建议里；分镜检测或读尺寸失败时建议为空，用户自己框的范围被整个丢掉，落回整页。
- **[x] ① 已修复** — 页号改成图片分区自己的必填字段，裁剪框不再依赖建议是否算出来；还在加载时仍不带框。
- **[x] ② 已加自动化测试** — `advanced_mining_controller_test.dart`「预选建议算不出来时」。
- **备注**：不能证明反馈人那一次一定是这条路径，请更新后复测。
