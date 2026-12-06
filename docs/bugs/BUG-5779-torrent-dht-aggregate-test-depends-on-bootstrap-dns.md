## BUG-5779 · torrent-dht-aggregate-test-depends-on-bootstrap-dns
- **报告**：2026-12-02（集成方读 PR #4722 CI：`linux-server` 的「fushi_torrent FFI tests」红，job 143218022865，提交 508ddea558；该 PR 不改 fushi_torrent）
- **真实性**：✅ 真 bug（测试依赖外网）。`packages/fushi_torrent/test/detail_info_test.dart:162` 的 BUG-5165 用例「双端点各一个 DHT 实例时报两者之和」要等 `dhtRunning`，而 libtorrent 的 `start_dht` 要先等 `ht_session_create` 写死的引导域名（`native/fushi_torrent/fushi_torrent_ffi.cpp:917` 的 `dht_bootstrap_nodes`）DNS 解析完成或失败才建 `dht_tracker`。BUG-5607 只放宽了 package:test 的用例超时，60 s 的 `_pollUntil` 上限仍取决于 runner 的 DNS 解析器何时返回，本次实测 60 s 内没起来：`timeout waiting for DHT running with aggregated dhtNodes >= 2`（46 passed / 1 failed / 2 skipped）。
- **[ ] ① 未修复** — 根本方案：会话创建参数允许调用方给出引导节点（测试传空，生产保持默认），测试会话不再走 DNS；`dhtRunning` 即刻成立，判据只剩本机两端点的节点聚合。要动 C ABI（只增参数 / 新入口）与 Dart 绑定，不在本 PR 范围。
- **[ ] ② 未加自动化测试** — 修复后本用例即回归测试，另加「测试会话不发起引导域名解析」的断言。
- **备注**：与 BUG-5607、BUG-2023 同类（torrent FFI 测试依赖外部网络 / 时序）。
