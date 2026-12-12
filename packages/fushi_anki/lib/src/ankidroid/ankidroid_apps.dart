import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 官方 AnkiDroid 的包名。**Dart 侧全仓唯一的字面量**（native 侧唯一来源是
/// `AnkiDroidTarget.MAIN_PACKAGE`，`ankidroid_package_single_source_guard_test` 钉两边
/// 同值且别处不得再写）：商店链接、「打开 AnkiDroid」、离线缓存旧键都从它派生。
const String kAnkiDroidMainPackage = 'com.ichi2.anki';

/// 官方 AnkiDroid 的 Play 商店页（引导页「先装 AnkiDroid」的外链）。
const String kAnkiDroidPlayStoreUrl =
    'https://play.google.com/store/apps/details?id=$kAnkiDroidMainPackage';

/// 「打开 AnkiDroid 类应用」该起哪个包：native 此刻解析出的那份（用户在「Anki 应用」里
/// 指定的、或回退的第一个可用的），没有任何一份装着 / 非 Android / 通道失败时退回
/// [kAnkiDroidMainPackage]（调用方带 `openStore` 时就是去装官方那份）。
Future<String> activeAnkiDroidPackageOrMain(MethodChannel channel) async {
  try {
    final String? active = await channel.invokeMethod<String>('activeAnkiApp');
    if (active != null && active.isNotEmpty) return active;
  } on PlatformException catch (e, stack) {
    debugPrint('activeAnkiDroidPackageOrMain: $e\n$stack');
  } on MissingPluginException {
    // 非 Android：没有 native 实现。
  }
  return kAnkiDroidMainPackage;
}

/// 这台设备上装着的一份「AnkiDroid API」应用：官方 AnkiDroid、它的并行版
/// （`com.ichi2.anki.e` 等），或沿用同一套 provider 的分支（kuma3 Anki）。
@immutable
class AnkiDroidApp {
  const AnkiDroidApp({
    required this.packageName,
    required this.label,
    required this.granted,
  });

  /// 安装包名，例如 `io.github.pedrubik2000.kuma3`。
  final String packageName;

  /// 系统里显示的应用名（并行版是 `AnkiDroid.E` 这类）。
  final String label;

  /// 是否已授予它自己的读写权限（每一份的权限名都带自己的包名）。
  final bool granted;
}

/// native（`AnkiDroidTarget`）持有的「用哪一份 AnkiDroid」状态的一次快照。
///
/// 选择存在 Android 侧、每次操作由 native 当场解析，Dart 不保存镜像：设置页每次
/// 显示都重新取，切换后用 native 回的新快照。
@immutable
class AnkiDroidApps {
  const AnkiDroidApps({
    required this.apps,
    this.preferredPackage,
    this.activePackage,
  });

  /// 非 Android / 没有 native 实现：没有可选的。
  static const AnkiDroidApps none = AnkiDroidApps(apps: <AnkiDroidApp>[]);

  /// 装着且 provider 开着的每一份，按 native 候选表的优先顺序。
  final List<AnkiDroidApp> apps;

  /// 用户指定的包名；`null` = 自动（按候选顺序取第一个可用的）。
  final String? preferredPackage;

  /// 此刻制卡实际会用的那份；一个都没有时为 `null`。
  final String? activePackage;

  /// 用户指定了、但那份此刻不可用（被卸载 / 关了 API），制卡已回退到 [activePackage]。
  bool get preferredUnavailable =>
      preferredPackage != null && preferredPackage != activePackage;

  /// 设置页要不要出现「Anki 应用」行：装了两份以上才有得选；指定的那份不在了也要
  /// 出现，让用户看到回退并能改回自动。
  bool get offersChoice => apps.length >= 2 || preferredUnavailable;

  /// [packageName] 对应的那份；不在 [apps] 里返回 `null`。
  AnkiDroidApp? appFor(String? packageName) {
    for (final AnkiDroidApp app in apps) {
      if (app.packageName == packageName) return app;
    }
    return null;
  }

  /// 解析 native `listAnkiApps` / `setAnkiApp` 的回包；形状不对时当作 [none]。
  static AnkiDroidApps fromChannel(Object? raw) {
    if (raw is! Map) return none;
    final List<AnkiDroidApp> apps = <AnkiDroidApp>[];
    final Object? list = raw['apps'];
    if (list is List) {
      for (final Object? item in list) {
        if (item is! Map) continue;
        final Object? packageName = item['package'];
        if (packageName is! String || packageName.isEmpty) continue;
        final Object? label = item['label'];
        apps.add(
          AnkiDroidApp(
            packageName: packageName,
            label: label is String && label.isNotEmpty ? label : packageName,
            granted: item['granted'] == true,
          ),
        );
      }
    }
    final Object? preferred = raw['preferred'];
    final Object? active = raw['active'];
    return AnkiDroidApps(
      apps: List<AnkiDroidApp>.unmodifiable(apps),
      preferredPackage: preferred is String ? preferred : null,
      activePackage: active is String ? active : null,
    );
  }
}
