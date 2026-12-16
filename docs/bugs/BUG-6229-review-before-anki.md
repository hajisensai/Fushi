## BUG-6229 · 已使用 Fushi 复习的配对设备仍被询问新卡去向
- **报告**：2026-12-16（用户：使用 Fushi 复习时突然提示本机找不到 Anki，要求重选新卡去向）
- **真实性**：✅ 真 bug。修复前 `packages/fushi_engine/lib/mining/mining_destination.dart:206` 对未单独选过去向的配对客户端一律返回待选，即便当前目标已是本机复习。由此进入 `fushi/lib/src/anki/mining_destination_choice_anki_repository.dart:112` 的询问流程，无前台时还会冻结卡片。
- **[x] ① 根因修复** — 转发优先，其次直接使用有效的本机复习目标。待选仅允许 Anki 后端，不修改设备选择。
- **[x] ② 自动化测试** — `packages/fushi_engine/test/mining/mining_destination_test.dart` 覆盖转发和复习开关；`fushi/test/mining/mining_destination_choice_test.dart` 覆盖全局与作品目标、回前台补问和待发卡重放。
- **备注**：拍板台 `design-review-destination-prompt`。
