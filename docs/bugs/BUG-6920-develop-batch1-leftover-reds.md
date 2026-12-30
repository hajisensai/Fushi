## BUG-6920 · 2026-12-30 第一批集成合入后 develop 自己还红的几处，所有 PR 的 CI 必红
- **报告**：2026-12-30（PR #6022 的 CI，run 52772984363）
- **真实性**：✅ 真 bug（按 CI 日志和提交记录判定，未在 develop 上本机复跑）。下列文件都不在 #6022 的改动里，改动来自 develop 的 `624247b4539`（复习首页重做）、`965938203d1`（转录跟读）、`5a1e8875eba`（句尾人声标记）与集成提交 `d2362c7171a`：
  1. `fushi/test/srs/donation/srs_donation_widgets_test.dart:27`、`:148`：从 `fushi_m3e_list_card.dart` 引 `FushiCard`，该库不导出它，analyze 报 2 条 error。
  2. `fushi/test/srs/srs_remote_review_test.dart:1523`、`fushi/test/srs/srs_retained_copy_wiring_test.dart:446`：都按 `ListView` 找牌组列表；复习首页的牌组表版式已改用 `CustomScrollView`（`fushi/lib/src/pages/implementations/srs/srs_deck_list_page.dart:1711`），找不到就抛 `No element`。
  3. `fushi/test/build/real_async_wait_ratchet_guard_test.dart`：`live_transcript_test.dart` 新增 5 处、`leaderboard_ui_test.dart` 新增 1 处按墙钟预算封顶的真实等待。
  4. analyze 的 info / warning：`tts_tail_check.dart:109`、`:157`、`:159` 缺花括号，`live_transcript_test.dart:106`、`audiobook_live_transcript_itest.dart:90` 缺 const，`fake_just_audio.dart:149` 抛非异常类型，`srs_deck_list_page.dart` 等两处多余 import。
- **[ ] ① 未修复** — 1、2 按新版式改测试；3 改用 `untilListenable` / `pumpRealUntil`，不往账本里加；4 逐条改。
- **[ ] ② 未加自动化测试** — 上述测试、守卫和 `dart analyze` 本身就是检查。
- **备注**：analyze 的两条双引号另见 BUG-6903。
