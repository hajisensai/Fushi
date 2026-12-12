## BUG-5673 · update-race-not-in-engine-ledger
- **报告**：2026-12-01（架构重构 Q1 / update-stack-fork 遗留，arch/update-stack）
- **真实性**：✅ 真遗留（结构债）。app 自更新的多镜像择源是私有的「先赛跑、再单源分片」：`fushi/lib/src/utils/misc/update_checker_race.dart:271`（`raceSelectFastestCandidate`）先用前若干字节测速选出一家，再把整个 `DownloadPlan` 只给这一家（`update_checker_download.dart` 的 `_downloadSegmented` 里 `urls: [url]`）。而 `fushi_engine` 的 `SegmentedDownloader` 已有按来源测速的 `SourceSpeedLedger`，推荐包就是多源一份计划、快源多领片。两套择源判据并存。
- **[x] ① 已修复**（arch/update-stack 第 1 轮返修）——
  - 引擎：`DownloadSource.preference`（偏好档）+ `DownloadPlan.ranged/forConnections(sourcePreference:)`；`SourceSpeedLedger.pick` 先收窄到「当前可用的最优档」再按实测吞吐派片，这一档全在冷却 / 本片已失败才落下一档。用户 2026-10-18 的「中转只在连不上 Cloudflare 与 GitHub 时才启用」与设置页「优先尝试所选来源」由偏好档表达（钉住的来源 0、首选来源 1、中转镜像 2），不再靠探针赛跑。`SegmentedDownloader.onSourcePicked` 给诊断报「正在从哪家下」。
  - 更新器：`_downloadUpdateAssetUncoalesced` 把全部候选一次交给 `DownloadPlan.forConnections(urls: candidateUrls, sourcePreference: …)`，探针按偏好序逐个试到第一个回 206 的来源；分片失败才按候选序单流逐源。删掉 `raceSelectFastestCandidate` / `orderedCandidatesAfterRace` / `selectRaceWinnerUrl` / `reorderCandidatesByRaceWinner` / `UpdateProbeOutcome`，`update_checker_race.dart` 改名 `update_checker_control.dart`（只剩超时档、状态翻转、取消令牌）。
- **[x] ② 已加自动化测试**：`packages/fushi_engine/test/utils/misc/source_speed_ledger_test.dart`「偏好档」组；`fushi/test/utils/misc/update_download_sources_test.dart`（多来源一份计划：首选来源中途 404 由其余候选接手、首选健康时中转不领片、首选全挂中转接手、钉住来源先用、全挂锚定直连）；守卫 `update_stack_single_source_guard_test.dart` 禁止 update_* 再出现赛跑选源 / `bytes=0-0` 探针。
- **备注**：真机未验（用户已取消真机验证）。
