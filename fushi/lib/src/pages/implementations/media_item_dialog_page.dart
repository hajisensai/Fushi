import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';
import 'package:fushi/src/media/privacy/media_privacy_dialog.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase, TagHostKind;
import 'package:fushi/src/media/types/reader_media_type.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/pages/implementations/media_item_edit_dialog_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_placement.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show fushiGlobalRectOf, fushiMenuOverlayLocalPosition;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/components/library_reorder.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassMenuDivider, GlassMenuItem;

part 'media_item_context_menu.part.dart';

// ---------------------------------------------------------------------------
// Action data model
// ---------------------------------------------------------------------------
//
// Every action carries a label + icon + onPressed. The three subtypes differ in
// placement / weight in the below-cover action column:
//   * [DialogQuickAction]  -> equal-width quick action (MD3 tonal button /
//                             Apple glass round button + caption).
//   * [DialogListAction]   -> a labelled row (MD3 segmented card / Apple menu).
//   * [DialogDangerAction] -> a destructive action at the bottom.
//
// 2026-10-25 重设计（用户拍板「手机 B + 桌面 D + E」）：动作再按 [group] 分组，
// 三种呈现共用同一份分组——手机图标宫格按组排序、桌面双栏对话框按组分节、
// 桌面右键菜单按组分段（[DialogActionGroup.settings] 收进悬停子菜单）。

/// 动作所属分组。没写 [DialogAction.slot] 时据此推断落点；「更多」里也按它排序。
enum DialogActionGroup {
  /// 整理：重命名、合集、标签、封面、编辑信息、隐私、打开所在位置……（默认）。
  organize,

  /// 内容：有声书 / 字幕 / 插画 / OCR / 远端下载等围绕条目内容的操作。
  content,

  /// 进度：标记读完、重置进度、清除观看记录、统计、悬浮字幕。
  progress,

  /// 条目级设置：内容语言、指定配置、书籍 CSS。桌面右键菜单里收进子菜单。
  settings,
}

/// 动作落在条目菜单的哪一段。右键菜单、窄屏抽屉、宽屏面板共用这一份分段
/// （[_ItemMenuModel]），只是排版不同；各媒体只管往段里填数据。
enum ItemMenuSlot {
  /// 带文字的快捷动作（详情 / 作品页 / 标记完成……）。
  primary,

  /// 媒体专属工作台入口（有声漫画工作台 / 制作有声书 / 字幕与刮削 / Hook）。
  workbench,

  /// 「整理」分组里平铺的一行。
  organize,

  /// 「整理」分组里收进「编辑信息 ›」的一项（重命名 / 封面 / 关联……）。
  edit,

  /// 「整理」分组里收进「排序 ›」的一项。
  sort,

  /// 隐私一段：就地拨动的开关（[DialogToggleAction]）或打开隐私对话框的一行。
  toggle,

  /// 收进「更多 ›」二级菜单的低频项。
  more,
}

sealed class DialogAction {
  const DialogAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.group = DialogActionGroup.organize,
    this.selected = false,
    this.slot,
    this.subtitle,
  });
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  /// 分组（见 [DialogActionGroup]）。
  final DialogActionGroup group;

  /// 开关类动作当前处于「开」（已读完、悬浮字幕开着……）：宫格格子与菜单行
  /// 用强调色标出，让用户点之前就知道现在的状态。
  final bool selected;

  /// 菜单里的落点（见 [ItemMenuSlot]）。null = 按 [group] 推断：
  /// 「整理」组平铺进整理分组，其余收进「更多」。
  final ItemMenuSlot? slot;

  /// 补充说明（工作台的状态等）：只进悬停提示与读屏，菜单行上不画。
  final String? subtitle;

  /// 实际落点：显式 [slot] 优先，否则按 [group] 推断。
  ItemMenuSlot get menuSlot =>
      slot ??
      (group == DialogActionGroup.organize
          ? ItemMenuSlot.organize
          : ItemMenuSlot.more);
}

final class DialogQuickAction extends DialogAction {
  const DialogQuickAction({
    required super.label,
    required super.icon,
    required super.onPressed,
    super.group = DialogActionGroup.content,
    super.selected,
    super.slot,
    super.subtitle,
  });
}

final class DialogListAction extends DialogAction {
  const DialogListAction({
    required super.label,
    required super.onPressed,
    super.icon = FushiIcons.settings,
    super.group,
    super.selected,
    super.slot,
    super.subtitle,
  });
}

/// 开关行当前状态：[value] 是**有效**状态（含合集 / 来源库继承），[locked] = 状态
/// 来自继承、在这一行拨不掉（点行改走 [DialogAction.onPressed] 打开说明对话框）。
typedef ItemMenuToggleState = ({bool value, bool locked});

/// 开关类菜单项（私密 / NSFW）：画成带开关的一行，打开时读 [loadState]、拨动直接
/// [onChanged] 落库、菜单不关；状态拨不掉时点行走 [onPressed]（完整的开关对话框）。
final class DialogToggleAction extends DialogListAction {
  const DialogToggleAction({
    required super.label,
    required super.icon,
    required super.onPressed,
    required this.loadState,
    required this.onChanged,
  }) : super(slot: ItemMenuSlot.toggle);

  final Future<ItemMenuToggleState> Function() loadState;

  /// 落库并给出结果提示；失败时抛出（行把开关拨回去）。
  final Future<void> Function(bool value) onChanged;
}

/// 媒体专属工作台入口。[subtitle] 是它的状态（同步给的），给了 [loadStatus] 时菜单
/// 打开后异步换成真实进度（返回 null 保留 [subtitle]）；状态只进悬停提示与读屏。
final class DialogWorkbenchAction extends DialogListAction {
  const DialogWorkbenchAction({
    required super.label,
    required super.icon,
    required super.onPressed,
    super.subtitle,
    this.loadStatus,
    this.children = const <DialogListAction>[],
  }) : super(slot: ItemMenuSlot.workbench, group: DialogActionGroup.content);

  final Future<String?> Function()? loadStatus;

  /// 非空 = 工作台是一组动作（视频的「字幕与刮削」）：画成子菜单行，[onPressed] 不用。
  final List<DialogListAction> children;
}

