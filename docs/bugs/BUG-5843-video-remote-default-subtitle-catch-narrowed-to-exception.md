## BUG-5843 · video-remote-default-subtitle-catch-narrowed-to-exception
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：⚠️ 待核。BUG-5813（0b89b8f942）把视频页远端默认字幕下载的局部兜底从 `catch (e)` 收窄成 `on Exception catch (e)`（`fushi/lib/src/pages/implementations/video_fushi_page.dart` 约 :6075），守卫 `fushi/test/pages/video_remote_default_subtitle_failure_guard_test.dart` 的正则 `\} catch \(\w+\) \{` 不再匹配而红。需判断：收窄后抛 `Error` 一类的字幕失败会冒到外层，整集被判播放失败，与守卫要护的「字幕失败不阻断起播」是否冲突。
- **[ ] ① 未修复** — 若 `Error` 代表编程错误（应当暴露），守卫改认 `on Exception catch`；若下载链路会把可恢复失败抛成 `Error`，在源头改成类型化异常。不放宽成裸 catch。
- **[ ] ② 未加自动化测试** — 守卫随结论同步。
- **备注**：develop 已有。
