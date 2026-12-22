/// 可选主资料源的用户可见名称。品牌名不翻译，但经 i18n 表统一出口，
/// 来源设置对话框与全局设置页共用一份。
library;

import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider_display_name.dart'
    show defaultVideoMetadataProviderDisplayName;

/// 紧凑身份行使用品牌名，不附带设置页的接入方式说明。
String videoMetadataShortLabel(String provider) {
  final VideoMetadataProviderKind? kind = VideoMetadataProviderKind.values
      .asNameMap()[provider.toLowerCase()];
  return kind == null
      ? provider.toUpperCase()
      : defaultVideoMetadataProviderDisplayName(kind);
}

String videoMetadataProviderLabel(VideoMetadataProviderKind kind) =>
    switch (kind) {
      VideoMetadataProviderKind.anidb => t.video_metadata_provider_anidb,
      VideoMetadataProviderKind.mal => t.video_metadata_provider_mal,
      VideoMetadataProviderKind.tmdb => t.video_metadata_provider_tmdb,
      VideoMetadataProviderKind.bangumi => t.video_metadata_provider_bangumi,
      _ => kind.name.toUpperCase(),
    };
