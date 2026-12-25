## BUG-6844 · AnkiConnect 只配 profile_keys 时本机不带 key 仍放行
- **报告**：https://github.com/hajisensai/Fushi/issues/5747
- **真实性**：✅ 真 bug。`packages/fushi_server/lib/src/server_ankiconnect.dart` `_route` 只在「请求带了 key」时才看 `hasAnyKey`；`api_key` 为空、请求又没带 key 时回 `key: null`，处理器当作「没设 key」放行，读写都落默认复习库。与 `docs/specs/2026-11-05-server-srs-design.md` §4.5「设了任一 key，本机也必须带」相反。
- **[x] ① 已修复** — 设了任意 key 时，不带 key 与 key 不对走同一条拒绝；只有一个 key 都没设才放行本机请求。请求头里的 key（引擎端点本来就收）也参与选配置文件，否则带对了专用 key 的请求会被新规则误拒。「设了 key」与「能不能监听非本机地址」共用一个判据 `ServerAnkiConnectConfig.hasAnyKey(served)`，只看共用 key 与提供中的配置文件的 key：停止提供的那份留下的 key 不算，否则一个能用的 key 都没有、本机却被要求带 key。拿残留 key 来的请求仍回 503，不落默认那份。停止提供唯一有 key 的那份时，局域网监听自己关掉并给出原因。WebUI「复习」页每个专用 key（含已停止提供的）都有清除按钮。新设的专用 key 或共用 key 与残留的相同时，`AdminSrs._ankiConnect` 顺手删掉残留的，否则重新提供那份会成重复 key、把监听停掉。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/server_ankiconnect_test.dart`「只配 profile_keys：本机请求不带 key 被拒……」（真实监听 + 回环请求）、「停止提供的那份留下的专用 key……」「非回环地址只剩停止提供的那份的 key：拒绝起」；`admin_srs_test.dart`「AnkiConnect：停止提供唯一有 key 的那份……」「AnkiConnect：新设的 key 与残留的相同……」。
- **备注**：升级后，只配了专用 key 而 Yomitan 漏填 key 的用户会看到 key 错误，填上对应的 key 即可。
