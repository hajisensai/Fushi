/// 浏览器扩展查词弹窗的「外观契约」：查词响应的 `theme` / `appLocale`、`/api/extension/status`
/// 的 `locale`、`POST /api/extension/popup-size` 回写。
///
/// 扩展连 Fushi app 时由 app 的 `FushiApiServer` 下发（`AppModel.browserExtensionThemeColors`，
/// 带成品色）；连无头服务端（fushi_server）时走互联 host（`FushiSyncServer`）的
/// [FushiHostAssembly.extensionPopupAppearance] 槽位。服务端没有 Flutter `ColorScheme`，所以
/// [PrefExtensionPopupAppearance] 只下发**主题身份**（种子 / 变体 / 纯黑），扩展按与 app 同一套
/// 算法派生 `--md-*`（`tools/browser-extension/theme.js` hostSpecPopupVars → theme-palette.js
/// derive，十款预设与 app 逐位一致由 theme-palette.test.js 钉住）。尺寸盒 / 缩放 / 列数 / 圆角
/// 与 app 的键同名同格式，弹窗尺寸读写 app 同名偏好键（`preferences` 表同一编码）。
library;

import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

/// 扩展回写弹窗尺寸的端点（app `FushiExtensionApiCore.popupSizePath` 与互联 host 同一路径）。
const String kExtensionPopupSizePath = '/api/extension/popup-size';

/// `/api/extension/status` 的 `hostKind`：无头服务端（fushi_server）。缺键 = Fushi app（新旧都是）。扩展据此把
/// 连接说明 / 报错换成服务端的说法。
const String kExtensionHostKindServer = 'server';

/// 互联 host 给浏览器扩展的弹窗外观（主题变量 / UI 语言 / 弹窗尺寸回写）与 host 的种类。
abstract interface class ExtensionPopupAppearance {
  /// `/api/extension/status` 的 `hostKind`（[kExtensionHostKindServer]）。由装配方给，不按平台猜。
  String get hostKind;

  /// 查词响应 `theme` 字段。[colorScheme] 是扩展显式要求的明暗（`'light'` / `'dark'`，已由
  /// `remoteLookupColorSchemeOf` 校验），null = 跟随 host。
  Map<String, String> themeVars(String? colorScheme);

  /// host 当前 UI 语言（扩展 i18n.js normalizeTag 认的 tag，如 `'en'` / `'zh'` / `'zh-CN'`）。
  String get appLocale;

  /// 扩展弹窗被拖角调整后回写的基准最大宽高（逻辑像素，未夹取）。
  Future<void> applyPopupSize(double maxWidth, double maxHeight);
}

/// app 缺省主题的种子色（`theme_notifier.dart` 的 `kCustomThemeDefaultSeed` 以此为值；
/// 扩展 theme-palette.js `DEFAULT_SEED` / theme.css ① 缺省调色板也是它）。
const int kFushiDefaultThemeSeedArgb = 0xFF1F4959;

/// app 的缺省 DynamicScheme 变体名（`kFushiDefaultSchemeVariant.name`）。
const String kFushiDefaultSchemeVariantName = 'vibrant';

/// 卡片圆角（`FushiRadii.cardValue` 以此为值），弹窗 `--fushi-radius-card`。
const double kFushiCardRadius = 12;

/// 词典字号基准：弹窗 zoom = 字号 / 16（与 app 内弹窗、扩展 popup-size.js 同一基准）。
const double kDictionaryFontSizeBase = 16;

/// 弹窗词典列数的出厂默认（`AppModel.popupDictionaryColumnsIn` 桌面 / 移动都是 3）。
const int kPopupDictionaryColumnsDefault = 3;

// 偏好键：与 app `PreferencesRepository` 同名（存量冻结），服务端 `preferences` 表同一编码。
const String kPrefPopupMaxWidth = 'popup_max_width';
const String kPrefPopupMaxHeight = 'popup_max_height';
const String kPrefExtensionPopupIndependentSize =
    'extension_popup_independent_size';
const String kPrefExtensionPopupMaxWidth = 'extension_popup_max_width';
const String kPrefExtensionPopupMaxHeight = 'extension_popup_max_height';
const String kPrefDictionaryFontSize = 'dictionary_entry_font_size';
const String kPrefPopupDictionaryColumns = 'popup_dictionary_columns';
const String kPrefPureBlackDark = 'pure_black_dark';

/// 浏览器弹窗的内容缩放：只跟「词典字号」，不叠加界面大小（BUG-688），夹到 0.3–8，
/// 非法值回 1。app（`AppModel._browserExtensionThemeColorsFrom`）与服务端共用。
double extensionPopupZoom(double dictionaryFontSize) {
  final double raw = dictionaryFontSize / kDictionaryFontSizeBase;
  return (raw.isFinite && raw > 0) ? raw.clamp(0.3, 8.0).toDouble() : 1.0;
}

