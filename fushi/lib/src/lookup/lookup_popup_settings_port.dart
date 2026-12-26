/// 「弹窗设置」面板的取值 / 写值口。弹窗的裸 WebView 宿主（应用外查词窗、浏览器扩展）画不了
/// Flutter 面板，由 popup.js 在弹窗里画同一份面板，经 `popupSettings` 桥问这里。
///
/// 实现（`lookup_popup_settings_service.dart`）要遍历整棵设置 schema，依赖 AppModel 与全部设置页；
/// 弹窗宿主与扩展端点只认这个叶子接口，app 根组件启动时登记，不把设置页拖进它们的依赖。
library;

import 'dart:math' as math;
import 'dart:ui' show Size;

/// 发起面板的弹窗在哪：决定宽高写哪一组偏好（各自可以独立于应用内弹窗），以及有没有底部停靠 /
/// 界面缩放这两项。
enum LookupPopupSettingsSurface { overlay, gameCard, extension }

/// 这个弹窗把设置里的宽高画成多大：乘界面缩放，游戏里的卡再整体缩进 [maxCard]。真弹窗的盒子
/// （`GlobalLookupController`）与面板里的缩小图、拖角写回都从这里换算。
class LookupPopupSurfaceGeometry {
  const LookupPopupSurfaceGeometry({
    this.uiScale = 1,
    this.maxCard,
    this.screen,
  });

  /// 设置里的一个像素画出来是几个逻辑像素。
  final double uiScale;

  /// 卡片画出来的尺寸上限（逻辑像素）；等比缩小，不改宽高比。null = 没有上限。
  final Size? maxCard;

  /// 弹窗所在的那块画面；null = 用请求里带的屏幕。
  final Size? screen;

  double _fit(double width, double height) => maxCard == null
      ? 1
      : math.min(1, math.min(maxCard!.width / width, maxCard!.height / height));

  /// 设置里的宽高 → 画出来的宽高。
  Size cardOf(Size setting) {
    final Size scaled = setting * uiScale;
    return scaled * _fit(scaled.width, scaled.height);
  }

  /// [cardOf] 的反向：想画成 [width] × [height]（null = 这一维没拖，沿用 [current]）时设置里该写多少。
  /// 没拖的那一维若已经把整张卡压小了，拖的这一维按同一比例放大回去，图上才跟手。
  Size settingFor(Size current, {double? width, double? height}) {
    final double otherFit = switch ((width, height)) {
      (double _, null) => _fit(1, current.height * uiScale),
      (null, double _) => _fit(current.width * uiScale, 1),
      _ => 1,
    };
    return Size(
      width == null ? current.width : width / uiScale / otherFit,
      height == null ? current.height : height / uiScale / otherFit,
    );
  }
}

/// 请求形状：
/// * `{op: 'read', screen: {width, height}, scale?}` → 面板。`scale` 是页面自己知道的缩放（扩展弹窗的
///   CSS zoom），宿主给了 [LookupPopupSurfaceGeometry] 时不看它；
/// * `{op: 'write', id, value, screen, scale?}` → 写入后回新面板；
/// * `{op: 'preview', width?, height?, screen, scale?}` → 只算缩小图（拖右下角途中用，不落库）。宽高是画
///   出来的像素，没拖的那一维不带；回包的 `maxWidth` / `maxHeight` 是夹过上下限、该写进设置的数；
/// * `{op: 'all'}` → 在主窗口打开全部查词设置。
///
/// 认不出的请求 / 写不进的值回 null，面板照旧显示写入前的值。
typedef LookupPopupSettingsHandler =
    Future<Map<String, Object?>?> Function(
      Map<String, Object?> request,
      LookupPopupSettingsSurface surface, {
      LookupPopupSurfaceGeometry? geometry,
    });

LookupPopupSettingsHandler? _handler;

/// 已登记的实现；null = 本进程没有设置页（独立引擎 / 测试），弹窗不给面板入口。
LookupPopupSettingsHandler? get lookupPopupSettingsHandler => _handler;

void registerLookupPopupSettingsHandler(LookupPopupSettingsHandler? handler) {
  _handler = handler;
}
