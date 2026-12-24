## BUG-6424 · 自动接活的云端机器没装 g++-14，派去的活全部准备失败
- **报告**：2026-12-24（用户：接好云端节点后第一次真跑）
- **真实性**：✅ 真 bug。云端镜像默认 GCC 13.3.0，编 `native/fushidicts` 报 `'to' is not a member of 'std::ranges'`；`build_linux_so.sh` 见到 gcc-14 / g++-14 会自动用，但安装它们的那段只写在 `tool/cloud_units/prepare.sh` 的 `libs` 分支（手动跑全量）。自动接活走 `tool/cloud_worker/start.sh` → `setup.sh` → `prepare.sh deps`，从来没装。4 台机器的准备全部失败，每次先花十来分钟。
- **[x] ① 已修复** — 安装收进 `tool/cloud_units/toolchain.sh`，`setup.sh`、`prepare.sh libs`、`start.sh` 都调它；装不上时 `start.sh` 直接退出，不报到接活。
- **[x] ② 已加自动化测试** — `fushi/test/tools/cloud_units_test.dart`「the C++ toolchain」：三条入口都走这一个脚本、包清单与托管 `host-test-libs` 一致、缺才装。
- **备注**：同一份包清单此前已在云端机器上由手动全量那条路编成过（`docs/agent/cloud-units.md` 2026-12-23 实测）。云端从 `develop` 取脚本，合入后新开的机器才生效，合入后看一次真跑。
