/// 「浏览」页的页签与跳转请求：首页、桌面小组件深链、副屏书架都要说得出「去哪一页」，不需要认识
/// 浏览页本身（它随下载中心走，`src/restricted/full/` 装进来）。
library;

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart'
    show DownloadTaskWorkFocus;

/// 「浏览」的页签。**用枚举而不是下标**：页签随平台 / 模块开关增减，跨页跳转
/// （视频发现详情「管理订阅」等）若按下标就会在页签少一个时静默落错页。
enum BrowseTab { discover, sources, extensions, downloads }

/// 「下载」页签里的两段。
enum BrowseDownloadsSection { tasks, subscriptions }

/// 一次「切到浏览某页签」的请求（见 `BrowsePage.navigationRequest`）。构造器刻意
/// 不是 const：每次跳转都是新对象，同一页签连续请求两次也能被识别成两次。
class BrowseNavigationRequest {
  BrowseNavigationRequest(
    this.tab, {
    this.downloadsSection = BrowseDownloadsSection.tasks,
    this.downloadsWorkFocus,
  });

  final BrowseTab tab;
  final BrowseDownloadsSection downloadsSection;

  /// 落到下载任务时只看某部作品（发现详情页「任务」）；null = 看全部。
  final DownloadTaskWorkFocus? downloadsWorkFocus;
}

/// 非页面代码（桌面小组件深链等）想把浏览页切到某页签时写这里；首页挂载后监听它，
/// 转成 [BrowseNavigationRequest] 并清空（用后即清，同 `HomePage._openBrowseTab`）。
final ValueNotifier<BrowseNavigationRequest?> externalBrowseRequest =
    ValueNotifier<BrowseNavigationRequest?>(null);
