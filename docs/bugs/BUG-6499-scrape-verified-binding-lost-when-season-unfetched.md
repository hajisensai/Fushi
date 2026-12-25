## BUG-6499 · 核对过的绑定所在的季这一轮没取到时，文件被解绑、整季被删
- **报告**：2026-12-25（#5764 合并前审查）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart` 组 `verifiedKeys` 时，卡片里没有那一集就把绑定丢掉，不分「资料取全了确实没有」和「这一轮没取到」。文件退回按文件名编号，后面判断「能不能删多余季集」看的是退回后的编号，于是照样按取全处理：Bangumi 主源、TMDB 超时，绑在 S0E1 的文件被解绑、第 0 季整季删除；TMDB 主源只有第 2 季分集失败，S2E1 的 `Show Kai - 01.mkv` 被改绑到 S1E1。同类的还有：指定到那一季且已经生效的绑定；一文件多集里没取到的那一集（`_unbindMovedBooks` 按文件整个解绑）；MAL / AniDB 主源从文件名看不出续作时根本不去拉那一季；MAL 资料够用时不问 TMDB；TMDB 搜索临时失败被当成没有这部剧。
- **[x] ① 已修复** — 只有主源、续作、补充源这一轮都答全了，卡片里没有才算不存在（`absenceKnown`）；否则核对过的、已生效的指定绑定留在原处，这一轮不删季集。已绑定所在的季由多季展开主动拉取（`boundSeasons`），主源里没有就去问 TMDB。解绑改成逐集，仍归这个文件、资料里没有的那一行不动。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_season_invariants.part.dart`「unseen」：四个主源 × 第 0 / 2 季 × TMDB 整体失败、单季失败、续作失败、映射表打不开 × 核对过 / 指定 × 有无哈希，断言位置、评级、那一季的集数；另有一文件多集，以及资料取全后确实没有才让开。
