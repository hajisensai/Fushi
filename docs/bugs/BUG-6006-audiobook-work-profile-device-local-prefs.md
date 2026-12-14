## BUG-6006 · audiobook-work-profile-device-local-prefs
- **报告**：2026-12-09（应用内反馈 6ofWIkd6O1 / AZeE3s35vj：有声书指定配置后查词兜底声音不跟随）
- **真实性**：✅ 真 bug。根因：作品级配置是会话覆盖层，只接管 `WorkProfileScope.isWorkScopedPrefKey` 白名单（`fushi/lib/src/profile/work_profile_scope.dart`）里的键；兜底声音 `mining_tts_fallback_voice` 是设备本地键、各配置的值停放在本机（`ProfileRepository.perProfileDeviceLocalPrefs`），覆盖层不接管它，于是查词发音 / 制卡 / 复习卡 TTS 兜底经 `prefsRepo` 读到的永远是激活配置的 live 值。
- **[x] ① 已修复** — 覆盖层接管「随作品走的停放键」（`WorkProfileScope.workParkedDeviceLocalPrefKeys`，当前 = 兜底声音）：会话内读绑定配置停放的值（`loadWorkComboView` 已按最高绑定层取好），写入落到最高绑定层的停放键（`ProfileRepository.writeWorkScopedPref`），全局 live 值不动。消费方（查词 ♪ / 自动发音 / 弹窗 ♪ 渲染判据 / 制卡单词音频 / 复习卡 TTS / 复习编辑器）照常经 `prefsRepo` 读，一处接管全部跟随，读写同一层。TTS 系统语音定语言的词典（`AppModel.installedDictionaryLanguages`）改取 `lookupViewDictionaries`，与查出词条的词典同一份。
  - 审查时否掉的初版做法（PR #5071 第一个提交）：给发音链各消费方默认套 `WorkProfileScope.lookupView` 的只读快照。问题：①会话内在设置里改兜底声音写的是全局 live，读的却是进书时冻结的视图，改了不生效；②音频源配置 / 倍速等非作品级键也被悄悄改成跟作品配置，越过会话白名单；③「选择音频源」菜单（`listLookupAudioCandidates`）没跟着改，菜单首项与单击 ♪ 不再一致。
- **[x] ② 已加自动化测试** — `fushi/test/profile/work_profile_parked_device_local_test.dart`（会话内读停放值、写停放键、live 不动、离开读回全局；停放空串 = 不兜底；没停放过沿用 live）。
- **[ ] ③ 遗留（同类，待拍板）** — 页面背景图片（`kPageBackdropProfileParkedPrefKeyPrefixes`）同为按配置停放的设备本地键，作品会话里背景样式跟作品走、图片却不跟。接进 `workParkedDeviceLocalPrefKeys` 前要先改 `ThemeNotifier` 的孤儿图片清扫口径（按 live / 停放键扫，会话内写停放键后 `skipParkedUid` 判据要重看），属用户可见行为变化，需上拍板台。
- **[ ] ④ 待决策** — 音频源配置（`audio_source_configs` / `audio_sources`）、TTS 倍速是否应成为作品级键（例：英语书绑定配置想用英语音频源）。目前它们不在会话白名单，会话内读写都是全局；要跟作品走应加进 `isWorkScopedPrefKey` 与设置树的作品层叶子，而不是让消费方读视图快照。
- **备注**：AZeE3s35vj（默认配置下开英语书，英语发音失效，重开恢复）无稳定复现，根因未证实；若再出现需日志。
