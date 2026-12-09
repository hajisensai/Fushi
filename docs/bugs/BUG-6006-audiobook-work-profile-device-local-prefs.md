## BUG-6006 · audiobook-work-profile-device-local-prefs
- **报告**：2026-12-09（应用内反馈 6ofWIkd6O1 / AZeE3s35vj：有声书指定配置后查词兜底声音不跟随）
- **真实性**：✅ 真 bug。根因：作品级配置是会话覆盖层，只接管 `WorkProfileScope.isWorkScopedPrefKey` 白名单（`fushi/lib/src/profile/work_profile_scope.dart`）里的键；兜底声音 `mining_tts_fallback_voice` 是设备本地键、各配置的值停放在本机（`ProfileRepository.perProfileDeviceLocalPrefs`），不在白名单，而查词发音 / 制卡 TTS 兜底读 `host.prefsRepo`（全局）。
- **[x] ① 已修复（发音链）** — 查词 ♪ / 自动发音 / 弹窗 ♪ 渲染判据 / 制卡单词音频的音频源与 TTS 兜底（声音、倍速、语言）统一经 `lookupAudioProfileView` 跟随作品会话视图。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/lookup_audio_work_session_test.dart`。
- **[ ] ③ 遗留（同类）** — 其余仍直接读 `appModel.prefsRepo` 的 profile 级 / 按配置停放键的消费方不跟作品会话：复习卡 TTS（`srs/srs_card_tts_audio.dart`）、复习编辑器（`srs_field_editors.dart`）、`mining_audio_format` 以外的各制卡偏好。要按类收口需把「作品会话接管哪些键」改成由偏好键登记表派生（拍板台级别改动），未做。
- **备注**：AZeE3s35vj（默认配置下开英语书，英语发音失效，重开恢复）同属切配置后发音源未跟随；无稳定复现，随本修复一并覆盖，若再出现需日志。
