import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:network_to_file_image/network_to_file_image.dart';
import 'package:fushi/src/creator/enhancement.dart';
import 'package:fushi/src/creator/fields/image_field.dart';
import 'package:fushi/src/creator/image_enhancement.dart';
import 'package:fushi/src/creator/image_export_field.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/creator/creator_model.dart';
import 'package:fushi/src/pages/implementations/crop_image_dialog_page.dart';
import 'package:fushi/i18n/strings.g.dart';

/// An enhancement that can be used to crop the current image.
class CropImageEnhancement extends ImageEnhancement {
  /// Initialise this enhancement with the hardset parameters.
  CropImageEnhancement()
    : super(
        uniqueKey: key,
        label: 'Crop Image',
        description: 'Crop the current selected image.',
        icon: Icons.crop_outlined,
        field: ImageField.instance,
      );

  /// Used to identify this enhancement and to allow a constant value for the
  /// default mappings value of [AnkiMapping].
  static const String key = 'crop_image';

  @override
  String getLocalisedLabel(AppModel appModel) =>
      t.creator_enhancement_crop_image;

  @override
  Future<void> enhanceCreatorParams({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required CreatorModel creatorModel,
    required EnhancementTriggerCause cause,
  }) async {
    ImageExportField imageField = field as ImageExportField;
    String? searchTerm;

    File? imageFile = imageField.exportFile?.file;
    if (imageFile == null) {
      return;
    }

    // 裁好的那份由图片字段拿着到导出，不在这里删。
    final File? cropped = await showCropImageDialog(context, imageFile);
    if (cropped == null) return;
    await imageField.setImages(
      cause: cause,
      appModel: appModel,
      creatorModel: creatorModel,
      newAutoCannotOverride: false,
      searchTerm: searchTerm,
      generateImages: () async => <NetworkToFileImage>[
        NetworkToFileImage(file: cropped),
      ],
    );
  }
}
