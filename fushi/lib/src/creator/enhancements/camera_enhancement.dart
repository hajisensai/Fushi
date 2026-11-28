import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:network_to_file_image/network_to_file_image.dart';
import 'package:path_provider/path_provider.dart';
import 'package:fushi/src/creator/enhancement.dart';
import 'package:fushi/src/creator/fields/image_field.dart';
import 'package:fushi/src/creator/image_enhancement.dart';
import 'package:fushi/src/creator/image_export_field.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/creator/creator_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// An enhancement that can be used to take a picture to set a new image.
class CameraEnhancement extends ImageEnhancement {
  /// Initialise this enhancement with the hardset parameters.
  CameraEnhancement()
    : super(
        uniqueKey: key,
        label: 'Camera',
        description: 'Take a new photo to use as the new image.',
        icon: Icons.camera_alt_outlined,
        field: ImageField.instance,
      );

  /// Used to identify this enhancement and to allow a constant value for the
  /// default mappings value of [AnkiMapping].
  static const String key = 'camera';

  /// Whether the camera is available on the current platform.
  static bool get isAvailable => isMobilePlatform;

  @override
  String getLocalisedLabel(AppModel appModel) => t.creator_enhancement_camera;

  @override
  Future<void> enhanceCreatorParams({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required EnhancementTriggerCause cause,
  }) async {
    if (!isMobilePlatform) return;
    ImageExportField imageField = field as ImageExportField;
    XFile? pickedFile = await ImagePicker().pickImage(
      source: ImageSource.camera,
    );

    if (pickedFile == null) {
      return;
    }

    Directory appDirDoc = await getApplicationSupportDirectory();
    String cameraImagePath = AppStorageArea.creatorCamera.slashJoinedPathUnder(
      appDirDoc.path,
    );
    Directory cameraImageDir = Directory(cameraImagePath);
    if (cameraImageDir.existsSync()) {
      cameraImageDir.deleteSync(recursive: true);
    }
    cameraImageDir.createSync(recursive: true);

    String timestamp = DateFormat('yyyyMMddTkkmmss').format(DateTime.now());
    Directory imageDir = Directory('$cameraImagePath/$timestamp');
    String imagePath = '${imageDir.path}/image';
    imageDir.createSync(recursive: true);

    await pickedFile.saveTo(imagePath);
    File pickedImage = File(imagePath);

    await imageField.setImages(
      cause: cause,
      appModel: appModel,
      creatorModel: creatorModel,
      newAutoCannotOverride: false,
      generateImages: () async {
        List<NetworkToFileImage> images = [
          NetworkToFileImage(file: pickedImage),
        ];

        return images;
      },
    );
  }
}
