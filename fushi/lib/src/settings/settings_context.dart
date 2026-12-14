import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/video_settings_host.dart';

class SettingsContext {
  /// [appModel] 在构造时从 [ref] 派生（构造发生在宿主 build / 操作执行时，ref 此刻有效）；
  /// 之后在异步回调里用它不再碰 ref，宿主先卸载也不会读到已失效的 ref。
  SettingsContext({
    required this.context,
    required this.ref,
    required this.readerSource,
    required this.refresh,
    this.video,
    Future<void> Function()? focusMainWindow,
  }) : _focusMainWindow = focusMainWindow,
       appModel = ref.read(appProvider);

  final BuildContext context;

  /// 设置行读写偏好 / 服务的唯一入口；[appModel] 由它派生，不另传（以前两者分开传，可能
  /// 指向不同的 [AppModel]：测试替身的 ProviderScope 没覆写 [appProvider] 时尤其如此）。
  final WidgetRef ref;
  final ReaderFushiSource readerSource;
  final VoidCallback refresh;

  /// 视频播放上下文能力槽；null = 不在视频播放页（全局设置）。
  final VideoSettingsHost? video;

  final Future<void> Function()? _focusMainWindow;

  /// 把宿主主窗口带到前台：控制通道 / AI 触发、结果以 app 内提示呈现的动作（如资产
  /// 传输）先调它，提示才不会落在后台窗口。设置页宿主不给（用户正看着 app），什么
  /// 也不做；控制通道的上下文由 `settingsIndexContext` 接上 `OpContext.focusMainWindow`。
  Future<void> focusMainWindow() async {
    final Future<void> Function()? focus = _focusMainWindow;
    if (focus != null) await focus();
  }

  /// [ref] 所在 ProviderScope 里的 [AppModel]（[appProvider]）。用 `read` 不用 `watch`：设置行的
  /// 重建由宿主的 [refresh] 与它自己 watch 的 Provider 驱动，这里只取实例。
  final AppModel appModel;

  /// 本代的偏好仓库（[preferencesRepositoryProvider]，首次取用时读）。设置行读写偏好
  /// 一律经它，不走 `appModel.prefsRepo`（F7 棘轮）。
  late final PreferencesRepository prefs = ref.read(
    preferencesRepositoryProvider,
  );

  /// 本代的主题服务（[themeProvider]，首次取用时读）。设置行读写主题 / 界面缩放走它，不走 `appModel.themeNotifier`。
  late final ThemeNotifier theme = ref.read(themeProvider);

  ReaderSettings? get readerSettings => ReaderFushiSource.readerSettings;
}

/// 设置宿主（State）统一构造 [SettingsContext] 的入口：readerSource 恒为单例、
/// refresh 恒为「mounted 时 setState」——四个宿主此前逐字重复这段样板。
/// [beforeRefresh] 在 setState 前执行额外联动（如阅读器面板主题行的
/// `_syncThemeSelection`）。
mixin SettingsContextHost<T extends StatefulWidget> on State<T> {
  SettingsContext createSettingsContext({
    required WidgetRef ref,
    VoidCallback? beforeRefresh,
    VideoSettingsHost? video,
  }) {
    return SettingsContext(
      context: context,
      ref: ref,
      readerSource: ReaderFushiSource.instance,
      refresh: () {
        if (!mounted) return;
        beforeRefresh?.call();
        setState(() {});
      },
      video: video,
    );
  }
}
