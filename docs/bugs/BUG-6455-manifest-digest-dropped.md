## BUG-6455 · 更新清单里的 sha256 和 size 被客户端丢掉
- **报告**：2026-12-24（[GitHub issue #5731](https://github.com/hajisensai/Fushi/issues/5731)）
- **真实性**：✅ 真 bug。CI 把每个包的 `size` / `sha256` 写进清单，`update_checker_release.dart` 的 `buildReleaseFromManifest` 重建 release 时没有复制这两个键，`UpdateAsset.sha256Digest` 恒为空：三个通道优先走的清单路径下载后不校验哈希；Windows 装在 `Program Files` 时提权安装要求有哈希（BUG-3567），因此必然失败。
- **[x] ① 已修复** — `buildReleaseFromManifest` 透传 `size` / `sha256`，格式仍由 `UpdateAsset.fromReleaseAsset` 统一规范化。下载校验、断点复用、提权安装都读 `UpdateAsset`，不用另改。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/update_checker_manifest_test.dart`「清单里的 sha256 / size 一路传到下载校验」：选包带哈希、相符的包登记为已验证、同大小被换内容的包拒收。
- **备注**：302 跳转回退合成的 release 本来就没有哈希，行为不变。哈希和清单同源，清单本身的可信性见 BUG-6456。
