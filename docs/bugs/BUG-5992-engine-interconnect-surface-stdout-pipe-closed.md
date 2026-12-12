## BUG-5992 · fushi_engine interconnect_host_surface_test 在 Windows 本机偶发红：shelf 往已关闭的 stdout 管道写错误日志
- **报告**：2026-12-09（集成 PR #5038 第三轮 local_gate，packages 项）
- **真实性**：⏳ 未定根因（偶发，未复现）。`packages/fushi_engine/test/sync/interconnect_host_surface_test.dart`「功能全接：各类端点的鉴权与状态码不变」在 local 节点红：`FileSystemException: writeFrom failed, path = '' (OS Error: 管道正在被关闭。, errno = 232)`，栈 `_StdSink.writeln` ← `package:shelf/shelf_io.dart 285:10 _logTopLevelError` ← `_logError` ← `handleRequest`。即测试里的 shelf 服务处理请求时抛了未捕获错误，shelf 往 stdout 写错误日志时 flutter_tester 的 stdout 管道已在关闭，写失败的异常变成测试错误。同一提交在 self-linux 上复跑绿；同一批的前两轮门该包全绿（5196 tests），本批未改 fushi_engine。
- **[ ] ① 未修复** — 待查两件事：(a) 被测端点为什么会抛到 shelf 顶层（handler 里有未收口的异常，按「状态码不变」的契约本该由 handler 自己转成响应）；(b) 服务在测试结束 / stdout 关闭后仍在处理请求（server 关闭顺序与 tearDown）。
- **[ ] ② 未加自动化测试** — 根因定了再在该测试里补：handler 抛错时断言返回的状态码、不落到 shelf 顶层日志。
- **备注**：local_gate 判为 node-dependent（only red on local），不是本批引入的红。
