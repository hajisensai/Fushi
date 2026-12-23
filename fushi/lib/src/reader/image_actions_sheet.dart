/// 长按图片的全局动作面板：阅读器正文（WebView 内长按）、缩放看图、阅读器与
/// 书架端插图册、歌词模式插图——凡是「长按一张磁盘上的图片」都走这一个面板，
/// 面板里的动作本体也各只有一份（保存 = [saveImageFileWithFeedback]，分享 =
/// [shareImageFile]，复制 = [copyImageFileToClipboard]，用图片搜索 =
/// [searchImageFile]）。宿主只负责把图解析成
/// [File]，可另外在前面挂几项宿主自己的动作（[ImageSheetExtraAction]，如漫画页
/// 的「复制文字」）。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/reader/illustration_zoom_viewer.dart'
    show copyImageFileToClipboard, shareImageFile;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/image_file_saver.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/visual_search/visual_search_flow.dart'
    show searchImageFile;

/// 面板里可能出现的动作。
enum ImageAction { save, share, copy, search }

/// 纯函数：某个操作系统上面板列哪些动作（顺序即显示顺序，保存永远第一）。
/// - 手机 / macOS：保存 + 系统分享；
/// - Windows：保存 + 复制到剪贴板（原生 `copyImageFile` channel 只在 Windows 注册）；
/// - Linux：保存（share_plus 在 Linux 没有注册）；
/// - 用图片搜索五个平台都有，恒在最后：它要联网，且先裁切、确认才发送。
List<ImageAction> imageActionsFor(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS => const <ImageAction>[
        ImageAction.save,
        ImageAction.share,
        ImageAction.search,
      ],
      TargetPlatform.windows => const <ImageAction>[
        ImageAction.save,
        ImageAction.copy,
        ImageAction.search,
      ],
      _ => const <ImageAction>[ImageAction.save, ImageAction.search],
    };

/// 宿主附加在图片动作**之前**的非图片动作（例如漫画长按 OCR 文本块时的「复制
/// 文字」）。面板只负责列出它、点中后关面板再调 [run]；动作本体归宿主。
class ImageSheetExtraAction {
  const ImageSheetExtraAction({
    required this.id,
    required this.icon,
    required this.label,
    required this.run,
  });

  /// 列表项 key 为 `image_extra_action_<id>`。
  final String id;
  final IconData icon;
  final String label;
  final Future<void> Function() run;
}

/// 弹出长按图片面板并执行用户选中的动作；返回选中的图片动作（关掉面板、或选的
/// 是 [extraActions] 里的宿主动作 = null）。[platform] 只给测试用，生产按真实操作
/// 系统取。
Future<ImageAction?> showImageActionsSheet(
  BuildContext context, {
  required File file,
  List<ImageSheetExtraAction> extraActions = const <ImageSheetExtraAction>[],
  TargetPlatform? platform,
}) async {
  final List<ImageAction> actions = imageActionsFor(
    platform ?? defaultTargetPlatformForImageSave(),
  );
  final Object? picked = await adaptiveModalSheet<Object>(
    context: context,
    isScrollControlled: false,
    builder: (BuildContext sheetContext) => ImageActionsSheet(
      fileName: p.basename(file.path),
      actions: actions,
      extraActions: extraActions,
    ),
  );
  if (picked is ImageSheetExtraAction) {
    await picked.run();
    return null;
  }
  if (picked is! ImageAction || !context.mounted) return null;
  await runImageAction(context, picked, file);
  return picked;
}

/// 执行一个动作（面板之外的入口，例如 Windows 右键菜单，也走这里）。[context] 给要弹
/// 裁切 / 确认框的 [ImageAction.search] 用。
Future<void> runImageAction(
  BuildContext context,
  ImageAction action,
  File file,
) => switch (action) {
  ImageAction.save => saveImageFileWithFeedback(file),
  ImageAction.share => shareImageFile(file),
  ImageAction.copy => copyImageFileToClipboard(file),
  ImageAction.search => searchImageFile(context, file),
};

/// 面板本体：分段卡列表、错峰进场；点一项就带着它关面板。
class ImageActionsSheet extends StatelessWidget {
  const ImageActionsSheet({
    required this.fileName,
    required this.actions,
    this.extraActions = const <ImageSheetExtraAction>[],
    super.key,
  });

  final String fileName;
  final List<ImageAction> actions;

  /// 列在图片动作之前的宿主动作；点中时面板以该对象出栈。
  final List<ImageSheetExtraAction> extraActions;

  @override
  Widget build(BuildContext context) {
    final List<({Key key, IconData icon, String label, Object value})> entries =
        <({Key key, IconData icon, String label, Object value})>[
          for (final ImageSheetExtraAction extra in extraActions)
            (
              key: ValueKey<String>('image_extra_action_${extra.id}'),
              icon: extra.icon,
              label: extra.label,
              value: extra,
            ),
          for (final ImageAction action in actions)
            (
              key: ValueKey<String>('image_action_${action.name}'),
              icon: imageActionIcon(action),
              label: imageActionLabel(action),
              value: action,
            ),
        ];
    return FushiModalSheetFrame(
      title: t.reader_image_actions_title,
      subtitle: fileName,
      leadingIcon: FushiIcons.image,
      bodyPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      body: FushiEntranceScope(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < entries.length; i++)
              FushiStaggeredEntrance(
                index: i,
                child: FushiGroupedListItem(
                  index: i,
                  count: entries.length,
                  child: FushiListItem(
                    key: entries[i].key,
                    autofocus: i == 0,
                    leading: FushiListLeadingIcon(
                      entries[i].icon,
                      shape: i == 0
                          ? FushiLeadingShape.cookie
                          : FushiLeadingShape.circle,
                      tone: i == 0
                          ? FushiCardTone.primary
                          : FushiCardTone.secondary,
                    ),
                    title: Text(entries[i].label),
                    onTap: () => Navigator.of(context).pop(entries[i].value),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 动作的图标（面板与漫画右键菜单等其它入口共用）。
IconData imageActionIcon(ImageAction action) => switch (action) {
  ImageAction.save => FushiIcons.download,
  ImageAction.share => FushiIcons.share,
  ImageAction.copy => FushiIcons.copy,
  ImageAction.search => FushiIcons.imageSearch,
};

/// 动作的文案（面板与漫画右键菜单等其它入口共用）。
String imageActionLabel(ImageAction action) => switch (action) {
  ImageAction.save => t.reader_image_save,
  ImageAction.share => t.reader_image_share,
  ImageAction.copy => t.reader_copy_image,
  ImageAction.search => t.visual_search_action,
};
