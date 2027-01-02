## BUG-7108 · 几个工具脚本用了 bash 4 才有的 mapfile，macOS 自带 bash 3.2 上跑不起来
- **报告**：2027-01-02（PR #6385 审查意见；同类：BUG-542）
- **真实性**：✅ 真 bug。macOS 的 `/bin/bash` 是 3.2，没有 `mapfile` / `readarray` 与关联数组。`tool/migrate_design_widgets.sh` 两处 `mapfile`，在 macOS 上手动跑第一步就退出；PR #6385 的可移植守卫只查空数组展开、`date -d`、`install -D`，抓不到这一类。同样写法还有 `tool/cloud_session/start.sh`、`tool/libplacebo/build_placebo.sh`、`tool/linux/flatpak/flatpak_build.sh`（只在 Linux / MSYS2 上跑，没有实际影响）。
- **[x] ① 已修复** — 守卫扫描面里的 4 个文件 6 处全部改成 `while IFS= read -r line; do ...; done < <(...)`，不留豁免名单。
- **[x] ② 已加自动化测试** — `fushi/test/build/shell_macos_portability_guard_test.dart` 增加 `mapfile` / `readarray` / `declare -A`（含 `local -A`）判据与正反自校验。
- **备注**：`.github/` 里只在 Linux / Windows runner 上跑的 `mapfile` 不在这条守卫的扫描面；`release-desktop.yml` 另有 `release_workflow_bash_portability_guard_test.dart` 守着。
