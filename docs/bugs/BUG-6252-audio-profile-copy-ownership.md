## BUG-6252 · 非活动配置引用的音频库副本被当作孤儿回收
- **报告**：2026-12-21（用户反馈 lkJj3uI9gI）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/models/app_model.dart:7228` 只传当前配置，`fushi/lib/src/models/local_audio_manager.dart:442–469` 锁内重载也只读活偏好。其他配置在 `profile_settings` 仍引用同一个库目录。直接移除（同文件 495–520）及无头端删除和去重（`packages/fushi_engine/lib/sync/local_audio_library_store.dart:224–267`）同样没有核对其他引用。
- **[x] ① 已修复** — App 和无头端共用回收判定，先提交登记，再持数据库写锁读活偏好和所有配置快照。按逻辑路径及本机路径保护清单、音频来源与旧单库引用，读坏时中止回收。仅回收库目录符合副本命名的文件和旁文件，保持按内容删除与同步范围。
- **[x] ② 已加自动化测试** — `fushi/test/models/local_audio_manager_test.dart` 覆盖跨配置移除、逻辑路径、禁用项、旧格式、损坏快照、最后引用释放及旁文件，`fushi/test/sync/local_audio_content_identity_test.dart` 覆盖无头端删除仍保留其他配置的副本。
- **同步回归**：集成头 d37ea8a03901 的 `local_audio_manager.dart:468` 直接移除仅写清单，活配置来源仍引用刚摘掉的库，阻止最后一个副本释放。现将两处登记原子提交，保留同路径幸存登记与其他配置。补 `app_model_synced_local_audio_test.dart` 对端删除的来源、共享引用和最终回收断言。
- **备注**：保护已有副本，不恢复先前已丢失的文件。
