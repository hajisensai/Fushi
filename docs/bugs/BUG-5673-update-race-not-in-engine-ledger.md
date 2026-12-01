## BUG-5673 · update-race-not-in-engine-ledger
- **报告**：2026-12-01（架构重构 Q1 / update-stack-fork 遗留，arch/update-stack）
- **真实性**：✅ 真遗留（结构债，非用户可见故障）。app 自更新的多镜像择源仍是私有的「先赛跑、再单源分片」：`fushi/lib/src/utils/misc/update_checker_race.dart:271`（`raceSelectFastestCandidate`）先用前若干字节测速选出一家，再把整个 `DownloadPlan` 只给这一家（`update_checker_download.dart` 的 `_downloadSegmented` 里 `urls: [url]`）。而 `fushi_engine` 的 `SegmentedDownloader` 已有按来源测速的 `SourceSpeedLedger`（`packages/fushi_engine/lib/utils/misc/source_speed_ledger.dart:25`），推荐包就是多源一份计划、快源多领片。两套择源判据并存，审查计划的「race 选择并入下载引擎」没做完。
- **[ ] ① 未修复** — 根本方案：更新器把全部候选镜像（含 404 重解析后的）一次交给 `DownloadPlan.forConnections(urls: candidates)`，由引擎账本择快；删 `update_checker_race.dart` 的赛跑与 `orderedCandidatesAfterRace`。前置条件已具备：本分支起引擎的 If-Range 校验子按来源分开记（不同镜像 ETag 不同不会被当成换包）。未在本 PR 做的原因：要同时改单流回退、404 重解析、下载诊断（sourceHost 单值）与对应 UI 文案，属用户可见行为变化，需单独一批。
- **[ ] ② 未加自动化测试** — 做时补：多镜像一份计划、慢镜像领片少、某镜像 404 后其余镜像接手的引擎级测试 + 守卫「update_* 不再定义赛跑」。
- **备注**：