/// [argb] 的 CSS `rgb(r, g, b)` 串（与 app `cssRgb` 同格式，扩展 parseCssColor 认它）。
String cssRgbOfArgb(int argb) =>
    'rgb(${(argb >> 16) & 0xFF}, ${(argb >> 8) & 0xFF}, ${argb & 0xFF})';

/// 扩展弹窗的有效最大宽高（跟随 app 内共享值 / 解锁后独立），读 [prefs] 里 app 同名键；
/// 与 `AppModel.extensionPopupEffectiveSizeIn` 同一判据。
LookupSize readExtensionPopupEffectiveSize(PrefStore prefs) {
  double read(Object? v, double fallback) => v is num ? v.toDouble() : fallback;

  final Object? independent = prefs.getPref(
    kPrefExtensionPopupIndependentSize,
    defaultValue: false,
  );
  return effectiveLookupSize(
    independent: independent == true,
    sceneWidth: read(
      prefs.getPref(
        kPrefExtensionPopupMaxWidth,
        defaultValue: kLookupPopupDefaultWidth,
      ),
      kLookupPopupDefaultWidth,
    ),
    sceneHeight: read(
      prefs.getPref(
        kPrefExtensionPopupMaxHeight,
        defaultValue: kLookupPopupDefaultHeight,
      ),
      kLookupPopupDefaultHeight,
    ),
    sharedWidth: read(
      prefs.getPref(kPrefPopupMaxWidth, defaultValue: kLookupPopupDefaultWidth),
      kLookupPopupDefaultWidth,
    ),
    sharedHeight: read(
      prefs.getPref(
        kPrefPopupMaxHeight,
        defaultValue: kLookupPopupDefaultHeight,
      ),
      kLookupPopupDefaultHeight,
    ),
  );
}

/// 扩展拖角回写：夹到设置页滑杆同一范围（[resolveExtensionPopupSize]）、拖即解锁独立尺寸、
/// 只写扩展键——与 app `AppModel._applyExtensionPopupSize` 同一语义。
Future<void> writeExtensionPopupSize(
  PrefStore prefs,
  double maxWidth,
  double maxHeight,
) async {
  final LookupSize size = resolveExtensionPopupSize(
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
  await prefs.setPref(kPrefExtensionPopupIndependentSize, true);
  await prefs.setPref(kPrefExtensionPopupMaxWidth, size.width);
  await prefs.setPref(kPrefExtensionPopupMaxHeight, size.height);
}

/// 没有 Flutter 主题系统的 host（无头服务端）按偏好表给扩展的弹窗外观。
///
/// 主题身份取 app 出厂主题（`system-theme`，无系统强调色时回落的缺省种子 + vibrant）：服务端
/// 没有「主题」设置可选。纯黑深色读 app 同名键 `pure_black_dark`。
final class PrefExtensionPopupAppearance implements ExtensionPopupAppearance {
  PrefExtensionPopupAppearance(this._prefs, {required String Function() locale})
    : _locale = locale;

  final PrefStore _prefs;
  final String Function() _locale;

  @override
  String get hostKind => kExtensionHostKindServer;

  @override
  String get appLocale => _locale();

  @override
  Future<void> applyPopupSize(double maxWidth, double maxHeight) =>
      writeExtensionPopupSize(_prefs, maxWidth, maxHeight);

  @override
  Map<String, String> themeVars(String? colorScheme) {
    final LookupSize size = readExtensionPopupEffectiveSize(_prefs);
    final Object? fontSize = _prefs.getPref(
      kPrefDictionaryFontSize,
      defaultValue: kDictionaryFontSizeBase,
    );
    final Object? columns = _prefs.getPref(
      kPrefPopupDictionaryColumns,
      defaultValue: kPopupDictionaryColumnsDefault,
    );
    final bool pureBlack =
        _prefs.getPref(kPrefPureBlackDark, defaultValue: false) == true;
    return <String, String>{
      // 只在扩展显式要了明暗时下发：服务端自己没有明暗，缺省交给扩展（跟系统）。
      if (colorScheme == 'light' || colorScheme == 'dark')
        '--fushi-color-scheme': colorScheme!,
      '--fushi-theme-seed': cssRgbOfArgb(kFushiDefaultThemeSeedArgb),
      '--fushi-theme-variant': kFushiDefaultSchemeVariantName,
      '--fushi-theme-system': '0',
      '--fushi-theme-neutral': '0',
      '--fushi-pure-black': pureBlack ? '1' : '0',
      '--fushi-radius-card': '${kFushiCardRadius.toInt()}px',
      '--fushi-popup-max-width': '${size.width.round()}px',
      '--fushi-popup-max-height': '${size.height.round()}px',
      '--fushi-popup-zoom': extensionPopupZoom(
        fontSize is num ? fontSize.toDouble() : kDictionaryFontSizeBase,
      ).toStringAsFixed(4),
      '--dict-columns':
          '${(columns is int ? columns : kPopupDictionaryColumnsDefault).clamp(1, 4)}',
      // 服务端没有墨水屏：玻璃按扩展风格走（与 app 非墨水屏同值）。
      '--fushi-glass': '1',
    };
  }
}
