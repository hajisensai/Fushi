## BUG-6487 · WebUI 设置页保存后，实际生效的值和页面显示的不一致
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5744）
- **真实性**：✅ 真 bug：① `UploadStore` 构造时存了一份配额，改设置后仍按旧值报 413；② 空数字框经 `Number('')` 变成 0，「WebUI 端口」清空等于关掉 WebUI，服务端对端口不校验范围，越界值到重启才失败；③ 保存提交整张旧表单，页面开着期间 `ctl` / AI 助手改过的项被改回去（「远程访问」「在线字幕来源」两张卡片同样）；④ 清空的路径 / qBittorrent 地址被删键或传 null，服务端按「不改」处理，提示已保存但旧值还在；⑤ 互联端口与 WebUI 端口能存成同一个，重启后 WebUI 起不来；⑥ 资源索引器卡片（BT 站编辑框、Torznab 清单）与 Anki 设置卡片也整份提交，且进页不重拉：会删掉别处刚加的 Torznab 源（连 key）、把别处改的值改回去。
- **[x] ① 已修复** — 配额每次现读；`PUT settings` 校验 `port` 1-65535、`adminPort` 0-65535、配额 ≥ 0，越界 400；页面只提交与加载时基线不同的键，进设置页重新拉取（有未保存的编辑就保留编辑）；可清空的项提交空串，其余项清空时拦下并点名；把 WebUI 端口设成 0 要确认。两个端口改成同一个回 400。索引器与 Anki 卡片同样只提交改过的项、没有未保存的编辑就显示最新值；服务端加 `torznabPatch` / `torznabAdd` / `fieldMappingsPatch`，在写入那一刻合并，没点名的条目和字段原样保留。新加的 Torznab 源在点「添加」时就定下 id 随 `torznabAdd` 提交，同 id 已在就整条覆盖，回应丢了再存一次不会多出一条。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/admin_settings_validation_test.dart`；`packages/fushi_server/test/admin_resource_indexers_test.dart`；`packages/fushi_server/test/web_ui_settings_save_test.dart`（真 AdminServer + 真 Chrome 操作设置页、订阅页、Anki 页）。
- **备注**：升级前已被存成 `admin_port: 0` 的配置分不清是误存还是有意关闭，不自动改回，要在配置文件里改。
