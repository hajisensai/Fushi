import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/onboarding/recommended_pack_discard.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// 老用户磁盘上遗留的推荐包的**全局**常驻迷你条，挂在首页 shell 的内容区底部
/// （`home_page.dart` 的 `_bodyWithMiniBar`，移动底栏 / 桌面 rail / macOS 三套布局
/// 共用），与「正在听书」迷你条并列。
///
/// 推荐包已下线（拍板 pr5087-minibar-import）：不再下载、续传或导入，这条只剩一个
/// 动作——删除已下载的推荐包（半截或完整都一样），外加收起（×，本次会话内）。盘上
/// 没有遗留文件时不渲染（[SizedBox]，不占布局）。读 [RecommendedPackDownloadController]，
/// 不自建任何状态。
class RecommendedPackDownloadMiniBar extends ConsumerWidget {
  const RecommendedPackDownloadMiniBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppModel appModel = ref.watch(appProvider.notifier);
    final RecommendedPackDownloadController controller =
        appModel.recommendedPackDownloadController;
    return RecommendedPackDownloadMiniBarView(
      controller: controller,
      onDelete: () =>
          unawaited(confirmAndDeleteRecommendedPack(context, controller)),
    );
  }
}

/// [RecommendedPackDownloadMiniBar] 的无 provider 依赖版本：controller 与删除回调从
/// 外面传进来，widget 测试因此不必先立起一个真 [AppModel]。
class RecommendedPackDownloadMiniBarView extends StatelessWidget {
  const RecommendedPackDownloadMiniBarView({
    required this.controller,
    required this.onDelete,
    super.key,
  });

  final RecommendedPackDownloadController controller;

  /// 删除遗留的推荐包（确认后删整个包目录）。删几 GB 要用户在确认框里按，
  /// controller 只提供原语。
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        controller.stage,
        controller.receivedBytes,
        controller.error,
        controller.isDeleting,
        controller.miniBarDismissed,
      ]),
      builder: (BuildContext context, _) {
        final bool visible =
            controller.isActive && !controller.miniBarDismissed.value;
        // 出现 / 收起走 M3E 弹簧：占位高度弹簧展开 / 收拢，条本身挂载时淡入上移
        // 一次（不是一帧跳出来把上方正文顶走）。收起时条立即卸载（测试与无障碍
        // 读到的就是「已收起」），只剩空位弹簧收拢。墨水屏 / 减弱动态效果下时长
        // 归零，瞬间到位。
        final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
        return FushiAnimatedSize(
          duration: spring.duration,
          curve: spring.curve,
          alignment: Alignment.bottomCenter,
          child: visible
              ? FushiStaggeredEntrance(index: 0, child: _buildBar(context))
              : const SizedBox(width: double.infinity),
        );
      },
    );
  }

  Widget _buildBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    // eink：overlay 面层塌成页面底色，这条状态带与上方 tab 正文连成一片；
    // 顶上描一条线把它切出来。
    final bool eink = isEinkTheme(context);
    final _MiniBarStyle style = _MiniBarStyle.of(context);
    final Widget body = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: style.rowPadding.horizontal / 2,
            vertical: style.rowPadding.vertical / 2,
          ),
          child: Row(
            children: <Widget>[
              style.leading(
                _icon,
                plainColor: tokens.surfaces.onVariant,
                shape: _failure == null
                    ? FushiLeadingShape.cookie
                    : FushiLeadingShape.circle,
                tone: _failure != null
                    ? FushiCardTone.error
                    : controller.stage.value ==
                          RecommendedPackDownloadStage.paused
                    ? FushiCardTone.tertiary
                    : FushiCardTone.primary,
              ),
              SizedBox(width: style.leadingGap),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      _title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.titleSmallEmphasized,
                    ),
                    Text(
                      _subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall.tabular.copyWith(
                        color: _failure == null
                            ? tokens.surfaces.onVariant
                            : scheme.error,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ..._actions,
              // 收起**从不**动下载本身：这是「不想看」，不是「不想下」。
              FushiIconButtonControl(
                icon: const FushiIcon(FushiIcons.close),
                tooltip: t.onboarding_pack_mini_bar_hide,
                onPressed: controller.dismissMiniBar,
              ),
            ],
          ),
        ),
      ],
    );
    // 外形三态：墨水屏贴边整条 + 顶线；Apple 离边 14 的浮动玻璃胶囊（导航与控件
    // 层）；M3E 离边 12 的浮动大圆角卡（surfaceContainerHigh、圆角 28、level2 投影）。
    return FushiSkinSwitch(
      apple: (BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
        child: GlassContainer(
          useOwnLayer: true,
          quality: fushiGlassQuality(context, prominent: true),
          // 与正在听书迷你条同一档：浮在内容上的大块条用无色 bar 玻璃，
          // 不是带灰填充的常规玻璃。
          settings: fushiClearGlassSettings(context, bar: true),
          shape: const LiquidRoundedSuperellipse(borderRadius: 28),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: body,
          ),
        ),
      ),
      material: (BuildContext context) => eink
          ? Material(
              color: tokens.surfaces.overlay,
              shape: Border(top: BorderSide(color: tokens.surfaces.outline)),
              child: body,
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Material(
                color: scheme.surfaceContainerHigh,
                surfaceTintColor: Colors.transparent,
                shadowColor: scheme.shadow,
                elevation: 3,
                shape: const RoundedRectangleBorder(
                  borderRadius: FushiM3eShape.containerLargeRadius,
                ),
                clipBehavior: Clip.antiAlias,
                child: body,
              ),
            ),
    );
  }

  String? get _failure => controller.error.value;

  IconData get _icon =>
      controller.stage.value == RecommendedPackDownloadStage.paused
      ? FushiIcons.pause
      : FushiIcons.downloadDone;

  String get _title {
    if (controller.isDeleting.value) return t.onboarding_pack_discard_running;
    return controller.stage.value == RecommendedPackDownloadStage.paused
        ? t.onboarding_pack_status_paused
        : t.onboarding_pack_status_ready;
  }

  /// 失败原因优先；否则半截包报占用字节，完整包报「已下线、删了释放空间」。
  String get _subtitle {
    final String? failure = _failure;
    if (failure != null) return failure;
    if (controller.stage.value == RecommendedPackDownloadStage.paused) {
      return FushiByteFormat.bytes(controller.receivedBytes.value);
    }
    return t.onboarding_pack_leftover_hint;
  }

  /// 唯一的动作：删除。半截与完整两态一样（误触代价是重下几 GB，所以点下去先过
  /// 确认框，见 `confirmAndDeleteRecommendedPack`）。
  List<Widget> get _actions => <Widget>[
    FushiTextButton(
      onPressed: controller.isDeleting.value ? null : onDelete,
      child: Text(t.onboarding_pack_delete_action),
    ),
  ];
}

