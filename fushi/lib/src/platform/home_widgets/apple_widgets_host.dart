import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/platform/home_widgets/review_badge.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/platform/home_widgets/home_widget_channel.dart';
import 'package:fushi/src/platform/home_widgets/home_widget_live_activities.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi/src/settings/setting_applicability.dart';

final Provider<SettingApplicabilityInputs> reviewBadgeInputsProvider =
    Provider<SettingApplicabilityInputs>(
      (Ref ref) => SettingApplicabilityInputs(
        modules: ref.watch(
          appProvider.select((AppModel app) => app.moduleVisibility),
        ),
        prefs: ref.watch(preferencesRepositoryProvider),
      ),
    );

final AutoDisposeProvider<bool> reviewBadgeEnabledProvider =
    Provider.autoDispose<bool>(
      (AutoDisposeProviderRef<bool> ref) => effectiveReviewBadge(
        ref.watch(reviewBadgeInputsProvider),
        ref.watch(prefProvider(kReviewAppBadgePref)),
      ),
    );

/// 只读当前复习库。关闭时不打开复习库，切换期间不沿用上一个库的数字。
final AutoDisposeProvider<int> reviewBadgeCountProvider =
    Provider.autoDispose<int>((AutoDisposeProviderRef<int> ref) {
      if (!ref.watch(reviewBadgeEnabledProvider)) {
        return 0;
      }
      final AsyncValue<SrsDeckListData?> state = ref.watch(srsDeckListProvider);
      final SrsDeckListData? data = state.asData?.value;
      if (data == null || data.rwkvPending) return 0;
      return data.todayNew + data.todayLearn + data.todayReview;
    });

/// iOS / macOS 的 Live Activity（灵动岛 + 锁屏）/ macOS 菜单栏播放条，以及小组件 /
/// 控制中心按钮回调的宿主，挂在 app 根上；其余平台原样透传 [child]。
///
/// 主屏小组件的**快照**不在这里：Android 与 Apple 共用一份 `WidgetSnapshotSource` →
/// `WidgetSnapshotPublisher`（`lib/src/platform/widget_snapshot*.dart`），原生侧各自落盘。
class AppleWidgetsHost extends ConsumerStatefulWidget {
  const AppleWidgetsHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppleWidgetsHost> createState() => _AppleWidgetsHostState();
}

class _AppleWidgetsHostState extends ConsumerState<AppleWidgetsHost>
    with WidgetsBindingObserver {
  final HomeWidgetChannel _channel = HomeWidgetChannel();
  HomeWidgetLiveActivities? _live;
  bool _started = false;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _live?.dispose();
    _channel.setActionHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (HomeWidgetChannel.supported) {
      final bool ready = ref.watch(
        appProvider.select((AppModel m) => m.isInitialised),
      );
      if (ready && !_started) {
        _started = true;
        _start();
      }
    }
    return widget.child;
  }

  void _start() {
    final AppModel app = ref.read(appProvider);
    WidgetsBinding.instance.addObserver(this);
    _channel.setActionHandler(_onAction);
    if (hostPlatform.isIOS) {
      ref.listenManual<int>(
        reviewBadgeCountProvider,
        (int? previous, int next) => unawaited(_channel.setReviewBadge(next)),
        fireImmediately: true,
      );
    }
    final HomeWidgetLiveActivities live = HomeWidgetLiveActivities(
      appModel: app,
      channel: _channel,
    );
    _live = live;
    unawaited(live.start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_started &&
        hostPlatform.isIOS &&
        ref.read(reviewBadgeEnabledProvider) &&
        (state == AppLifecycleState.resumed ||
            state == AppLifecycleState.paused)) {
      // 前台恢复时可能已跨日或权限被改过；评分后直接回桌面也要读到最新计数。
      ref.invalidate(srsDeckListProvider);
      unawaited(_channel.setReviewBadge(ref.read(reviewBadgeCountProvider)));
    }
    _live?.setBackgrounded(
      state == AppLifecycleState.paused || state == AppLifecycleState.hidden,
    );
  }

  /// 原生 → Dart 的按钮动作。返回 true = 接住了（原生侧据此决定要不要把 app 带到前台）。
  Future<bool> _onAction(String action, String? argument) async {
    final HomeWidgetLiveActivities? live = _live;
    if (live == null) return false;
    switch (action) {
      case 'playback':
        return live.handlePlaybackAction(argument);
      case 'resume':
        return live.resumePlayback(argument);
    }
    return false;
  }
}
