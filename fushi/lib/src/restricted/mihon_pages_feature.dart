/// Mihon / mokuro.moe 的界面与装配登记槽：漫画发现页、在线来源面、扩展页，以及「AI 下载」
/// 「获取途径」里的在线源。宿主层的窄接口在 `mihon_feature.dart`。
library;

import 'package:flutter/widgets.dart';

import 'package:fushi/src/media/acquisition/media_acquisition_backends.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_backends.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/restricted/mihon_feature.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

final RestrictedSlot<MihonPagesFeature> mihonPagesFeature =
    RestrictedSlot<MihonPagesFeature>('mihon-pages');

abstract interface class MihonPagesFeature {
  /// 漫画发现页（来源热门行 + 浏览来源 + 全源搜索）。参数见 `MangaDiscoveryPage`。
  Widget mangaDiscovery({
    Widget? navigation,
    bool embedded = false,
    VoidCallback? onOpenSources,
    ValueChanged<String>? onAiAcquire,
  });

  /// 漫画域的一节在线来源面（自带滚动）。
  Widget mangaOnlineSources({required OnlineSourcesSection section, Key? key});

  /// 视频域的一节在线来源面（sliver）。
  Widget animeSourcesSliver({
    required OnlineSourcesSection section,
    required MihonExtensionHost host,
  });

  /// 独立的扩展页；不给 [host] 就是漫画扩展。
  Widget extensionsPage([MihonExtensionHost? host]);

  /// 「获取途径」的在线源渠道：已启用的视频源，每个源可按名称搜。
  Future<List<VideoAcquisitionSearchTarget>> animeAcquisitionTargets(
    MihonExtensionHost host,
  );

  /// 「AI 下载」漫画域的在线源后端。
  MediaAcquisitionBackend mangaAcquisitionBackend(AppModel appModel);
}
