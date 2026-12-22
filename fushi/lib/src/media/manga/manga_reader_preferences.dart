import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart'
    show kMangaSpreadOffsetDefault;

/// Mihon-compatible page scaling choices.
enum MangaScaleType { fitScreen, stretch, fitWidth, fitHeight, original, smart }

extension MangaScaleTypeKey on MangaScaleType {
  String get key => switch (this) {
    MangaScaleType.fitScreen => 'fit_screen',
    MangaScaleType.stretch => 'stretch',
    MangaScaleType.fitWidth => 'fit_width',
    MangaScaleType.fitHeight => 'fit_height',
    MangaScaleType.original => 'original',
    MangaScaleType.smart => 'smart',
  };

  static MangaScaleType fromKey(String value) => switch (value) {
    'stretch' => MangaScaleType.stretch,
    'fit_width' => MangaScaleType.fitWidth,
    'fit_height' => MangaScaleType.fitHeight,
    'original' => MangaScaleType.original,
    'smart' => MangaScaleType.smart,
    _ => MangaScaleType.fitScreen,
  };
}

/// Tap-zone layouts exposed by Mihon.  The existing [MangaTapZoneLayout]
/// remains the rendering type; this enum is the persisted reader contract.
enum MangaTapZonePreset {
  defaultZones,
  lShaped,
  kindle,
  edge,
  rightAndLeft,
  disabled,
  topBottom,
}

extension MangaTapZonePresetKey on MangaTapZonePreset {
  String get key => switch (this) {
    MangaTapZonePreset.defaultZones => 'default',
    MangaTapZonePreset.lShaped => 'l_shaped',
    MangaTapZonePreset.kindle => 'kindle',
    MangaTapZonePreset.edge => 'edge',
    MangaTapZonePreset.rightAndLeft => 'right_left',
    MangaTapZonePreset.disabled => 'disabled',
    MangaTapZonePreset.topBottom => 'top_bottom',
  };

  static MangaTapZonePreset fromKey(String value) => switch (value) {
    'l_shaped' => MangaTapZonePreset.lShaped,
    'kindle' => MangaTapZonePreset.kindle,
    'edge' => MangaTapZonePreset.edge,
    'right_left' => MangaTapZonePreset.rightAndLeft,
    'disabled' => MangaTapZonePreset.disabled,
    'top_bottom' => MangaTapZonePreset.topBottom,
    _ => MangaTapZonePreset.defaultZones,
  };
}

/// 右上角 OCR 进度浮标的显示方式（反馈 IpdWk54b_G）：`full` = 顶栏下沿的完整
/// 胶囊（读数 + 后端 + 进度条），`edge` = 贴屏幕右缘的小标签（只剩转圈 / 页数），
/// `hidden` = 不显示进度。只管**进度读数**：OCR 报错（没有可用引擎等）走独立的
/// 报错提示，不受这项影响——隐藏进度不能连报错一起吞掉。
enum MangaOcrProgressBadgeStyle { full, edge, hidden }

extension MangaOcrProgressBadgeStyleKey on MangaOcrProgressBadgeStyle {
  String get key => switch (this) {
    MangaOcrProgressBadgeStyle.full => 'full',
    MangaOcrProgressBadgeStyle.edge => 'edge',
    MangaOcrProgressBadgeStyle.hidden => 'hidden',
  };

  static MangaOcrProgressBadgeStyle fromKey(String value) => switch (value) {
    'edge' => MangaOcrProgressBadgeStyle.edge,
    'hidden' => MangaOcrProgressBadgeStyle.hidden,
    _ => MangaOcrProgressBadgeStyle.full,
  };
}

/// 桌面鼠标触发气泡放大的默认方式：按住 Ctrl 指向气泡（拍板台 _5emrTFV1l：
/// 默认「停留就弹」读图时鼠标一停就误弹，改成显式手势；想要停留放大的在设置里改）。
/// 只影响没存过这一项的用户——已存的 `bubbleZoomHover` 原样生效。
const String kMangaBubbleZoomHoverDefault = 'ctrl';

/// 气泡放大悬停停留时长（毫秒）的默认值与区间。
const int kMangaBubbleZoomDelayDefault = 350;
const int kMangaBubbleZoomDelayMin = 150;
const int kMangaBubbleZoomDelayMax = 1000;

