## BUG-7073 · LNReader 官方索引里 46 个插件装上就报「Module not available」，完全不能用
- **报告**：2027-01-01（应用内反馈 BzNceQjH3N）
- **真实性**：✅ 真 bug。`fushi/assets/lnreader/lnreader_host.js` `makeRequire` 的模块表没有 `@libs/pluginError`，插件一 `require` 就抛错。上游插件从这个模块拿错误类型与响应检查。
- **[x] ① 已修复** — 按上游 lnreader-plugins 的 `src/lib/pluginError.ts` 补齐这个模块的全部导出；顺带给 `@/types/constants` 补 `PluginError`，给 `NovelStatus` 补上游新增的两个状态。
- **[x] ② 已加自动化测试** — `fushi/test/media/novel/lnreader_host_modules_test.dart` 在 node 里真跑宿主脚本：官方索引用到的每个模块都能取到，各状态码的错误分类与上游一致。
- **备注**：按官方索引 v3.0.0 的 394 个插件逐个扫过 `require`：除 pluginError 外没有别的缺项。5 个插件会用 `fetchViaWebview`，它们先判断有没有，没有就走普通请求。