final class DialogDangerAction extends DialogAction {
  const DialogDangerAction({
    required super.label,
    required super.onPressed,
    super.icon = FushiIcons.delete,
    this.muted = false,
    this.disabledReason,
  });
  final bool muted;

  /// 非 null = 这一项此刻不可用：照常画出来（让用户知道有这个动作），但点不了，
  /// 并在旁边写明原因（例：对端离线时的「同时从远端删除」，反馈 R8duEiqRuy）。
  /// 原因必须写出来，不能只靠灰掉——触屏上没有悬停 tooltip。
  final String? disabledReason;

  bool get enabled => disabledReason == null;
}

/// 「隐私」菜单项（书 / 漫画 / 字幕书 / 视频 / 合集 / 游戏 / 音乐专辑共用一份定义，
/// 拍板台 qiqSbvdxrk）：一个入口打开 [showMediaPrivacyDialog]，里面是隐私分级（公开 /
/// 私密 / 上锁）与 NSFW 开关——原先并排的「私密」「NSFW」两行开关合到这里。
/// [nsfw] 缺省读写通用 NSFW 表（游戏传自己的「成人向」绑定）。
DialogListAction mediaPrivacyAction(
  BuildContext context, {
  required FushiDatabase db,
  required TagHostKind kind,
  required String entryKey,
  required String title,
  MediaNsfwBinding? nsfw,
  VoidCallback? onChanged,
  VoidCallback? beforeOpen,
}) => DialogListAction(
  label: t.media_privacy_action,
  icon: FushiIcons.shield,
  slot: ItemMenuSlot.toggle,
  subtitle: t.media_privacy_action_hint,
  onPressed: () {
    beforeOpen?.call();
    unawaited(
      showMediaPrivacyDialog(
        context,
        db: db,
        kind: kind,
        entryKey: entryKey,
        title: title,
        nsfw: nsfw,
        onChanged: onChanged,
      ),
    );
  },
);

/// 删除类动作不可用时写在按钮 / 菜单行下方的原因说明。
class _DangerActionDisabledNote extends StatelessWidget {
  const _DangerActionDisabledNote({required this.action});

  final DialogDangerAction action;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        action.disabledReason!,
        key: ValueKey<String>('dialog_danger_disabled_reason_${action.label}'),
        style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Dialog page
// ---------------------------------------------------------------------------

class MediaItemDialogPage extends BasePage {
  const MediaItemDialogPage({
    required this.item,
    required this.isHistory,
    this.extraActions,
    this.showLaunchAction = true,
    this.coverFallbackIcon,
    this.nsfw,
    this.launchLabel,
    this.onLaunch,
    this.launchInMenu = true,
    this.progressLabel,
    this.progress,
    this.progressDetail,
    super.key,
  });

  /// 启动按钮文案；null = 「阅读」（[t.dialog_read]）。
  final String? launchLabel;

  /// 启动按钮做的事（先收起菜单再调）；null = 直接打开这个条目。
  final VoidCallback? onLaunch;

  /// 见 [MediaItemDialogFrame.launchInMenu]。
  final bool launchInMenu;

  /// 见 [MediaItemDialogFrame.progressLabel]。
  final String? progressLabel;

  /// 见 [MediaItemDialogFrame.progress]。
  final double? progress;

  /// 见 [MediaItemDialogFrame.progressDetail]。
  final String? progressDetail;

  final MediaItem item;
  final bool isHistory;
  final List<DialogAction> Function(MediaItem)? extraActions;
  final bool showLaunchAction;

  /// TODO-1094：当条目没有任何可显示封面（无 override 缩略图 / imageUrl /
  /// base64Image / extraUrl）时，用它作占位图标渲染封面块，而不是整块隐藏封面区。
  /// 供 SRT/字幕卡与网格 `_buildSrtCover` 的占位判据统一；其它来源不传（保持
  /// 「无封面则不渲染封面块」的既有行为）。
  final IconData? coverFallbackIcon;

  /// 条目的 NSFW 宿主（见 [MediaItemDialogFrame.nsfw]）；null = 不可标的条目。
  final MediaNsfwTarget? nsfw;

  @override
  BasePageState createState() => _MediaItemDialogPageState();
}

class _MediaItemDialogPageState extends BasePageState<MediaItemDialogPage> {
  /// 作品弹窗按来源现取封面、标题与动作（各来源读的状态不同），只在打开期间存在。
  @override
  AppModelScope get appModelScope => AppModelScope.everything;

  MediaSource get mediaSource => widget.item.getMediaSource(appModel: appModel);

  // -- action categorisation ------------------------------------------------

  List<DialogAction> get _externalActions =>
      widget.extraActions?.call(widget.item) ?? const [];

  List<DialogQuickAction> get _quickActions =>
      _externalActions.whereType<DialogQuickAction>().toList();

  List<DialogListAction> get _listActions => [
    ..._externalActions.whereType<DialogListAction>(),
    if (widget.item.canEdit && widget.isHistory)
      DialogListAction(
        label: t.dialog_edit_info,
        icon: FushiIcons.edit,
        slot: ItemMenuSlot.edit,
        onPressed: _executeEdit,
      ),
  ];

  List<DialogDangerAction> get _dangerActions => [
    ..._externalActions.whereType<DialogDangerAction>(),
    if (widget.item.canDelete && widget.isHistory)
      DialogDangerAction(
        label: t.dialog_clear,
        icon: FushiIcons.deleteSweep,
        onPressed: _executeClear,
        muted: true,
      ),
  ];

  // -- callbacks ------------------------------------------------------------

  void _executeEdit() async {
    await showAppDialog(
      context: context,
      builder: (context) => MediaItemEditDialogPage(item: widget.item),
    );
  }

  void _executeLaunch() async {
    Navigator.pop(context);
    final VoidCallback? launch = widget.onLaunch;
    if (launch != null) {
      launch();
      return;
    }
    await appModel.openMedia(
      mediaSource: mediaSource,
      ref: ref,
      item: widget.item,
    );
  }

  void _executeClear() async {
    final navigator = Navigator.of(context);
    await appModel.deleteMediaItem(widget.item);
    navigator.pop();
  }