/// 气泡放大倍率（百分比）的默认值与区间：2.4×，可调 2–3×。
const int kMangaBubbleZoomScaleDefault = 240;
const int kMangaBubbleZoomScaleMin = 200;
const int kMangaBubbleZoomScaleMax = 300;

/// 文字条 / 台词栏字号（逻辑像素）的默认值与区间。
const int kMangaBubbleTextStripSizeDefault = 22;
const int kMangaBubbleTextStripSizeMin = 14;
const int kMangaBubbleTextStripSizeMax = 40;

/// 阅读画面旋转的取值（顺时针角度），顺序即「旋转」按钮轮换的顺序。
const List<String> kMangaPageRotations = <String>['0', '90', '180', '270'];

/// Immutable, validated reader defaults. Per-book overrides are sparse JSON:
/// absent/null fields inherit the current global value, including future changes.
class MangaReaderPreferences {
  const MangaReaderPreferences({
    this.mode = MangaReadingMode.spread,
    this.scaleType = MangaScaleType.fitScreen,
    this.direction = 'rtl',
    this.background = 'black',
    this.zoomStartPosition = 'automatic',
    this.rotation = 'free',
    this.zoomStart = 100,
    this.longStripSidePadding = 0,
    this.tapZones = MangaTapZonePreset.defaultZones,
    this.autoMode = false,
    this.autoZoomWide = false,
    this.panWide = true,
    this.animateDoubleTap = true,
    this.disableZoomOut = false,
    this.zoomedEdgeTurn = true,
    this.zoomOutLimit = 'free',
    this.quickZoomGesture = 'off',
    this.quickZoomTarget = 'fit_height',
    this.cropBorders = false,
    this.splitWidePages = false,
    this.rotateWidePages = false,
    this.pageRotation = '0',
    this.showPageNumber = true,
    this.invertHorizontal = false,
    this.invertVertical = false,
    this.invertBoth = false,
    this.showReadingMode = true,
    this.showTapZonesOverlay = false,
    this.animateTransitions = true,
    this.fullscreen = true,
    this.keepScreenOn = true,
    this.showCutout = true,
    this.flashOnPageChange = false,
    this.skipRead = false,
    this.skipFiltered = true,
    this.skipDuplicate = false,
    this.alwaysShowChapterTransition = true,
    this.downloadAhead = true,
    this.volumeKeys = true,
    this.invertVolumeKeys = false,
    this.automaticBackground = false,
    this.webtoonDoubleTapZoom = true,
    this.showPageGaps = true,
    this.autoScroll = false,
    this.autoScrollSpeed = 40,
    this.readerHideThreshold = 13,
    this.einkMode = false,
    this.enhancedScaling = true,
    this.gammaCorrectScaling = false,
    this.aiUpscale = 'off',
    this.lookupOnHover = false,
    this.bubbleZoom = true,
    this.bubbleZoomHover = kMangaBubbleZoomHoverDefault,
    this.bubbleZoomDelay = kMangaBubbleZoomDelayDefault,
    this.bubbleZoomScale = kMangaBubbleZoomScaleDefault,
    this.bubbleFocusDim = 'light',
    this.bubbleTextStrip = false,
    this.bubbleTextStripSize = kMangaBubbleTextStripSizeDefault,
    this.showOcrBoxes = false,
    this.invertColors = false,
    this.grayscale = false,
    this.brightness = 0,
    this.contrast = 100,
    this.saturation = 100,
    this.customColorFilter = false,
    this.colorFilterColor = '#F4ECD8',
    this.colorFilterOpacity = 20,
    this.ocrTrigger = 'automatic',
    this.ocrProgressBadge = MangaOcrProgressBadgeStyle.full,
    this.spreadOffset = kMangaSpreadOffsetDefault,
  });

  final MangaReadingMode mode;
  final MangaScaleType scaleType;
  final String direction;
  final String background;
  final String zoomStartPosition;
  final String rotation;
  final int zoomStart;
  final int longStripSidePadding;
  final MangaTapZonePreset tapZones;
  final bool autoMode;
  final bool autoZoomWide;
  final bool panWide;
  final bool animateDoubleTap;
  final bool disableZoomOut;

  /// 放大看细节时把页面拖过边缘继续拖是否翻页（反馈 EjyFnomM6w：墨水屏上放大看
  /// 句子常被翻走）。默认开 = 旧行为。
  final bool zoomedEdgeTurn;

