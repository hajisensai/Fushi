## BUG-5817 · channel-unsupported-error-escapes-boundary
- **报告**：2026-12-03（BUG-5813 收尾时对改动文件跑 `dart analyze` 顺带报出，本分支没动这条链）
- **真实性**：✅ 真问题（`fushi_boundary_failures_are_exceptions` 报出，账本为零时不该有）。`fushi/lib/src/pages/implementations/video_fushi_page.dart:10054` 的 `on Exception` 边界（外部导航关页）体里 `_toggleWebWindowFullscreen` → `_enterVideoNativeFullscreen` → `WindowCaptionChannel.setFullscreen` → `FushiContractChannel.invoke` 会抛 `FushiChannelUnsupportedError`（`packages/fushi_platform/lib/src/channels/fushi_channel.dart:194`）。
- **根因**：`FushiChannelUnsupportedError extends UnsupportedError`（`fushi_channel.dart:142`），注释说它是「调用方漏了 `isSupported` 判断」的编程错误，但它不在规则的编程错误白名单里（白名单按类型认 `InvariantError` / `ContractError` 等，见 `packages/fushi_lints/lib/src/rules/not_loaded_throws.dart` `isRuntimeError`），于是被当成运行期 `Error`。与本分支无关：边界与整条调用链在本分支都没改（疑由 `95c301b90a` 通道契约生成引入）。
- **[ ] ① 未修复** — 二选一定性：它确属编程错误就改成 `ContractError` 的子类型（先查 `on UnsupportedError` 的接法：`fushi/lib/src/asr_host/asr_model_catalog.dart:175`、`fushi/lib/src/mining/gal_voice_dump_index.dart:341/487/536`，以及 `fushi/test/lookup/lookup_ime_binding_test.dart:161`）；或让调用方在 `isSupported` 为假时不发调用。
- **[ ] ② 未加自动化测试** — 规则本身即守卫；改完 `dart analyze` 该处为零。
- **备注**：