  // -- build ----------------------------------------------------------------

  bool get _hasCover =>
      mediaSource.getOverrideThumbnailFromMediaItem(
            appModel: appModel,
            item: widget.item,
          ) !=
          null ||
      (widget.item.imageUrl?.isNotEmpty ?? false) ||
      (widget.item.base64Image?.isNotEmpty ?? false) ||
      (widget.item.extraUrl?.isNotEmpty ?? false);

  /// 封面材质按条目域推断：阅读器条目（书 / 漫画 / 有声书）= 光面书皮；其它
  /// 媒体类型（词典历史等）没有库页材质，保留旧封面卡。
  ShelfCoverMaterial? get _coverMaterial =>
      widget.item.mediaTypeIdentifier == ReaderMediaType.instance.uniqueKey
      ? ShelfCoverMaterial.glossyBook
      : null;

  @override
  Widget build(BuildContext context) {
    final String displayTitle = mediaSource.getDisplayTitleFromMediaItem(
      widget.item,
    );
    final String? author = widget.item.author;
    final bool hasAuthor = author != null && author.isNotEmpty;

    final IconData? fallbackIcon = widget.coverFallbackIcon;
    final Widget? cover = _hasCover
        ? _buildCover()
        : (fallbackIcon != null ? _buildFallbackCover(fallbackIcon) : null);
    return MediaItemDialogFrame(
      cover: cover,
      nsfw: widget.nsfw,
      title: displayTitle,
      author: hasAuthor ? author : null,
      showLaunchAction: widget.showLaunchAction,
      launchLabel: widget.launchLabel ?? t.dialog_read,
      onLaunch: _executeLaunch,
      launchInMenu: widget.launchInMenu,
      progressLabel: widget.progressLabel,
      progress: widget.progress,
      progressDetail: widget.progressDetail,
      quickActions: _quickActions,
      listActions: _listActions,
      dangerActions: _dangerActions,
      coverMaterial: _coverMaterial,
      coverBackdrop: _hasCover
          ? mediaSource.getDisplayThumbnailFromMediaItem(
              appModel: appModel,
              item: widget.item,
            )
          : null,
    );
  }

