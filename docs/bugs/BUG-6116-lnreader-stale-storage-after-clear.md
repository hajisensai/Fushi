## BUG-6116 · 小说源清除数据后旧请求重新写入插件存储
- **报告**：2026-12-12（反馈 `FH7M125X4Q`，小说源代码审查）
- **真实性**：✅ 真 bug。原 `fushi/assets/lnreader/lnreader_host.js:190–205,498–500` 仅按插件名移除实例，在途搜索仍持有旧存储闭包。`fushi/lib/src/media/novel/online/lnreader_runtime.dart:244–255` 未校验代次，`lnreader_manager.dart:770–775` 清表后仍会写入包含旧登录态的快照。
- **[x] ① 已修复** — 每次装载独立编号，宿主闭包和 Dart 桥均校验所属代次。清除和卸载期间阻止新装载，先作废旧代，排空在途写回，再删除持久数据。
- **[x] ② 已加自动化测试** — `test/js/lnreader_host.test.mjs` 挂起旧搜索、重装并写新值后放行。`fushi/test/media/novel/lnreader_plugin_ledger_test.dart` 覆盖旧回调、排队和装载失效，`lnreader_manager_test.dart` 覆盖清除及卸载的顺序。
- **备注**：默认卸载保留数据的语义不变。
