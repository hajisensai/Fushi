## BUG-7072 · 一季分两段的动画按总集号命名时，后半段被折到后面几季
- **报告**：2027-01-01（应用内反馈 af3Qx7yC_S）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/metadata/anime_identity_mapping.dart` 的 `_byTmdbOrder` / `_byTvdbOrder` 先比集偏移再比季号，而偏移是季内的。進撃の巨人 第 3 季后半（偏移 12）因此排在第 4 季后面；刮削按这个顺序把总集号往下折算，也按它给卡片编季号，两样都错位。
- **[x] ① 已修复** — 改成先季号后偏移；没标季号的条目仍排最前（真实数据里它们是横跨前几季的长篇或特典）。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/anime_identity_mapping_test.dart`、`fushi/test/media/video/metadata/multi_season_coordinator_test.dart`「总集号按播出顺序往下折算」，旧代码两条都红。
- **备注**：用 2027-01-01 的 Fribb 映射表核对：4295 部剧里 19 部的顺序会变（進撃の巨人、食戟のソーマ、ジョジョ、ダンまち 等），其余不变。已经刮错的合集重新刮一次才会更正。