/// 迷你条的条内排版契约。扁平排版（Apple 浮动玻璃胶囊里、墨水屏贴边整条里）：
/// 素图标、紧凑行距；卡内排版（M3E 浮动卡）：色调图标、卡片内边距。
@immutable
class _MiniBarStyle implements FushiSkinStyle {
  const _MiniBarStyle({
    required bool flat,
    required this.rowPadding,
    required this.leadingGap,
  }) : _flat = flat;

  factory _MiniBarStyle.of(BuildContext context) =>
      fushiStyleBySkin<_MiniBarStyle>(
        context,
        material: () {
          if (isEinkTheme(context)) return _MiniBarStyle._flatStyle;
          final FushiSpacingTokens spacing = FushiDesignTokens.of(
            context,
          ).spacing;
          return _MiniBarStyle(
            flat: false,
            rowPadding: EdgeInsets.symmetric(
              horizontal: spacing.card,
              vertical: spacing.gap,
            ),
            leadingGap: spacing.card,
          );
        },
        apple: () => _MiniBarStyle._flatStyle,
      );

  static const _MiniBarStyle _flatStyle = _MiniBarStyle(
    flat: true,
    rowPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    leadingGap: 10,
  );

  /// 扁平排版：行首素图标（否则行首色调图标）。只在契约内部决定排版，调用方经
  /// [leading] 取结果。
  final bool _flat;

  /// 行首图标：扁平排版是 [plainColor] 素图标，卡内排版是 [shape] / [tone] 的
  /// 色调图标。
  Widget leading(
    IconData icon, {
    required Color plainColor,
    required FushiLeadingShape shape,
    required FushiCardTone tone,
  }) => _flat
      ? FushiIcon(icon, color: plainColor)
      : FushiListLeadingIcon(icon, shape: shape, tone: tone);

  /// 内容行的内边距。
  final EdgeInsets rowPadding;

  /// 行首图标与文字的间距。
  final double leadingGap;
}