  /// TODO-1094：无真实封面时的占位封面块，居中显示一个来源相关图标。视觉与书架
  /// 网格 `_coverPlaceholderIcon`（size 40 / onSurfaceVariant）保持一致，让长按
  /// 对话框不再出现「网格有占位图标、长按却空白」的不一致。
  Widget _buildFallbackCover(IconData icon) {
    return SizedBox(
      height: 120,
      child: Center(
        child: FushiIcon(
          icon,
          size: 40,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildCover() {
    return FadeInImage(
      placeholder: MemoryImage(kTransparentImage),
      imageErrorBuilder: (_, __, ___) {
        if (widget.item.extraUrl != null) {
          return FadeInImage(
            placeholder: MemoryImage(kTransparentImage),
            imageErrorBuilder: (_, __, ___) => const SizedBox.shrink(),
            image: mediaSource.getDisplayThumbnailFromMediaItem(
              appModel: appModel,
              item: widget.item,
              fallbackUrl: widget.item.extraUrl,
            ),
            fit: BoxFit.contain,
          );
        }
        return const SizedBox.shrink();
      },
      image: mediaSource.getDisplayThumbnailFromMediaItem(
        appModel: appModel,
        item: widget.item,
      ),
      fit: BoxFit.contain,
    );
  }
}

// ---------------------------------------------------------------------------
// Presentation
// ---------------------------------------------------------------------------

/// 条目菜单的三种呈现，共用同一份分段（[_ItemMenuModel]）：
///
/// * [contextMenu]：鼠标右键，抬起的卡片旁边（或指针处）的菜单；
/// * [dialog]：长按 / 键盘 / 手柄，宽屏，居中面板——左边大封面与进度，右边标题、
///   快捷动作、分组卡、删除与主动作；
/// * [sheet]：长按等，窄屏，底部抽屉。
enum MediaItemActionsLayout { sheet, dialog, contextMenu }

/// 告诉 [MediaItemDialogFrame] 当前由哪种容器承载。没有它时按 [dialog] 排版
/// （直接用 [showAppDialog] 弹出的旧调用点与测试）。
class MediaItemActionsHost extends InheritedWidget {
  const MediaItemActionsHost({
    required this.layout,
    required super.child,
    this.pointer = true,
    super.key,
  });

  final MediaItemActionsLayout layout;

  /// [MediaItemActionsLayout.contextMenu] 是鼠标在指针处点开的；false = 长按卡片（触屏、
  /// 键盘、手柄）：行高按手指来，二级菜单在面板内下钻。
  final bool pointer;

  static bool pointerOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MediaItemActionsHost>()
          ?.pointer ??
      true;

  static MediaItemActionsLayout layoutOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MediaItemActionsHost>()
          ?.layout ??
      MediaItemActionsLayout.dialog;

  @override
  bool updateShouldNotify(MediaItemActionsHost oldWidget) =>
      oldWidget.layout != layout || oldWidget.pointer != pointer;
}

/// 全应用唯一的条目菜单入口：书 / 漫画 / 有声书 / 视频 / 游戏 / 合集卡的长按、
/// 右键与键盘 / 手柄长按确认都走这里。
///
/// * [anchor] 非空（鼠标右键的全局坐标）→ 右键菜单：Fushi 外观且知道是哪张卡片
///   （[source]，缺省读 [activeContextMenuSource]）时卡片抬起、周围变糊变暗，菜单摆在
///   卡片旁边；否则在指针处弹出；
/// * 否则（长按、键盘、手柄）窄屏（< [kFushiSheetWideBreakpoint]）→ 底部抽屉；
/// * 否则 → 居中对话框。
///
/// [builder] 返回 [MediaItemDialogPage] / [MediaItemDialogFrame]，三种容器共用
/// 同一份动作清单，各动作的 `Navigator.pop(dialogContext)` 对三种路由都成立。
Future<T?> showMediaItemActions<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Offset? anchor,
  RenderRepaintBoundary? source,
}) {
  // 卡片右键经 [contextMenuInvoker] 同步派发到这里时，按下坐标就在
  // [activeContextMenuAnchor] 里；先 await 再弹的调用方自己在入口处读好传进来。
  final Offset? globalAnchor = anchor ?? activeContextMenuAnchor;
  // 弹出处若可排序（库页 / 合集页的 [LibraryReorderHost]），把入口带进菜单路由，
  // [MediaItemDialogFrame] 据此补一项「排序」。
  final VoidCallback? onStartReorder = libraryReorderEntryOf(context);
  Widget host(MediaItemActionsLayout layout, Widget child) =>
      LibraryReorderScope(
        onStartReorder: onStartReorder,
        child: MediaItemActionsHost(
          layout: layout,
          pointer: globalAnchor != null,
          child: child,
        ),
      );
  // 抬起卡片只归右键菜单；长按 / 键盘 / 手柄走下面的抽屉或面板（BUG-7044）。
  final RenderRepaintBoundary? card = globalAnchor == null
      ? null
      : source ?? activeContextMenuSource;
  final PopupRoute<T>? overCard = card == null || !card.attached
      ? null
      : _ItemMenuStyle.of(context).routeOverCard<T>(
          context,
          card,
          (BuildContext menuContext) =>
              host(MediaItemActionsLayout.contextMenu, builder(menuContext)),
        );
  if (overCard != null) {
    return Navigator.of(context, rootNavigator: true).push<T>(overCard);
  }
  if (globalAnchor != null) {
    final NavigatorState navigator = Navigator.of(context, rootNavigator: true);
    // 锚点留作窗口坐标：由菜单路由在自己所在的 Overlay 里换算
    // （[fushiMenuOverlayLocalPosition]，与 showFushiMenu 同一份实现，BUG-781）。
    return navigator.push<T>(
      _MediaItemContextMenuRoute<T>(
        globalAnchor: globalAnchor,
        context: context,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        barrierLabel: MaterialLocalizations.of(
          context,
        ).modalBarrierDismissLabel,
        builder: (BuildContext menuContext) =>
            host(MediaItemActionsLayout.contextMenu, builder(menuContext)),
      ),
    );
  }
  final bool narrow =
      MediaQuery.sizeOf(context).width < kFushiSheetWideBreakpoint;
  if (narrow) {
    return adaptiveModalSheet<T>(
      context: context,
      builder: (BuildContext sheetContext) =>
          host(MediaItemActionsLayout.sheet, builder(sheetContext)),
    );
  }
  return showAppDialog<T>(
    context: context,
    builder: (BuildContext dialogContext) =>
        host(MediaItemActionsLayout.dialog, builder(dialogContext)),
  );
}

/// 多选态下右键 / 长按的批量菜单（#4b）：头部写「已选 N 项」，只列当前选中集
/// 能做的批量动作（与底部批量操作栏同一份 [BatchAction] 定义），删除类排进
/// 危险段。走与单条菜单同一套容器（右键在指针处 / 手机底部面板）。
Future<void> showBatchItemActions({
  required BuildContext context,
  required int selectedCount,
  required List<BatchAction> actions,
  Offset? anchor,
}) => showMediaItemActions<void>(
  context: context,
  anchor: anchor,
  builder: (BuildContext menuContext) {
    VoidCallback closeThen(VoidCallback action) => () {
      Navigator.pop(menuContext);
      action();
    };
    return MediaItemDialogFrame(
      title: t.batch_selected_count(n: selectedCount),
      showLaunchAction: false,
      listActions: <DialogListAction>[
        for (final BatchAction action in actions)
          if (action.enabled && !action.destructive)
            DialogListAction(
              label: action.label,
              icon: action.icon,
              // 批量动作不多，全部平铺（不进「更多」）。
              slot: ItemMenuSlot.organize,
              onPressed: closeThen(action.onPressed),
            ),
      ],
      dangerActions: <DialogDangerAction>[
        for (final BatchAction action in actions)
          if (action.enabled && action.destructive)
            DialogDangerAction(
              label: action.label,
              icon: action.icon,
              onPressed: closeThen(action.onPressed),
            ),
      ],
    );
  },
);

// ---------------------------------------------------------------------------
// Dialog frame (pure layout, testable in isolation)
// ---------------------------------------------------------------------------

/// 书、漫画、有声书、视频、游戏与合集共用的条目菜单：只装数据，排法由承载容器
/// （[MediaItemActionsHost]）决定，三种形态见 [MediaItemActionsLayout]。
///
/// 动作在三种形态里分段与次序相同（[_ItemMenuModel]）。菜单行不画副文字、没有整条
/// 主色底；主色只给主动作（「继续阅读」一类）和图标。
///
/// 不是 `@visibleForTesting`：视频卡、游戏卡与合集的菜单在生产直接用本骨架。
class MediaItemDialogFrame extends StatelessWidget {
  const MediaItemDialogFrame({
    required this.title,
    this.cover,
    this.author,
    this.showLaunchAction = true,
    this.launchLabel,
    this.onLaunch,
    this.quickActions = const [],
    this.listActions = const [],
    this.dangerActions = const [],
    this.coverBackdrop,
    this.coverMaterial,
    this.nsfw,
    this.progressLabel,
    this.progress,
    this.progressDetail,
    this.launchInMenu = true,
    super.key,
  });

  /// 进度文字（「读到 9%」「继续看第 3 集」「在玩」）。右键菜单里它写在标题下，
  /// null 时退回 [author]。
  final String? progressLabel;

  /// 0–1 的进度，面板与抽屉据此画进度条；null = 没有可画的进度。
  final double? progress;

  /// 进度条右上角的补充（「第 17 / 186 页」）；没有真实数据就是 null。
  final String? progressDetail;

  /// 右键菜单里也放主动作。点卡片就是同一件事的条目传 false：菜单旁边就是那张卡，
  /// 再放一个是重复入口；面板与抽屉盖住了卡片，照常放。
  final bool launchInMenu;

  /// 封面 widget（调用方自己负责 `BoxFit.contain` 与解码失败兜底）。本骨架把它
  /// 放进按宽高比定尺寸的封面卡里，所以 contain 恰好铺满、不留边。
  final Widget? cover;

  /// 条目的 NSFW 宿主（拍板台 w04vrhUAaX）：它是 NSFW 且「模糊 NSFW 封面」开着时
  /// 头部封面与库页卡一样打模糊——长按菜单是标 NSFW 的入口，不能在这里露原图。
  /// null = 不可标的条目（远端 / 词典历史等），封面原样。
  final MediaNsfwTarget? nsfw;

  /// 封面图源：只用来探测封面宽高比（横版视频封面与竖版书封排法不同）。
  ///
  /// 只收图源、不复用 [cover] widget：后者可能带 key / GlobalKey，画两遍会撞
  /// key。解码按 [_aspectDecodeWidth] 降采样，宽高比只差不到 1%。为 null 时
  /// 封面卡按默认竖版比例。
  final ImageProvider? coverBackdrop;

  /// 封面卡的条目材质（库页定版，用户 2026-10-26：长按菜单封面与库页同一套
  /// 材质）：由调用方按条目域给——书 / 漫画 [ShelfCoverMaterial.glossyBook]、
  /// 视频 [ShelfCoverMaterial.glossyPoster]、游戏 [ShelfCoverMaterial.gameCase]。
  /// null = 旧封面卡（圆角 + 投影）；墨水屏下材质自动退回描边框。
  final ShelfCoverMaterial? coverMaterial;
  final String title;
  final String? author;
  final bool showLaunchAction;
  final String? launchLabel;
  final VoidCallback? onLaunch;
  final List<DialogQuickAction> quickActions;
  final List<DialogListAction> listActions;
  final List<DialogDangerAction> dangerActions;

  /// 宽高比探测的解码宽度（像素）。
  static const int _aspectDecodeWidth = 64;

  /// 面板宽度：有封面时左右两栏，没有封面时只有右边那一栏。
  static const double _panelMaxWidth = 860;
  static const double _panelNoCoverMaxWidth = 560;

  /// 材质封面宽不超过它时走 [ShelfCoverDensity.compact]（菜单与抽屉的
  /// 小书头），更宽的（面板的大封面）走完整材质。
  static const double _compactCoverMaxWidth = 104;

  /// 宽高比尚未解析时的默认比例：书封最常见的 2:3。
  static const double _defaultPortraitAspect = 2 / 3;

  /// 快捷动作一排最多几个；多出来的 [ItemMenuSlot.primary] 动作收进「更多」。
  static const int primaryMax = 3;

  /// 「整理」一段最多几行（含「编辑信息 ›」「排序 ›」两个簇行），多出来的收进
  /// 「更多」——1280×720 窗口里菜单不出滚动条（#4b 验收）。
  static const int organizeMaxRows = 4;

  static ImageProvider? _downsampled(ImageProvider? source) {
    if (source == null) return null;
    return redecodedImage(source, width: _aspectDecodeWidth);
  }

  bool get _hasLaunch =>
      showLaunchAction && launchLabel != null && onLaunch != null;

  bool get _hasProgress => progress != null || (progressLabel ?? '').isNotEmpty;

  /// 菜单从可排序的库页 / 合集页弹出时补上的「排序」（见 [LibraryReorderScope]）：
  /// 关菜单后进入该页的排序模式。
  ///
  /// 返回的是**只供本次 build 取数的值对象**，不挂进 widget 树：此前把补好动作的
  /// 骨架当子 widget 再包一层，树里就有两个 [MediaItemDialogFrame]（外层还把自己的
  /// [key] 原样传给内层，带 GlobalKey 的调用方会撞 key），按类型找骨架的调用方与
  /// 测试全部失配。
  MediaItemDialogFrame _withReorderAction(
    BuildContext context,
    VoidCallback onStartReorder,
  ) => MediaItemDialogFrame(
    title: title,
    cover: cover,
    author: author,
    showLaunchAction: showLaunchAction,
    launchLabel: launchLabel,
    onLaunch: onLaunch,
    quickActions: quickActions,
    listActions: <DialogListAction>[
      ...listActions,
      DialogListAction(
        label: t.library_reorder_action,
        icon: FushiIcons.swapVert,
        slot: ItemMenuSlot.sort,
        onPressed: () {
          Navigator.pop(context);
          onStartReorder();
        },
      ),
    ],
    dangerActions: dangerActions,
    coverBackdrop: coverBackdrop,
    coverMaterial: coverMaterial,
    nsfw: nsfw,
    progressLabel: progressLabel,
    progress: progress,
    progressDetail: progressDetail,
    launchInMenu: launchInMenu,
  );

  @override
  Widget build(BuildContext context) {
    final VoidCallback? onStartReorder = libraryReorderEntryOf(context);
    final MediaItemDialogFrame frame = onStartReorder == null
        ? this
        : _withReorderAction(context, onStartReorder);
    return frame._buildLayout(context);
  }

  /// 按 [MediaItemActionsHost] 给的容器形态排版（右键菜单 / 抽屉 / 对话框）。
  Widget _buildLayout(BuildContext context) {
    final MediaItemActionsLayout layout = MediaItemActionsHost.layoutOf(
      context,
    );
    final ImageProvider? decoded = _downsampled(coverBackdrop);
    Widget resolve(Widget Function(double? aspect) build) =>
        _CoverAspectResolver(
          image: decoded,
          builder: (BuildContext context, double? aspect) => build(aspect),
        );
    switch (layout) {
      case MediaItemActionsLayout.contextMenu:
        return resolve(
          (double? aspect) => FushiSkinSwitch(
            apple: (_) => _AppleItemMenu(frame: this, aspect: aspect),
            material: (_) => _ItemMenuPanel(
              frame: this,
              aspect: aspect,
              // 旁边放不下二级菜单（手机、窄窗口）时同样在面板内下钻，不压住主菜单。
              flyout:
                  MediaItemActionsHost.pointerOf(context) &&
                  MediaQuery.sizeOf(context).width >=
                      _ItemMenuPanel.flyoutMinWidth,
              form: _ItemMenuForm.menu,
            ),
          ),
        );
      case MediaItemActionsLayout.sheet:
        return resolve(
          (double? aspect) => SafeArea(
            top: false,
            child: _ItemMenuPanel(
              frame: this,
              aspect: aspect,
              flyout: false,
              form: _ItemMenuForm.sheet,
            ),
          ),
        );
      case MediaItemActionsLayout.dialog:
        return FushiDialogFrame(
          maxWidth: cover == null ? _panelNoCoverMaxWidth : _panelMaxWidth,
          // 内容比对话框惯常的高度上限高一点时用掉窗口里空着的地方，不为几个像素
          // 滚动、把底部的主动作切在边上；窗口真矮时照旧滚动。
          maxHeightFactor: 0.94,
          child: resolve(
            (double? aspect) => _ItemMenuPanel(
              frame: this,
              aspect: aspect,
              flyout: false,
              form: _ItemMenuForm.panel,
            ),
          ),
        );
    }
  }

  // -- shared pieces -----------------------------------------------------------

  /// 封面卡：按 [aspect] 定尺寸（宽不超过 [maxWidth]、高不超过 [maxHeight]），
  /// 整幅可见不裁切。MD3 圆角 [radius] + 投影；Apple 两层柔和阴影；给了
  /// [coverMaterial] 时改走库页材质框（[ShelfCoverFrame]）。
  Widget _buildCoverCard(
    BuildContext context, {
    required double? aspect,
    required double maxWidth,
    required double maxHeight,
    double radius = 12,
  }) {
    final _ItemCoverStyle coverStyle = _ItemCoverStyle.of(context);
    final Color fill = coverStyle.fill;
    final ShelfCoverMaterial? material = coverMaterial;
    // 无材质旧卡的圆角（材质封面的外形归 [ShelfCoverShape]）。
    final BorderRadius borderRadius = BorderRadius.all(Radius.circular(radius));
    // 前景封面只画这一次（材质 / 旧卡共用）：外层再决定材质框还是圆角投影卡。
    // 材质封面按材质外形裁（Cupertino 专辑是连续曲率），与外层材质框重合。
    final Widget coverImage = cover!;
    final Widget clipped = material == null
        ? ClipRRect(
            borderRadius: borderRadius,
            clipBehavior: Clip.antiAlias,
            child: coverImage,
          )
        : ShelfCoverShape.of(context, material).clip(child: coverImage);
    // NSFW 条目（拍板台 w04vrhUAaX）：前景封面按「模糊 NSFW 封面」打模糊。
    final Widget front = switch (nsfw) {
      final MediaNsfwTarget target => MediaNsfwCover(
        target: target,
        child: clipped,
      ),
      null => clipped,
    };
    final Widget card;
    if (material != null) {
      // 材质封面：外轮廓 / 投影 / 光泽全归 [ShelfCoverFrame]，不再叠本卡的
      // 圆角与投影。宽不超过 [_compactCoverMaxWidth] 的小头像（宫格书头、右键
      // 菜单书头）走简化档：只有圆角 + 内描边 + 轻光泽。
      card = ShelfCoverMaterialScope(
        material: material,
        child: ShelfCoverFrame(
          backgroundColor: fill,
          density: maxWidth <= _compactCoverMaxWidth
              ? ShelfCoverDensity.compact
              : ShelfCoverDensity.regular,
          child: front,
        ),
      );
    } else {
      final List<BoxShadow>? shadows = coverStyle.shadows;
      card = DecoratedBox(
        decoration: BoxDecoration(
          color: fill,
          borderRadius: borderRadius,
          boxShadow: shadows,
        ),
        child: front,
      );
    }
    final double ratio = aspect ?? _defaultPortraitAspect;
    double width = maxWidth;
    double height = width / ratio;
    if (height > maxHeight) {
      height = maxHeight;
      width = height * ratio;
    }
    return SizedBox(width: width, height: height, child: card);
  }
}

// ---------------------------------------------------------------------------
// E: desktop right-click context menu
// ---------------------------------------------------------------------------

class _MediaItemContextMenuRoute<T> extends FushiAnchoredMenuRoute<T> {
  _MediaItemContextMenuRoute({
    required super.context,
    required this.globalAnchor,
    required this.builder,
    required this.themes,
    required this.barrierLabel,
  }) : super(materialOpen: FushiMotion.short, materialClose: FushiMotion.micro);

  /// 窗口坐标；换算到本路由 Overlay 的本地坐标见 [fushiMenuOverlayLocalPosition]。
  final Offset globalAnchor;
  final WidgetBuilder builder;
  final CapturedThemes themes;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return themes.wrap(
      Builder(
        builder: (BuildContext context) => CustomSingleChildLayout(
          delegate: _ContextMenuLayout(
            anchor: fushiMenuOverlayLocalPosition(context, globalAnchor),
            padding: MediaQuery.paddingOf(context),
          ),
          child: builder(context),
        ),
      ),
    );
  }

  @override
  Widget buildMaterialTransitions(
    BuildContext context,
    Animation<double> animation,
    Widget child,
  ) {
    final Animation<double> curved = CurvedAnimation(
      parent: animation,
      curve: FushiMotion.enter,
      reverseCurve: FushiMotion.exit,
    );
    final Animation<double> scale = Tween<double>(
      begin: 0.92,
      end: 1,
    ).animate(curved);
    // [child] 是铺满 Overlay 的整页（菜单由 [_ContextMenuLayout] 定位在其中），
    // 缩放原点必须是指针本身：菜单的某个角就贴在指针上，绕指针缩放 = 从那个角
    // 长出来。原点若取整页的 topLeft（屏幕左上角），进场时整块菜单会从屏幕左上
    // 方向朝指针滑过来，指针越靠右下滑得越远，看起来像从侧边弹出。
    return FadeTransition(
      opacity: curved,
      child: AnimatedBuilder(
        animation: scale,
        child: child,
        builder: (BuildContext context, Widget? child) => Transform.scale(
          scale: scale.value,
          alignment: Alignment.topLeft,
          origin: fushiMenuOverlayLocalPosition(context, globalAnchor),
          child: child,
        ),
      ),
    );
  }
}

/// 手上有卡片画面时，它的菜单怎么出。Apple 与墨水屏没有单独的出法（返回 null，照常用
/// 指针处的菜单或面板），Fushi 外观把卡片抬起来（[_LiftedItemMenuStyle]）。
class _ItemMenuStyle implements FushiSkinStyle {
  const _ItemMenuStyle();

