/// 「弹窗设置」面板的取值 / 写值口。弹窗的裸 WebView 宿主（应用外查词窗、浏览器扩展）画不了
/// Flutter 面板，由 popup.js 在弹窗里画同一份面板，经 `popupSettings` 桥问这里。
///
/// 实现（`lookup_popup_settings_service.dart`）要遍历整棵设置 schema，依赖 AppModel 与全部设置页；
/// 弹窗宿主与扩展端点只认这个叶子接口，app 根组件启动时登记，不把设置页拖进它们的依赖。
library;

/// 发起面板的弹窗在哪：决定宽高写哪一组偏好（各自可以独立于应用内弹窗），以及有没有底部停靠 /
/// 界面缩放这两项。
enum LookupPopupSettingsSurface { overlay, gameCard, extension }

/// 请求形状：
/// * `{op: 'read', screen: {width, height}}` → 面板；
/// * `{op: 'write', id, value, screen}` → 写入后回新面板；
/// * `{op: 'preview', maxWidth, maxHeight, screen}` → 只算缩小图（拖右下角途中用，不落库）；
/// * `{op: 'all'}` → 在主窗口打开全部查词设置。
///
/// 认不出的请求 / 写不进的值回 null，面板照旧显示写入前的值。
typedef LookupPopupSettingsHandler =
    Future<Map<String, Object?>?> Function(
      Map<String, Object?> request,
      LookupPopupSettingsSurface surface,
    );

LookupPopupSettingsHandler? _handler;

/// 已登记的实现；null = 本进程没有设置页（独立引擎 / 测试），弹窗不给面板入口。
LookupPopupSettingsHandler? get lookupPopupSettingsHandler => _handler;

void registerLookupPopupSettingsHandler(LookupPopupSettingsHandler? handler) {
  _handler = handler;
}
