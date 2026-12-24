## BUG-6487 · 映射表坏一轮时，第 2 季的集名被首季的盖掉
- **报告**：2026-12-25（#5764 第四轮审查，用两版引擎对跑实证；不是 #5764 引入的）
- **真实性**：✅ 真 bug。MAL / AniDB 一个条目只是一季，别的季靠跨站映射表展开。合集里只有第 2 季的文件时，映射表打不开（或这一轮缺了续作），`packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart` `_numberCard` 拿不到主源条目是第几季，就用「本地写着第几季」代替（`videoScrapeEntrySeason`），于是首季条目的分集编成了第 2 季，盖掉库里第 2 季的集名、播出日。映射表恢复后下一轮才改回来。
- **[x] ① 已修复** — 多季展开时追加的每一季在库里都记着自己的条目 id（`video_metadata_provider_identities`）。展开没做成时先查它：本地那一季在库里是**另一个**条目的，主源条目就不编到那一季，改用它自己的季号，这一轮按「有季没拿到」处理，不删也不改那一季的分集，文件的绑定也不挪（`_entrySeasonByStored`、`_SeasonCoverage.failed`、`resolveCardEpisodeOverrides` 的 `seasonsKnown`）。没有新增字段。作品改认成另一部时，不论那一轮资料取没取全，旧作品各季各集的条目 id 都清掉（`VideoMetadataDatabaseStore.apply` 的 `_IdentityChange`），以后不会拿旧作品的续作条目来判断新作品的季。续作从映射表消失期间新加的集没有分集可绑，会发「第 N 季的资料这一轮没拿到」的说明，恢复后重刮绑上。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/metadata/scrape_season_invariants.part.dart`「review-title」：映射表打不开、缺续作各跑一轮，全部分集与绑定不变；「review-rename」改认作品时映射表打不开，连刮三轮；「review-lapsed」续作消失后加一集再恢复。
- **备注**：第一次刮就碰上映射表打不开时，库里还没有记录，仍按本地写的季号编，恢复后自愈。
