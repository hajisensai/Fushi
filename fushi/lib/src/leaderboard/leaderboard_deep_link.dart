import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;

import 'package:fushi/src/pages/implementations/leaderboard/leaderboard_tab.dart';
import 'package:fushi/src/pages/implementations/leaderboard/leaderboard_user_page.dart';
import 'package:fushi/src/pages/implementations/leaderboard/leaderboard_work_page.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/leaderboard/leaderboard_link.dart';
import 'package:fushi/src/platform/deferred_link_queue.dart';

export 'package:fushi/src/leaderboard/leaderboard_link.dart';

/// 排行榜深链的冷启动排队（见 [DeferredLinkQueue]）。
typedef LeaderboardDeepLinkQueue = DeferredLinkQueue<LeaderboardDeepLink>;

/// 落地一条排行榜深链：在当前页面之上推对应页面（不打断正在看的东西，返回即回原处）。
///
/// 用户页 / 作品页靠已开启账户的签名客户端取数据；本机还没开启排行榜（或账户读取
/// 失败）时推排行榜主页——它显示开启说明 / 读取错误与重试，而不是一个永远空着的
/// 用户页。[isLeaderboardActive] 负责先等账户文件读完（`LeaderboardService.load`）。
Future<void> openLeaderboardDeepLink(
  LeaderboardDeepLink link, {
  required NavigatorState? navigator,
  required Future<bool> Function() isLeaderboardActive,
}) async {
  if (navigator == null || !navigator.mounted) return;
  bool active;
  try {
    active = await isLeaderboardActive();
  } on Exception catch (error, stackTrace) {
    // 只接 Exception：读账户要恢复签名身份（原生 p256），加载失败原样上抛（BUG-5813 复审）。
    // 排行榜主页自己会重新 load 并显示错误与重试。
    ErrorLogService.instance.log('Leaderboard.deepLink', error, stackTrace);
    active = false;
  }
  if (!navigator.mounted) return;
  final Widget page = !active
      ? const LeaderboardPage()
      : switch (link) {
          LeaderboardUserLink(:final String id) => LeaderboardUserPage(
            accountId: id,
          ),
          LeaderboardWorkLink(:final String id) => LeaderboardWorkPage(
            workId: id,
          ),
        };
  unawaited(
    navigator.push<void>(
      MaterialPageRoute<void>(builder: (BuildContext _) => page),
    ),
  );
}