  /// 缩小下限：`free` = 只受最小倍率约束；`fit_height` = 最多缩到页高撑满视口。
  final String zoomOutLimit;

  /// 快速缩回手势：`off` / `double_tap` / `two_finger_tap`，缩回到 [quickZoomTarget]。
  final String quickZoomGesture;

  /// 快速缩回的目标：`fit_height` = 适应页高，`fit_width` = 适应页宽。
  final String quickZoomTarget;
  final bool cropBorders;
  final bool splitWidePages;
  final bool rotateWidePages;

  /// 读者在阅读器内选的阅读画面旋转（顺时针角度）：`0` / `90` / `180` / `270`。与 [rotation]
  /// （屏幕方向锁）无关；宽页自动旋转只作用于画面内的单页。
  final String pageRotation;

  /// [pageRotation] 折成的顺时针四分之一圈数 0..3，供整个阅读视口使用。
  int get pageQuarterTurns => (int.tryParse(pageRotation) ?? 0) ~/ 90 % 4;
  final bool showPageNumber;
  final bool invertHorizontal;
  final bool invertVertical;
  final bool invertBoth;
  final bool showReadingMode;
  final bool showTapZonesOverlay;
  final bool animateTransitions;
  final bool fullscreen;
  final bool keepScreenOn;
  final bool showCutout;
  final bool flashOnPageChange;
  final bool skipRead;

  /// 同 [alwaysShowChapterTransition]：没有章节过滤概念可跳，面板不再露出，
  /// 字段只为兼容旧覆盖 JSON。
  final bool skipFiltered;
  final bool skipDuplicate;

  /// 旧版设置面板上的开关，从未被阅读器读取；现在已不在面板上露出，只为兼容
  /// 已同步 / 已落库的覆盖 JSON 保留字段。
  final bool alwaysShowChapterTransition;

  /// 读在线章到后段时自动把下一话排进下载队列（对齐 Mihon「预下载」）。
  final bool downloadAhead;
  final bool volumeKeys;
  final bool invertVolumeKeys;
  final bool automaticBackground;
  final bool webtoonDoubleTapZoom;
  final bool showPageGaps;
  final bool autoScroll;

  /// Continuous scrolling speed in CSS pixels per second.
  final int autoScrollSpeed;
  final int readerHideThreshold;
  final bool einkMode;

  /// 画质缩放（默认开）：页图由原生内核按显示尺寸重采样（缩小面积平均、放大三次），
  /// 低清源预放大，不交 WebView 双线性 / mipmap（见 `manga_page_fit.dart`）。
  final bool enhancedScaling;

  /// 画质缩放的文字感知 Gamma 校正（默认关，只在 [enhancedScaling] 开着时起作用）：OCR 文字框
  /// 之外在线性光里平均（网点明度更准），框内仍在 sRGB 里平均；没有 OCR 数据的页整页 sRGB。
  /// 2026-12-01 起默认关：线性光平均让画面里的细黑线变淡，用户对比别的阅读器嫌糊，默认要最清楚
  /// （实测见 `manga_page_fit.dart`）。
  final bool gammaCorrectScaling;

  /// 低清页 AI 超分：`off` / `light` / `high`（默认关）。只在页图显示得比原图大时才做；轻量档框外
  /// ArtCNN、框内 Catmull-Rom，高质量档 waifu2x swin_unet（只在 Windows DirectML 加速包上跑——
  /// CoreML 建不了 swin 会话、CPU 太慢，引擎 `tier_supported` 判不支持时按轻量档做）。见 `manga_upscale_controller.dart` 与设计文档 §4。
  final String aiUpscale;
  final bool lookupOnHover;

  /// 气泡原位放大（方案 A）：把 OCR 气泡在原位置放大成浮层，浮层里照常查词。
  /// 移动端双击气泡触发；桌面按 [bubbleZoomHover] 触发。
  final bool bubbleZoom;

  /// 桌面鼠标触发放大的方式：`dwell` = 在气泡上停留 [bubbleZoomDelay] 毫秒；
  /// `ctrl` = 按住 Ctrl 指向气泡；`off` = 不靠悬停触发（双击仍可）。
  final String bubbleZoomHover;

