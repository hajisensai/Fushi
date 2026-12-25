import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';

/// 发现作品的类别名（电影 / 剧集 / 动画）：发现页、作品详情与 AI 对话页共用一份。
String videoDiscoveryCategoryLabel(VideoDiscoveryCategory category) =>
    switch (category) {
      VideoDiscoveryCategory.movie => t.video_discovery_category_movie,
      VideoDiscoveryCategory.tv => t.video_discovery_category_tv,
      VideoDiscoveryCategory.anime => t.video_discovery_category_anime,
    };
