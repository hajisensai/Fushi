## BUG-6456 · 更新清单可以来自第三方镜像，没有签名
- **报告**：2026-12-24（[GitHub issue #5732](https://github.com/hajisensai/Fushi/issues/5732)）
- **真实性**：✅ 真问题。直连失败时 `update_checker_release.dart` 的 `_httpGetString` 从默认开启的第三方 GitHub 镜像取清单，谁先返回用谁；内容不验证，下载地址和（BUG-6455 之后的）哈希都由镜像说了算。清单取不到时的回退（GitHub API、302 跳转）同样经镜像，只给清单加签名会被绕过。
- **[x] ① 已修复，2026-12-25 启用** — CI 配了 `UPDATE_MANIFEST_SIGNING_KEY` 时多发一份 `latest-<channel>-fushi.signed.json`（清单原始字节 + 签名时刻 + ECDSA P-256 签名，装在同一个文件里）。客户端 `kUpdateManifestPublicKeys` 非空时：清单逐候选验签；签名时刻不许倒退（防重放）；回退只走直连 GitHub API；没有哈希的包不提供安装；验签通过的清单从哪个镜像取来都算可信，BUG-6474 对镜像用户的限制（不自动安装、包不走镜像）随之解除。启用时三个通道的 `.signed.json` 都已在 `update-manifest` 分支上（debug 由 CI 签，stable / beta 是对现有清单补签），主、备两把公钥随后内置。已装的旧版客户端不验签，升级到含公钥的版本后才受保护。换钥匙与补签见 `docs/agent/release.md`「更新清单签名」。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/update_checker_signed_manifest_test.dart`（镜像来的已签清单按可信放行、未签 / 坏签拒绝、伪造 API / 302、重放、撤回重签、串通道、无哈希、未启用）；`packages/fushi_engine/test/updates/update_manifest_signature_test.dart`（验签与下限）；`fushi/test/tools/update_manifest_publish_race_test.dart`「signed manifest」用真 openssl 密钥跑真发布脚本，再用客户端代码验签。
- **备注**：验签复用 `native/fushi_compute` 的 P-256 实现，没有新依赖。比签名时刻而不是发布序号，是因为撤回坏版本时清单会改回旧版本重签，那要能生效。