  /// 悬停停留多久才放大（毫秒）。只路过不弹。
  final int bubbleZoomDelay;

  /// 放大倍率（百分比，200–300）。气泡放大后放不进视口时自动降到放得下。
  final int bubbleZoomScale;

  /// 逐格读（聚焦模式）时气泡外的压暗：`off` / `light`（默认）/ `medium`。用户嫌
  /// 深压暗「只看字不看漫画」，所以没有更深的档、默认浅。
  final String bubbleFocusDim;

  /// 文字条 / 台词栏（方案 C）：移动端底部大字文字条、桌面右侧本页台词栏。默认关。
  final bool bubbleTextStrip;

  /// 文字条 / 台词栏字号（逻辑像素）。
  final int bubbleTextStripSize;
  final bool showOcrBoxes;
  final bool invertColors;
  final bool grayscale;

  /// Percentage adjustment, with zero preserving the source brightness.
  final int brightness;
  final int contrast;
  final int saturation;
  final bool customColorFilter;
  final String colorFilterColor;
  final int colorFilterOpacity;

  /// 阅读时的文字识别：`automatic` = 打开即识别；`manual` = 用户点了、或朗读要文字
  /// 时才识别；`off` = 本作品停用，只有用户点「识别」才识别。`off` 是作品级选项，
  /// 只由本书覆盖写入（面板在全局作用域不给这一档）。
  final String ocrTrigger;

  /// OCR 进度浮标完整 / 贴边 / 隐藏（见 [MangaOcrProgressBadgeStyle]）。
  final MangaOcrProgressBadgeStyle ocrProgressBadge;

  /// 双页模式的跨页偏移：1 = 封面独占后再两两配对，0 = 从第一页起配对。
  final int spreadOffset;

  Map<String, Object> toJson() => <String, Object>{
    'mode': mode.storageKey,
    'scaleType': scaleType.key,
    'direction': direction,
    'background': background,
    'zoomStartPosition': zoomStartPosition,
    'rotation': rotation,
    'zoomStart': zoomStart,
    'longStripSidePadding': longStripSidePadding,
    'tapZones': tapZones.key,
    'autoMode': autoMode,
    'autoZoomWide': autoZoomWide,
    'panWide': panWide,
    'animateDoubleTap': animateDoubleTap,
    'disableZoomOut': disableZoomOut,
    'zoomedEdgeTurn': zoomedEdgeTurn,
    'zoomOutLimit': zoomOutLimit,
    'quickZoomGesture': quickZoomGesture,
    'quickZoomTarget': quickZoomTarget,
    'cropBorders': cropBorders,
    'splitWidePages': splitWidePages,
    'rotateWidePages': rotateWidePages,
    'pageRotation': pageRotation,
    'showPageNumber': showPageNumber,
    'invertHorizontal': invertHorizontal,
    'invertVertical': invertVertical,
    'invertBoth': invertBoth,
    'showReadingMode': showReadingMode,
    'showTapZonesOverlay': showTapZonesOverlay,
    'animateTransitions': animateTransitions,
    'fullscreen': fullscreen,
    'keepScreenOn': keepScreenOn,
    'showCutout': showCutout,
    'flashOnPageChange': flashOnPageChange,
    'skipRead': skipRead,
    'skipFiltered': skipFiltered,
    'skipDuplicate': skipDuplicate,
    'alwaysShowChapterTransition': alwaysShowChapterTransition,
    'downloadAhead': downloadAhead,
    'volumeKeys': volumeKeys,
    'invertVolumeKeys': invertVolumeKeys,
    'automaticBackground': automaticBackground,
    'webtoonDoubleTapZoom': webtoonDoubleTapZoom,
    'showPageGaps': showPageGaps,
    'autoScroll': autoScroll,
    'autoScrollSpeed': autoScrollSpeed,
    'readerHideThreshold': readerHideThreshold,
    'einkMode': einkMode,
    'enhancedScaling': enhancedScaling,
    'gammaCorrectScaling': gammaCorrectScaling,
    'aiUpscale': aiUpscale,
    'lookupOnHover': lookupOnHover,
    'bubbleZoom': bubbleZoom,
    'bubbleZoomHover': bubbleZoomHover,
    'bubbleZoomDelay': bubbleZoomDelay,
    'bubbleZoomScale': bubbleZoomScale,
    'bubbleFocusDim': bubbleFocusDim,
    'bubbleTextStrip': bubbleTextStrip,
    'bubbleTextStripSize': bubbleTextStripSize,
    'showOcrBoxes': showOcrBoxes,
    'invertColors': invertColors,
    'grayscale': grayscale,
    'brightness': brightness,
    'contrast': contrast,
    'saturation': saturation,
    'customColorFilter': customColorFilter,
    'colorFilterColor': colorFilterColor,
    'colorFilterOpacity': colorFilterOpacity,
    'ocrTrigger': ocrTrigger,
    'ocrProgressBadge': ocrProgressBadge.key,
    'spreadOffset': spreadOffset,
  };

