## BUG-7114 · 同名资产追踪到错误的源文件，应用资产改了仍命中绿结果缓存
- **报告**：2027-01-02（issue #6300，外部 PR #6384 审查）
- **真实性**：✅ 真 bug。应用与依赖声明同一个包内路径时，flutter_tools `asset.dart` `_setIfConfigurationChanged` 保留先到的（transformers 不同才换），`fushi/tool/test_flow/suite_assets.dart` `PlannedBundle` 却用 `addAll` 让后到的覆盖：记下的输入是依赖那份文件，改应用那份仍答「绿」。
- **[x] ① 已修复** — PR #6384：按 transformers 链先到先得；清单仍由后来的同名条目覆盖，与 flutter_tools 相同。
- **[x] ② 已加自动化测试** — `suite_bundle_test.dart`（与真 flutter_tools 对照）、`suite_assets_test.dart`、`suite_inputs_test.dart`
- **备注**：
