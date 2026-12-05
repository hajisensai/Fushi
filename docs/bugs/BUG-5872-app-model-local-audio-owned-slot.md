## BUG-5872 · app-model-local-audio-owned-slot
- **报告**：2026-12-06（用户：架构重构 F7 第三轮 f7-s5 定向测试时发现，integration/batch6 尖端既有）
- **真实性**：✅ 真守卫红。`fushi/lib/src/models/app_model.dart` 的 `LocalAudioManager? _localAudioOrNull`（#4919 / `31183c7189` f7-s4 引入，随每次初始化新建，在 `wireLocalAudioForTesting`、主进程初始化、`:popup` 初始化三处赋值）是新的可空绑代缓存字段，没走 `OwnedSlot`、也不在 `test/startup/app_model_dispose_ratchet_test.dart` 的 `_mutableFieldBaseline` 里，「AppModel 的可变缓存字段只减不增」用例红：`Actual: ['_localAudioOrNull  ×1']`（self-linux 与本机复跑都红）。
- **[ ] ① 未修复** — 根本解：本地音频管理器握着当代偏好仓库，应按其余绑代缓存的范式改成 `OwnedSlot`（写槽位与登记同一步、随那一代清空），不是把字段名加进棘轮基线。归 F7 本地音频那条流（f7-s4 / #4919）收尾；f7-s5（#4924）不改本地音频，不在本 PR 顺手改。
- **[ ] ② 未加自动化测试** — 既有守卫 `app_model_dispose_ratchet_test.dart` 即回归测试，修完转绿即可。
- **备注**：
