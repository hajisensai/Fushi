## BUG-5843 · video-remote-default-subtitle-catch-narrowed-to-exception
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：❌ 不是实现 bug（守卫跟不上全仓兜底收窄，已在 2c43867da7 改认 `on Exception catch`）。原文：BUG-5813（0b89b8f942）把视频页远端默认字幕下载的局部兜底从 `catch (e)` 收窄成 `on Exception catch (e)`（`fushi/lib/src/pages/implementations/video_fushi_page.dart` 约 :6075），守卫 `fushi/test/pages/video_remote_default_subtitle_failure_guard_test.dart` 的正则 `\} catch \(\w+\) \{` 不再匹配而红。需判断：收窄后抛 `Error` 一类的字幕失败会冒到外层，整集被判播放失败，与守卫要护的「字幕失败不阻断起播」是否冲突。
- **[x] ① 已结论** — 下载链路的可恢复失败全是 `Exception`：互联 host `downloadContentFile` 的 HTTP / 传输失败、Jellyfin `FileSystemException`（无媒体源 / 无文本轨）与 HTTP 失败原样重抛，`boundary_failures_are_exceptions` lint 也要求来源边界抛 `Exception`；能抛 `Error` 的只有编程错误（如 `ContractError`：客户端不具备 host 外挂能力却被当成具备），应当暴露、不该被「字幕失败不阻断起播」吞掉。所以 `on Exception catch` 是对的，守卫 `fushi/test/pages/video_remote_default_subtitle_failure_guard_test.dart` 已改认 `\} (?:on Exception )?catch \(\w+\) \{`。第 6 批 h7-s4 把默认字幕下载收进 `VideoSubtitleSourceProvider.downloadDefaultSubtitle` 后，守卫锚点随之改成 `.downloadDefaultSubtitle(`，在 integration/batch6 尖端复核为绿。
- **[x] ② 已加自动化测试** — 守卫随结论同步（见上）。
- **备注**：develop 已有。
