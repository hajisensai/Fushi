## BUG-5873 · download-jobs-identity-full-scan
- **报告**：2026-12-06（架构重构 batch6 N5 自查）
- **真实性**：✅ 真问题（性能，非错误结果）。batch6 N5 把按指纹 / 种子身份 / 任务 id / 来源的全表扫描改成定向查询（v184 索引），剩下按**元数据身份**（`metadata_provider` + `external_id`）在内存里过滤全部下载任务的读者仍是全表扫描：`packages/fushi_engine/lib/media/video/download/video_library_presence.dart:119`（订阅 / 发现页判「这一集已经有人管」，每轮订阅检查都跑）、`fushi/lib/src/pages/implementations/home_page.dart:3299` / `:3487`（发现页字幕搜索与订阅对话框）。表上没有 `(metadata_provider, external_id)` 索引，且比较口径是 `lower(trim(metadata_provider))` / `trim(external_id)`，要配表达式索引。
- **[ ] ① 未修复** — 根本方案：加 `(lower(trim(metadata_provider)), trim(external_id))` 表达式索引（需新 schema 台阶）+ `getVideoDownloadJobsByMetadataIdentity`，三处读者改用；与下一次 schema 变更合并做，不单独占一个版本号。
- **[ ] ② 未加自动化测试** — 随修复补：定向查询的大小写 / 空白口径测试 + 在场判定回归测试。
- **备注**：其余保留 `getVideoDownloadJobs` 的读者确实要全表（任务面板、互联 host 列表、备份、旧版迁移、音乐发布扫描、内置引擎 resume 集、桌面小组件含近期失败）。
