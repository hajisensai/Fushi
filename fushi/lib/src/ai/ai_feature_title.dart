import 'package:fushi_engine/ai/ai_feature.dart';

import 'package:fushi/i18n/strings.g.dart';

/// AI 功能给人看的名字：设置页与「以后都用 API」的确认框共用。
String aiFeatureTitle(AiFeature feature) => switch (feature) {
  AiFeature.galgameTextProcess => t.ai_feature_galgame_text_process,
  AiFeature.dictStyle => t.ai_feature_dict_style,
  AiFeature.lapisStyle => t.ai_feature_lapis_style,
  AiFeature.srsTemplate => t.ai_feature_srs_template,
  AiFeature.srsNoteField => t.ai_feature_srs_note_field,
  AiFeature.videoIdentify => t.ai_feature_video_identify,
  AiFeature.videoSearch => t.ai_feature_video_search,
  AiFeature.customTheme => t.ai_feature_custom_theme,
  AiFeature.acquire => t.ai_feature_acquire,
  AiFeature.mangaOcr => t.ai_feature_manga_ocr,
  AiFeature.audiobookCast => t.ai_feature_audiobook_cast,
  AiFeature.mangaAudio => t.ai_feature_manga_audio,
  AiFeature.collectionOrder => t.ai_feature_collection_order,
  AiFeature.libraryOrganize => t.ai_feature_library_organize,
  AiFeature.subtitleProofread => t.ai_feature_subtitle_proofread,
  AiFeature.cloudTranscription => t.ai_feature_cloud_transcription,
  AiFeature.mediaLinks => t.ai_feature_media_links,
  AiFeature.musicVisualizerTheme => t.ai_feature_music_visualizer_theme,
  AiFeature.agent => t.ai_feature_agent,
};
