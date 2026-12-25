## BUG-6473 · 待确认设备卡片没说旧历史与媒体也被扣着，看起来像同步失败
- **报告**：2026-12-25（应用内反馈 0_fvxzSjqd 第 4 点「依旧无法同步」，iOS）
- **真实性**：✅ 真 bug（文案与行为不符）。用户手机日志（2026-12-01～12-05，3.4.2-debug.34857）里同一台设备 `01a1fec3…` 每轮都被跳过：`Deferred(UntrustedUploader)` 与 `media ingest: device … is untrusted (1)`。未信任的设备除了删除与彻底清除，它上传的承袭段（旧版本带过来的卡片与复习历史，`native/fushi_fsrs/src/store/gen4/receive.rs` `heritage_inner`）和媒体清单（`gen4/media.rs`）也整段不收——这是拍板过的设计（D20），不改。但冲突中心的「待确认的设备」卡片（`fushi/lib/src/pages/implementations/srs/srs_conflicts_page.dart` `_TrustCard`）沿用协议 3 的文案，只说「它的修改与复习已经生效」、扣着几项删除：没有删除时看上去什么都没扣，用户不会去点信任，旧卡片、历史、图片和音频就一直不来。
- **[x] ① 已修复** — 卡片（待确认 / 已拒绝两态）加一句 `srs_trust_history_held`：信任之前，它从旧版本带过来的卡片与复习历史、图片和音频都不会同步到本机。17 种语言都有译文。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_device_trust_test.dart`（MD3 + Apple：待确认卡片上有这一句）。
- **备注**：只改说明，不改信任规则；反馈里的设备仍要用户在手机上确认信任。反馈其余三点（打开卡组慢、编辑卡片慢、编辑无预览）已由 BUG-3579 / 3961 / 3988 / 3712 / 3788 / 3721 / 3732 修复。
