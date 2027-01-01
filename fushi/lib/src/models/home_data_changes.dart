// 首页仪表盘、桌面小组件、伴屏库页共用的「数据变了」信号（架构重构 H5）。
//
// 两路合一：
// - 统计 / 活动 / 阅读位置 / 书 / 游戏会话这些表的表级通知（`watchDashboardDataChanges`，
//   fushi_core）；
// - 视频库行：只走书库行读缓存（[VideoLibraryProjection]），且只在展示相关的列变了时
//   才发（[videoBookDisplayDiffers]）。`video_books` 的表级监听只许读缓存一家挂
//   （`fushi/test/pages/video_library_projection_guard_test.dart`）。从前这里直接监听
//   `video_books` 表：空写（同值 UPDATE）、字幕延迟 / 音轨这类只有播放页用的列也把
//   首页 / 小组件 / 伴屏唤醒。断点仍算展示相关（「继续观看」画进度），播放期间被盖住
//   的首页自己推迟重载、小组件自己防抖。
import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';

/// 见文件头。不带数据，订阅方自行重查聚合。用手动 [StreamController]，取消能收敛
/// （BUG-834）。
Stream<void> watchHomeDataChanges(FushiDatabase db) {
  late final StreamController<void> controller;
  final List<StreamSubscription<Object?>> subscriptions =
      <StreamSubscription<Object?>>[];
  void emit() {
    if (!controller.isClosed) controller.add(null);
  }

  controller = StreamController<void>(
    onListen: () {
      subscriptions
        ..add(db.watchDashboardDataChanges().listen((_) => emit()))
        // 多配置下，增删配置和修改作品绑定都可能改变读完标记的归属。
        ..add(
          db
              .tableUpdates(TableUpdateQuery.onTable(db.bookProfiles))
              .listen((_) => emit()),
        )
        ..add(
          db
              .tableUpdates(TableUpdateQuery.onTable(db.profiles))
              .listen((_) => emit()),
        )
        ..add(
          VideoLibraryProjection.of(
            db,
          ).changes(differs: videoBookDisplayDiffers).listen((_) => emit()),
        );
    },
    onCancel: () async {
      for (final StreamSubscription<Object?> subscription in subscriptions) {
        await subscription.cancel();
      }
      subscriptions.clear();
    },
  );
  return controller.stream;
}
