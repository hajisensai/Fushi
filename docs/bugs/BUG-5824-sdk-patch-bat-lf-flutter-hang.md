## BUG-5824 · SDK 补丁脚本把启动脚本写成 LF，worker 上 flutter --version 永久死循环
- **报告**：2026-12-04（用户：wight-win 连不上，调度器日志一直报 `unhealthy: unreachable: no answer within 50s`）
- **真实性**：✅ 真 bug。现场（wight-win，本机 fushitest worker）：ssh 登录都成功，shim `hello` 卡在第二行 `flutter --version`；
  `D:\fushi-worker-home\flutter\bin\flutter.bat` 与 `bin\internal\shared.bat` 是纯 LF（12-03 06:53 打 BUG-5789 补丁时写出），
  cmd 在 LF 批处理里找不到 `:do_ensure_engine_version`（"The system cannot find the batch label specified"），
  `shared.bat` 的 `CALL :subroutine ... || GOTO acquire_lock` 无限重试；每次探测被 50 s 超时掐断都留下一个空转的
  `flutter.bat` 孤儿（现场 31 个，各吃满一核）。用 Wight 身份对同一 SDK 跑、以及「未打补丁 / 只打 flutter.bat / 只打 shared.bat」
  三组对照都复现，只有 LF 的 shared.bat 触发。
  根因 `ci/apply-flutter-sdk-patches.sh` `put_like`：以被替换的文件自己为行尾参照，一旦目标是 LF 就永远照 LF 写回；
  `sdk_state` 的 diff 又 `tr -d '\r'`，戳记看不出行尾坏了，一直 "up to date"，不会重写。
- **[x] ① 已修复** — `put_like` 对 `*.bat` / `*.cmd` 一律写 CR LF（git 与压缩包两条路径共用）；`sdk_state` 在被补丁点名的
  批处理文件出现纯 LF 行时追加 `lf-batch:` 标记，使其不再被当成目标状态、重写成 CR LF（健康 SDK 的戳记不变，不触发全机重跑）。
  现场已手工恢复 CR LF 并清掉孤儿，之后探测 28 s 内正常断开。
- **[x] ② 已加自动化测试** — `fushi/test/tools/flutter_sdk_patch_apply_test.dart`「打过补丁的 .bat 被写成 LF（戳记仍在）」：
  旧脚本上红（`LF 的启动脚本不能被当成已是目标状态`），新脚本上绿。
- **备注**：同类面：仓库内只有这个脚本用 shell 写批处理文件。另一个放大因素——shim 的 `hello` 里 `flutter --version`
  没有自身超时，连接被掐断后子进程树不随之结束——不在本条范围。