  factory MangaReaderPreferences.fromJson(Map<String, Object?> json) {
    bool flag(String key, bool fallback) =>
        json[key] is bool ? json[key]! as bool : fallback;
    int number(String key, int fallback, int min, int max) {
      final Object? value = json[key];
      return value is num && value.isFinite
          ? value.round().clamp(min, max)
          : fallback;
    }

    String text(String key, String fallback, Set<String> allowed) {
      final Object? value = json[key];
      return value is String && allowed.contains(value) ? value : fallback;
    }

    return MangaReaderPreferences(
      mode: MangaReadingModeSemantics.fromStorageKey(
        json['mode'] is String ? json['mode']! as String : 'spread',
      ),
      scaleType: MangaScaleTypeKey.fromKey(
        json['scaleType'] is String
            ? json['scaleType']! as String
            : 'fit_screen',
      ),
      direction: text('direction', 'rtl', <String>{'rtl', 'ltr'}),
      background: text('background', 'black', <String>{
        'black',
        'white',
        'gray',
        'theme',
      }),
      zoomStartPosition: text('zoomStartPosition', 'automatic', <String>{
        'automatic',
        'left',
        'center',
        'right',
      }),
      rotation: text('rotation', 'free', <String>{
        'free',
        'portrait',
        'landscape',
      }),
      zoomStart: number('zoomStart', 100, 50, 400),
      longStripSidePadding: number('longStripSidePadding', 0, 0, 24),
      tapZones: MangaTapZonePresetKey.fromKey(
        json['tapZones'] is String ? json['tapZones']! as String : 'default',
      ),
      autoMode: flag('autoMode', false),
      autoZoomWide: flag('autoZoomWide', false),
      panWide: flag('panWide', true),
      animateDoubleTap: flag('animateDoubleTap', true),
      disableZoomOut: flag('disableZoomOut', false),
      zoomedEdgeTurn: flag('zoomedEdgeTurn', true),
      zoomOutLimit: text('zoomOutLimit', 'free', <String>{
        'free',
        'fit_height',
      }),
      quickZoomGesture: text('quickZoomGesture', 'off', <String>{
        'off',
        'double_tap',
        'two_finger_tap',
      }),
      quickZoomTarget: text('quickZoomTarget', 'fit_height', <String>{
        'fit_height',
        'fit_width',
      }),
      cropBorders: flag('cropBorders', false),
      splitWidePages: flag('splitWidePages', false),
      rotateWidePages: flag('rotateWidePages', false),
      pageRotation: text('pageRotation', '0', kMangaPageRotations.toSet()),
      showPageNumber: flag('showPageNumber', true),
      invertHorizontal: flag('invertHorizontal', false),
      invertVertical: flag('invertVertical', false),
      invertBoth: flag('invertBoth', false),
      showReadingMode: flag('showReadingMode', true),
      showTapZonesOverlay: flag('showTapZonesOverlay', false),
      animateTransitions: flag('animateTransitions', true),
      fullscreen: flag('fullscreen', true),
      keepScreenOn: flag('keepScreenOn', true),
      showCutout: flag('showCutout', true),
      flashOnPageChange: flag('flashOnPageChange', false),
      skipRead: flag('skipRead', false),
      skipFiltered: flag('skipFiltered', true),
      skipDuplicate: flag('skipDuplicate', false),
      alwaysShowChapterTransition: flag('alwaysShowChapterTransition', true),
      downloadAhead: flag('downloadAhead', true),
      volumeKeys: flag('volumeKeys', true),
      invertVolumeKeys: flag('invertVolumeKeys', false),
      automaticBackground: flag('automaticBackground', false),
      webtoonDoubleTapZoom: flag('webtoonDoubleTapZoom', true),
      showPageGaps: flag('showPageGaps', true),
      autoScroll: flag('autoScroll', false),
      autoScrollSpeed: number('autoScrollSpeed', 40, 5, 200),
      readerHideThreshold: number('readerHideThreshold', 13, 0, 100),
      einkMode: flag('einkMode', false),
      enhancedScaling: flag('enhancedScaling', true),
      gammaCorrectScaling: flag('gammaCorrectScaling', false),
      aiUpscale: text('aiUpscale', 'off', <String>{'off', 'light', 'high'}),
      lookupOnHover: flag('lookupOnHover', false),
      bubbleZoom: flag('bubbleZoom', true),
      bubbleZoomHover: text(
        'bubbleZoomHover',
        kMangaBubbleZoomHoverDefault,
        <String>{'dwell', 'ctrl', 'off'},
      ),
      bubbleZoomDelay: number(
        'bubbleZoomDelay',
        kMangaBubbleZoomDelayDefault,
        kMangaBubbleZoomDelayMin,
        kMangaBubbleZoomDelayMax,
      ),
      bubbleZoomScale: number(
        'bubbleZoomScale',
        kMangaBubbleZoomScaleDefault,
        kMangaBubbleZoomScaleMin,
        kMangaBubbleZoomScaleMax,
      ),
      bubbleFocusDim: text('bubbleFocusDim', 'light', <String>{
        'off',
        'light',
        'medium',
      }),
      bubbleTextStrip: flag('bubbleTextStrip', false),
      bubbleTextStripSize: number(
        'bubbleTextStripSize',
        kMangaBubbleTextStripSizeDefault,
        kMangaBubbleTextStripSizeMin,
        kMangaBubbleTextStripSizeMax,
      ),
      showOcrBoxes: flag('showOcrBoxes', false),
      invertColors: flag('invertColors', false),
      grayscale: flag('grayscale', false),
      brightness: number('brightness', 0, -100, 100),
      contrast: number('contrast', 100, 0, 200),
      saturation: number('saturation', 100, 0, 200),
      customColorFilter: flag('customColorFilter', false),
      colorFilterColor:
          json['colorFilterColor'] is String &&
              RegExp(
                r'^#[0-9a-fA-F]{6}$',
              ).hasMatch(json['colorFilterColor']! as String)
          ? json['colorFilterColor']! as String
          : '#F4ECD8',
      colorFilterOpacity: number('colorFilterOpacity', 20, 0, 100),
      ocrTrigger: text('ocrTrigger', 'automatic', <String>{
        'automatic',
        'manual',
        'off',
      }),
      ocrProgressBadge: MangaOcrProgressBadgeStyleKey.fromKey(
        text('ocrProgressBadge', 'full', <String>{'full', 'edge', 'hidden'}),
      ),
      spreadOffset: number('spreadOffset', kMangaSpreadOffsetDefault, 0, 1),
    );
  }

