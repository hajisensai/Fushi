## BUG-6984 · 设了代理的机器上，接本机假服务器的 https 测试必红
- **报告**：2026-12-31（合并印地语 PR 时，引擎测试在三台云端机器上都红）
- **真实性**：✅ 真 bug，本机稳定复现；产品代码没有问题。`jimaku_client_timeout_test.dart`「正文一直有数据」报 `TimeoutException after 0:00:00.300000`，develop 上同样红。根因：测试只换了 `HttpClient.connectionFactory`，而 Dart 的 `HttpClient` 默认读 `HTTPS_PROXY`，于是 https 请求先对假服务器发 `CONNECT jimaku.cc:443` 要隧道，假服务器把它当下载请求慢慢回字节，客户端等不到响应头。同文件其余三条用例本来就期望超时，所以在这种机器上照样绿，但测的不是原来的路径。`packages/fushi_server/test/server_subtitle_backfill_test.dart` 是同样的写法。
- **[x] ① 已修复** — 新增 `package:fushi_net_trust/testing.dart` 的 `connectOnlyTo`，把「换连接」和「直连」绑在一起；上述两处与 `cli_json_and_exit_codes_test.dart` 改用它。
- **[x] ② 已加自动化测试** — 守卫 `fushi/test/tools/test_connection_factory_direct_guard_test.dart`：测试代码不许自己设 `connectionFactory`；原来红的用例在设了代理的机器上复跑。
- **备注**：`fushi/test/helpers/ai_route_e2e_kit.dart` 换的是整个 `HttpOverrides`，已在自己的 `findProxyFromEnvironment` 上直连，登记为豁免。
