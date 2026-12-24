## BUG-6489 · 别的设备在 Kavita 上的进度被认成本机写的，不问就盖掉
- **报告**：2026-12-25（复核 PR #5796 时提出）
- **真实性**：✅ 真 bug。行号按 6cfa5f56823。① `fushi/lib/src/media/kavita/kavita_progress_sync.dart` 在发出前就记「本机写过这一页」，没送到的也认；别的设备之后真读到同一页，就被当成本机写的盖掉。② `packages/fushi_engine/lib/media/kavita/kavita_models.dart` 的 `kavitaPageIndex` 把不小于旧页数的进度都换算成旧末页；服务器加过页后，别的设备读到的新页看起来等于基线，被直接盖掉。③ 会话打开时对过账，之后的推送就不再核对，读书期间别的设备写的进度直接盖掉（原有，写不变量测试时发现）。
- **[x] ① 已修复** — 默认不认：服务器停着的页只有等于「两侧上次一致的页」才算没被动过；一致的页只来自推送收到成功答复、读到两侧同页、采用服务器、用户手动标记。去掉「本机写过的页」记录和所有时钟判断。打开裁决、后台对账、推送前校验、清理共用 `resolveKavitaProgress`；每次推送前都先核对。页号只在恰好等于服务器此刻的总页数时换算成末页，进度到了已知末页就现问总页数，分不清的原样保留、去问用户。
- **[x] ② 已加自动化测试** — `fushi/test/media/kavita/kavita_progress_invariant_test.dart`：漫画、EPUB 各 200 条固定种子的随机操作序列，断言别的设备的进度不被静默覆盖、本机独有的进度不被静默丢弃；复核给出的序列 3 条固定用例。另有 `kavita_progress_test.dart` 的判定表、`packages/fushi_engine/test/media/kavita/kavita_api_test.dart` 的换算用例。
- **备注**：用户可见变化：两侧都有进度又从没一致过的，不再按时间挑，改为问；推送答复丢失后也会多问一次（见 BUG-6482）。Kavita 没有条件写接口，核对与写入之间那一瞬拦不住。
