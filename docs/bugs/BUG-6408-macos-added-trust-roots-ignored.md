## BUG-6408 · macOS 上用 SecurityContext 追加的信任根不生效，证书链仍被判不受信
- **报告**：2026-12-24（合并门派到 mac 测试机时红；尚无用户报告）
- **真实性**：✅ 有稳定复现，根因未定。`packages/fushi_net_trust/test/app_tls_trust_test.dart` 的两条「握手成功」与 `fushi/test/sync/tls/fushi_tls_identity_test.dart`「默认上下文已信任的对端仍须匹配钉扎指纹」都报 `CERTIFICATE_VERIFY_FAILED: application verification failure(handshake.cc:319)`。后者在 self-mac、wight-mac 两台上单独跑都红，在 self-linux 上绿；前者在 self-mac 上红，在 Windows 上绿。
  - 已排除：不是机器忙（单独跑也红）；不是 macOS 的 825 天有效期上限或缺 EKU（换成有效期 365 天、带 `serverAuth` 的临时证书链，在 self-mac 上照样红）。
  - 可能的影响：随包的 Mozilla 信任根（BUG-5994）在 mac 上可能也没有生效，只剩系统信任库。互联连接靠指纹钉扎，同一文件里的钉扎用例在 mac 上是绿的。
- **[ ] ① 未修复** — 先查当前 Dart 版本在 macOS 上怎么处理 `setTrustedCertificatesBytes`，再决定在哪一层补。
- **[ ] ② 未加自动化测试** — 上面三条就是复现；目前在 macOS 上带本 BUG 号跳过，修好后去掉 `skip`。
- **备注**：Linux / Windows 上这三条照常跑。
- **复核**（2026-12-27，`3a5b24fa2cc`）：`packages/fushi_net_trust/lib/src/app_tls_trust.dart:59` 仍用 `setTrustedCertificatesBytes` 追加根证书。`app_tls_trust_test.dart:12–13,88,95` 与 `fushi/test/sync/tls/fushi_tls_identity_test.dart:205` 的三项 macOS 跳过条件仍在。本轮仅核对代码，未在 macOS 重测，保留原平台失败记录。