  static _ItemMenuStyle of(BuildContext context) =>
      fushiStyleBySkin<_ItemMenuStyle>(
        context,
        material: () => const _LiftedItemMenuStyle(),
        apple: () => const _ItemMenuStyle(),
      );

  PopupRoute<T>? routeOverCard<T>(
    BuildContext context,
    RenderRepaintBoundary card,
    WidgetBuilder builder,
  ) => null;
}

class _LiftedItemMenuStyle extends _ItemMenuStyle {
  const _LiftedItemMenuStyle();

  @override
  PopupRoute<T> routeOverCard<T>(
    BuildContext context,
    RenderRepaintBoundary card,
    WidgetBuilder builder,
  ) => _LiftedItemMenuRoute<T>(
    source: card,
    backdrop: !isEinkTheme(context),
    pixelRatio: MediaQuery.devicePixelRatioOf(context),
    themes: InheritedTheme.capture(
      from: context,
      to: Navigator.of(context, rootNavigator: true).context,
    ),
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    builder: builder,
  );
}

/// 右键一张卡片（Fushi 外观；mochi 的 MochiContextMenu，Apache-2.0）：卡片的画面抬到
/// 遮罩上面、弹到 102%，周围变糊变暗，菜单在它旁边，不盖住它。墨水屏摆放相同，但不
/// 模糊、不变暗、不放大（[backdrop] = false）：整屏灰阶会留残影。
class _LiftedItemMenuRoute<T> extends PopupRoute<T> {
  _LiftedItemMenuRoute({
    required RenderRepaintBoundary source,
    required double pixelRatio,
    required this.backdrop,
    required this.themes,
    required this.barrierLabel,
    required this.builder,
  }) : _source = source,
       _pixelRatio = pixelRatio,
       _rect = fushiGlobalRectOf(source);

