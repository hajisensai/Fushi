## BUG-7101 · 反馈附件收不下能导入的漫画包、词典包和部分音视频格式
- **报告**：2027-01-02（PR #6391 审查）
- **真实性**：✅ 真 bug。根因：反馈样本文件白名单（`services/leaderboard/contract/feedback_wire.js` `fileExtensions`）与各导入面的扩展名表是两份手写清单，守卫只核对书籍；`cbr` / `cb7` / `rar` / `7z` / `mokuro` / `dsl`、播放列表、`kAudioExtensions` 与 `kVideoExtensions` 里的大部分格式都能导入、却附不上。
- **[x] ① 已修复** — 契约、生成的 Dart 与服务端文件头表（`services/leaderboard/src/feedback_files.js`）补齐；压缩包按内容收 zip / RAR / 7z 三种头（`.cbr` 里是 zip 很常见）。Dart 守卫改为核对全部可导入媒体格式，以后新增格式漏了就红。
- **[x] ② 已加自动化测试** — `fushi/test/media/import/book_format_whitelist_sync_guard_test.dart`；`services/leaderboard/test/feedback_files.test.js`（仓库里的真实 7z / RAR / 音频样本 + 伪装反例）。
- **备注**：要先部署排行榜 Worker，再发带新白名单的 app，否则新 app 选得中、旧服务端回 415。删掉 `wire_contract.test.js` 里用正则解析五个 Dart 文件的那份重复守卫；另加 `test/workflow_paths.test.js`，测试读到的目录外文件漏列进 `leaderboard-worker.yml` 的 paths 就红。
