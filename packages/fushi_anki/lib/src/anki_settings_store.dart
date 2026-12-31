/// Anki 制卡设置（整份 [AnkiSettings] JSON 原始串）的持久化端口。
///
/// 为什么抽这一层：设置以前只存在 SharedPreferences 里，而 SP 插件在**每个
/// isolate / 进程**里各有一份内存缓存——Android 的 `:popup` 独立进程与悬浮词典
/// 副 engine 一旦初始化过，就一直读自己那份旧缓存，主 app 改了牌组 / 配置，应用外
/// 制卡仍用旧值（反馈 fiwDIpFep7）。app 侧把实现换成 Drift `preferences` 表（每次
/// 读直查 DB 单行、写递增跨进程版本号），本包不依赖 fushi_core，故只定义端口。
///
/// 默认实现 `SharedPreferencesAnkiSettingsStore`（shared_preferences_anki_settings_store.dart）留给
/// 测试与没有 Drift 库的 Flutter 宿主。
abstract interface class AnkiSettingsStore {
  /// 读原始 JSON 串；null = 从未存过。
  Future<String?> read();

  /// 写原始 JSON 串。失败必须抛异常（调用方据此报「保存失败」）。
  Future<void> write(String json);
}
