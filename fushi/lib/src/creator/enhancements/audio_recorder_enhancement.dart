import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:fushi_core/fushi_core.dart' show flushFileToDiskSync;
import 'package:fushi/src/creator/audio_enhancement.dart';
import 'package:fushi/src/creator/audio_export_field.dart';
import 'package:fushi/src/creator/enhancement.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/creator/creator_model.dart';
import 'package:fushi/src/pages/implementations/audio_recorder_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// An enhancement that can be used to record audio.
class AudioRecorderEnhancement extends AudioEnhancement {
  /// Initialise this enhancement with the hardset parameters.
  AudioRecorderEnhancement({required super.field})
    : super(
        uniqueKey: key,
        label: 'Audio Recorder',
        description:
            'Record and use audio captured from the device microphone.',
        icon: Icons.mic_outlined,
      );

  /// Used to identify this enhancement and to allow a constant value for the
  /// default mappings value of [AnkiMapping].
  static const String key = 'audio_recorder';

  /// Whether audio recording is available on the current platform.
  ///
  /// record supports Android/iOS/macOS/Windows/Linux. On Linux the encoder
  /// needs system tools (parecord/pactl/ffmpeg) present; without them start()
  /// throws at runtime and the recorder dialog falls back gracefully.
  static bool get isAvailable => true;

  @override
  String getLocalisedLabel(AppModel appModel) =>
      t.creator_enhancement_audio_recorder;

  @override
  Future<void> enhanceCreatorParams({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required EnhancementTriggerCause cause,
  }) async {
    AudioExportField audioField = field as AudioExportField;

    final Directory recorderRoot = await AppPaths.areaDirectory(
      AppStorageArea.creatorAudioRecorder,
    );
    String tempAudioPath =
        '${recorderRoot.path}/${field.uniqueKey}/audioRecorderTemp';
    Directory tempAudioDirectory = Directory(tempAudioPath);

    String tempTimestamp = DateFormat('yyyyMMddTkkmmss').format(DateTime.now());

    Directory recordingDirectory = Directory('$tempAudioPath/$tempTimestamp');
    recordingDirectory.createSync(recursive: true);
    String tempFilePath = '${recordingDirectory.path}/audio.m4a';
    if (context.mounted) {
      await showAppDialog<File?>(
        context: context,
        builder: (_) => AudioRecorderDialogPage(
          filePath: tempFilePath,
          onSave: (tempFile) {
            String audioRecorderPath =
                '${recorderRoot.path}/${field.uniqueKey}/audioRecorder';
            Directory audioRecorderDirectory = Directory(audioRecorderPath);
            if (audioRecorderDirectory.existsSync()) {
              audioRecorderDirectory.deleteSync(recursive: true);
            }
            audioRecorderDirectory.createSync(recursive: true);

            String finalTimestamp = DateFormat(
              'yyyyMMddTkkmmss',
            ).format(DateTime.now());
            Directory finalTimestampDirectory = Directory(
              '$audioRecorderPath/$finalTimestamp',
            );
            String finalFilePath = '${finalTimestampDirectory.path}/audio.m4a';

            finalTimestampDirectory.createSync(recursive: true);
            tempFile.copySync(finalFilePath);
            // 临时目录里那份是唯一的录音原件，副本落盘后才删。
            flushFileToDiskSync(finalFilePath);

            tempAudioDirectory.deleteSync(recursive: true);

            audioField.setAudio(
              cause: cause,
              appModel: appModel,
              creatorModel: creatorModel,
              newAutoCannotOverride: false,
              generateAudio: () async {
                return File(finalFilePath);
              },
            );
          },
        ),
      );
    }
  }

  @override
  Future<File?> fetchAudio({
    required AppModel appModel,
    required BuildContext context,
    required String term,
    required String reading,
  }) async {
    return null;
  }
}
