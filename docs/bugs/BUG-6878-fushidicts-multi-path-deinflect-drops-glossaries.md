## BUG-6878 · 查词多变形路径同词头先到先得导致主力词典释义被丢弃
- **报告**：2026-12-26（用户反馈 `https://rank.fushi.moe/dev/f/61jL1CRwc6`：查 `乗り越えられますように！` / `耐えられない` 时，首条 `乗り越える` / `耐える` 只显示 `被动形` 且仅剩 `Pixiv Light` / `類語辞典` 等 4 本词典，明鏡 / 新明解 / 大辞泉等 16+ 本主力日语词典整批消失；关掉那 4 本后主力词典与 `可能形或被动形` 全部恢复）
- **真实性**：✅ 真 bug（回归自 `2417ef0dd7` / `BUG-6199`）。根因：
  1. `native/fushidicts/fushidicts_src/deinflector.cpp:99, 391` 按 key 字典序载入变形表：`ja.json` 的 `られる` 恒先走 `passive [v5]` 再走 `potential or passive [v1]`；`en.json` 的 `-s/-es` 恒先走 `3rd pers. sing. pres [v_base]` 再走 `plural [ns]`。
  2. `native/fushidicts/fushidicts_src/lookup.cpp:895-935`（`BUG-6199` 改为逐条 glossary 判词性）在首条路径剔除词性不符的主力词典，但无词性通配 `*` 词典（`native/fushidicts/fushidicts_src/query.cpp:312, 756`）或标另一词性的词典行存活，使 `term.glossaries` 非空。
  3. `native/fushidicts/fushidicts_src/lookup.cpp:264, 478-534` 的 `result_map` 以 `(expression, reading)` 为键，等长命中（`incoming == held`）时在同变体内因 `variant.steps != it->second.preprocessor_steps` 恒假，把后续路径及其携带的全部主力词典释义静默丢弃；同条件也阻断了同变体内 `more_direct`（`走れ` 2 步 `continuative+potential` 压过 1 步 `imperative`，`行け` 丢失 `v5sp` 主力词典）。
- **[x] ① 已修复** — 修改 `native/fushidicts/fushidicts_src/lookup.cpp`：
  - 将 `dictionary_index` 提到 `Lookup::lookup` 顶部，与 `dictionary_rank` 共用；`result_map` 改存局部 `HeldEntry{LookupResult, TraceRank}`（不改 `lookup.hpp` / FFI 协议）。
  - 等长同键命中（`incoming == held`）改为**合并所有有效路径存活的 glossary**（按 `(blob 身份, definition_tags, term_tags, rules)` 去重，合并后按词典注册顺序稳定重排并同步重建 `term.rules`、`score` 取 `max`）；带词性重定向等长并入时先经 `rows_share_pos` 过滤，避免把前面 `filter_by_pos` 剔除的无关词性行回灌进来。
  - 新增严格弱序比较 `incoming_trace_wins` 择优保留代表 `trace`（去掉旧的 `variant.steps != preprocessor_steps` 门控）：依次按 `pos_verified`（精确命中 / 落地重定向 / 至少 1 条显式词性 glossary 存活 > 纯通配 `*`）→ `more_direct(chain_length, preprocessor_steps)` → 精确表记匹配 → 最靠前显式词性词典下标 `best_explicit_rank` → 显式词性条数 `explicit_pos_count` 决胜，同时守住 `食べれ`（2 步实词性 `v1` 必须胜过 1 步纯通配 `*` 的 `imperative [v5]`）。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/multi_path_deinflect_merge_test.cpp`（已注册进 `native/fushidicts/tests/CMakeLists.txt`，读真 `ja.json` 与 `en.json`）：
  - 覆盖 M1 `乗り越えられますように！`（`Meikyo [v1]` + `Pixiv [*]`，正反注册顺序）、M2 `乗り越えられますように！`（`Meikyo [v1]` + `Ruigo [v5]`，正反注册顺序）、M3 `耐えられない`、M4 `students`（`Wty [n]` + `ECDICT [*]`，正反注册顺序）、M5 `books`（单本词典 `n`+`v` 行合并及 `explicit_pos_count` 决胜）、M6 `走れ`（`v5` 与通配词典均取 1 步 `imperative`）、M7 `行け`（`v5sp` + `*`）、M8 反例守卫 `食べれ`、M9 精确命中 `耐える`/`book` 不降级、M10 带词性重定向合并边界（`walked` 不漏名词行、`running` 合法名词重定向并入）。
  - 修前红测 19 处 FAIL（M1–M7、M10b 全红复现）；修后全套原生 `ctest` 71/71 全绿（含 `redirect_row_rules_lookup_test` W1–W17、`ja_kansai_ta_boundary_test`、`korean_hangul_lookup_test`、`dictionary_language_gate_lookup_test` 等）。
- **备注**：不改 `docs/BUGS.md` 索引（由 `develop` 上 `bug-number-settle.yml` 自动重建）。
