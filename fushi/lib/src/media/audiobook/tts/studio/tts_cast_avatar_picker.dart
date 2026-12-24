/// 制作台的角色头像界面：角色行前面的按钮、一个角色全部头像的管理框、系列各卷插画的挑选框。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/tts/cast/cast_avatar.dart';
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
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRowChevron;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/cover_image.dart' show resizedFileImage;
import 'package:fushi/src/utils/fushi_icons.dart';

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

  @override
  Widget build(BuildContext context) => FushiIconButtonControl(
    tooltip: t.audiobook_studio_cast_avatar,
    onPressed: onPressed,
    icon: _AvatarImage(file: file, fallback: fallback, size: 32),
  );
}

/// 圆形头像；没有图 / 读不出时是 [fallback] 图标。
class _AvatarImage extends StatelessWidget {
  const _AvatarImage({
    required this.file,
    required this.fallback,
    required this.size,
  });

  final File? file;
  final IconData fallback;
  final double size;

  @override
  Widget build(BuildContext context) {
    final File? image = file;
    if (image == null) return FushiIcon(fallback);
    return ClipOval(
      child: Image(
        image: resizedFileImage(image),
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => FushiIcon(fallback),
      ),
    );
  }
}

/// 在头像管理框里选的动作。[avatar] 只在移除 / 改起点时有。
enum TtsCastAvatarAction { fromBook, fromFile, remove, moveStart }

typedef TtsCastAvatarChoice = ({
  TtsCastAvatarAction action,
  CastAvatar? avatar,
});

/// 一个角色的全部头像：点一张改从哪一章起用，行尾移除，底部两种加法。每个动作都关掉本框
/// 返回，由制作台做完再打开。
class TtsCastAvatarDialog extends StatelessWidget {
  const TtsCastAvatarDialog({
    super.key,
    required this.speakerLabel,
    required this.avatars,
    required this.fileOf,
    required this.startLabelOf,
    required this.ownOf,
    required this.scopeLabel,
  });

  final String speakerLabel;
  final List<CastAvatar> avatars;
  final File? Function(CastAvatar avatar) fileOf;

  /// 「某卷 · 某章」。
  final String Function(CastAvatar avatar) startLabelOf;

  /// 是不是只用于这本书（系列里的各卷都用的为 false）。
  final bool Function(CastAvatar avatar) ownOf;

  /// 新加的写到哪一层；没有系列时为 null。
  final String? scopeLabel;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    void close(TtsCastAvatarAction action, [CastAvatar? avatar]) =>
        Navigator.of(context).pop((action: action, avatar: avatar));
    final String? scope = scopeLabel;
    return FushiDialogFrame(
      maxWidth: 520,
      maxHeightFactor: 0.86,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: '${t.audiobook_studio_cast_avatar} · $speakerLabel',
        subtitle: <String>[
          t.audiobook_studio_cast_avatar_hint,
          if (scope != null) t.audiobook_studio_cast_avatar_scope(scope: scope),
        ].join('\n'),
        leadingIcon: FushiIcons.person,
        scrollable: true,
        body: FushiEntranceScope(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final (int i, CastAvatar avatar) in avatars.indexed)
                FushiStaggeredEntrance(
                  index: i,
                  child: FushiListItem(
                    key: ValueKey<String>('tts-cast-avatar-${avatar.file}'),
                    leading: _AvatarImage(
                      file: fileOf(avatar),
                      fallback: FushiIcons.brokenImage,
                      size: 48,
                    ),
                    title: Text(
                      t.audiobook_studio_cast_avatar_from(
                        place: startLabelOf(avatar),
                      ),
                    ),
                    titleMaxLines: 2,
                    subtitle: scope != null && ownOf(avatar)
                        ? Text(t.audiobook_studio_voice_scope_book)
                        : null,
                    onTap: () => close(TtsCastAvatarAction.moveStart, avatar),
                    trailing: FushiIconButtonControl(
                      key: ValueKey<String>(
                        'tts-cast-avatar-${avatar.file}-remove',
                      ),
                      tooltip: t.audiobook_studio_cast_avatar_remove,
                      icon: const FushiIcon(FushiIcons.delete),
                      onPressed: () =>
                          close(TtsCastAvatarAction.remove, avatar),
                    ),
                  ),
                ),
            ],
          ),
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            FushiTextButton(
              key: const ValueKey<String>('tts-cast-avatar-add-file'),
              onPressed: () => close(TtsCastAvatarAction.fromFile),
              child: Text(t.audiobook_studio_cast_avatar_from_file),
            ),
            FushiFilledButton(
              key: const ValueKey<String>('tts-cast-avatar-add-book'),
              onPressed: () => close(TtsCastAvatarAction.fromBook),
              child: Text(t.audiobook_studio_cast_avatar_from_book),
            ),
          ],
        ),
      ),
    );
  }
}

