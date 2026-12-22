import 'package:flutter/foundation.dart' show VoidCallback, debugPrint;
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart'
    show Color, ColorScheme, TextTheme;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show kAppleSystemBlue;
import 'package:fushi/src/utils/system_transparency.dart';

/// 设计系统偏好键（冻结名）：auto / material（MD3）/ glass（Apple，Cupertino）。
const String kDesignSystemPrefKey = 'design_system';

/// [kDesignSystemPrefKey] 的登记：随 Profile、进备份、跨设备同步（与登记成类型化键
/// 之前按名字兜底的生效策略 [PrefPolicy.profile] 相同）；值是 [PrefCodec] 编码的
/// 字符串，缺行 = auto。键名只在本文件出现一次，设计系统的偏好由设计系统层自己登记。
const PrefKey<String> kDesignSystemPref = PrefKey<String>(
  kDesignSystemPrefKey,
  defaultValue: 'auto',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

/// 设计系统层的偏好键登记（经 `fushi_pref_registry.dart` 汇总）。
const List<PrefKeyDef> kDesignSystemPrefKeyDefs = <PrefKeyDef>[
  kDesignSystemPref,
];

/// 玻璃画质档位偏好键（存 [FushiGlassMaterial] 的枚举名）。旧键 `glass_material`
/// （frosted / liquid）冻结，不读不改写。
const String kGlassQualityPrefKey = 'glass_quality';

/// 设计系统偏好的合法值：auto / material（MD3）/ glass（玻璃）。auto 与 material
/// 渲染相同（五平台统一 MD3）；glass 是唯一改变外观的取值，经
/// [DesignSystemPreference.themeDataInputs] 进主题（[FushiGlassTheme.glassDesign]，
/// 消费端唯一判据 [isGlassDesign] / [glassMaterialOf]）。其余旧值（早年的
/// cupertino / macos 等）一律归一成 auto，读写两头都走这里。
String normalizeDesignSystemPreference(Object? value) {
  return switch (value) {
    final String v when v == 'material' || v == 'glass' => v,
    _ => 'auto',
  };
}

/// 全局 `design_system` 行是早年的隐藏取值时，要把它改写成归一值的那次「比较后写」的两端。
typedef _HiddenValueMigration = ({String expectedRaw, String normalizedRaw});

/// 设计系统偏好的持有方（架构重构 O2：皮肤判据的源头在组件层，不在主题模型里）。
///
/// 持有 `design_system` / `glass_quality` 两个键的读写、隐藏旧值的归一迁移，并由它们派生
/// 进主题的那几样东西：生效玻璃画质（[glassMaterial]）、主题工厂的设计系统输入
/// （[themeDataInputs]）、按设计系统定的库页布局出厂值（[shellContentLayoutDefault]）。
/// 主题模型（`ThemeNotifier`）只持有一份本对象、把它的派生值原样交给主题工厂，自己不判
/// 设计系统。
///
/// 读写经主题模型那份偏好缓存（[PrefsCore]，作品叠加层在里面分流），本类不存副本；写完由
/// [onChanged] 通知主题模型重建主题。
final class DesignSystemPreference {
  DesignSystemPreference({
    required PrefsCore core,
    required FushiDatabase db,
    required bool readOnly,
    required VoidCallback onChanged,
    required bool Function() isListening,
  }) : _core = core,
       _db = db,
       _readOnly = readOnly,
       _onChanged = onChanged,
       _isListening = isListening;

  final PrefsCore _core;
  final FushiDatabase _db;

  /// true = 某个非激活配置的只读主题视图：任何写入都抛 [UnsupportedError]。
  final bool _readOnly;
  final VoidCallback _onChanged;

  /// 主题模型还有订阅者（没被 dispose）：迁移重读后才通知。
  final bool Function() _isListening;

  void _ensureWritable(String operation) {
    if (_readOnly) {
      throw UnsupportedError(
        'DesignSystemPreference.$operation on a read-only profile view',
      );
    }
  }

  /// 设计系统偏好（归一后的取值）。纯读：缺省返回 auto，不落盘。
  String get designSystem {
    final String? raw = _core.rawOf(kDesignSystemPrefKey);
    return normalizeDesignSystemPreference(
      raw == null ? 'auto' : PrefCodec.decode<Object?>(raw, 'auto'),
    );
  }

  Future<void> setDesignSystem(String value) async {
    _ensureWritable('setDesignSystem');
    await _core.setRaw(
      kDesignSystemPrefKey,
      PrefCodec.encode(normalizeDesignSystemPreference(value)),
    );
    _onChanged();
  }

  /// 选的是不是 Apple（Cupertino）设计系统。
  bool get _glassDesign => designSystem == 'glass';

  /// 用户选的玻璃画质档位（不看设计系统，供设置页显示选中项），缺省
  /// [FushiGlassMaterial.defaultTier]（精简）。
  ///
  /// 历史：2026-10-12 用户拍板 Apple 外观去掉玻璃、全部实色（每颗悬浮胶囊一层
  /// 实时模糊掉帧）；2026-11 改为由用户在「玻璃画质」四档里自己权衡，「实色」档
  /// 即原先的观感。
  FushiGlassMaterial get glassMaterialTier {
    final String fallback = FushiGlassMaterial.defaultTier.name;
    final String? raw = _core.rawOf(kGlassQualityPrefKey);
    return FushiGlassMaterial.fromPrefValue(
      PrefCodec.typedOrNull<String>(
        raw == null ? fallback : PrefCodec.decode<Object?>(raw, fallback),
        defaultValue: fallback,
      ),
    );
  }

  Future<void> setGlassMaterial(FushiGlassMaterial value) async {
    _ensureWritable('setGlassMaterial');
    await _core.setRaw(kGlassQualityPrefKey, PrefCodec.encode(value.name));
    _onChanged();
  }

  /// 生效的玻璃画质档位（与颜色主题正交）：只有设计系统选「玻璃」（Apple /
  /// Cupertino）时才非 off；系统「降低透明度」下回退 off。墨水屏 / 增强对比度
  /// / 引擎能力的回退在消费端唯一判据 [glassMaterialOf] 里判。窗口级 Mica /
  /// vibrancy 不读这里，见 [windowBackdropRequestedOf]。
  FushiGlassMaterial get glassMaterial {
    if (!_glassDesign) return FushiGlassMaterial.off;
    // 系统开了「降低透明度 / 关闭透明效果」：整套玻璃回退实心（主题层半透明
    // 色阶与 BackdropFilter 一起关），窗口材质也随之关闭。
    if (SystemTransparency.reduceTransparency.value) {
      return FushiGlassMaterial.off;
    }
    return glassMaterialTier;
  }

  /// 没选过库页布局时生效的布局，也是设置页「恢复默认」的目标。Apple（Cupertino）
  /// 设计系统下一律封面网格（用户 2026-11-25「cupertino 默认用封面网格」）：拼贴是
  /// M3E 的色块语言，与 iOS 27 的封面墙不搭；MD3 按本安装的出厂判定
  /// [installDefault]（新安装拼贴、升级上来的老用户封面网格）。
  ShellContentLayout shellContentLayoutDefault(
    ShellLayoutInstallDefault installDefault,
  ) => _glassDesign ? ShellContentLayout.grid : installDefault.layout;

  /// 系统不给强调色时用的颜色：Apple 设计系统是 iOS 默认的系统蓝，其余用 [material]。
  Color systemAccentFallback(Color material) =>
      designSystemInputs.glassDesign ? kAppleSystemBlue : material;

  /// 主题工厂里设计系统相关的两项输入（[themeDataInputs] 用的也是这两项）。
  FushiDesignSystemInputs get designSystemInputs =>
      FushiDesignSystemInputs(glassDesign: _glassDesign, glass: glassMaterial);

  /// 主题工厂的全部输入：设计系统相关的两项（生效玻璃画质、是否 Apple 设计系统）由本对象
  /// 填，其余由主题模型给。值相等即可复用同一份 ThemeData。
  FushiThemeDataInputs themeDataInputs({
    required ColorScheme scheme,
    required TextTheme textTheme,
    required bool eink,
    required FushiShellTheme shell,
    Color? appleAccent,
  }) => FushiThemeDataInputs(
    scheme: scheme,
    textTheme: textTheme,
    eink: eink,
    glass: designSystemInputs.glass,
    glassDesign: designSystemInputs.glassDesign,
    shell: shell,
    appleAccent: appleAccent,
  );

  /// 全局行是早年的隐藏取值时要做的那次「比较后写」；已经是合法值 = null。纯计算：读侧
  /// [designSystem] 本来就归一，不需要先改缓存。
  _HiddenValueMigration? _hiddenValueMigration() {
    final String? expectedRaw = _core.baseRawOf(kDesignSystemPrefKey);
    if (expectedRaw == null) return null;
    final Object? decoded = PrefCodec.decodeUntyped(expectedRaw);
    final String normalized = normalizeDesignSystemPreference(decoded);
    if (decoded == normalized) return null;
    return (
      expectedRaw: expectedRaw,
      normalizedRaw: PrefCodec.encode(normalized),
    );
  }

  /// 载入期归一：全局行是隐藏旧值时改写成归一值（比较后写：期望值来自缓存，别的进程可能在
  /// 那之后改过这一行）。写期间缓存乐观地当它已经是归一值；没写成（行被别人改了）就按行
  /// 重读，库里的值才是真值，[notifyOnReload] 时值变了就通知。无事可做时同步返回。
  ///
  /// 迁移只是兼容性清理，失败不影响渲染，错误吞在这一层（调用方之一是启动期的
  /// fire-and-forget 边界，乐观写在第一个 await 之前同步生效）。
  Future<void> normalizeHiddenValue({required bool notifyOnReload}) async {
    final _HiddenValueMigration? migration = _hiddenValueMigration();
    if (migration == null) return;
    try {
      final String before = designSystem;
      final bool migrated = await _core.optimistic<bool>(
        <String, String?>{kDesignSystemPrefKey: migration.normalizedRaw},
        () => _db.compareAndSetPref(
          kDesignSystemPrefKey,
          expectedValue: migration.expectedRaw,
          newValue: migration.normalizedRaw,
        ),
      );
      if (migrated) return;
      await _core.reloadKeys(const <String>[kDesignSystemPrefKey]);
      if (notifyOnReload && before != designSystem && _isListening()) {
        _onChanged();
      }
    } on Exception catch (error, stackTrace) {
      debugPrint(
        '[DesignSystemPreference] design_system migration write failed: '
        '$error\n$stackTrace',
      );
    }
  }
}

/// 设置页 / 设置索引列出的一个设计系统选项。
typedef DesignSystemChoice = ({String value, String label});

/// 设计系统偏好（持久键 `design_system`）可选值与显示名的唯一来源（按显示顺序）。外观
/// 设置里的分段行（`buildDesignSystemSelector`）与设置索引（AI / CLI 读写
/// `appearance.design_system`）都从这里派生，读写一律经 [DesignSystemPreference]。
///
/// 只开放三档；早年的 cupertino / macos 等隐藏值由 [normalizeDesignSystemPreference]
/// 在读写边界归一成 auto，所以 [DesignSystemPreference.designSystem] 恒落在这里面。
/// 这是用户的**选择**，不是生效的皮肤——功能页分两套设计系统走
/// `utils/components/fushi_skin.dart`，不读这里。
List<DesignSystemChoice> designSystemChoices() => <DesignSystemChoice>[
  (value: 'auto', label: t.design_system_auto),
  (value: 'material', label: 'Fushi'),
  (value: 'glass', label: t.design_system_glass),
];

/// 设置面读当前持久化的设计系统选择（已归一，恒是 [designSystemChoices] 之一）。
String designSystemPreferenceOf(DesignSystemPreference preference) =>
    preference.designSystem;

/// 设置面写入设计系统选择（[DesignSystemPreference] 负责归一与通知）。
Future<void> setDesignSystemPreference(
  DesignSystemPreference preference,
  String value,
) => preference.setDesignSystem(value);
