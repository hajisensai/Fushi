import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/novel/online_book/online_novel_chapter_loader.dart';
import 'package:fushi/src/media/novel/online_book/online_novel_missing_images.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

/// 小说在线源的宿主，公共代码只经通用宿主契约用它。
typedef OnlineNovelHost = OnlineSourceHost<Object?, Object?>;

/// 小说在线源（`StoreRestrictedCapability.onlineNovelSource`）的登记槽。
///
/// 取 [RestrictedSlot.required] 前先过 `OnlineSourceKind.novel.isAvailable`。
final RestrictedSlot<OnlineNovelFeature> onlineNovelFeature =
    RestrictedSlot<OnlineNovelFeature>('online novel sources');

/// 公共代码要小说在线源做的事：建宿主、给阅读器取章 / 补图、画「浏览」里的两节。
///
/// 要读 AppModel 的两处另立槽（`online_novel_acquisition_feature.dart`、
/// `online_novel_ops_feature.dart`）：本文件被 AppModel 直接依赖，不能反向 import 它。
abstract interface class OnlineNovelFeature {
  /// 旧版（v182 以前）内置过的插件仓库地址，只给旧状态导入用。
  String get legacyBuiltinStoreUrl;

  /// 建宿主并在后台开始初始化。[ensureImported] 跑旧状态导入（失败抛）。
  OnlineNovelHost createHost({
    required FushiDatabase database,
    required Directory rootDirectory,
    required Future<void> Function() ensureImported,
  });

  void disposeHost(OnlineNovelHost host);

  /// [row] 是在线小说书就给出它的按需取章加载器，否则 null。[host] 惰性：普通书不该
  /// 为了这个判断把插件运行时拉起来。
  OnlineNovelChapterLoader? chapterLoaderFor({
    required EpubBookRow? row,
    required String extractDir,
    required FushiDatabase database,
    required OnlineNovelHost Function() host,
  });

  /// 没有取章加载器的书（下载成的 EPUB）的缺图补取。[host] 同样惰性。
  OnlineNovelMissingImagesRetrier? downloadedBookImagesFor({
    required EpubBookRow? row,
    required String extractDir,
    required FushiDatabase database,
    required OnlineNovelHost Function() host,
  });

  /// 「浏览 › 来源」的小说一节（sliver）。[context] 用来打开源的浏览页。
  Widget installedSourcesSliver(
    BuildContext context, {
    required OnlineNovelHost host,
    required VoidCallback onBrowseExtensions,
  });

  /// 「浏览 › 扩展」的小说一节（sliver）；[stores] 为 true 时是扩展仓库管理。
  Widget extensionsSliver({
    required OnlineNovelHost host,
    required bool stores,
    VoidCallback? onOpenStores,
  });
}