  final RenderRepaintBoundary _source;
  final double _pixelRatio;

  /// 卡片在窗口坐标里的位置。
  final Rect _rect;

  /// 卡片的画面。右键按下常常刚让卡片换了悬停 / 按压态、还没重画，所以等菜单的第一帧
  /// 画完再取；那一帧遮罩还是全透明的，底下就是卡片自己，看不出换手。
  final ValueNotifier<ui.Image?> _picture = ValueNotifier<ui.Image?>(null);
  bool _disposed = false;
  final bool backdrop;
  final CapturedThemes themes;
  final WidgetBuilder builder;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration =>
      fushiRouteMotionDuration(this, FushiMotion.medium);

  @override
  Duration get reverseTransitionDuration =>
      fushiRouteMotionDuration(this, FushiMotion.short);

  @override
  void install() {
    super.install();
    if (!backdrop) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !_source.attached) return;
      _picture.value = _source.toImageSync(pixelRatio: _pixelRatio);
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _picture.value?.dispose();
    _picture.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(
    Builder(
      builder: (BuildContext context) {
        final Rect rect = Rect.fromPoints(
          fushiMenuOverlayLocalPosition(context, _rect.topLeft),
          fushiMenuOverlayLocalPosition(context, _rect.bottomRight),
        );
        final bool dark = Theme.of(context).brightness == Brightness.dark;
        final Animation<double> fade = animation.drive(
          CurveTween(curve: FushiMotion.enter),
        );
        return Stack(
          children: <Widget>[
            if (backdrop) ...<Widget>[
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: fade,
                    builder: (BuildContext context, Widget? _) =>
                        BackdropFilter(
                          filter: ui.ImageFilter.blur(
                            sigmaX: _blur * fade.value,
                            sigmaY: _blur * fade.value,
                            tileMode: TileMode.clamp,
                          ),
                          child: ColoredBox(
                            color: Colors.black.withValues(
                              alpha: (dark ? 0.5 : 0.3) * fade.value,
                            ),
                          ),
                        ),
                  ),
                ),
              ),
              Positioned.fromRect(
                rect: rect,
                child: IgnorePointer(
                  child: ScaleTransition(
                    scale: animation.drive(
                      Tween<double>(
                        begin: 0.96,
                        end: 1.02,
                      ).chain(CurveTween(curve: FushiMotion.release)),
                    ),
                    child: ValueListenableBuilder<ui.Image?>(
                      valueListenable: _picture,
                      builder: (BuildContext _, ui.Image? picture, Widget? _) =>
                          RawImage(image: picture, fit: BoxFit.fill),
                    ),
                  ),
                ),
              ),
            ],
            Positioned.fill(
              child: CustomSingleChildLayout(
                delegate: FushiMenuPlacementLayout(
                  trigger: rect.inflate(_lift),
                  width: _ItemMenuPanel.width,
                  padding: MediaQuery.paddingOf(context) + _margin,
                  preferWhole: true,
                ),
                child: FadeTransition(
                  opacity: fade,
                  child: ScaleTransition(
                    scale: fade.drive(Tween<double>(begin: 0.92, end: 1)),
                    child: builder(context),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  static const double _blur = 11;

  /// 抬起后卡片四边多出来的那一点，菜单从它外面算间距。
  static const double _lift = 2;
  static const EdgeInsets _margin = EdgeInsets.all(8);
}

/// 让菜单的一个角贴在指针上（桌面右键菜单惯例）：横向默认向右展开、右侧放不下
/// 翻到左侧；纵向默认向下展开、下方放不下翻到上方。两侧都放不下时取空间大的
/// 一侧，并把菜单限高到那一侧的空间（面板自带滚动）——而不是整块夹到屏幕顶 /
/// 底，那样菜单会横跨指针、没有任何一个角在指针处。
class _ContextMenuLayout extends SingleChildLayoutDelegate {
  const _ContextMenuLayout({required this.anchor, required this.padding});

  final Offset anchor;
  final EdgeInsets padding;

  static const double _margin = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final Size size = constraints.biggest;
    final double left = padding.left + _margin;
    final double top = padding.top + _margin;
    final double right = size.width - padding.right - _margin;
    final double bottom = size.height - padding.bottom - _margin;
    // 只给指针两侧中较大的那一侧：菜单无论怎么翻，都能完整落在那一侧。
    return BoxConstraints(
      maxWidth: math.max(0, math.max(right - anchor.dx, anchor.dx - left)),
      maxHeight: math.max(0, math.max(bottom - anchor.dy, anchor.dy - top)),
    );
  }

  /// 一维上选展开方向：正向（右 / 下）放得下就正向，否则反向放得下就反向，
  /// 都放不下取空间大的一侧（[getConstraintsForChild] 已按它限过尺寸）。
  static double _place(double anchor, double extent, double min, double max) {
    if (anchor + extent <= max) return anchor;
    if (anchor - extent >= min) return anchor - extent;
    return max - anchor >= anchor - min ? anchor : anchor - extent;
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final double left = padding.left + _margin;
    final double top = padding.top + _margin;
    final double right = size.width - padding.right - _margin;
    final double bottom = size.height - padding.bottom - _margin;
    double x = _place(anchor.dx, childSize.width, left, right);
    double y = _place(anchor.dy, childSize.height, top, bottom);
    // 指针本身落在安全区外（刘海 / 边距里右键）时的兜底。
    x = x.clamp(left, math.max(left, right - childSize.width));
    y = y.clamp(top, math.max(top, bottom - childSize.height));
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_ContextMenuLayout oldDelegate) =>
      anchor != oldDelegate.anchor || padding != oldDelegate.padding;
}

class _MenuDivider extends StatelessWidget {
  const _MenuDivider({this.vertical = 6, this.start = 12});

  final double vertical;

  /// 左侧缩进；卡片里的分隔线从文字左缘开始。
  final double start;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsetsDirectional.fromSTEB(start, vertical, 12, vertical),
    child: SizedBox(
      height: fushiHairline(context),
      child: ColoredBox(color: FushiRoleColors.of(context).separator),
    ),
  );
}

/// 此刻不可用的删除类动作：灰掉、不可点、不进焦点链，第二行写明原因
/// （[DialogDangerAction.disabledReason]）。两套设计系统共用——灰色语义一致。
class _ContextMenuDisabledRow extends StatelessWidget {
  const _ContextMenuDisabledRow({required this.action});

  final DialogDangerAction action;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color disabled = theme.colorScheme.onSurface.withValues(alpha: 0.38);
    return Semantics(
      enabled: false,
      button: true,
      label: action.label,
      hint: action.disabledReason,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: _ItemMenuRowStyle.of(context).minHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              FushiIcon(action.icon, size: 20, color: disabled),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      action.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: (theme.textTheme.bodyMedium ?? const TextStyle())
                          .copyWith(color: disabled),
                    ),
                    _DangerActionDisabledNote(action: action),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 解析 [image] 的宽高比交给 [builder]；未解析完 / 解析失败 / 无图源时给 null。
///
/// 封面卡要在第一帧就按真实比例定尺寸才不会留 letterbox，而 [cover] 是调用方
/// 给的不透明 widget、量不到图片本身。这里直接监听图源（与模糊垫底同一个降采样
/// provider，ImageCache 命中后同步回调，不额外解码）。
class _CoverAspectResolver extends StatefulWidget {
  const _CoverAspectResolver({required this.image, required this.builder});

  final ImageProvider? image;
  final Widget Function(BuildContext context, double? aspect) builder;

  @override
  State<_CoverAspectResolver> createState() => _CoverAspectResolverState();
}

class _CoverAspectResolverState extends State<_CoverAspectResolver>
    with StateResourceScope<_CoverAspectResolver> {
  ImageStream? _stream;
  late final ImageStreamListener _listener = ImageStreamListener(
    _onImage,
    onError: (Object _, StackTrace? __) {},
  );
  double? _aspect;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(_CoverAspectResolver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) {
      _aspect = null;
      _resolve();
    }
  }

  void _resolve() {
    final ImageProvider? image = widget.image;
    if (image == null) {
      // 空撤销顶掉旧槽位（旧流的监听随之摘掉）。
      releaseSlot(#stream);
      _stream = null;
      return;
    }
    final ImageStream stream = image.resolve(
      createLocalImageConfiguration(context),
    );
    if (stream.key == _stream?.key) return;
    _stream = stream;
    stream.addListener(_listener);
    onTeardown(() => stream.removeListener(_listener), slot: #stream);
  }

  void _onImage(ImageInfo info, bool synchronousCall) {
    final int width = info.image.width;
    final int height = info.image.height;
    info.dispose();
    if (width <= 0 || height <= 0) return;
    final double aspect = width / height;
    if (aspect == _aspect) return;
    if (synchronousCall) {
      _aspect = aspect;
    } else if (mounted) {
      setState(() => _aspect = aspect);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _aspect);
}

/// 菜单封面卡（无材质旧卡）的样式契约：占位底与投影。M3E overlay 底 + 14 模糊
/// 投影（墨水屏无投影）；Apple secondaryFill 底 + 更散更柔的下沉投影（深色更重）。
@immutable
class _ItemCoverStyle implements FushiSkinStyle {
  const _ItemCoverStyle({required this.fill, required this.shadows});

  factory _ItemCoverStyle.of(BuildContext context) =>
      fushiStyleBySkin<_ItemCoverStyle>(
        context,
        material: () => _ItemCoverStyle(
          fill: FushiDesignTokens.of(context).surfaces.overlay,
          shadows: isEinkTheme(context)
              ? null
              : <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.28),
                    blurRadius: 14,
                    offset: const Offset(0, 5),
                  ),
                ],
        ),
        apple: () {
          final bool dark =
              Theme.of(context).colorScheme.brightness == Brightness.dark;
          return _ItemCoverStyle(
            fill: appleColorsOf(context).secondaryFill,
            shadows: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? 0.45 : 0.18),
                blurRadius: 24,
                spreadRadius: -4,
                offset: const Offset(0, 10),
              ),
            ],
          );
        },
      );

  final Color fill;

  /// null = 不投影。
  final List<BoxShadow>? shadows;
}
