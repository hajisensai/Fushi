## BUG-6308 · 网页视频制卡失败时，非中文界面显示中文原因
- **报告**：2026-12-22（#5376 审查登记，报告里编号 6267）
- **真实性**：✅ 真 bug。`fushi/lib/src/mining/immersion_payload_mining.dart`、`fushi/lib/src/sync/remote_mine_result.dart` 和 `host_remote_lookup_service.part.dart` 把失败原因写死成中文，经提示直接给用户看，也回传给浏览器扩展。
- **[x] ① 已修复** — 改用 9 条 `mining_immersion_*` 文案，按当前界面语言取。技术细节照旧随 `detail` 进错误日志。
- **[x] ② 已加自动化测试** — `fushi/test/mining/immersion_mine_failure_i18n_test.dart`（英文界面下各种中止原因不含中文，加一条扫描源码字面量的守卫），以及 `ffmpeg_app_proxy_args_test.dart` 里中英文两种界面的断言。
- **备注**：文案取自 PR #5421。没有取它新增的六个错误码：错误码会让提示换成不带来源和原因的通用句，信息反而变少。
