## BUG-5653 · 查词弹窗的英语变形标签不跟界面语言翻译
- **报告**：2026-12-01（用户：用 ECDICT 英汉词典查 `came`，come / come up with 条目上的变形标签是 `irregular past`，中文界面也不翻译）
- **真实性**：✅ 真 bug。标签走 `localizeDeinflectionTags` → `TransformDescriptionCatalog.localize`（`packages/fushi_dictionary/lib/src/language/transform_description_i18n.dart`），查表键是 `assets/transforms/<lang>.json` 的英文原文，日语靠这条路翻译。
  根因在数据：`fushi/assets/transforms/i18n/zh-CN.json` 收了所有语言的 `description` 和 ja.json 的 `name`，但 **en.json / en_irregular.json 的 25 个 `name` 一个都没有**（`plural` / `past` / `irregular past` / `comparative` …），查不到就原样回落英文。
  守卫也只钉了一半：`fushi/test/dictionary/transform_description_i18n_test.dart:175`「英文标签都有中文译名」只遍历 ja.json 的名称，「每条英文说明都有中文译文」只查 description，英语名称没有任何守卫。
- **[x] ① 已修复** — 提交 `bebf6cd9797`：zh-CN.json 补齐 en.json 17 个、en_irregular.json 8 个变形名的译名（`past` 过去式、`irregular past` 不规则过去式、`comparative` 比较级 …）。键是英文原文，`plural` 这类与 es / eo / la / yi 同名的键一并生效（含义相同）。
- **[x] ② 已加自动化测试** — `fushi/test/dictionary/transform_description_i18n_test.dart` 新增「英语每项变形名都有中文译名」：逐个读 en.json / en_irregular.json 的 `name` 走真实显示路径 `localizeDeinflectionTags`，任何一个仍回落英文即红。
- **备注**：ar / de / eo / es / eu / fr / grc / ka / la / sga / sq / tl / yi 的变形名同样没有中文译名（共约 300 个），不在本次范围（用户只报英语）；descriptions 已全有译文。
