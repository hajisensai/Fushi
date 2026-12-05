## BUG-5872 · app-model-local-audio-owned-slot
- **报告**：2026-12-06（用户：架构重构 F7 第三轮 f7-s5 定向测试时发现，integration/batch6 尖端既有）
- **真实性**：✅ 真守卫红。`fushi/lib/src/models/app_model.dart` 的 `LocalAudioManager? _localAudioOrNull`（#4919 / `31183c7189` f7-s4 引入，随每次初始化新建，在 `wireLocalAudioForTesting`、主进程初始化、`:popup` 初始化三处赋值）是新的可空绑代缓存字段，没走 `OwnedSlot`、也不在 `test/startup/app_model_dispose_ratchet_test.dart` 的 `_mutableFieldBaseline` 里，「AppModel 的可变缓存字段只减不增」用例红：`Actual: ['_localAudioOrNull  ×1']`（self-linux 与本机复跑都红）。
- **[x] ① 已修复（integration/batch6，reds6 流）** — `fushi/lib/src/models/app_model.dart` 的 `LocalAudioManager? _localAudioOrNull` 换成 `OwnedSlot<LocalAudioManager> _localAudioSlot`（标签 `localAudio`）：主进程 / `:popup` 初始化经 `_localAudioSlot.replace(session, …)` 建在当代上、随那一代清空；测试 seam `wireLocalAudioForTesting` 经 `replace(_ownerScope, …)`；`localAudioManager` / `rebindLocalAudioForNativeHandler` 读 `valueOrNull`。f7-s6（`5a8bbe041a`）为让棘轮转绿把基线里的旧名改成 `_localAudioOrNull`，等于把新字段加进了基线——这次一并从 `_mutableFieldBaseline` 删掉（真实减少）。
- **[x] ② 自动化测试** — 既有守卫 `fushi/test/startup/app_model_dispose_ratchet_test.dart`「AppModel 的可变缓存字段只减不增」即回归测试：基线已删掉该字段，字段回退成可空缓存就红。
- **备注**：
