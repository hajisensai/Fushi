## BUG-6474 · 第三方镜像给的更新信息能让 App 自动安装、并提供提权哈希
- **报告**：2026-12-25（代码审查，PR #5780 / #5786）
- **真实性**：✅ 真 bug（测试复现）。直连 GitHub 不通时，`update_checker_net.dart` 的 `raceFirstSuccessfulBody` 采用第三方镜像的正文，但只返回字符串，来源在这里就丢了。之后镜像说的版本、下载地址、sha256 与直连拿到的一视同仁：`buildReleaseFromManifest` 只查地址非空，镜像能把包指到自己的服务器；开着自动安装就直接下载安装；镜像还能同时给出与恶意包相符的 sha256，`downloadUpdateAsset` 据此登记 `UpdateDownloadTrust`，Windows 会用管理员权限运行它。没有哈希的包（302 回退合成的）同样会从镜像下载。
- **[x] ① 已修复** — 竞速结果带来源（`UpdateCheckResponse.origin`，哪些可信只由 `UpdateOrigin.trusted` 定义）。清单、GitHub API、302 三条来源都经唯一关口 `admitFetchedRelease`：下载地址和发布页只认本仓库 release，并给资产盖来源印记，由 `UpdateAsset.metadataTrusted` 带到下游；没过关口的一律不可信。镜像给的信息：不自动安装，改弹「发现新版本」对话框；互联远程更新拒绝，提示在本机操作；哈希只校验下载，不登记为提权凭据；404 重取时可信的包不能换成镜像说的包。没有可信哈希的包只从官网 R2 和 GitHub 直连下载（`mayDownloadViaRelay`），Android 除外，系统安装更新时自己验签。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/update_checker_relay_trust_test.dart`、`update_checker_manifest_test.dart`、`update_checker_mirror_fallback_test.dart`。
- **备注**：不依赖签名密钥，现状就生效。原来的代价是 Windows / macOS 用户连不上 GitHub 时，测试版 / 调试版只能看到有新版；现在清单也从官网 fushi.moe 发（可信来源，`UpdateOrigin.official`），官网能连上就恢复自动安装和镜像下载。启用清单签名（BUG-6456）后，验签通过的清单以 `trusted: true` 进 `admitFetchedRelease`，自动安装和镜像下载随之恢复。
