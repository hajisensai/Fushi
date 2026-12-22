import 'package:flutter/widgets.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:fushi_engine/media/tracking/tracking_provider.dart';

import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi/src/sync/shared_plugin_store.dart';

/// 追踪插件（docs/specs/2026-11-10-tracking-plugins.md）：安装并运行第三方追踪站点。
/// 只在 `isTrackingPluginsAvailable` 为真时取。
abstract interface class TrackingPluginFeature {
  /// 本机原生库带不带插件运行时。
  bool get runtimeSupported;

  /// 建插件体系；[rootDir] 是 `<数据库目录>/tracking_plugins`。[onAccountChanged]：某个站点
  /// 登录 / 退出了。
  TrackingPluginsHost createPluginsHost({
    required String rootDir,
    required void Function() onAccountChanged,
  });
}

/// 一套建好的追踪插件体系，由 AppModel 持有并收尾。
abstract interface class TrackingPluginsHost {
  /// 插件清单变了（装 / 卸 / 启停 / 首次列出）。
  Listenable get changes;

  /// 每个启用的插件一个站点。
  List<TrackingProvider> providers();

  Future<bool> hasAnySignIn();

  /// 装随 app 自带的插件并把旧的内置 Bangumi 令牌搬进插件；返回这次是否搬了令牌。
  Future<bool> installBundled({
    required PreferencesRepository preferences,
    required void Function(Object error, StackTrace stack) onError,
  });

  /// 用访问令牌登录自带的 Bangumi 插件，返回账号名。插件没启用抛 [StateError]，令牌被拒抛
  /// [ArgumentError]。
  Future<String> signInBangumiWithToken(String token);

  /// 「设置 › 媒体追踪」里的插件列表。
  Widget settingsSection({required MediaTrackingService service});

  /// 互联「来源共享」读写插件包的面。
  SharedPluginStore get sharedStore;

  Future<void> dispose();
}

final RestrictedSlot<TrackingPluginFeature> trackingPluginFeature =
    RestrictedSlot<TrackingPluginFeature>('tracking plugins');
