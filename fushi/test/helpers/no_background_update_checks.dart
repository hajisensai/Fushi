import 'package:flutter/widgets.dart' show BuildContext;
import 'package:fushi/src/models/app_updates_host.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/update_notifier.dart';

export 'package:fushi/src/models/app_updates_host.dart' show AppUpdatesHost;

/// 测试替身：更新中心与系统通知后端照常用真实的那份（[_real]），只是不起后台更新检查
/// （调度器的定时器、探针、安装心跳）——组件测试里 HomePage 一就绪就会调
/// [AppUpdatesHost.startUpdateChecks]。
///
/// `AppModel` 子类这样接：
/// ```dart
/// @override
/// AppUpdatesHost get appUpdates => _appUpdates;
/// late final AppUpdatesHost _appUpdates =
///     NoBackgroundUpdateChecks(super.appUpdates);
/// ```
class NoBackgroundUpdateChecks implements AppUpdatesHost {
  NoBackgroundUpdateChecks(this._real);

  final AppUpdatesHost _real;

  @override
  UpdateFeedService get feed => _real.feed;

  @override
  UpdateNotifier get systemNotifier => _real.systemNotifier;

  @override
  Map<String, Future<void> Function(BuildContext context)>
  get notificationHandlers => _real.notificationHandlers;

  @override
  void startUpdateChecks() {}

  @override
  void dispose() => _real.dispose();
}
