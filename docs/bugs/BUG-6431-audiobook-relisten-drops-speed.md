## BUG-6431 · 有声书往回跳后倍速突然变成 1×，暂停续播也不恢复
- **报告**：2026-12-24（用户：有声书前后句跳转往前跳会突然倍速没了；歌词模式下用快捷键暂停也会）
- **真实性**：✅ 真问题。#5486 的「往回跳时用原速重听」默认开（`fushi/lib/src/prefs/app_pref_keys.dart` `kAudiobookRelistenNormalSpeedPref`），`fushi/lib/src/media/audiobook/audiobook_controller.dart` `_trackRelisten` 在任何不到 2 分钟的主动回跳后把播放器改成 1×，听回跳走之前的位置才恢复，界面没有提示。暂停 / 续播（`togglePlayPause`）本身不写倍速；重听没结束时暂停，续播仍是 1×（据代码推断，用户现场未取证）。另有一条误判：歌词模式暂停后点当前句续播走 `playCueAndContinue`，跳回句首也被当成重听。
- **[x] ① 已修复** — 用户拍板默认关（手动设过开关的不受影响）；重听期间关掉开关立即恢复倍速；暂停中点当前句续播不再算重听。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/audiobook_relisten_speed_test.dart`：默认值、暂停续播倍速不变、开关关着时回跳再暂停续播不变、重听中关开关即恢复、暂停后点当前句不降速而点更早的句子仍降速。
- **备注**：测试用假音频后端，没有在真实设备上听过。
