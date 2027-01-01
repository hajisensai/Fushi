## BUG-7067 · Linux 上 Anki 读不到媒体路径，制卡全部失败
- **报告**：2026-12-01（反馈 19z7Akk2c0，CachyOS Flatpak）
- **真实性**：✅ 真 bug。`packages/fushi_anki/lib/src/ankiconnect/ankiconnect_service.dart` `canReadLocalMediaPaths` 只看地址是不是本机，就把暂存文件路径交给 AnkiConnect。Flatpak 沙盒有自己的 `/tmp`，那个路径在 Anki 那边不存在，`storeMediaFile` 报 Errno 2，整张卡失败。
- **[x] ① 已修复** — Linux 上一律发文件内容（Anki 也常是 Flatpak，两边都看不出对方在不在沙盒里）；Windows / macOS 仍发路径。
- **[x] ② 已加自动化测试** — `packages/fushi_anki/test/ankiconnect_service_test.dart`。
- **备注**：没有在 Flatpak 里实机验证。
