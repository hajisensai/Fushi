## BUG-6464 · 同时下载的任务多时，排在后面的任务一直轮不到
- **报告**：2026-12-25（审查 PR #5796 时提出）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:3328` 每轮最多处理 8 条，领取按优先级、创建时间排序（`packages/fushi_core/lib/src/database/database_video_domain.part.dart:2621`）；处理过的在下任务 5 秒后又到期、插回队首。实测 12 条在下的任务加 1 条新任务，连续领取 60 次，新任务一次都没领到。同一写法的订阅检查（`packages/fushi_engine/lib/media/video/download/video_download_subscription_service.dart:387`，上限 64 条）按到期时刻排序，不会饿死，但 `checkNow()` 报完成时第 65 条起还没查。行号按 b974bc9ddc8。
- **[x] ① 已修复** — 两处共用 `packages/fushi_engine/lib/media/video/download/due_work_round.dart` 的 `runDueWorkRound`：一轮只认本轮起点之前到期的，领到空为止，取消条数上限。处理过、又排到之后的留给下一轮，所以每条排期到了的活一轮只轮到一次，一轮必然结束；优先级照旧决定先后；每次领取前看停止标志。系统时钟轮中被拨回时起点跟着收。「立即可领」统一写成空排期（推进阶段、用户重试 / 继续、订阅重派此前写的是当前时刻），轮中出现的当轮就领。一轮可能变长，种子列表的复用因此加一条上限：不早于一个轮询间隔之前。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart`「任务多时不饿死」6 条（轮得到、每条一次、时钟拨回、优先级与重试、停止、种子列表复用）；`video_download_subscription_cadence_test.dart`「到期的订阅再多，checkNow 完成时也都查过了」（修前 64/70）。
- **备注**：`next_attempt_at` 为空本来就表示立即可领，旧版本读得懂，不涉及 schema 改动。
