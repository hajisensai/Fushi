import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:fushi/src/creator/audio_enhancement.dart';
import 'package:fushi/src/creator/audio_export_field.dart';
import 'package:fushi/src/creator/enhancement.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/creator/creator_model.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// An enhancement that can be used to select an audio file.
class PickAudioEnhancement extends AudioEnhancement {
  /// Initialise this enhancement with the hardset parameters.
  PickAudioEnhancement({required super.field})
    : super(
        uniqueKey: key,
        label: 'Pick Audio',
        description: 'Pick an audio file to use with an external picker.',
        icon: Icons.upload_file_outlined,
      );

  /// Used to identify this enhancement and to allow a constant value for the
  /// default mappings value of [AnkiMapping].
  static const String key = 'pick_audio';

  @override
  String getLocalisedLabel(AppModel appModel) =>
      t.creator_enhancement_pick_audio;

  @override
  Future<void> enhanceCreatorParams({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required EnhancementTriggerCause cause,
  }) async {
    AudioExportField audioField = field as AudioExportField;
    final String? pickedPath = await pickRealFilePath(
      context: context,
      appModel: appModel,
      allowedExtensions: AudiobookStorage.audioExtensionsNoDot,
    );

    if (pickedPath == null) {
      return;
    }

    File file = File(pickedPath);

    Directory appDirDoc = await getApplicationSupportDirectory();
    String pickAudioPath = AppStorageArea.creatorPickAudio.slashJoinedPathUnder(
      appDirDoc.path,
    );
    Directory pickAudioDir = Directory(pickAudioPath);
    if (pickAudioDir.existsSync()) {
      pickAudioDir.deleteSync(recursive: true);
    }
    pickAudioDir.createSync(recursive: true);

    String timestamp = DateFormat('yyyyMMddTkkmmss').format(DateTime.now());
    Directory audioDir = Directory('$pickAudioPath/$timestamp');
    String ext = file.path.contains('.')
        ? '.${file.path.split('.').last.toLowerCase()}'
        : '';
    String audioPath = '${audioDir.path}/audio$ext';
    audioDir.createSync(recursive: true);

    file.copySync(audioPath);
    File audioFile = File(audioPath);

    await audioField.setAudio(
      cause: cause,
      appModel: appModel,
      creatorModel: creatorModel,
      newAutoCannotOverride: false,
      generateAudio: () async {
        return audioFile;
      },
    );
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