  MangaReaderPreferences copyWithJson(Map<String, Object?> changes) =>
      resolve(this, changes);

  static MangaReaderPreferences resolve(
    MangaReaderPreferences global,
    Map<String, Object?>? override,
  ) => MangaReaderPreferences.fromJson(<String, Object?>{
    ...global.toJson(),
    ...normalizedOverride(override ?? const <String, Object?>{}),
  });

  /// Only known fields of the correct wire type can override a global value.
  /// Invalid enum values inherit rather than resetting to an unrelated default.
  static Map<String, Object?> normalizedOverride(Map<String, Object?> values) {
    final Map<String, Object> defaults = const MangaReaderPreferences()
        .toJson();
    final Map<String, Object> normalized = MangaReaderPreferences.fromJson(
      values,
    ).toJson();
    return <String, Object?>{
      for (final MapEntry<String, Object?> entry in values.entries)
        if (defaults.containsKey(entry.key) &&
            entry.value != null &&
            ((defaults[entry.key] is bool && entry.value is bool) ||
                (defaults[entry.key] is int &&
                    entry.value is num &&
                    (entry.value! as num).isFinite) ||
                (defaults[entry.key] is String &&
                    entry.value == normalized[entry.key])))
          entry.key: normalized[entry.key],
    };
  }
}