/// 从系列各卷的插画里挑中的一张。
typedef TtsCastPickedImage = ({String bookKey, TtsCastBookImage image});

/// 插画网格：先看 [initial] 这一卷，系列有多卷时可以换卷。点一张返回它。
class TtsCastBookImageDialog extends StatefulWidget {
  const TtsCastBookImageDialog({
    super.key,
    required this.volumes,
    required this.initial,
    required this.load,
  });

  final List<TtsCastVolume> volumes;
  final String initial;

  /// 取一卷的插画；抛出时框里显示加载出错（与「没有插画」分开）。
  final Future<List<TtsCastBookImage>> Function(String bookKey) load;

  @override
  State<TtsCastBookImageDialog> createState() => _TtsCastBookImageDialogState();
}

class _TtsCastBookImageDialogState extends State<TtsCastBookImageDialog> {
  late String _book = widget.initial;
  late Future<List<TtsCastBookImage>> _images = widget.load(_book);

  Future<void> _pickVolume() async {
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.audiobook_studio_cast_avatar_volume,
      selected: _book,
      options: <FushiChoiceOption<String>>[
        for (final TtsCastVolume v in widget.volumes)
          FushiChoiceOption<String>(value: v.bookKey, label: v.title),
      ],
    );
    if (picked == null || picked == _book || !mounted) return;
    setState(() {
      _book = picked;
      _images = widget.load(picked);
    });
  }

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
        child: Column(
          children: <Widget>[
            if (widget.volumes.length > 1)
              FushiListItem(
                key: const ValueKey<String>('tts-cast-avatar-volume'),
                leading: const FushiIcon(FushiIcons.collections),
                title: Text(
                  widget.volumes
                          .where((TtsCastVolume v) => v.bookKey == _book)
                          .firstOrNull
                          ?.title ??
                      '',
                ),
                subtitle: Text(t.audiobook_studio_cast_avatar_volume),
                trailing: const FushiRowChevron(),
                onTap: () => unawaited(_pickVolume()),
              ),
            Expanded(child: _grid(context)),
          ],
        ),
      ),
    ),
  );

  Widget _grid(BuildContext context) => FutureBuilder<List<TtsCastBookImage>>(
    key: ValueKey<String>(_book),
    future: _images,
    builder:
        (BuildContext context, AsyncSnapshot<List<TtsCastBookImage>> snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const FushiLoadingView();
          }
          if (snap.hasError) {
            return FushiPlaceholderMessage(
              icon: FushiIcons.brokenImage,
              message: t.error_load_failed,
            );
          }
          final List<TtsCastBookImage> images =
              snap.data ?? const <TtsCastBookImage>[];
          if (images.isEmpty) {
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
              itemCount: images.length,
              itemBuilder: fushiStaggeredItemBuilder(
                (BuildContext context, int index) => FushiPressScale(
                  child: ClipRRect(
                    borderRadius: FushiM3eShape.cardRadius,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        Image(
                          image: cropSourceImageProvider(
                            File(images[index].path),
                            maxDimension: 480,
                          ),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                              const FushiIcon(FushiIcons.brokenImage),
                        ),
                        Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: ValueKey<String>(
                              'tts-cast-avatar-image-$index',
                            ),
                            onTap: () => Navigator.of(
                              context,
                            ).pop((bookKey: _book, image: images[index])),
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
  );
}
