import 'package:flutter/widgets.dart';
import 'package:fushi/src/media/video/acquisition/ai_video_acquisition_launcher.dart';
import 'package:fushi/src/media/video/acquisition/app_video_acquisition_assembly.dart';
import 'package:fushi/src/restricted/video_acquisition_feature.dart';
import 'package:fushi/src/restricted/video_acquisition_ui_feature.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_ai_video_download.dart';

/// 「AI 下视频」：首页对话页、设置段、互联 host 会话。
void installVideoAcquisitionFeature() {
  videoAcquisitionAssistant.install(createVideoAcquisitionAssistantHost);
  videoAcquisitionUi.install(const _VideoAcquisitionUi());
}

final class _VideoAcquisitionUi implements VideoAcquisitionUiFeature {
  const _VideoAcquisitionUi();

  @override
  Future<void> open(BuildContext context, AiVideoAcquisitionLaunch launch) =>
      AiVideoAcquisitionLauncher(launch).open(context);

  @override
  SettingsSection settingsSection() => buildAiVideoDownloadSection();
}
