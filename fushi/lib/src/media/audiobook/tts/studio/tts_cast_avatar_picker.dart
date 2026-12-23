/// 制作台给角色选头像：书中插画 / 本地图片 → 裁成方形；以及角色行前面的头像按钮。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/pages/implementations/crop_image_dialog_page.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/gallery_image_picker.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 选头像的结果：裁好的图（归调用方，用完 `discardCroppedImage`），或移除。
typedef TtsCastAvatarChoice = ({File? image});

enum _AvatarSource { book, file, remove }

/// 角色行前面的头像按钮：设了显示头像，没设显示 [fallback] 图标。
class TtsCastAvatarButton extends StatelessWidget {
  const TtsCastAvatarButton({
    super.key,
    required this.file,
    required this.fallback,
    required this.onPressed,
  });

  final File? file;
  final IconData fallback;
  final VoidCallback? onPressed;

  static const double _size = 32;

  @override
  Widget build(BuildContext context) {
    final File? image = file;
    return FushiIconButtonControl(
      tooltip: t.audiobook_studio_cast_avatar,
      onPressed: onPressed,
      icon: image == null
          ? FushiIcon(fallback)
          : ClipOval(
              child: Image.file(
                image,
                width: _size,
                height: _size,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => FushiIcon(fallback),
              ),
            ),
    );
  }
}

/// 走一遍选头像流程；取消返回 null。[bookImages] 按需列出书中插画的文件路径。
Future<TtsCastAvatarChoice?> pickTtsCastAvatar(
  BuildContext context, {
  required String speakerLabel,
  required bool hasAvatar,
  required Future<List<String>> Function() bookImages,
}) async {
  final _AvatarSource? source = await showFushiChoiceDialog<_AvatarSource>(
    context: context,
    title: '${t.audiobook_studio_cast_avatar} · $speakerLabel',
    message: t.audiobook_studio_cast_avatar_hint,
    options: <FushiChoiceOption<_AvatarSource>>[
      FushiChoiceOption<_AvatarSource>(
        value: _AvatarSource.book,
        label: t.audiobook_studio_cast_avatar_from_book,
        icon: FushiIcons.audiobook,
      ),
      FushiChoiceOption<_AvatarSource>(
        value: _AvatarSource.file,
        label: t.audiobook_studio_cast_avatar_from_file,
        icon: FushiIcons.image,
      ),
      if (hasAvatar)
        FushiChoiceOption<_AvatarSource>(
          value: _AvatarSource.remove,
          label: t.audiobook_studio_cast_avatar_remove,
          icon: FushiIcons.delete,
        ),
    ],
  );
  if (source == null || !context.mounted) return null;
  final File? original;
  switch (source) {
    case _AvatarSource.remove:
      return (image: null);
    case _AvatarSource.file:
      original = await pickGalleryImageFile();
    case _AvatarSource.book:
      final String? path = await showAppDialog<String>(
        context: context,
        builder: (_) => TtsCastBookImageDialog(images: bookImages()),
      );
      original = path == null ? null : File(path);
  }
  if (original == null || !context.mounted) return null;
  final File? cropped = await showCropImageDialog(
    context,
    original,
    aspectRatio: 1,
    maxDimension: kTtsCastAvatarSourceMaxPixels,
  );
  return cropped == null ? null : (image: cropped);
}

/// 书中插画网格：点一张返回它的路径。
class TtsCastBookImageDialog extends StatelessWidget {
  const TtsCastBookImageDialog({super.key, required this.images});

  final Future<List<String>> images;

  @override
  Widget build(BuildContext context) => FushiDialogFrame(
    maxWidth: 720,
    maxHeightFactor: 0.86,
    scrollable: false,
    child: FushiModalSheetFrame(
      title: t.audiobook_studio_cast_avatar_from_book,
      leadingIcon: FushiIcons.image,
      body: SizedBox(
        width: double.maxFinite,
        height: 480,
        child: FutureBuilder<List<String>>(
          future: images,
          builder: (BuildContext context, AsyncSnapshot<List<String>> snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const FushiLoadingView();
            }
            final List<String> paths = snap.data ?? const <String>[];
            if (paths.isEmpty) {
              return FushiPlaceholderMessage(
                icon: FushiIcons.image,
                message: t.audiobook_studio_cast_avatar_no_images,
              );
            }
            final double gap = FushiDesignTokens.of(context).spacing.gap;
            return FushiEntranceScope(
              child: GridView.builder(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  childAspectRatio: 0.75,
                  mainAxisSpacing: gap,
                  crossAxisSpacing: gap,
                ),
                itemCount: paths.length,
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int index) => FushiPressScale(
                    child: ClipRRect(
                      borderRadius: FushiM3eShape.cardRadius,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          Image(
                            image: cropSourceImageProvider(
                              File(paths[index]),
                              maxDimension: 480,
                            ),
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) =>
                                const FushiIcon(FushiIcons.brokenImage),
                          ),
                          Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              key: ValueKey<String>('tts-cast-avatar-$index'),
                              onTap: () =>
                                  Navigator.of(context).pop(paths[index]),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
