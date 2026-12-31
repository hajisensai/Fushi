import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show
        BaseAnkiRepository,
        AnkiNoteHandle,
        AnkiOpenWordOutcome,
        MiningRequestOverrides;
import 'package:flutter/services.dart' show KeyDownEvent, KeyEvent;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/anki/popup_mining_settings.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/mining/popup_mine_task.dart';
import 'package:fushi/src/dictionary/dictionary_file_health.dart';
import 'package:fushi/src/media/video/underlay_composition.dart'
    show UnderlayInputRegion;
import 'package:fushi_engine/dictionary/effective_lookup_size.dart'
    show
        kLookupPopupDefaultHeight,
        kLookupPopupDefaultWidth,
        kLookupPopupMinHeight,
        kLookupPopupMinWidth;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart'
    show CrossAppAudioSnapshot;
import 'package:fushi/src/models/popup_header_buttons.dart'
    show kPopupTocSearchFeatureEnabled;
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_realm.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_mining_target.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_resource_source.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_presentation.dart'
    show DictionaryBrowseBridge;
import 'package:fushi/src/pages/implementations/dictionary_popup_layout_view.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/reader/fushi_layout_runtime.dart';
import 'package:fushi/src/reader/popup_swipe_close_script.dart'
    show PopupSelectionChangedNotification;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show dispatchClaimedMouseAction;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/lookup/lookup_refine.dart';
import 'package:fushi/src/lookup/swipe_dismiss_wrapper.dart';
import 'package:fushi/src/utils/misc/swipe_dismiss_threshold.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
// BUG-2953：根 Overlay 查词浮层的自带导航层；宿主经本文件取用，故此处 re-export。
export 'package:fushi/src/lookup/lookup_overlay_navigator.dart'
    show LookupOverlayNavigator;
// 占位单例的 canonical 声明已收口到 dictionary_popup_controller.dart（controller
// 内部 seed/复位也用它，必须同一对象）；此处 re-export 维持既有宿主 import 不变。
export 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart'
    show kPopupSearchingPlaceholderResult;

Rect calcPopupPosition({
  required Rect selectionRect,
  required Size screen,
  double padding = 6.0,
  double maxWidth = kLookupPopupDefaultWidth,
  // 默认与单一真相源（kLookupPopupDefaultWidth/Height）对齐；两个真实调用方都显式
  // 传 appModel.prefsRepo.popupMaxWidth/Height，此默认仅兜底/测试用。
  double maxHeight = kLookupPopupDefaultHeight,
  double bottomReserve = 0.0,
  double topReserve = 0.0,

  /// 竖排（vertical-rl）时把弹窗放在当前列的左/右侧而非上/下，避免压住正在读的列。
  bool verticalWriting = false,

  /// TODO-107：竖排两侧都放不下时回退横排上下避让的最小宽度阈值。两侧可用宽度都
  /// 低于它（极窄屏 / 选区贴边把弹窗压成窄条）时，左右避让已无意义，改走横排上/下
  /// 避让把整宽留给弹窗——避免「为了不压列而把弹窗挤成一根竖条」的更差观感。
  double minPopupWidth = 200.0,

  /// TODO-107：上下避让分支若被压扁到此高度以下视为「装不下」。仅作竖排回退判据的
  /// 下界保护，避免回退横排后弹窗反而被压成一条更矮的横带——两难时不引入更差结果。
  double minPopupHeight = 120.0,
}) {
  final double reserve = bottomReserve.clamp(0, screen.height);
  final double effectiveTop = topReserve.clamp(0, screen.height);
  final double effectiveBottom = screen.height - reserve;
  final double horizontalInset = padding.clamp(0, screen.width / 2);
  final double verticalInset = padding.clamp(0, effectiveBottom / 2);
  final double availableWidth = (screen.width - horizontalInset * 2).clamp(
    0,
    maxWidth,
  );
  final double availableHeight =
      (effectiveBottom - effectiveTop - verticalInset * 2).clamp(0, maxHeight);
  final double minLeft = horizontalInset;
  final double minTop = effectiveTop + verticalInset;
  final double maxBottom = effectiveBottom - verticalInset;
  final double maxRight = screen.width - horizontalInset;

  // 当 top+bottom 预留合计超过屏高时 minTop 会越过 maxBottom，使后续 clamp 上下界
  // 反转抛错；夹住 minTop 不超过 maxBottom，两分支共用。
  final double safeMinTop = minTop.clamp(0, maxBottom).toDouble();

  const double gap = 4.0;

  // 横排上/下避让：把弹窗整宽放在选区上方或下方，绝不与 selectionRect 垂直重叠
  // （BUG-098）。竖排两侧都放不下时也回退到它（TODO-107），故抽成共用闭包。
  Rect placeAboveBelow() {
    final double width = availableWidth;
    // 高度直接用 availableHeight（已按 maxHeight 与屏幕可用空间双重 clamp）。
    // 旧实现额外乘 0.5 把高度顶死在半屏，使「弹窗最大高度」设置在半屏以上失效；
    // 去掉后高度设置真正说了算，最高可拉到接近整屏（减边距）。
    double height = availableHeight;
    final double maxLeft = screen.width - width - horizontalInset;

    // BUG-098: the popup must never cover the looked-up word. Place it flush
    // against the selection (above or below) and, when neither side fits the
    // full height, pick the side with more room and shrink the popup to that
    // room — so its rect never overlaps [selectionRect]. The old
    // `top.clamp(maxTop)` pulled a too-tall "below" popup back up over the
    // selection.
    final double roomBelow = maxBottom - (selectionRect.bottom + gap);
    final double roomAbove = (selectionRect.top - gap) - safeMinTop;
    final bool below = height <= roomBelow
        ? true
        : (height <= roomAbove ? false : roomBelow >= roomAbove);

    double top;
    if (below) {
      if (height > roomBelow) height = roomBelow.clamp(0, availableHeight);
      top = selectionRect.bottom + gap;
    } else {
      if (height > roomAbove) height = roomAbove.clamp(0, availableHeight);
      top = (selectionRect.top - gap) - height;
    }
    // Final guard: keep the rect on-screen without re-introducing overlap (the
    // upper bound never drops below minTop / the chosen flush edge).
    final double maxTop = (maxBottom - height).clamp(safeMinTop, maxBottom);
    top = top.clamp(safeMinTop, maxTop);

    double left = selectionRect.left;
    left = left.clamp(minLeft, maxLeft);

    return Rect.fromLTWH(left, top, width, height);
  }

  if (verticalWriting) {
    // 竖排 vertical-rl：右→左读，右侧是已读列。优先把弹窗贴当前列右侧（盖已读、
    // 不挡左边还没读的下一列）；右侧放不下才退到左侧。竖直方向锚到选区顶端往下铺，
    // 与列并排——不与 selectionRect 水平重叠即不压当前列。
    double width = availableWidth;
    final double height = availableHeight;
    final double roomRight = maxRight - (selectionRect.right + gap);
    final double roomLeft = (selectionRect.left - gap) - minLeft;

    // TODO-107：两侧都装不下整宽弹窗、且都低于最小宽阈值时，左右避让只会把弹窗压成
    // 一根挡视线的窄竖条——回退横排上/下避让（placeAboveBelow）把整宽让给弹窗，改从
    // 竖直方向避开当前列。仅当横排回退确有可用高度（>=minPopupHeight）才回退，否则
    // 保留原竖排逻辑（极端两难时不引入更差结果）。
    final bool widthFitsAside = width <= roomRight || width <= roomLeft;
    if (!widthFitsAside &&
        roomRight < minPopupWidth &&
        roomLeft < minPopupWidth) {
      final double roomBelow = maxBottom - (selectionRect.bottom + gap);
      final double roomAbove = (selectionRect.top - gap) - safeMinTop;
      final double bestVerticalRoom = roomBelow > roomAbove
          ? roomBelow
          : roomAbove;
      if (bestVerticalRoom >= minPopupHeight) {
        return placeAboveBelow();
      }
    }

    final bool right = width <= roomRight
        ? true
        : (width <= roomLeft ? false : roomRight >= roomLeft);
    double left;
    if (right) {
      if (width > roomRight) width = roomRight.clamp(0, availableWidth);
      left = selectionRect.right + gap;
    } else {
      if (width > roomLeft) width = roomLeft.clamp(0, availableWidth);
      left = (selectionRect.left - gap) - width;
    }
    final double maxLeftV = (maxRight - width).clamp(minLeft, maxRight);
    left = left.clamp(minLeft, maxLeftV);

    final double maxTopV = (maxBottom - height).clamp(safeMinTop, maxBottom);
    final double top = selectionRect.top.clamp(safeMinTop, maxTopV);
    return Rect.fromLTWH(left, top, width, height);
  }

  return placeAboveBelow();
}

/// TODO-872：app 外悬浮字幕条（FloatingLyricService 系统悬浮窗）查词弹窗的位置。
/// 被查字的屏幕矩形 [glyphRect]（逻辑像素，与全屏弹窗窗口同坐标系）作为锚点，弹窗
/// 贴在该字上方或下方、绝不盖住被查字——复用 [calcPopupPosition] 久经考验的横排上/下
/// 避让 + clamp 逻辑（单行字幕无竖排，故 verticalWriting 恒 false），避免重复实现一套
/// 几何。返回的矩形 left/top/width/height 直接喂给 Positioned。纯函数。
Rect computeFloatingLyricPopupRect({
  required Rect glyphRect,
  required Size screen,
  required double maxWidth,
  required double maxHeight,
  double gap = 6.0,
}) {
  return calcPopupPosition(
    selectionRect: glyphRect,
    screen: screen,
    padding: gap,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
}

/// TODO-108：底部固定（dock）模式下的弹窗矩形——忽略选区位置，把弹窗放成屏幕底部
/// 一条全宽面板。[screen] 是可用区域大小；[dockedHeight] 是面板目标高度（会按可用高度
/// clamp）；[bottomReserve]/[topReserve] 与跟随模式同义（底栏/状态栏等预留），保证 dock
/// 面板不被这些区域遮住。纯函数，reader 与 video 两个收口点共用同一实现，保证两表面
/// dock 行为一致。
///
/// 两个内边距**分轴**（BUG-2439）：
///   * [horizontalInset] 默认 **0** —— 「整宽面板」就该从屏幕最左铺到最右。此前它与
///     纵向共用一个 [inset]，而两个收口点都把跟随模式的贴边避让 padding（6）转发进来，
///     于是 dock 面板左右各缺 6px，怎么调设置都补不上。跟随模式的 padding 是「别贴着
///     屏幕边缘弹出」，与 dock 的「铺满」诉求相反，不该共用同一个数。
///   * [inset] 只管纵向：面板与屏幕底（或 [bottomReserve] 上沿）之间的留白。
Rect dockedPopupRect({
  required Size screen,
  double inset = 6.0,
  double horizontalInset = 0.0,
  double dockedHeight = 360.0,
  double bottomReserve = 0.0,
  double topReserve = 0.0,
}) {
  final double reserve = bottomReserve.clamp(0, screen.height);
  final double effectiveTop = topReserve.clamp(0, screen.height);
  final double effectiveBottom = screen.height - reserve;
  final double sideInset = horizontalInset.clamp(0, screen.width / 2);
  final double verticalInset = inset.clamp(
    0,
    (effectiveBottom).clamp(0, screen.height) / 2,
  );
  final double width = (screen.width - sideInset * 2).clamp(0, screen.width);
  final double maxAvail = (effectiveBottom - effectiveTop - verticalInset * 2)
      .clamp(0, screen.height);
  final double height = dockedHeight.clamp(0, maxAvail);
  final double top = (effectiveBottom - verticalInset - height)
      .clamp(effectiveTop + verticalInset, effectiveBottom)
      .toDouble();
  return Rect.fromLTWH(sideInset, top, width, height);
}

/// 查词弹窗位置分流的单一收口：[bottomDocked] 时忽略选区返回屏幕底部全宽 dock 面板
/// （[dockedPopupRect]），否则跟随选区（[calcPopupPosition]）。
///
/// 收口自 base_source_page._calculatePopupPosition（reader/有声书/独立查词页家族）
/// 与 dictionary_page_mixin._calcMixinPopupPosition（video/首页/texthooker 家族）两份
/// 语义同构的包装器。两者差异仅在传参：base 传实例 getter 的 padding/reserve/
/// verticalWriting（子类可 override），mixin 全用默认 0。故此处把它们全参数化，
/// 默认值（padding=6.0/reserve=0/verticalWriting=false）与底层默认一致，两家族各自
/// 传自己的值即行为不变。
Rect resolvePopupRect({
  required Rect selectionRect,
  required Size screen,
  required bool bottomDocked,
  required double maxWidth,
  required double maxHeight,
  double padding = 6.0,
  double bottomReserve = 0.0,
  double topReserve = 0.0,
  bool verticalWriting = false,
}) {
  if (bottomDocked) {
    return dockedPopupRect(
      screen: screen,
      // [padding] 只喂纵向。横向留默认 0：dock 面板铺满屏幕最左到最右（BUG-2439）。
      inset: padding,
      dockedHeight: maxHeight,
      bottomReserve: bottomReserve,
      topReserve: topReserve,
    );
  }
  return calcPopupPosition(
    selectionRect: selectionRect,
    screen: screen,
    padding: padding,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    bottomReserve: bottomReserve,
    topReserve: topReserve,
    verticalWriting: verticalWriting,
  );
}

/// BUG-3604：在「优先避让的大矩形」[preferred] 与「被点字形」[fallback] 之间选弹窗锚点。
///
/// 漫画把弹窗锚到整句 OCR 分组的并集矩形（[preferred]），为的是让弹窗落在气泡外、
/// 不压住正在读的那句话。可分组矩形可以大到占满（放大后甚至超出）整屏：OCR 把一整张
/// 资料表 / 一大段旁白并成一句时，并集上下（竖排是左右）都没有空间。
/// [calcPopupPosition] 的「绝不覆盖选区」（BUG-098）此时只能把弹窗压到所剩空间——空间
/// 为负就被压成 0 高 / 0 宽的一条，用户看到的是弹窗「跑到屏幕外」、只剩边角的拖拽把手。
///
/// 判据：按 [preferred] 摆出的弹窗被压到低于最小可用尺寸（[minPopupHeight] /
/// [minPopupWidth]，各自再不超过当前最大尺寸与屏幕可用空间）即视为避让失败，改锚到
/// [fallback]（被点的那个字）——字形矩形很小，四周总有空间，弹窗完整落在屏内、只是
/// 可能盖住同一气泡里的其它字。避让成功时原样返回 [preferred]，既有行为不变。
/// 底部固定模式忽略选区，不需要选。
///
/// 最小可用尺寸默认就是弹窗系统自己的下限（[kLookupPopupMinWidth] /
/// [kLookupPopupMinHeight]，宿主再乘界面大小）：内容自适应收高、拖拽把手与设置滑杆都
/// 不会让弹窗小于它。反馈 9VPd0p5d0V 的未放大截图里，资料表并集上方只剩约 130 高，
/// 旧阈值 120 判它「放得下」，弹窗被推到屏顶、只露出顶栏和词头、离被点的词半屏远
/// ——比弹窗系统自己允许的最小尺寸还小的结果不能算避让成功。
Rect choosePopupAnchorRect({
  required Rect preferred,
  required Rect? fallback,
  required Size screen,
  required bool bottomDocked,
  required double maxWidth,
  required double maxHeight,
  double padding = 6.0,
  double bottomReserve = 0.0,
  double topReserve = 0.0,
  bool verticalWriting = false,
  double minPopupWidth = kLookupPopupMinWidth,
  double minPopupHeight = kLookupPopupMinHeight,
}) {
  if (fallback == null || bottomDocked || fallback == preferred) {
    return preferred;
  }
  final Rect placed = resolvePopupRect(
    selectionRect: preferred,
    screen: screen,
    bottomDocked: false,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    padding: padding,
    bottomReserve: bottomReserve,
    topReserve: topReserve,
    verticalWriting: verticalWriting,
  );
  // 「放得下」的上限：屏幕本身（减边距与预留）或用户最大尺寸比最小阈值还小时，以它们
  // 为准，免得小屏 / 小尺寸设置下把正常结果误判成避让失败。
  final double horizontalInset = padding.clamp(0, screen.width / 2);
  final double usableWidth = math.max(0, screen.width - horizontalInset * 2);
  final double usableHeight = math.max(
    0,
    screen.height - bottomReserve - topReserve - padding * 2,
  );
  final double widthFloor = math.min(
    minPopupWidth,
    math.min(maxWidth, usableWidth),
  );
  final double heightFloor = math.min(
    minPopupHeight,
    math.min(maxHeight, usableHeight),
  );
  const double epsilon = 0.5;
  final bool squeezed =
      placed.width + epsilon < widthFloor ||
      placed.height + epsilon < heightFloor;
  return squeezed ? fallback : preferred;
}

/// BUG-1651：根据 WebView 内容高度与当前视口高度的差值，求下一帧弹窗总高度。
///
/// `currentPopupHeight` 是包含 Flutter 顶栏/header 的外壳高度；JS 上报的两个值只属于
/// WebView body。用差值增减当前总高，就不需要在 Dart 重复猜顶栏高度。结果受用户的
/// 最小/最大高度约束；平台视图初始化期的 0/NaN 测量保持原高，避免闪跳。
///
/// **单位铁律**：[contentHeight] 与 [viewportHeight] 必须同为 **host CSS px**。内容
/// 高度的原始测量是容器 `scrollHeight`——CSS `zoom` 不改它，那是未乘 z 的 layout px；
/// 换算在 popup.js 的 `__fushiReportedContentHeight()` 里完成（乘回 documentElement /
/// shadow host 上的 zoom = 界面大小 × 词典字号/16）。默认 z=1 时两种单位恰好相等，
/// 所以只用 z=1 的用例永远发现不了单位错配。
double resolveAutoFitPopupHeight({
  required double currentPopupHeight,
  required double contentHeight,
  required double viewportHeight,
  required double minHeight,
  required double maxHeight,
}) {
  if (!currentPopupHeight.isFinite ||
      !contentHeight.isFinite ||
      !viewportHeight.isFinite ||
      contentHeight < 0 ||
      viewportHeight <= 0 ||
      minHeight > maxHeight) {
    return currentPopupHeight;
  }
  final double desired = currentPopupHeight + contentHeight - viewportHeight;
  return desired.clamp(minHeight, maxHeight).toDouble();
}

/// 根 Overlay 左上角在**屏幕（`localToGlobal` 根坐标）**里的位置。
///
/// mixin 家族（video / 首页词典 / texthooker / 网页视频）把查词浮层插进根 Overlay，
/// 再用 [FushiAppUiScaleNeutralizer] 中和回净缩放 1；选区矩形则来自被点字符的
/// `localToGlobal`。两者只有在根 Overlay 原点与屏幕原点重合时才同系。Windows 上
/// `FushiDesktopTitleBar` 把整个导航器（含根 Overlay）压在一条 32 逻辑像素的自绘
/// 标题栏之下（main.dart），根 Overlay 原点就比屏幕原点低一个标题栏：浮层按
/// 「屏幕 rect」摆到 Overlay 坐标里，整栈集体下移 32px，贴在被查词上方的弹窗底边
/// 正好压进词里。中和层的原点与根 Overlay 原点重合（FittedBox 左上对齐、净缩放 1），
/// 故屏幕 rect 减去本偏移即中和层坐标——一处换算覆盖首层 / 嵌套 / 搜索占位全部入口，
/// 不需要各宿主逐个 `globalToLocal`。
///
/// 无根 Overlay（纯逻辑测试 / 独立窗口）或尚未布局时返回 [Offset.zero]，行为与历史
/// 逐字节一致。
Offset rootOverlayScreenOrigin(BuildContext context) {
  final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
  final RenderObject? box = overlay?.context.findRenderObject();
  if (box is! RenderBox || !box.hasSize || !box.attached) return Offset.zero;
  return box.localToGlobal(Offset.zero);
}

/// Phase B 拖拽尺寸（2026-07-15）— 把贴词算出的 [anchored] rect 的**原点钉回**
/// [topLeft]（拖拽起始时那张卡的左上角），只保留其尺寸并夹住不越出屏幕（右下不出界）。
///
/// 根因：[calcPopupPosition] 在词靠右缘（横排）或词在右侧（竖排）时，弹窗左缘由
/// 「词位置 − 宽度」推出（右缘锚在词），故宽度一变大 left 就左移。用户拖**右下**把手时
/// 期望「左上不动、右下生长」（标准 resize），左移就成了「从右下拖却从左上动」的 bug。
/// 拖拽期间及被拖的这张卡后续渲染都用本函数把原点冻结在拖拽起点——消除该特殊情况，且
/// 松手不回跳（尺寸落偏好后同一选区仍读冻结原点，直到换词/关窗）。
///
/// [inset] = 屏幕边距（popupPadding）。尺寸取 [anchored] 的（已按当前 max/预览 + 屏幕
/// clamp），再从冻结原点二次夹住确保右/下不出屏。
Rect anchorPopupTopLeft({
  required Rect anchored,
  required Offset topLeft,
  required Size screen,
  required double inset,
}) {
  final double maxLeft = (screen.width - inset).clamp(0.0, screen.width);
  final double maxTop = (screen.height - inset).clamp(0.0, screen.height);
  final double left = topLeft.dx.clamp(inset.clamp(0.0, maxLeft), maxLeft);
  final double top = topLeft.dy.clamp(inset.clamp(0.0, maxTop), maxTop);
  final double width = anchored.width.clamp(
    0.0,
    (screen.width - inset - left).clamp(0.0, screen.width),
  );
  final double height = anchored.height.clamp(
    0.0,
    (screen.height - inset - top).clamp(0.0, screen.height),
  );
  return Rect.fromLTWH(left, top, width, height);
}

/// BUG-3685：所在路由「是否栈顶」变化的探针。
///
/// 查词浮层挂在根 Overlay、跨路由生存（[DictionaryPageMixin.lookupOwnerRoute]），它
/// 读路由栈顶状态的那一刻只在自己 build 时；而别的路由压上来 / 退下去时没有任何东西
/// 让那个 entry 重建。把本探针放进宿主路由的子树：它经 `ModalRoute.isCurrentOf`
/// 订阅路由作用域，栈顶状态一变 [onChanged] 就被调用，宿主据此刷新浮层 entry。
///
/// [onChanged] 在依赖变化的 build 阶段触发，宿主须把实际刷新排到帧后（与浮层同步的
/// 既有 post-frame 收口一致），不能在回调里同步 setState。[child] 原样透传、不重建。
class LookupOwnerRouteProbe extends StatefulWidget {
  const LookupOwnerRouteProbe({
    required this.onChanged,
    required this.child,
    super.key,
  });

  final VoidCallback onChanged;
  final Widget child;

  @override
  State<LookupOwnerRouteProbe> createState() => _LookupOwnerRouteProbeState();
}

class _LookupOwnerRouteProbeState extends State<LookupOwnerRouteProbe> {
  bool? _wasCurrent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool? isCurrent = ModalRoute.isCurrentOf(context);
    if (isCurrent == _wasCurrent) return;
    final bool firstReport = _wasCurrent == null;
    _wasCurrent = isCurrent;
    if (!firstReport) widget.onChanged();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 反馈 vXYKPudf7U：查词浮层空态标题。知道查的是哪个词就写进去（「没有找到「BEENSO」的
/// 结果」一眼暴露取词出错），查询词为空（纯符号被清洗掉）退回通用文案。
String dictionaryPopupNoResultsMessage(String? searchTerm) {
  final String term = searchTerm?.trim() ?? '';
  return term.isEmpty
      ? t.no_search_results
      : t.dictionary_popup_no_results_term(term: term);
}

/// 查词浮层的整屏 dismiss barrier（点浮层外面关栈）这一帧要不要挂。
///
/// 三个走**根 Overlay** 的表面（视频页 / 首页词典页 / texthooker）各写一份这条件，
/// BUG-1327 就是漏项：barrier 只看了「有可见层或正在搜索」，没接
/// [DictionaryPageMixin.lookupPopupHiddenByDialog]。根 Overlay 里手动 `insert` 的 entry
/// 永远排在 `showAppDialog` 推的路由之上，全屏 + translucent 的 barrier 于是把落在对话框
/// 上的点击整个吃掉：用户点「确认制卡」既点不到按钮，还被判成「点浮层外面」→ 清整栈
/// （用户报「制卡没反应，而且把我查词弹窗关了」）。BUG-797 当时只把 WebView 停到屏外，
/// 解决了「看得见」，命中测试这一半漏了。
///
/// 收口成纯函数，让三处共用同一真值表、不再漂移，也便于单测。
bool shouldShowLookupDismissBarrier({
  required bool hasVisiblePopup,
  required bool isSearching,
  required bool hiddenByDialog,
}) => (hasVisiblePopup || isSearching) && !hiddenByDialog;

/// BUG-2633：给查词浮层里的「悬停探针」补回**命中认领**。
///
/// `MouseRegion(opaque: false)` 不是「只旁听、不改命中」——`RenderMouseRegion.hitTest`
/// 是 `super.hitTest(...) && opaque`（proxy_box.dart），`opaque: false` 时它**无条件返回
/// false**：子树里所有 opaque 吸收层（弹窗矩形的 TODO-805 吸收层、barrier 的
/// `ColoredBox`）认领的命中一到这一层就被丢掉，父 `Stack` 继续测下一个子项、根 Overlay
/// 的 `_RenderTheater` 继续测下面的路由——整个查词 overlay entry 对命中测试变成透明：
/// 弹窗上滚滚轮，词典滚了、视频音量也跟着变（页面级 `_handleVideoWheelSignal` 在命中
/// 路径上）；barrier 上的滚轮同样穿到画面。真机逐层 `hitTest` 取证：
/// `Semantics=true → MouseRegion=false → … → Stack(overlay)=false → _Theater=true`。
///
/// 修法是在 `MouseRegion(opaque: false)` **外面**再包一层会认领命中的 opaque
/// [Listener]。这层必须是探针的**祖先**——放在探针里面无济于事，探针自己就会把结果
/// 翻成 false。视频页的两处探针（浮层内容 / barrier）都经此包装；新的探针一律照此
/// 办理（全树守卫见 `fushi/test/pages/lookup_overlay_hit_claim_guard_test.dart`）。
///
/// **hover 归属确实变了，别再写成「一字不改」。** 认领之后指针落在浮层上时 barrier
/// 不再被 hitTest，于是会收到 exit。这一路无害：MouseTracker 在同一次同步派发里先发
/// exit 再发 enter，浮层探针的 enter 紧接着就把 barrier exit 起的表撤掉。依赖的是
/// 派发顺序与 arm/cancel 的同步性，把任何一边改成异步都会让指针移进浮层误触发续播。
///
/// 另一条**没有守卫的隐含前提**：同一个 `Stack` 里 barrier 与浮层之间的兄弟层
/// （加载占位、停在屏外的 parked realm）都不认领命中。哪天给占位层加个
/// `GestureDetector(behavior: opaque)`，就会出现「barrier exit 起了表、却没有任何
/// 浮层 enter 来撤」——弹窗自己把自己关掉并续播。要加先想清楚这条。
Widget lookupOverlayHitClaim({required Widget child}) =>
    Listener(behavior: HitTestBehavior.opaque, child: child);

/// P1-A（2026-10-20）：把**一层**查词弹窗直接绑到 [controller] 上——controller 一
/// notify，这一层就地重建，不必等宿主整页 `setState`。
///
/// 为什么需要它：视频页 / 首页词典 / texthooker 等 mixin 宿主把弹窗栈挂在**根
/// Overlay** 的 entry 里，旧链路是「结果到达 → 宿主整页 setState → 宿主 build 尾部
/// post-frame 回调 `markNeedsBuild` 根 Overlay entry → 下一帧才推结果」：每次查词先白
/// 重建一遍整个视频页，结果还晚一帧。阅读器（`BaseSourcePageState.buildDictionary`）
/// 早就用 `AnimatedBuilder` 监听 controller；这里给 mixin 家族同一个订阅点，而且做在
/// mixin 内部——宿主一行都不用改。
///
/// 只认「[entry] 仍在栈内」时的通知：被裁掉 / 清栈的那一层**保持上一次的子树**，
/// 交给宿主下一次重建把它摘掉或把它的 WebView 键搬进停驻层（BUG-2039 ③ 靠同一把
/// GlobalKey 搬家保温）。若这里抢先改画别的东西，WebView element 会在宿主重建前被销毁，
/// 停驻 realm 就退化成冷建。条目在栈里的下标在其存活期内不变（栈只从尾部裁、从尾部压），
/// 所以 [builder] 捕获的下标始终有效。
///
/// 自身是 [StatefulWidget]，夹在 [Stack] 与 [builder] 返回的 [Positioned] 之间合法
/// （ParentDataWidget 只要求中间没有 RenderObjectWidget）。BUG-941 的 entry 身份 key
/// 挂在它身上（它才是 Stack 的直接子项）。
class DictionaryPopupEntryBinding extends StatefulWidget {
  const DictionaryPopupEntryBinding({
    super.key,
    required this.controller,
    required this.entry,
    required this.builder,
  });

  final DictionaryPopupController controller;
  final DictionaryPopupEntry entry;

  /// 产出这一层（[Positioned]）的构造器；每次 controller 变化（[entry] 仍在栈内）
  /// 与宿主重建时调用，读的是 controller / entry 的当前状态。
  final Widget Function() builder;

  @override
  State<DictionaryPopupEntryBinding> createState() =>
      _DictionaryPopupEntryBindingState();
}

class _DictionaryPopupEntryBindingState
    extends State<DictionaryPopupEntryBinding>
    with StateResourceScope<DictionaryPopupEntryBinding> {
  Widget? _lastBuilt;

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _onControllerChanged, slot: #controller);
  }

  @override
  void didUpdateWidget(DictionaryPopupEntryBinding oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(widget.controller, _onControllerChanged, slot: #controller);
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (!widget.controller.entries.contains(widget.entry)) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // 宿主重建时本层若已离栈（同一帧里先 notify 后重建的窗口），沿用上一次的子树，
    // 理由见类注释；宿主这一轮重建本来就不会再带上它。
    if (_lastBuilt != null &&
        !widget.controller.entries.contains(widget.entry)) {
      return _lastBuilt!;
    }
    return _lastBuilt = widget.builder();
  }
}

/// 把一个弹窗层 [child] 按 [pos] 摆放；隐藏层（[visible]=false，即 BUG-094 常驻热槽 /
/// TODO-058 挂起冷层）停到屏幕右外侧 `(screen.width + 8, 0)` 继续预热。
///
/// BUG-135：隐藏热槽的 Android `InAppWebView` 是原生平台视图，即使被 [Visibility] 的
/// `Opacity(0)+IgnorePointer` 包住也照样截获触摸、盖住正文/控件点击；停到屏外（仍保持
/// 真实尺寸冷加载，宿主 Stack 须用 `Clip.none` 不裁）才放掉触摸。[Visibility] 的
/// `maintainState/Animation/Size` 让 WebView 在树里活着、查词时翻可见。
/// base_source_page._buildPopupLayer 与 dictionary_page_mixin.buildNestedPopupLayer
/// 此前各写一份此 parking + Visibility 几何（BUG-135 的 `parked ? width+8` 改一处忘另
/// 一处即漂移），收口于此；两宿主各自的 [DictionaryPopupLayer] 回调差异留在各自方法。
///
/// [onEntranceSettled]：本层入场淡入是否已走完、在屏上满不透明（隐藏即回 false）。
/// 宿主据此把本层记进更下层的 [occluders]——见 [DictionaryPopupEntry.entranceSettled]。
/// 回调一律在帧末（post-frame）发出，宿主可直接 setState。
Widget parkedPopupLayer({
  Key? key,
  required Rect pos,
  required bool visible,
  required Size screen,
  required Widget child,
  double entranceStartProgress = 0.0,
  List<Rect> occluders = const <Rect>[],
  ValueChanged<bool>? onEntranceSettled,
}) {
  return _ParkedPopupPositioned(
    key: key,
    pos: pos,
    visible: visible,
    screen: screen,
    entranceStartProgress: entranceStartProgress,
    occluders: occluders,
    onEntranceSettled: onEntranceSettled,
    child: child,
  );
}

/// 查词卡与软键盘之间的留白（逻辑像素），与跟随模式贴边避让的默认 padding 同值。
const double kPopupKeyboardGap = 6.0;

/// 软键盘避让的单一几何：把宿主算好的「无键盘」卡片矩形 [rect] 收进键盘挤剩下的区域。
///
/// [keyboardInset] 是宿主 Stack 底边被软键盘盖住的高度（`MediaQuery.viewInsetsOf`
/// 的 bottom，与 [screen] 同坐标系）。规则：
///   * 卡片底边本就在键盘上沿（减 [gap]）之上 → 原样返回（无键盘 / 键盘不挡时零改动）；
///   * 否则整卡上移到底边贴住键盘上沿；上移最多到 [minTop]（卡片原本就更高时以原位为
///     顶，绝不往下挪）；上移到顶仍装不下，再把高度收成剩下的那一截（不小于 0）。
/// 左右与宽度不动。键盘收起（inset 归 0）即回到原矩形——宿主那份几何从未被改写，
/// 「回原位、回原尺寸」由纯函数天然保证。
Rect avoidKeyboardInset({
  required Rect rect,
  required Size screen,
  required double keyboardInset,
  double minTop = 0.0,
  double gap = kPopupKeyboardGap,
}) {
  if (keyboardInset <= 0) return rect;
  final double limit = screen.height - keyboardInset - gap;
  if (rect.bottom <= limit) return rect;
  final double ceiling = math.min(rect.top, minTop);
  final double top = math.max(ceiling, limit - rect.height);
  final double height = math.max(0.0, limit - top);
  return Rect.fromLTWH(rect.left, top, rect.width, height);
}

/// 从 [context] 读出本 Stack 坐标系下的软键盘避让参数，返回把「无键盘」矩形映射到
/// 实际落点的函数（见 [avoidKeyboardInset]）。只读 viewInsets / padding 两个切面，
/// 键盘动画逐帧变化时只重建依赖它的那一个落位 widget。
Rect Function(Rect) _popupKeyboardAvoider(BuildContext context, Size screen) {
  final double inset = MediaQuery.viewInsetsOf(context).bottom;
  if (inset <= 0) return (Rect r) => r;
  final double minTop = MediaQuery.paddingOf(context).top + kPopupKeyboardGap;
  return (Rect r) => avoidKeyboardInset(
    rect: r,
    screen: screen,
    keyboardInset: inset,
    minTop: minTop,
  );
}

/// 查词卡 / 搜索占位卡在宿主 [Stack] 里的落位原语：按 [rect] 摆放，同时让卡片始终待在
/// 软键盘挤剩下的区域里（[avoidKeyboardInset]）——键盘弹起时整卡上移、必要时收矮，
/// 收起即回原位原尺寸。弹窗层经 [parkedPopupLayer]，占位卡直接用本类，宿主只交「无
/// 键盘」几何，不必各自记得避让键盘。
///
/// 键盘量取自 `MediaQuery.viewInsetsOf(context).bottom`：位于 `resizeToAvoidBottomInset`
/// 为 true 的 Scaffold 里时那份 inset 已被 Scaffold 收走（宿主 Stack 本身已缩到键盘
/// 之上），这里自然零改动；为 false 的宿主（阅读器 / 首页 / 根 Overlay 浮层）由这里接管。
/// 本类消费过后把子树的 bottom viewInsets 清零（与 Scaffold 同约定），卡内若再嵌一层
/// 落位（独立查词窗卡内的弹窗栈）不会重复避让。
///
/// 动效：位移跟随平台逐帧下发的键盘 inset（Android 11+ / iOS 键盘动画期每帧更新），
/// 卡片与键盘同步滑动；不另叠补间——再叠一层缓动只会让卡片落后于键盘边缘。
///
/// 纯布局原语，与设计系统无关（M3E / Cupertino 共用）。
class KeyboardAvoidingPositioned extends StatelessWidget {
  const KeyboardAvoidingPositioned({
    super.key,
    required this.rect,
    required this.screen,
    required this.child,
  });

  /// 宿主算好的「无键盘」矩形（宿主 Stack 坐标系）。
  final Rect rect;

  /// 宿主 Stack 的尺寸（与 [rect] 同坐标系）。
  final Size screen;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Rect placed = _popupKeyboardAvoider(context, screen)(rect);
    return Positioned(
      left: placed.left,
      top: placed.top,
      width: placed.width,
      height: placed.height,
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: child,
      ),
    );
  }
}

/// [parkedPopupLayer] 的落位体：可见时按键盘避让后的矩形摆放（[occluders] 同步换算，
/// 与上层卡片的实际落点同口径），隐藏时停到屏外。祖先结构恒定、只翻参数（平台视图
/// 上方的祖先在层的生命周期内不能增删，见下方 [PopupOccluderClip] 的说明）。
class _ParkedPopupPositioned extends StatelessWidget {
  const _ParkedPopupPositioned({
    super.key,
    required this.pos,
    required this.visible,
    required this.screen,
    required this.entranceStartProgress,
    required this.occluders,
    required this.onEntranceSettled,
    required this.child,
  });

  final Rect pos;
  final bool visible;
  final Size screen;
  final double entranceStartProgress;
  final List<Rect> occluders;
  final ValueChanged<bool>? onEntranceSettled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 隐藏层停在屏外，不吃键盘避让（也就不订阅 viewInsets，键盘动画不重建它）。
    final Rect Function(Rect) avoid = visible
        ? _popupKeyboardAvoider(context, screen)
        : (Rect r) => r;
    // 本层的实际落点（无键盘时即宿主给的 [this.pos]）。
    final Rect pos = avoid(this.pos);
    return Positioned(
      left: visible ? pos.left : screen.width + 8,
      top: visible ? pos.top : 0,
      width: pos.width,
      height: pos.height,
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: Visibility(
          visible: visible,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          // TODO-890 姊妹项：入场淡入。四表面共用此收口，一处补齐全部。
          // [entranceStartProgress]>0：本层接替已在屏上的搜索占位卡翻出，从占位卡当前的
          // 淡入进度接着淡；从 0 重来会在交接处露出一段透底空框（见
          // DictionaryPopupEntry.searchPlaceholderShownFor）。
          child: _PopupLayerVisibility(
            visible: visible,
            child: _PopupEntranceFade(
              visible: visible,
              startProgress: entranceStartProgress,
              onSettledChanged: onEntranceSettled,
              // 恒包一层、只改参数（反馈 5hnsRtTrQj）：子层入场就位 / 关闭会让本层的
              // [occluders] 在空与非空之间翻转。若按条件增删这一层，[child] 里的查词
              // WebView（带 GlobalKey）会被搬家，Android 平台视图的 RenderBox 在 detach
              // 里 `_gestureRecognizer.reset()` 直接丢掉正在转发的指针、不补 cancel——
              // controller 的指针表里留下一根「幽灵手指」，此后每次触摸都被当成第二根
              // 手指（捏合）：弹窗滑不动、点词不触发、选区菜单关不掉，热槽复用到
              // 退出视频页为止。平台视图上方的祖先结构在层的生命周期内必须恒定。
              child: PopupOccluderClip(
                // 上层卡片的矩形与本层同经键盘避让换算，裁洞对准它们的实际落点。
                layerRect: pos,
                occluders: visible
                    ? <Rect>[for (final Rect r in occluders) avoid(r)]
                    : const <Rect>[],
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 嵌套查词「玻璃叠玻璃」修正：把本层被**更上层查词卡**盖住的区域整块裁掉。
///
/// 每层查词面板的 BackdropFilter 模糊的是「它下面已经画好的一切」。Skia 后端
/// （Windows / Linux 默认渲染器）不认 [kFushiLookupPopupBackdropKey] 的背景快照分组，
/// 子层压在父层卡上时采到的是父层那块 88% 面板，结果是 0.88 + 0.12 × 0.88 ≈ 99%
/// 的实色板，与第一层（采到的是正文 / 视频）观感明显不同（用户 2026-10-05 截图：
/// 第一层天空处 (44,52,48)，第二层同一片天空处 (23,29,23) ≈ 纯面板色）。
///
/// 把下层被上层覆盖的部分（含 WebView 纹理）裁掉后，上层模糊采到的就是正文本身，
/// 每层同一背景、同一参数、同一观感。被盖住的部分本来就看不见（上层 88% 不透明），
/// 命中测试也只该落在上层。
///
/// 只在 Flutter 自己能采到弹窗背后画面的平台生效（[fushiPopupBackdropSampleable]：
/// Windows / Linux）：iOS / macOS 的模糊由原生系统材质在窗口内做，给平台视图挂路径
/// 裁剪会让祖先多出 layer mask、原生材质失去模糊；Android 面板本就不透明。
///
/// [layerRect] 与 [occluders] 同在宿主 Stack 坐标系；[occluderRadius] 与查词面板
/// 外圈圆角一致（[FushiDesignTokens] 卡片圆角 10），上层圆角外的那一小角仍露出下层。
class PopupOccluderClip extends StatelessWidget {
  const PopupOccluderClip({
    required this.layerRect,
    required this.occluders,
    required this.child,
    super.key,
    this.occluderRadius = 10,
  });

  final Rect layerRect;
  final List<Rect> occluders;
  final double occluderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final List<Rect> local = <Rect>[
      if (fushiPopupBackdropSampleable(context))
        for (final Rect r in occluders)
          if (r.overlaps(layerRect)) r.shift(-layerRect.topLeft),
    ];
    // 不论裁不裁都是同一个 [ClipPath]：增删这一层会把 [child] 里的平台视图搬家、
    // 丢掉正在转发的指针（见 [parkedPopupLayer]）。不裁时 clipper 为 null（命中
    // 不受限）+ [Clip.none]（不推裁剪层，iOS / macOS 原生材质不受影响）。
    return ClipPath(
      clipper: local.isEmpty
          ? null
          : _PopupOccluderClipper(local, occluderRadius),
      clipBehavior: local.isEmpty ? Clip.none : Clip.antiAlias,
      child: child,
    );
  }
}

class _PopupOccluderClipper extends CustomClipper<Path> {
  _PopupOccluderClipper(this.occluders, this.radius);

  final List<Rect> occluders;
  final double radius;

  @override
  Path getClip(Size size) {
    Path visible = Path()..addRect(Offset.zero & size);
    for (final Rect r in occluders) {
      visible = Path.combine(
        PathOperation.difference,
        visible,
        Path()..addRRect(RRect.fromRectAndRadius(r, Radius.circular(radius))),
      );
    }
    return visible;
  }

  @override
  bool shouldReclip(_PopupOccluderClipper oldClipper) =>
      oldClipper.radius != radius ||
      !listEquals(oldClipper.occluders, occluders);
}

/// 把 [parkedPopupLayer] 的**最终**可见性（条目可见 && 未被对话框挪到屏外）交给层内
/// 的 [DictionaryPopupLayer]，供 `popupLookupPending` 判「这一层当前真的在屏上」。
/// 停驻层的 Visibility 维持了 TickerMode（maintainAnimation），无法借它判停驻，故单设。
/// 不经 [parkedPopupLayer] 直接挂的层（串流查词等）本来就在屏上，缺省按可见。
class _PopupLayerVisibility extends InheritedWidget {
  const _PopupLayerVisibility({required this.visible, required super.child});

  final bool visible;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_PopupLayerVisibility>()
          ?.visible ??
      true;

  @override
  bool updateShouldNotify(_PopupLayerVisibility oldWidget) =>
      visible != oldWidget.visible;
}

/// 停驻 realm 在停驻期的外壳尺寸（逻辑像素）。接管时 Positioned 换成真实几何，
/// WebView 随之改尺寸——与常驻热槽停驻期按 `Rect.zero` 算位一样只是个占位盒。
const Size kParkedRealmSize = Size(360, 480);

/// BUG-2039 ③：把一把停驻的嵌套 realm 键（[DictionaryPopupController.parkedRealms]）
/// 渲染成一层**屏外隐藏**弹窗，让键背后的 WebView element 在两次嵌套查词之间活着。
/// 宿主 Stack 里紧跟在 entries 层之后逐把渲染；下一条嵌套层用同一把键建 entry 时，
/// 这层从 Stack 消失、entry 层带着同一把 GlobalKey 出现，Flutter 按 GlobalKey 把
/// element（连同原生 WebView 表面）整体搬过去，不拆不建。
///
/// 停驻期只挂一个 seed 空结果（与热槽同一单例 [kPopupSearchingPlaceholderResult]，
/// `keepWebViewWarm` 让 [DictionaryPopupLayer] 在无结果时也挂 WebView）；所有回调
/// 都是 no-op——屏外隐藏层收不到任何用户输入。
Widget parkedRealmPopupLayer({
  required GlobalKey<DictionaryPopupRealmState> webViewKey,
  required Size screen,
  required bool isDark,
  Color? overrideFillColor,
}) {
  return parkedPopupLayer(
    key: ObjectKey(webViewKey),
    pos: Rect.fromLTWH(0, 0, kParkedRealmSize.width, kParkedRealmSize.height),
    visible: false,
    screen: screen,
    child: DictionaryPopupLayer(
      result: kPopupSearchingPlaceholderResult,
      webViewKey: webViewKey,
      // 停驻 realm 属于 controller 的栈：接管它的嵌套层同样是 stack，GlobalKey 搬家时
      // 路由不变，不会在登记处进出一次。
      shortcutRouting: DictionaryPopupShortcutRouting.stack,
      keepWebViewWarm: true,
      isDark: isDark,
      overrideFillColor: overrideFillColor,
      onDismiss: () {},
      onTextSelected:
          (
            String text,
            Rect localRect,
            List<FushiRubySpan> rubySpans,
            String contextSentence,
          ) {},
      onLinkClick: (String query, Rect localRect) {},
      onMineEntry: (Map<String, String> fields) async =>
          const MinePopupResult(),
      onDuplicateCheck: (String expression, String reading, _) async => false,
    ),
  );
}

/// 一把停驻 realm 键 → 一批屏外隐藏层。**六（现七）个宿主共用的唯一原语**。
///
/// 此前只有 `DictionaryPageMixin.buildParkedRealmLayers` 一个薄封装，而
/// `base_source_page.dart` 没混入那个 mixin，于是把循环体内联抄了一遍；
/// `popup_dictionary_page.dart` 干脆一处都没接。漏一处的症状是**嵌套查词静默
/// 退回冷建 WebView**——控制器照常把离栈层的键停驻（[_retireEntries] 是所有
/// 出栈路径的必经处），宿主不渲染就等于键背后的 element 被销毁，
/// `_takeRealmKey()` 接管到的是一把已死的键。测试全绿、analyze 全绿，
/// 只有用户觉得慢。登记面由 `parked_realm_host_registration_guard_test.dart` 守。
List<Widget> parkedRealmPopupLayers({
  required Iterable<GlobalKey<DictionaryPopupRealmState>> parkedRealms,
  required Size screen,
  required bool isDark,
  Color? overrideFillColor,
}) {
  return <Widget>[
    for (final GlobalKey<DictionaryPopupRealmState> key in parkedRealms)
      parkedRealmPopupLayer(
        webViewKey: key,
        screen: screen,
        isDark: isDark,
        overrideFillColor: overrideFillColor,
      ),
  ];
}

/// 把 WebView 布局得比可见区高 [overflowHeight]、顶端对齐并裁掉超出部分（见
/// [DictionaryPopupLayer.webViewOverflowHeight]），并把可见高度交给 [builder]
/// （裁剪时为可见区高度，不裁剪为 null）——popup.js 的浮层定位据此避开被裁掉的区域。
///
/// 结构**恒定**：无论溢出多少，WebView 都在同一个 LayoutBuilder / ClipRect /
/// OverflowBox 之下，溢出为 0 时 OverflowBox 取原高。若溢出归零就直接返回 WebView，
/// 它会在两种树深度之间搬家，只靠 GlobalKey 保住 State，移动端平台视图有重建闪烁风险。
Widget popupWebViewOverflow({
  required double overflowHeight,
  required Widget Function(double? visibleHeight) builder,
}) {
  final double extra = overflowHeight.isFinite && overflowHeight > 0
      ? overflowHeight
      : 0.0;
  return LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final bool bounded = constraints.hasBoundedHeight;
      final double? height = bounded ? constraints.maxHeight + extra : null;
      return ClipRect(
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: height,
          maxHeight: height,
          child: builder(bounded && extra > 0 ? constraints.maxHeight : null),
        ),
      );
    },
  );
}

/// 入场淡入在 [elapsed] 时刻走到的进度（0..1，线性时间轴；透明度 = easeOut(进度)）。
///
/// 真弹窗接替搜索占位卡时从占位卡当前进度接着淡（[DictionaryPopupEntry.searchPlaceholderShownFor]）：
/// 直接满不透明会让快速查词从半透明「跳」到满不透明，从 0 重来又会在交接处露底。
double popupEntranceProgressAfter(Duration? elapsed) {
  if (elapsed == null) return 0.0;
  final double t =
      elapsed.inMicroseconds / _kSlideDuration.inMicroseconds.toDouble();
  if (!t.isFinite || t <= 0) return 0.0;
  return t >= 1 ? 1.0 : t;
}

/// 搜索期加载占位卡的入场淡入：与 [parkedPopupLayer] 同一个 [_PopupEntranceFade]
/// （同时长 / 曲线 / 墨水屏归零），占位卡每次插入 Stack 都是新 State，故每次查词淡入
/// 一次。接替它的真弹窗用 [popupEntranceProgressAfter] 接着这条时间轴淡完。
Widget popupEntranceFade({required Widget child}) =>
    _PopupEntranceFade(visible: true, child: child);

/// TODO-890 姊妹项：查词弹窗**入场淡入**收口。app 外覆盖窗靠注入 CSS
/// `transition:opacity 200ms ease-out` + 双 gate 翻 `opacity 0→1` 做平滑淡入；app 内
/// 各表面（阅读器 / 视频 / 首页 / 安卓独立窗）此前经 [parkedPopupLayer] 的 [Visibility]
/// **硬切**出现，观感生硬且冷路径显得慢。此包装器把「隐藏→可见」补成
/// [_kSlideDuration] / easeOut 淡入，与 app 外覆盖窗的淡入同时长 / 曲线。
///
/// 关键：[ImplicitlyAnimatedWidget] 首帧取目标值不补间，故不能只写
/// `AnimatedOpacity(opacity: visible ? 1 : 0)`——首次挂载即 `visible:true` 的
/// 视频 / 首页 / 独立窗会跳过淡入。这里用显式 [AnimationController]：每次进入可见态把
/// 进度置到起点再 forward（含首帧即可见），镜像 app 外「shell 默认 opacity:0，reveal
/// gate 齐才翻 1」；起点可非 0，好让接替占位卡的真弹窗接着占位卡的进度淡（BUG-2734）。
class _PopupEntranceFade extends StatefulWidget {
  const _PopupEntranceFade({
    required this.visible,
    required this.child,
    this.startProgress = 0.0,
    this.onSettledChanged,
  });

  final bool visible;
  final Widget child;

  /// 「本层满不透明在屏上」翻转时回报（见 [parkedPopupLayer] 的 onEntranceSettled）。
  final ValueChanged<bool>? onSettledChanged;

  /// 进入可见态时从这个进度（0..1，见 [popupEntranceProgressAfter]）开始淡入。
  final double startProgress;

  @override
  State<_PopupEntranceFade> createState() => _PopupEntranceFadeState();
}

class _PopupEntranceFadeState extends State<_PopupEntranceFade>
    with
        SingleTickerProviderStateMixin,
        StateResourceScope<_PopupEntranceFade> {
  // 在 initState 里建，不能写成 `late final` 懒初始化：停在屏外、从没可见过的层
  // （热槽 / 停驻 realm）会拖到 dispose 才第一次建 controller，那时已不能查祖先
  // （TickerMode），直接断言失败。
  late final AnimationController _progress;
  late final Animation<double> _opacity;

  /// 最近一次 build 是否不播动效（墨水屏 / 系统「减弱动态效果」，判据
  /// [fushiMotionEnabled]）：淡入归零 = 一可见即满不透明。
  bool _instant = false;

  /// 已回报给 [_PopupEntranceFade.onSettledChanged] 的值；null = 还没回报过。
  bool? _reportedSettled;
  bool _settledReportScheduled = false;

  @override
  void initState() {
    super.initState();
    _progress = AnimationController(vsync: this, duration: _kSlideDuration)
      ..addStatusListener((AnimationStatus _) => _scheduleSettledReport());
    _opacity = CurvedAnimation(
      parent: _progress,
      curve: FushiSpringCurve.effects,
    );
    if (widget.visible) _enterVisible();
    _scheduleSettledReport();
  }

  /// 本层此刻是否满不透明地画在屏上。
  bool get _settled => widget.visible && (_instant || _progress.isCompleted);

  /// 把 [_settled] 的翻转回报给宿主。状态可能在 build 期间变（didUpdateWidget 里复位
  /// 进度、首帧即满进度），那时宿主不能 setState，所以统一挪到本帧帧末发出。
  void _scheduleSettledReport() {
    if (widget.onSettledChanged == null || _settledReportScheduled) return;
    _settledReportScheduled = true;
    schedulePostFrame((Duration _) {
      _settledReportScheduled = false;
      if (!mounted) return;
      final bool settled = _settled;
      if (settled == _reportedSettled) return;
      _reportedSettled = settled;
      widget.onSettledChanged?.call(settled);
    });
  }

  @override
  void didUpdateWidget(_PopupEntranceFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) {
      _enterVisible(); // 重新进入可见态：再淡入一次。
    } else if (!widget.visible && oldWidget.visible) {
      _progress.value = 0.0; // 隐藏即复位，避免下次瞬间满不透明。
    }
    _scheduleSettledReport();
  }

  /// 从 [_PopupEntranceFade.startProgress] 接着往 1 走；首个可见帧就是这个进度，
  /// 剩余时长按比例缩短（AnimationController.forward 自带）。
  void _enterVisible() {
    final double start = widget.startProgress;
    _progress.value = start.isFinite ? start.clamp(0.0, 1.0).toDouble() : 0.0;
    if (_progress.value < 1.0) _progress.forward();
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool instant = !fushiMotionEnabled(context);
    if (instant != _instant) {
      _instant = instant;
      _scheduleSettledReport();
    }
    return FadeTransition(
      // 不播动效（墨水屏 / 系统「减弱动态效果」）：淡入归零为瞬时显示——慢刷新屏上
      // 0→1 补间是一段灰阶残影，且弹窗「先出壳后出内容」的观感在 e-ink 上尤其糟。
      opacity: !widget.visible
          ? kAlwaysDismissedAnimation
          : (instant ? kAlwaysCompleteAnimation : _opacity),
      child: widget.child,
    );
  }
}

/// Maps a word rect reported in the popup WebView's own coordinate space
/// ([localRect] — CSS px == the WebView's logical px, origin at the WebView's
/// top-left) to absolute screen coordinates, using the WebView's *live*
/// rendered geometry via [webViewKey].
///
/// BUG-129: a nested lookup must place the child popup against the word the user
/// actually selected inside the parent popup. The parent popup's `Positioned`
/// rect is NOT the WebView's origin — the WebView sits below the popup header
/// (the index-0 audio/favorite controls, ~48px tall) and inside the popup
/// surface border, and may be scaled by ancestor transforms (appUiScale).
/// Reconstructing the rect as `localRect.shift(positioned.topLeft)` ignores all
/// of that, placing the child popup ~header-height above the real word so it
/// covers the very word being looked up. Asking the rendered WebView's
/// [RenderBox] where its corners map (`localToGlobal`) walks the real transform
/// chain, accounting for the header offset, border inset, and any scale in one
/// shot. Falls back to [fallback] only when the render box is unavailable
/// (should not happen at selection time — the parent popup is on-screen).
/// With [coordinateSpaceKey], return coordinates in that popup Stack instead.
/// BUG-2416: reader popup placement must not apply screen offsets/scale twice.
Rect popupWordScreenRect({
  required GlobalKey webViewKey,
  required Rect localRect,
  required Rect fallback,
  GlobalKey? coordinateSpaceKey,
}) {
  final RenderObject? obj = webViewKey.currentContext?.findRenderObject();
  if (obj is RenderBox && obj.attached && obj.hasSize) {
    final Offset topLeft = obj.localToGlobal(localRect.topLeft);
    final Offset bottomRight = obj.localToGlobal(localRect.bottomRight);
    if (coordinateSpaceKey != null) {
      final RenderObject? target = coordinateSpaceKey.currentContext
          ?.findRenderObject();
      if (target is! RenderBox || !target.attached || !target.hasSize) {
        return fallback;
      }
      return Rect.fromPoints(
        target.globalToLocal(topLeft),
        target.globalToLocal(bottomRight),
      );
    }
    return Rect.fromPoints(topLeft, bottomRight);
  }
  return fallback;
}

/// BUG-2054：把嵌套查词刚打开的**子层**（父层 [parentIndex] + 1）从「点击的首字符」
/// 重锚到**整词 bbox**。
///
/// 子层打开时用的锚点来自 selection.js `getSelectionRect()` —— 那是选区**首字符**的
/// 矩形（发 textSelected 时词典还没查，匹配长度未知），跨行选区时它只覆盖点击那一行，
/// 于是弹窗贴在第一行下方、正好盖住选区的第二行。查词命中后
/// [DictionaryPopupWebView.highlightSelection] 返回的 [wordLocalRect] 才是整词
/// bbox（跨行时 bottom 落在最后一行），用它重锚即可让弹窗落到整个选区之下 —— 与
/// [popupWordScreenRect] 的 BUG-129、阅读器正文车道的 BUG-767 是同一条不变式：
/// **弹窗不覆盖被查词**。
///
/// [expectedTerm] 是本次查的词，**身份门**：`pushNestedPopup` 的 `beginTop` 是在
/// `await searchDictionary` **之前**同步压栈的，所以用户在高亮 eval 的往返（WebView2
/// 一次 eval，桌面上可达数十 ms）期间再点一个词时，`truncateTo(index+1)` + `beginTop`
/// 会立刻在**同一个下标**建好另一个词的子层。只按位置取条目就会把上一个词的 bbox 锚到
/// 新子层上，弹窗停在完全无关的位置。比对词形即可挡住这种迟到回调（同词同锚，无害）。
///
/// 返回 true = 真的改了锚点（调用方若不监听 controller 需自行重建）。以下情况 no-op
/// 并返回 false，一律退回既有锚点，绝不让重锚失败影响查词：
/// - [wordLocalRect] 为 null（无匹配 / eval 失败）或退化为零面积；
/// - 子层已不在栈内（期间被更新的查词截断 / 关栈）；
/// - 子层已被换成**另一个词**（见 [expectedTerm]）；
/// - 父卡 RenderBox 不可用（[popupWordScreenRect] 回落到 [fallback]）；
/// - 算出的 rect 与现锚点相同（[DictionaryPopupController.reanchorEntry] 内部也再判
///   一次热槽与 rect 变化，不重建、不抖动）。
bool reanchorNestedPopupToWord({
  required DictionaryPopupController controller,
  required GlobalKey parentWebViewKey,
  required int parentIndex,
  required String expectedTerm,
  required Rect? wordLocalRect,
  required Rect fallback,
  GlobalKey? coordinateSpaceKey,
}) {
  if (wordLocalRect == null || wordLocalRect.isEmpty) return false;
  final int childIndex = parentIndex + 1;
  if (childIndex <= 0 || childIndex >= controller.entries.length) return false;
  final DictionaryPopupEntry child = controller.entries[childIndex];
  if (child.searchTerm != expectedTerm.trim()) return false;
  final Rect targetRect = popupWordScreenRect(
    webViewKey: parentWebViewKey,
    localRect: wordLocalRect,
    fallback: fallback,
    coordinateSpaceKey: coordinateSpaceKey,
  );
  if (targetRect == fallback || targetRect == child.selectionRect) return false;
  controller.reanchorEntry(child, targetRect);
  return true;
}

// [kPopupSearchingPlaceholderResult]（BUG-080 搜索期预挂载共享空结果）现声明于
// dictionary_popup_controller.dart，经文件头 export 在此可用（_buildBody 的
// `result ?? kPopupSearchingPlaceholderResult` 兜底与热槽 seed 是同一单例）。

/// 弹窗顶栏「← →」（弹窗内原地跳转历史，对齐 Hoshi Reader iOS `PopupView.actionBar`）
/// 的接线。宿主只在本层**发生过**原地跳转（[DictionaryPopupEntry.hasNavigationHistory]）
/// 时传入：与 Hoshi 默认（`popupActionBar=false`）一致——没跳过就不占顶栏。两颗按钮
/// 总是一起画，不可去的方向置灰（Hoshi：`.disabled` + `opacity(0.3)`），而不是消失，
/// 否则 ← 一按到底按钮就跳位。
class DictionaryPopupHistoryNav {
  const DictionaryPopupHistoryNav({
    required this.canGoBack,
    required this.canGoForward,
    required this.onBack,
    required this.onForward,
  });

  final bool canGoBack;
  final bool canGoForward;
  final VoidCallback onBack;
  final VoidCallback onForward;
}

/// 顶栏动作按钮的边长（= 命中区）：桌面 36（鼠标精确，压缩顶栏）；移动端 44——
/// 触控目标下限，不得再往下收。
///
/// 这一个值同时是**三组**控件的可见尺寸——左簇按钮组胶囊高、中段宿主 header（收藏 /
/// 有声书）胶囊高、右簇关闭圆钮直径，都等于它（BUG-3412）。中段此前被挤小不是 44 本身
/// 的问题，而是对称预留布局只给 header 留 `宽 − 2×左簇宽`；[_PopupTopBarLayout] 改为把
/// 两簇之间的全部剩余宽给 header 后，390 宽手机上 44 边长的 4 颗中段按钮放得下。
/// 「可以变小」由统一的 [kDictionaryPopupTopActionIconSize]（20 → 18）承担。
double dictionaryPopupTopActionExtent({required bool mobile}) =>
    mobile ? 44 : 36;

/// 顶栏所有动作按钮（左簇 / 中段 header / 右簇关闭 / 溢出菜单 / 制卡目标）共用的图标
/// 尺寸（BUG-3412）。宿主 header 也必须用它，不得各写各的 `size:`。
const double kDictionaryPopupTopActionIconSize = 18;

/// 顶栏所有动作按钮（左簇字号 / 导航、中段宿主 header 的收藏 / 有声书 / 视频句子动作、
/// 右簇关闭）共用的命中盒（用户 10-09「中间的收藏句子按钮比其他按钮小一圈」）。宿主的
/// [DictionaryPopupLayer.headerWidget] 里的按钮也用它，整条顶栏一个尺寸。
BoxConstraints dictionaryPopupTopActionConstraints() {
  final double extent = dictionaryPopupTopActionExtent(
    mobile: isMobilePlatform,
  );
  return BoxConstraints.tightFor(width: extent, height: extent);
}

/// 顶栏随正文一起缩放的系数（用户 10-09「顶栏按钮不随缩放变化」）。与正文 CSS zoom
/// 同一个公式（`DictionaryPopupWebViewState.popupContentZoom`：界面大小 × 词典字号/16，
/// A−/A+ / Ctrl+滚轮改的就是词典字号），夹到 [0.8, 1.5]：再小点不中，再大顶栏会吃掉
/// 正文高度。弹窗处在界面缩放中和器之下（净缩放 1），界面大小只能由这里乘进来——此前
/// 只有阅读器 header 自己乘了界面大小，左右两簇没乘，于是中间的收藏按钮与两侧大小不一。
/// 反馈 2jGkpD-iD6：[appUiScale] 传的是弹窗生效缩放 `PopupDictionaryEntry.popupUiScale`（界面大小 ×
/// 弹窗缩放系数），与正文 zoom 同源。
double dictionaryPopupTopBarScale({
  required double appUiScale,
  required double dictionaryFontSize,
}) {
  final double raw = appUiScale * dictionaryFontSize / 16.0;
  if (!raw.isFinite || raw <= 0) return 1.0;
  return raw.clamp(0.8, 1.5).toDouble();
}

/// 顶栏宽度低于此值且有 [DictionaryPopupLayer.headerWidget] 时，A−/A+ 收进
/// 「⋯」溢出菜单（2026-10 体验优化），优先保住居中 header 与关闭按钮的宽度。
const double kDictionaryPopupTopBarCompactWidth = 360;

/// 每个查词层（按其 WebView GlobalKey）的「正文已滚离顶部」状态，见
/// [DictionaryPopupLayer._scrolledUnder]。
final Expando<ValueNotifier<bool>> _popupScrolledUnderOf =
    Expando<ValueNotifier<bool>>('popupScrolledUnder');

/// 顶栏的 M3 scrolled-under 底：正文滚离顶部时淡入 surfaceContainerHigh 底，回到顶部
/// 淡回透明。玻璃设计系统与墨水屏不铺底（前者是材质、后者灰阶下色块读不出来），
/// 无可渲染词条（搜索中 / 空态）时恒透明。
/// 标出查词弹窗顶栏子树，供宿主键盘通道判「焦点是不是落在顶栏按钮上」
/// （[DictionaryPopupLayer._maybeWrapHostKeyInput]）。只做标记，不改布局。
class _PopupTopBarFocusRegion extends StatelessWidget {
  const _PopupTopBarFocusRegion({required this.child});

  final Widget child;

  /// 当前主焦点是否落在某个弹窗顶栏子树内。
  static bool containsPrimaryFocus() {
    final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
    return focused != null &&
        focused.findAncestorWidgetOfExactType<_PopupTopBarFocusRegion>() !=
            null;
  }

  @override
  Widget build(BuildContext context) => child;
}

class _PopupScrolledUnderBar extends StatelessWidget {
  const _PopupScrolledUnderBar({
    required this.scrolledUnder,
    required this.enabled,
    required this.child,
  });

  final ValueListenable<bool> scrolledUnder;
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Color? tone = dictionaryPopupToolGroupColor(context);
    if (!enabled || tone == null) return child;
    final Color under = Theme.of(context).colorScheme.surfaceContainer;
    final Duration duration = fushiMotionDuration(context, Durations.short4);
    return ValueListenableBuilder<bool>(
      valueListenable: scrolledUnder,
      child: child,
      builder: (BuildContext context, bool isUnder, Widget? child) {
        return AnimatedContainer(
          duration: duration,
          curve: FushiMotion.enter,
          decoration: BoxDecoration(
            color: isUnder ? under : under.withValues(alpha: 0),
            boxShadow: isUnder
                ? <BoxShadow>[
                    BoxShadow(
                      color: Theme.of(
                        context,
                      ).colorScheme.shadow.withValues(alpha: 0.12),
                      blurRadius: 6,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : const <BoxShadow>[],
          ),
          child: child,
        );
      },
    );
  }
}

/// 顶栏按钮组之间的间距、顶栏四周留白（M3E button group 口径）。
const double _kTopBarGroupGap = 6;
const double _kTopBarInset = 6;

/// [DictionaryPopupToolGroup] 胶囊的左右内边距。
const double _kToolGroupHorizontalPadding = 2;

/// 查词弹窗顶栏按钮组 / 关闭圆钮的 tonal 底色（[_PopupToolGroupSkin.fill]）；
/// null = 不铺。
Color? dictionaryPopupToolGroupColor(BuildContext context) =>
    _PopupToolGroupSkin.of(context).fill(context);

/// 查词弹窗顶栏按钮组的两套实现（样式契约）：按钮组外观与 tonal 底色出自同一套。
sealed class _PopupToolGroupSkin implements FushiSkinStyle {
  const _PopupToolGroupSkin();

  static _PopupToolGroupSkin of(BuildContext context) =>
      fushiStyleBySkin<_PopupToolGroupSkin>(
        context,
        material: () => const _PopupToolGroupMaterialSkin(),
        apple: () => const _PopupToolGroupAppleSkin(),
      );

  /// 按钮组胶囊 / 关闭圆钮的底色；null = 不铺。
  Color? fill(BuildContext context);

  /// 托住一组按钮（[row]）的那一层。
  Widget group(BuildContext context, Widget row);
}

/// M3E：一枚 surfaceContainerHigh 全圆角胶囊托住一组小号图标按钮；墨水屏不铺色、
/// 改 1px 描边胶囊（灰阶抖动下色块读不出来）。
final class _PopupToolGroupMaterialSkin extends _PopupToolGroupSkin {
  const _PopupToolGroupMaterialSkin();

  @override
  Color? fill(BuildContext context) => isEinkTheme(context)
      ? null
      : Theme.of(context).colorScheme.surfaceContainerHigh;

  @override
  Widget group(BuildContext context, Widget row) {
    final bool eink = isEinkTheme(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fill(context),
        shape: StadiumBorder(
          side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: _kToolGroupHorizontalPadding,
        ),
        child: row,
      ),
    );
  }
}

/// Apple：沿用原生玻璃按钮，不再套一层底。
final class _PopupToolGroupAppleSkin extends _PopupToolGroupSkin {
  const _PopupToolGroupAppleSkin();

  @override
  Color? fill(BuildContext context) => null;

  @override
  Widget group(BuildContext context, Widget row) => row;
}

/// 查词弹窗顶栏的 M3E 按钮组：一枚 surfaceContainerHigh 全圆角胶囊托住一组小号
/// 图标按钮（字号组 / 导航组 / 阅读器的收藏 + 有声书动作组），组间留白分开语义，
/// 取代旧的「一排裸图标挤在一起」。按钮自身的按压 / 悬停 / 焦点状态层不变（仍是
/// [FushiIconButton]）。玻璃设计系统沿用原生玻璃按钮、不再套一层底；墨水屏改
/// 1px 描边胶囊（灰阶抖动下色块读不出来）。
class DictionaryPopupToolGroup extends StatelessWidget {
  const DictionaryPopupToolGroup({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final Widget row = Row(mainAxisSize: MainAxisSize.min, children: children);
    return _PopupToolGroupSkin.of(context).group(context, row);
  }
}

/// [_PopupTopBarLayout] 的三个槽。
enum _PopupTopBarSlot { left, header, right }

/// 查词弹窗顶栏布局（BUG-3412）：左簇钉行首、右簇钉行尾，[DictionaryPopupLayer.headerWidget]
/// 拿两簇之间（各留 [gap]）的全部剩余宽，优先相对整条顶栏居中，放不下居中位置时夹在
/// 剩余区内——永不压到两簇（BUG-822 / BUG-826），也不因对称预留被无谓地缩小。
class _PopupTopBarLayout extends MultiChildLayoutDelegate {
  _PopupTopBarLayout({required this.gap});

  final double gap;

  @override
  void performLayout(Size size) {
    final BoxConstraints loose = BoxConstraints.loose(size);
    final Size left = layoutChild(_PopupTopBarSlot.left, loose);
    final Size right = layoutChild(_PopupTopBarSlot.right, loose);
    positionChild(
      _PopupTopBarSlot.left,
      Offset(0, (size.height - left.height) / 2),
    );
    positionChild(
      _PopupTopBarSlot.right,
      Offset(size.width - right.width, (size.height - right.height) / 2),
    );
    if (!hasChild(_PopupTopBarSlot.header)) return;
    final double start = left.width > 0 ? left.width + gap : 0;
    final double end = size.width - (right.width > 0 ? right.width + gap : 0);
    final double available = math.max(0, end - start);
    final Size header = layoutChild(
      _PopupTopBarSlot.header,
      BoxConstraints(maxWidth: available, maxHeight: size.height),
    );
    final double centred = (size.width - header.width) / 2;
    final double x = centred
        .clamp(start, math.max(start, end - header.width))
        .toDouble();
    positionChild(
      _PopupTopBarSlot.header,
      Offset(x, (size.height - header.height) / 2),
    );
  }

  @override
  bool shouldRelayout(_PopupTopBarLayout oldDelegate) => oldDelegate.gap != gap;
}

/// 顶栏溢出菜单里的动作。
enum _PopupTopBarOverflowAction { zoomOut, zoomIn, toc }

/// 每层由构造它的宿主提供。热槽复用时 entry 不变，必须另外比对会话号。
final class PopupMinePolicy {
  PopupMinePolicy({
    required this.controller,
    required this.entry,
    required this.mounted,
    required this.repository,
    required this.action,
    required this.dropPauseMark,
    required this.closeAll,
  }) : session = entry.lookupSession;

  final DictionaryPopupController controller;
  final DictionaryPopupEntry entry;
  final int session;
  final bool Function() mounted;
  final BaseAnkiRepository? Function(bool overwrite) repository;
  final AfterMiningPopupAction Function() action;
  final VoidCallback dropPauseMark;
  final VoidCallback closeAll;

  bool get current =>
      mounted() &&
      entry.lookupSession == session &&
      controller.isEntryOnScreen(entry);

  bool mayClose() =>
      current &&
      controller.lastVisibleIndex >= 0 &&
      identical(controller.entries[controller.lastVisibleIndex], entry);

  /// 选了新增重复/覆写后才做去向与权限预检。查看和取消不能进入这一步。
  static Future<MinePopupResult> write(
    BaseAnkiRepository? repo,
    Map<String, String> fields,
    Future<MinePopupResult> Function() run, {
    required bool overwrite,
  }) async {
    final bool Function() valid = PopupMineTask.captureOrigin();
    Future<MinePopupResult> dispatch() async {
      if (!valid()) return const MinePopupResult.cancelled();
      final MinePopupResult result = await run();
      if (result.accepted) PopupMineTask.accept();
      return result;
    }

    if (repo == null) return dispatch();
    return withPopupMiningSettings(
      repo,
      dispatch,
      overwrite: overwrite,
      fields: fields,
      suppressAcceptance: PopupMineTask.suppressAcceptance,
    );
  }
}

class DictionaryPopupLayer extends StatelessWidget {
  const DictionaryPopupLayer({
    required this.result,
    required this.webViewKey,
    required this.onDismiss,
    required this.onTextSelected,
    required this.onLinkClick,
    this.onMineEntry,
    this.onLookupMined,
    this.minePolicy,
    this.onDuplicateCheck,
    this.onOverwriteTargetNoteId,
    this.onMinedCardAction,
    this.onQueueOverwrite,
    this.onOpenInAnki,
    this.onCopySentence,
    this.onUpdateEntry,
    this.isSessionOnScreen,
    this.onFavoriteEntry,
    this.onFavoriteCheck,
    this.onAppendSentence,
    this.onSetSentenceContext,
    this.onClearSentenceDraft,
    this.onOpenAdvancedMining,
    this.browseBridge,
    this.onOpenInBrowse,
    this.crossAppAudio,
    this.preMineSentenceEdit = false,
    this.isSearching = false,
    this.keepWebViewWarm = false,
    this.showMiningTargetSwitch = false,
    this.hasChildPopup = false,
    this.onTapOutside,
    this.onScrolledToBottom,
    this.onRendered,
    this.onContentMetrics,
    this.onRenderError,
    this.inputSpec = const DictionaryPopupInputSpec(),
    this.onHostInputToken,
    this.debugHostOwnsPointer,
    this.headerWidget,
    this.topBarScale = 1.0,
    this.overlayWidget,
    this.isDark = false,
    this.overrideFillColor,
    this.coverFillColor,
    this.showBorder = true,
    this.bottomDocked = false,
    this.webViewOverflowHeight = 0,
    this.swipeDismissible = true,
    this.enableSwipeToClose = true,
    this.enableTouchSwipeToClose,
    this.onClose,
    this.onBack,
    this.historyNav,
    this.restoreScrollTop,
    this.lookupSession = 0,
    this.transparentDocumentBackground = false,
    this.mineShortcutAction,
    this.showResizeGrip = false,
    this.onResizeStart,
    this.onResizeUpdate,
    this.onResizeEnd,
    this.onResizeCancel,
    this.resourceSource,
    this.onRefineQuery,
    this.refineSource = '',
    this.refineTokenizer = defaultLookupRefineTokenizer,
    this.shortcutRouting = DictionaryPopupShortcutRouting.webView,
    super.key,
  });

  final DictionarySearchResult? result;

  /// 透传给 [DictionaryPopupWebView.shortcutRouting]：谁把这层登记为查词弹窗动作的执行体。
  /// controller 管的层传 [DictionaryPopupShortcutRouting.stack]。
  final DictionaryPopupShortcutRouting shortcutRouting;
  final bool isSearching;

  /// 拍板台 Um72dWD9Cz（方案 B）：「查不到」时的词块 / 修改框换词入口
  /// `(要查的词, 词块来源)`，宿主在**同一层**原地换词（空结果也换，好让用户看到
  /// 「这个词也查不到」并接着点别的）。null = 本宿主不支持（空态只显示「未找到」，
  /// 与旧行为一致）。
  final void Function(String query, String refineSource)? onRefineQuery;

  /// 本页的词块来源（[DictionaryPopupEntry.refineSource]）：非空时结果上方画一行
  /// 词块，点进来的那个高亮，可接着换词；空态里也优先用它拆词块（不然点进一个同样
  /// 查不到的词块后，词块就只剩它自己）。
  final String refineSource;

  /// 词块切分器；只有测试注入。
  final LookupRefineTokenizer refineTokenizer;

  /// 透传给 [DictionaryPopupWebView.resourceSource]：结果来自别的设备时，词典样式 /
  /// 媒体 / 发音取自那台设备。null = 本机。
  final DictionaryPopupResourceSource? resourceSource;

  /// When true, the popup's [DictionaryPopupWebView] is mounted (and stays
  /// mounted) even with no results and not searching — so the WebView cold-loads
  /// popup.html + JS + CSS ONCE while idle/hidden and is then reused warm for
  /// every later lookup. Used by the persistent warm slot in
  /// [BaseSourcePageState] (BUG-092) to kill the per-lookup white flash on the
  /// reader/video/audiobook surfaces.
  final bool keepWebViewWarm;

  /// 顶栏是否给出「制卡目标」按钮（[DictionaryPopupMiningTargetButton]：切配置 /
  /// 牌组）。只有真能制卡的宿主（制卡模块开着）才开：in-app 三车道与应用外独立查词窗
  /// （`popup_dictionary_page.dart`，Anki 设置迁 Drift 后跨进程一致，fiwDIpFep7）。
  /// 默认关，停驻热槽等不制卡的层不出现，也不去碰 Anki / 配置 provider。
  final bool showMiningTargetSwitch;

  /// TODO-869：本层弹窗是否有子（后代）弹窗。透传给 [DictionaryPopupWebView] 注入
  /// `window.__hasChildPopup`，让 popup.js 点卡片本体留白时据此关后代层（有子层才发
  /// tapOutside，叶子层不发，保持 TODO-859）。宿主按 `index < entries.length - 1` 派生。
  final bool hasChildPopup;
  final GlobalKey<DictionaryPopupRealmState> webViewKey;
  final VoidCallback onDismiss;
  final DictionaryTextSelected onTextSelected;
  final void Function(String query, Rect localRect) onLinkClick;

  /// 制卡（「+」按钮）回调。**可空**：宿主没有制卡能力（或「制卡」功能模块被关掉）
  /// 时传 null，与 [onAppendSentence] 等一样走「回调为 null 就不接线」的既有契约，
  /// 而不是挂一个点了没反应的 no-op。
  ///
  /// 制卡按钮同时受模块开关和宿主能力约束。没有制卡能力的层不提供制卡组，
  /// 独立的收藏、选词等能力仍按各自的回调接线。
  final Future<MinePopupResult> Function(Map<String, String> fields)?
  onMineEntry;

  /// 这一层经 [onMineEntry] 制的卡**被收下**（[MinePopupResult.accepted]）之后调：宿主把它交给这一页的查词事件
  /// （controller 管的层：`controller.noteLookupMined(entry, result.lookupMinedCard(fields)!)`；自己管查词的
  /// 表面交给自己的 [LookupEventSessionSet]）。app 里每个构造点都要接（停驻层这种不是查词的除外），源码守卫
  /// `lookup_event_recorder_guard_test.dart` 钉住。
  final void Function(Map<String, String> fields, MinePopupResult result)?
  onLookupMined;

  /// TODO-270 D：覆盖「最新制的那张卡」（笔记句柄 + 新字段）。null 时弹窗不进
  /// 「最新可改」第三态，点 ✓ 仍走旧的查重/再制流程（向后兼容）。
  final Future<MinePopupResult> Function(
    AnkiNoteHandle note,
    Map<String, String> fields,
  )?
  onUpdateEntry;

  /// BUG-3652 续：这一层此刻是否仍在屏上（宿主模型真值，通常是
  /// `controller.isEntryOnScreen(entry)`）。透传给 [DictionaryPopupWebView]：制卡失败
  /// 回包回来时弹窗已不在，原因就改由宿主 toast，而不是交给一个没人看的弹窗。null =
  /// 挂载期间一直在屏上。
  final bool Function()? isSessionOnScreen;

  /// 查重（词条渲染时问 Anki「这张卡已经有了吗」）。**可空**：与 [onMineEntry] 同
  /// 进同退——制卡不可用时传 null，弹窗既不画 ✓ 也不发查重探测。
  final Future<bool> Function(
    String expression,
    String reading,
    MiningRequestOverrides? overrides,
  )?
  onDuplicateCheck;

  /// TODO-614：覆写范围=「全部」时按内容反查可覆写的已存在笔记句柄（多张取最近），
  /// 透传给 [DictionaryPopupWebView] 让更早的卡也能进「✓↩ 最新可改」态。null 时弹窗
  /// 维持旧两态行为（默认 latest）。
  final Future<AnkiNoteHandle?> Function(String expression, String reading)?
  onOverwriteTargetNoteId;

  /// TODO-1007/1008：点 ✓（卡已存在）弹操作选择（覆写/新增重复卡/查看·在 Anki 中打开），
  /// 命中多张让用户选。透传给 [DictionaryPopupWebView]。null 时回退旧两态行为。
  ///
  /// `openChooser`：用户用的是「管理」手势（右键 / 长按 ✓），宿主必须弹选择单；单击时
  /// 为 false，「允许重复」开着就直接新增（`ankiMinedTapMinesNewDirectly`）。
  final Future<MinePopupResult> Function(
    Map<String, String> fields, {
    bool openChooser,
  })?
  onMinedCardAction;

  /// BUG-3492：卡还在后台写入时的覆盖请求（排队、落地后自动覆盖），透传给
  /// [PopupMiningBridge.onQueueOverwrite]。null = 宿主没有后台写入这条路。
  final Future<QueuedOverwriteReply> Function(Map<String, String> fields)?
  onQueueOverwrite;

  /// TODO-1360 / BUG-2051：已制卡的词旁 ↗「在 Anki 中打开卡片」按钮回调，透传给
  /// [DictionaryPopupWebView]。宿主把 Anki 浏览器过滤到「Anki 认为这个词已有的卡」
  /// （判据与画 ✓ 的查重同源），并回传三态结局供弹窗就地提示。
  final Future<AnkiOpenWordOutcome> Function(String expression, String reading)?
  onOpenInAnki;

  /// 「复制当前句」的宿主回调，透传给 [PopupSentenceBridge.onCopySentence]。
  final Future<String> Function()? onCopySentence;
  final Future<bool> Function(Map<String, String> fields)? onFavoriteEntry;
  final Future<bool> Function(String expression, String reading)?
  onFavoriteCheck;

  /// TODO-270 F/G「查词窗口多句合一制卡」(乙方案)：弹窗「+句」追加当前句到宿主草稿，
  /// 返回累积句数。null 时弹窗不渲染「+句」按钮（纯查词页 / 视频 E 未接入前向后兼容）。
  final Future<int> Function()? onAppendSentence;

  /// TODO-393：「上 N 句 / 下 N 句」上下文选择回调，透传给 webview。
  final Future<int> Function(int prevCount, int nextCount)?
  onSetSentenceContext;

  /// TODO-382「+句」可撤销：弹窗点「清空已加句子」清空宿主草稿，返回清空后句数（恒 0）。
  /// 与 [onAppendSentence] 同生命周期：支持草稿的表面非空，纯查词页 null（不渲染清空入口）。
  final Future<int> Function()? onClearSentenceDraft;

  /// 「高级制卡」：弹窗点某词条「高级制卡」→ 宿主弹 app 原生顶层对话框。透传给 webview；
  /// null 时弹窗不渲染该按钮（宿主只在制卡模块开着时接线）。
  final OpenAdvancedMiningCallback? onOpenAdvancedMining;

  /// 词典翻阅的桥，组成 [AppPopupBridgeHost.browse]（宿主有翻阅时卡头画
  /// 「在 X 中翻阅」）。
  final DictionaryBrowseBridge? browseBridge;
  final void Function(String dictionary, String key)? onOpenInBrowse;

  /// 跨应用语音缓存的查词快照，透传给 webview（见 [AppPopupBridgeHost.crossAppAudio]）。
  final Future<CrossAppAudioSnapshot?>? crossAppAudio;

  /// 「编辑例句后制卡」入口，透传给 webview（见 [DictionaryPopupWebView.preMineSentenceEdit]）。
  final bool preMineSentenceEdit;
  final VoidCallback? onTapOutside;
  final VoidCallback? onScrolledToBottom;
  final VoidCallback? onRendered;

  /// JS 内容高度与当前 WebView 视口高度。宿主用二者差值自适应外壳总高。
  final void Function(double contentHeight, double viewportHeight)?
  onContentMetrics;

  /// TODO-058 fail-safe：弹窗 WebView 主框架加载失败时触发，宿主据此立即翻可见
  /// 挂起的冷层（加载失败也显示，不卡死）。
  final VoidCallback? onRenderError;

  /// 弹窗内要交回宿主的输入集合（键盘 token + 鼠标按钮），见 [DictionaryPopupInputSpec]。
  final DictionaryPopupInputSpec inputSpec;

  /// [inputSpec] 命中时弹窗回传的 token。
  final ValueChanged<String>? onHostInputToken;

  /// 仅测试注入：覆盖 [hostOwnsDictionaryPopupPointerInput]（默认 null = 按运行平台）。
  @visibleForTesting
  final bool? debugHostOwnsPointer;
  final Widget? headerWidget;

  /// 顶栏整体缩放（宿主传 [dictionaryPopupTopBarScale]）。按钮、
  /// 图标与 [headerWidget] 一起等比缩放，跟随正文的 A−/A+。
  final double topBarScale;
  final Widget? overlayWidget;
  final bool isDark;
  final Color? overrideFillColor;

  /// 搜索中 / 真实空结果盖板的底色；缺省按 [overrideFillColor] 推导。面板本身透明
  /// 的宿主（app 外查词窗基础层，卡片底色由外层画）必须显式给一个不透明色：盖板
  /// 透明 = 没盖住热槽 WebView，popup.js 自己画的「未找到」会和 Flutter 占位叠成两份。
  final Color? coverFillColor;
  final bool showBorder;
  final bool swipeDismissible;

  /// TODO-407②：平台级"滑动关闭"开关。与 [swipeDismissible] 取并（两者皆真才挂
  /// [SwipeDismissWrapper]）：调用方用 [swipeDismissible] 表达"此层是否允许滑关"
  /// （如 popup_dictionary_page 基础层 false），用 [enableSwipeToClose] 表达"当前
  /// 平台/偏好是否允许滑关"（Windows/Linux 默认 false）。
  final bool enableSwipeToClose;

  /// BUG-2770：「滑动关闭」的**触摸半边**开关（手指 / 触控笔）。[enableSwipeToClose]
  /// 为假而本值为真时，顶栏 / 整窗改挂 `touchOnly` 的 [SwipeDismissWrapper]、正文仍挂
  /// 触摸横拖检测器——鼠标照旧不能滑关（BUG-299），触屏能。宿主传
  /// [ReaderFushiSource.enableTouchSwipeToClose]；null = 跟随 [enableSwipeToClose]
  /// （旧调用点语义逐字不变）。
  final bool? enableTouchSwipeToClose;

  /// TODO-407①：顶层右端"X 关闭"按钮的回调。非空时弹窗顶栏渲染一个始终可关的 X
  /// （任何平台、即便滑关被禁用也能关）。点 X 走各表面既有的关闭汇聚点。
  final VoidCallback? onClose;

  /// TODO-485：嵌套层左端"返回"按钮的回调。非空时弹窗顶栏渲染一个不依赖滑动
  /// 的返回入口，语义是关闭当前子层并回到父层。
  final VoidCallback? onBack;

  /// 弹窗内原地跳转的 ← → 历史导航（见 [DictionaryPopupHistoryNav]）。null = 不画。
  /// 与 [onBack] 语义不同：[onBack] 是关掉**一层**弹窗，这里是在**同一层**的历史页
  /// 间来回。
  final DictionaryPopupHistoryNav? historyNav;

  /// 透传 [DictionaryPopupWebView.restoreScrollTop]：后退 / 前进回到历史页时该页离开
  /// 时的滚动位（[DictionaryPopupEntry.restoreScrollTop]）；常态 null。
  final double? restoreScrollTop;

  /// 透传 [DictionaryPopupWebView.lookupSession]（[DictionaryPopupEntry.lookupSession]）。
  /// 不按 entry 驱动的宿主（串流页等）留默认 0。
  final int lookupSession;

  /// TODO-1065：转发给 [DictionaryPopupWebView] —— 本层属「app 外 / 悬浮字幕」独立
  /// 查词窗（popup_main 宿主）时 true，令弹窗 `<html>` 透明消除整窗泛白（默认 false =
  /// in-app 行为，见 DictionaryPopupWebView.transparentDocumentBackground）。
  final bool transparentDocumentBackground;

  /// 宿主页面上「点＋制卡」真正响应的键盘动作，只用于「＋」按钮的快捷键提示。
  /// 见 [DictionaryPopupWebView.mineShortcutAction]。
  final ShortcutAction? mineShortcutAction;

  /// 弹窗尺寸拖拽（2026-07-13 设计 Phase B）：为真时在弹窗右下角叠一个可拖拽把手，
  /// 拖动 = 可视化地改「最大宽/高」偏好（`popupMaxWidth/Height`，与设置页两滑杆同一
  /// 真值）。仅 app 内 reader / video 两宿主开启（默认 false，app 外覆盖窗 / 嵌套返回层
  /// 不受影响）。三个回调都非空时才真正渲染并接线把手。
  final bool showResizeGrip;

  /// 拖拽开始：宿主据此把当前基准尺寸存入预览态（[onResizeUpdate] 累积于其上）。
  final VoidCallback? onResizeStart;

  /// 拖拽进行：[deltaPx] 是本次指针增量位移（弹窗盒坐标系，已缩放逻辑像素）。宿主
  /// 经 `resolveDraggedLookupSize` 折算回基准并实时预览。
  final void Function(Offset deltaPx)? onResizeUpdate;

  /// 拖拽结束：宿主把预览尺寸一次性落偏好（`setPopupMaxWidth/Height`）。
  final VoidCallback? onResizeEnd;

  /// 拖拽被竞技场中途取消（不走 [onResizeEnd]）：宿主借此丢弃预览态、还原到已落库
  /// 尺寸，避免弹窗悬停在预览尺寸；偏好从不会因取消被写坏。
  final VoidCallback? onResizeCancel;

  /// 拖拽把手的测试锚点（widget 测试用 `find.byKey` 定位后模拟 pan）。
  static const Key resizeGripKey = ValueKey<String>(
    'dictionary-popup-resize-grip',
  );

  /// 本层是否是「底部停靠」的整宽面板（`popup_bottom_docked`）。
  ///
  /// 只影响**贴边处的观感**：dock 面板的矩形铺满屏幕最左到最右（见 [dockedPopupRect]
  /// 的 `horizontalInset`），此时卡片圆角的四段弧会在屏幕左右缘露出背景色，看起来就是
  /// 「全宽没铺满」。为真时把圆角摊平成直角，让 surface 真正边到边（BUG-2439）。跟随
  /// 选区的普通弹窗四周都有留白，保持既有圆角。
  final bool bottomDocked;

  /// WebView 比正文可见区**多**布局出来的高度（逻辑像素，≥0），多出部分裁掉。
  ///
  /// 自适应高度（BUG-1651）的宿主把外壳收到内容高度，但让 WebView 始终按「外壳取
  /// 用户最大高度」时的正文高度布局、顶端对齐、超出部分裁剪。这样内容增减（换词、
  /// 分页追加词条）只改裁剪框，原生 WebView 表面尺寸不变：Windows 上 WebView2 表面
  /// 改尺寸要重建 WGC 帧池、新尺寸的帧晚于 Flutter 布局到达，那几帧旧帧被 [Texture]
  /// 拉伸到新矩形里——用户看到的「查词框内容先放大一帧再缩回」「高度一格一格撑开」。
  /// app 外覆盖窗在 DOM 内改卡片高度，本来就没有这个问题。
  ///
  /// 前提：外壳比最大高度矮时，内容本就完整落在可见区内（外壳 = 内容高度），被裁掉的
  /// 只是空白；外壳顶到最大高度时本值为 0，与改前逐字节一致。0 = 不裁剪（默认）。
  final double webViewOverflowHeight;

  /// TODO-406/407：滑动关闭是否生效——平台/偏好开关（[enableSwipeToClose]）与调用方
  /// 层级开关（[swipeDismissible]）同时为真才挂 [SwipeDismissWrapper]。
  bool get _swipeActive => swipeDismissible && enableSwipeToClose;

  /// BUG-2770：触摸类指针的滑关是否生效。[_swipeActive] 为真时恒真（全指针都放行）。
  bool get _touchSwipeActive =>
      swipeDismissible &&
      (enableSwipeToClose || (enableTouchSwipeToClose ?? enableSwipeToClose));

  /// BUG-2770：给顶栏 / 整窗挂滑关包装。鼠标滑关开 → 全指针包装（旧行为）；只有触摸
  /// 滑关开 → `touchOnly` 包装；都关 → 原样返回。
  Widget _wrapSwipeDismiss(Widget child) {
    if (!_touchSwipeActive) return child;
    return SwipeDismissWrapper(
      sensitivity: ReaderFushiSource.instance.dismissSwipeSensitivity,
      onDismiss: onDismiss,
      touchOnly: !_swipeActive,
      child: child,
    );
  }

  /// 本层正文是否已滚离顶部（顶栏 scrolled-under 底色的唯一真值）。按 [webViewKey]
  /// 挂在 [Expando] 上：层是无状态 widget，而 WebView 身份（同一把 GlobalKey）跨重建
  /// 稳定，键被回收时通知器随之回收。
  ValueNotifier<bool> get _scrolledUnder =>
      _popupScrolledUnderOf[webViewKey] ??= ValueNotifier<bool>(false);

  /// 顶栏按钮的命中区（见 [dictionaryPopupTopActionExtent]）。
  static double get _topActionExtent =>
      dictionaryPopupTopActionExtent(mobile: isMobilePlatform);

  static BoxConstraints get _topActionConstraints => BoxConstraints.tightFor(
    width: _topActionExtent,
    height: _topActionExtent,
  );

  final PopupMinePolicy? minePolicy;

  Future<MinePopupResult> _submit(
    Map<String, String> fields,
    Future<MinePopupResult> Function(Map<String, String>) send, {
    bool overwrite = false,
    bool chooser = false,
  }) async {
    final PopupMinePolicy? policy = minePolicy;
    if (policy == null) {
      final MinePopupResult result = await send(fields);
      if (result.accepted && !overwrite && !chooser) {
        onLookupMined?.call(fields, result);
      }
      return result;
    }
    if (!policy.current) return const MinePopupResult.cancelled();
    return closePopupAfterAcceptedMine(
      (Map<String, String> copy) => chooser
          ? send(copy)
          : PopupMinePolicy.write(
              policy.repository(overwrite),
              copy,
              () => send(copy),
              overwrite: overwrite,
            ),
      action: policy.action,
      dropPauseMark: policy.dropPauseMark,
      closeAll: policy.closeAll,
      isCurrent: policy.mayClose,
      report: overwrite ? null : onLookupMined,
      acceptResult: !chooser,
    )(Map<String, String>.of(fields));
  }

  Future<MinePopupResult> Function(Map<String, String> fields)?
  _mineEntryReportingLookup() {
    final mine = onMineEntry;
    return mine == null
        ? null
        : (Map<String, String> fields) => _submit(fields, mine);
  }

  Future<QueuedOverwriteReply> _queueOverwrite(
    Map<String, String> fields,
  ) async {
    final PopupMinePolicy? policy = minePolicy;
    if (policy != null && !policy.current) return const QueuedOverwriteReply();
    final QueuedOverwriteReply reply = await onQueueOverwrite!(fields);
    if (reply.accepted && policy != null && policy.mayClose()) {
      applyAfterMiningPopupAction(
        policy.action(),
        dropPauseMark: policy.dropPauseMark,
        closeAll: policy.closeAll,
      );
    }
    return reply;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final fillColor = overrideFillColor ?? colorScheme.surface;
    // 搜索中 / 空结果的不透明盖板与面板实际底色同色系（[fushiPopupPanelColor]）。
    final Color coverColor =
        coverFillColor ??
        (overrideFillColor == null
            ? fushiPopupPanelColor(context, fillColor)
            : fillColor);

    final Widget? topBar = _buildTopBar(context);
    final Widget body = _buildContent(context, coverColor);

    final Widget surfaceChild;
    if (topBar != null) {
      // TODO-406：可拖/可滑区收敛到顶栏（header + X）。WebView 正文 body 不在
      // [SwipeDismissWrapper] 的 Listener 子树内——正文里左键框选的指针位移序列
      // 不再冒泡进滑动判定，彻底消除"框选误触滑动关闭"。
      // BUG-2770：鼠标滑关关时仍按触摸开关挂 touchOnly 包装。
      final Widget topRegion = _wrapSwipeDismiss(
        _PopupTopBarFocusRegion(child: topBar),
      );
      // M3E（2026-10-06，用户：「这条线很丑」）：顶栏与正文之间不再画常驻硬分隔线
      // （旧 TODO-1187 的 0.5px Divider）。未滚动时两者只靠间距区分；正文一离开顶部，
      // 顶栏铺上一层 surfaceContainerHigh 底（M3 top app bar 的 scrolled-under），
      // 回到顶部再淡回透明。判据来自 WebView 的 `popupScrolledUnder` 回报。
      surfaceChild = Column(
        children: <Widget>[
          _PopupScrolledUnderBar(
            scrolledUnder: _scrolledUnder,
            enabled: _hasRenderableResults,
            child: topRegion,
          ),
          Expanded(child: body),
        ],
      );
    } else {
      // 无顶栏的层（如 app 外查词页 popup_dictionary_page 的嵌套返回层）保留旧的
      // 整窗滑动语义，不改其既有横滑返回行为；其余表面顶层恒有顶栏走上面分支。
      surfaceChild = body;
    }

    final Widget surface = FushiPopupSurface(
      color: fillColor,
      showBorder: showBorder,
      // dock 面板贴着屏幕左右缘，圆角摊平才是真正的「整宽」（BUG-2439）。
      borderRadius: bottomDocked ? BorderRadius.zero : null,
      clipBehavior: showBorder ? Clip.antiAlias : Clip.none,
      // BUG-1692：本 surface 里装的是原生 WebView（平台视图）。描边默认走
      // foregroundPainter、画在 WebView **之后**且 bounds 覆盖整个浮层，macOS engine
      // 据此把整块浮层写进 FlutterMutatorView 的 _hitTestIgnoreRegion，`hitTest:`
      // 处处 return nil ⇒「查词框点哪都没反应」。挪到 WebView 之前绘制即解除。
      borderOnForeground: false,
      child: surfaceChild,
    );

    // TODO-805：弹窗的「关闭命中区」必须等于弹窗的可视矩形。宿主把弹窗摆在
    // [parkedPopupLayer] 的 `Positioned` 矩形里，全屏 dismiss barrier 是这块矩形的
    // **补集**（点矩形外 → barrier → 关一层）。但 [FushiPopupSurface] 是 `Material`，
    // 圆角 `Clip.antiAlias` 让 `RenderPhysicalShape.hitTest` 按圆角形状裁剪命中：圆角
    // 弧外的角落（仍在 `Positioned` 矩形内、视觉上仍是弹窗）命中假 → 漏到下面的
    // barrier → 关窗；透明 WebView 正文外的余白、顶栏空白同理。用户因此感到「点击
    // 消失的位置和弹窗外边有差异」。包一层 `HitTestBehavior.opaque` 的吸收层，使整个
    // `Positioned` 矩形（含圆角余白）一律命中真值、停在弹窗层不再下穿 barrier；空
    // `onTap` 在竞技场必输给任何子识别器，按钮 / WebView / 顶栏滑动判定一律不受影响。
    //
    // TODO-880：手机滑关回归 + 桌面开关不生效都在这一层修。TODO-406 把可滑区砍到 40px
    // 顶栏后，那条裸 [SwipeDismissWrapper] 的 `Listener` 与本 opaque 吸收层 + header
    // 按钮在窄带里同处竞技场，横拖被判成 tap / 被按钮吞 → 手机滑关失效；桌面 716
    // barrier 横拖只在弹窗矩形**外**生效，用户在弹窗本体上拖永远到不了它 → 开关「开了
    // 也没用」。在 **同一个** opaque GestureDetector 上追加 `onHorizontalDrag*`：tap 与
    // 横拖共享一个识别器，Flutter 竞技场天然把单击走 `onTap`、横拖走 drag，互斥不互吞，
    // 可滑区自然恢复到整窗（含顶栏 + 正文外余白），与 805 前体验一致。受
    // [enableSwipeToClose] 门控（关时只 onTap 如旧）；阈值/灵敏度与顶栏 wrapper、716
    // barrier 同源（[swipeDismissThreshold] + [dismissSwipeSensitivity]）。双向水平
    // （左右皆可）。顶栏原 wrapper 保留（冗余但无害）。
    //
    // 仅有顶栏的层让本吸收层兼管「弹窗本体横拖关」（[bodySwipe]=true）；无顶栏的层
    // （popup_dictionary_page 嵌套返回层）仍交给下方整窗 [SwipeDismissWrapper]，本层只
    // onTap 吸收命中，避免两条路径同时触发 [onDismiss] 双关。
    // BUG-2770：正文检测器本身只认触摸类指针，门控跟触摸开关走——此前跟鼠标开关
    // （[_swipeActive]）一起关，Windows/Linux 默认触屏也滑不关，属误伤。
    final bool bodySwipe = _touchSwipeActive && topBar != null;
    final Widget content = _BodySwipeDismissDetector(
      enableSwipeToClose: bodySwipe,
      onDismiss: onDismiss,
      child: surface,
    );

    final Widget shell = topBar != null ? content : _wrapSwipeDismiss(content);

    // 底层合成的网页档（视频站点）里查词框画在 WebView2 子窗口上面：登记成输入区，
    // 否则点击全落进网页（underlay_composition.dart）。
    return UnderlayInputRegion(
      child: _maybeWrapHostKeyInput(
        _maybeWrapHostPointerInput(_maybeWrapResizeGrip(shell)),
      ),
    );
  }

  /// BUG-1347 键盘那一半：Flutter 焦点落在弹窗子树里时，把绑到宿主动作的按键交回宿主。
  ///
  /// 「第一层有效、嵌套无效」就断在焦点链上：视频/首页查词把整棵浮层挂在**根 Overlay**
  /// （为了盖过 media_kit 全屏路由），而宿主的快捷键入口是**页面自己那层**
  /// `Focus(onKeyEvent:)`。用户点弹窗里的词唤出嵌套层时，平台视图会把 Flutter 焦点
  /// 请求过去（`custom_platform_view` 的 `onPointerDown` → `requestFocus`），此后
  /// `KeyEvent` 沿 根 Overlay → Navigator → App 冒泡，**永远到不了**宿主页面的 `Focus`
  /// ——不只是关词典，整条宿主快捷键通道都断。第一层之所以有效，只是因为它是从页面里
  /// 点出来的、焦点还留在页面上。
  ///
  /// 在弹窗层自己挂 `Focus` 接住即可：命中就交回宿主并消费，未命中返回 `ignored`
  /// 继续冒泡（弹窗在页面 `Stack` 里的宿主——如阅读器——照旧走它原本那条链，不双触发）。
  /// `canRequestFocus: false` + `skipTraversal`：本节点只做拦截，不参与遍历、不抢焦点。
  ///
  /// 与弹窗内的 JS 桥天然互斥，故**不需要平台判据**：按键只会到达其中一个——DOM 收得到
  /// keydown 的平台（Android 等原生 WebView），Flutter 这边根本收不到 `KeyEvent`。
  Widget _maybeWrapHostKeyInput(Widget child) {
    final ValueChanged<String>? sink = onHostInputToken;
    if (sink == null || inputSpec.keyTokens.isEmpty) return child;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        // 只在按下沿触发：关词典是一次性动作，按住不该逐层关掉整条弹窗栈
        // （与 JS 桥的 `forwardRepeats: false` 同语义）。
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        // 顶栏按钮（阅读器有声控制 / 视频收藏星标 …）持 Flutter 焦点时，方向键是
        // 按钮间遍历、Enter / 空格是激活——属于控件自己，不截走交给宿主；与 JS 桥
        // 放行输入框 / 键盘聚焦控件同一条原则。
        if (dictionaryPopupTopBarOwnsKey(event.logicalKey) &&
            _PopupTopBarFocusRegion.containsPrimaryFocus()) {
          return KeyEventResult.ignored;
        }
        final String? token = dictionaryPopupKeyToken(
          key: event.logicalKey,
          modifiers: activeModifierKeys(),
          spec: inputSpec,
        );
        if (token == null) return KeyEventResult.ignored;
        sink(token);
        return KeyEventResult.handled;
      },
      child: child,
    );
  }

  /// BUG-1269 复诉（鼠标键那一半）：在**宿主拥有指针**的平台（Windows，见
  /// [hostOwnsDictionaryPopupPointerInput]）就地消费绑到弹窗表面的鼠标键。
  ///
  /// 为什么不能只靠弹窗里的 JS 桥：Windows 的 WebView2 是无窗口 composition 模式，
  /// 指针先到 Flutter 再由 fork 转发进去，而 fork 的 `PointerButton` 枚举里**没有**
  /// 侧键——后退/前进在转发前就被折成 `none` 丢掉。于是「关闭词典」绑侧键时，弹窗
  /// DOM 里根本不会发生 `mousedown`，桥永远拿不到 `Mouse3`/`Mouse4`。而指针明明已经
  /// 到过 Flutter：这里旁听同一次按下即可，不必让 native 把它送进 WebView 再绕回来
  /// （那样还会顺带打开 Chromium 的「侧键=历史后退」，阅读器正文换章有历史会乱跳）。
  ///
  /// 只旁听、不消费：[Listener] 默认 `deferToChild`，且不做任何 hit-test 拦截，
  /// WebView 的正常点击 / 划词 / 滑动关闭 / 尺寸把手全部照旧（Never break userspace）。
  /// 命中后走的 token 与 JS 桥**完全同形**（`Mouse<n>`），汇进同一个
  /// [onHostInputToken] → 同一个 resolve → 同一个宿主落地入口，没有第二套语义。
  ///
  /// ## 它同样必须认领这次按下（BUG-2031 第二条腿）
  ///
  /// 本层与 `LookupDismissBarrier` 是同一个几何问题的两半：barrier 覆盖弹窗矩形
  /// **之外**，本层覆盖矩形**之内**。两者都是 app 根鼠标兜底 [Listener]
  /// （`wrapWithGlobalNavigation`）的**后代**——Flutter 的命中收集沿命中路径把每一层
  /// 都加进 result，`opaque` / `deferToChild` 只影响**同层兄弟**方向要不要继续测试，
  /// 从不阻止祖先进入 result。所以只调 [onHostInputToken] 就往下走，根兜底照样收到
  /// 同一次按下：侧键绑「返回上一级」时，指针压在浮窗**上**按一下 = 关词典 **+**
  /// 退书，而键盘 Esc 在同样状态下只关词典。barrier 那一半已由 BUG-2031 修掉，本层
  /// 当时漏了，症状只是从「浮窗外」挪到了「浮窗上」。
  ///
  /// **认领判据是「指针落在谁的表面上」，不是「动作最终做没做成」**：token 折得出来
  /// 就说明这个按钮在弹窗那套输入表里（[dictionaryPopupPointerToken] 只对
  /// `inputSpec.mouseButtons` 里的按钮出 token），而指针此刻确实压在弹窗表面上——
  /// 所有权在这一刻是确定的，与 [onHostInputToken] 内部走到哪一级、关了几层无关。
  ///
  /// 这与**页面根**那条腿按「执行体是否真的 handled」认领的差异是**有意的**：那里
  /// 指针落在页面自己的表面上，页面 scope 与 universal / global 谁都没有几何上的
  /// 优先权，只能按「本层是否真消费」定夺，否则「解析到了但没执行」会把外层的合法
  /// 绑定白白挡掉。本层没有这个歧义——弹窗表面就是弹窗的。
  Widget _maybeWrapHostPointerInput(Widget child) {
    final ValueChanged<String>? sink = onHostInputToken;
    // 判据默认取运行平台；测试显式注入，否则同一份守卫在 Windows 上过、Linux CI 上
    // 静默变成另一条分支（本机绿 / CI 绿但测的不是同一件事）。
    final bool byHost =
        debugHostOwnsPointer ?? hostOwnsDictionaryPopupPointerInput;
    if (sink == null || !byHost) return child;
    return Listener(
      onPointerDown: (PointerDownEvent event) {
        if (event.kind != PointerDeviceKind.mouse) return;
        dispatchClaimedMouseAction(event, () {
          final String? token = dictionaryPopupPointerToken(
            buttons: event.buttons,
            spec: inputSpec,
          );
          // 折不出 token = 这个按钮不属于弹窗输入表 ⇒ 本层不是所有者，**不认领**，
          // 让 app 根兜底照常解析同一按钮上的 universal / global 绑定。
          if (token == null) return false;
          sink(token);
          return true;
        });
      },
      child: child,
    );
  }

  /// 尺寸拖拽（Phase B）：仅当 [showResizeGrip] 且已接线 [onResizeUpdate] 时，在弹窗
  /// 盒右下角叠一个拖拽把手。把手是 [Stack] 的**同级顶层**（不在 [SwipeDismissWrapper]
  /// / [_BodySwipeDismissDetector] 子树内），其 `HitTestBehavior.opaque` 在右下角吸收
  /// 命中，pan 识别器在竞技场天然赢过下面的滑关/关窗判定，故绝不破坏既有滑动关闭 /
  /// barrier / 嵌套弹窗几何（Never break userspace）。外层 [Stack] 填满宿主给的
  /// `Positioned` 盒，把手钉在 `right:0,bottom:0`（右下），向右增宽、向下增高——弹窗可能
  /// 锚在词上方，几何 recompute 由 `resolvePopupRect` 处理，无需在此关心锚点方向。
  Widget _maybeWrapResizeGrip(Widget shell) {
    if (!showResizeGrip || onResizeUpdate == null) return shell;
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned.fill(child: shell),
        Positioned(
          right: 0,
          bottom: 0,
          // BUG-1692：把手排在浮层 WebView **之后**绘制。不自带 RepaintBoundary 就会
          // 并进上层那张 cull rect = 整个浮层的 PictureLayer，macOS engine 把整块浮层
          // 写进 FlutterMutatorView 的 _hitTestIgnoreRegion ⇒ WebView 全域收不到鼠标
          // 事件。包一层让忽略区收缩到把手自身那一小角。
          child: RepaintBoundary(
            child: _PopupResizeGrip(
              key: resizeGripKey,
              onStart: onResizeStart,
              onUpdate: onResizeUpdate!,
              onEnd: onResizeEnd,
              onCancel: onResizeCancel,
            ),
          ),
        ),
      ],
    );
  }

  /// 顶栏 = 可选的 [headerWidget]（reader 音频控制 / video 句子收藏星标）叠加
  /// 左端返回按钮（[onBack]）/ 右端关闭按钮（[onClose]）。三者都空时返回 null。
  ///
  /// BUG-822：旧实现用 [Stack] 把三组按钮各自 [Align] 叠在同一水平带上——左端 A−/A+、
  /// 全宽居中的 [headerWidget]（音频控制最多 4 颗按钮 ≈ 144px）、右端关闭。这是「重叠即
  /// 设计」：三层互不预留空间，弹窗宽度收窄到 [kLookupPopupMinWidth]（250）或 UI 缩放放大
  /// 时，居中的音频行向两侧张开压到 A−/A+ 与关闭按钮上，视觉上按钮相互重叠。
  ///
  /// 改成一条 [Row] 顺序排布：左簇（返回/A−/A+）→ 弹性居中的 header → 右簇（关闭）。左右
  /// 簇定宽钉在两端，中段用 [Expanded] 吃掉剩余宽度并让 header 在其中 [Center] 居中——header
  /// 被夹在两簇之间的有界宽度里，Row 顺序排布天然不重叠（消除特殊情况）。header 自身在窄宽
  /// 下的收缩由内容侧负责（reader 音频行用 `FittedBox(scaleDown)` 等比缩小，见
  /// `buildPopupAudioControls`），本层只给它有界宽度、不再全宽居中压到两侧。[Center] 给
  /// header 的是 loose 约束（0..剩余宽），故 header 即便是贪婪/无限宽（`double.infinity`）也
  /// 被夹到剩余宽，绝不抛无界宽异常；同时保住 [ReaderChromeScaler] 需要的有界宽（UI 缩放
  /// 不失效）。header 缺省（app 外覆盖窗）时中段退化成 [Spacer]，行为与旧的「只有 A−/A+ +
  /// 关闭」一致。
  ///
  /// BUG-3412：三段排布现由 [_PopupTopBarLayout] 完成（语义同上：两簇钉两端、header 拿
  /// 两簇之间的有界宽，能相对整条顶栏居中就居中），三组控件共用同一边长与图标尺寸。
  Widget? _buildTopBar(BuildContext context) {
    if (headerWidget == null &&
        onClose == null &&
        onBack == null &&
        historyNav == null) {
      return null;
    }

    // 2026-10 体验优化：窄宽（且有居中 header）时 A−/A+ 收进「⋯」菜单。
    // LayoutBuilder 只读本层拿到的有界宽度，不改 BUG-822 的 Row 三段结构。
    //
    // 用户 10-09「顶栏按钮不随缩放变化」：整条顶栏按 [topBarScale] 等比缩放——在
    // 「宽 / scale」的逻辑宽度里排好，再用 FittedBox 放回实际宽度，按钮 / 图标 /
    // header 一起变大变小，命中区与绘制一致（FittedBox 的变换参与命中测试）。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double scale = topBarScale.isFinite && topBarScale > 0
            ? topBarScale
            : 1.0;
        final bool bounded =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite;
        final double? logicalWidth = bounded
            ? constraints.maxWidth / scale
            : null;
        final bool compact =
            headerWidget != null &&
            logicalWidth != null &&
            logicalWidth < kDictionaryPopupTopBarCompactWidth;
        final Widget row = _buildTopBarRow(context, compact: compact);
        if (logicalWidth == null || scale == 1.0) return row;
        // 外层定死实际宽度：顶栏在 Column 里拿到的是宽松约束，FittedBox 自己会缩成
        // 子尺寸（logicalWidth）而不放大。
        return SizedBox(
          width: constraints.maxWidth,
          child: FittedBox(
            fit: BoxFit.fitWidth,
            alignment: Alignment.topCenter,
            child: SizedBox(width: logicalWidth, child: row),
          ),
        );
      },
    );
  }

  Widget _buildTopBarRow(BuildContext context, {required bool compact}) {
    final String backTooltip = MaterialLocalizations.of(
      context,
    ).backButtonTooltip;
    final DictionaryPopupHistoryNav? nav = historyNav;

    // 左簇：返回（可选）+ 历史 ← →（可选）+ A−/A+ 字号按钮（TODO-1353）。定宽，钉在行首。
    // M3E：导航与字号各自落进一枚 tonal 胶囊按钮组（[DictionaryPopupToolGroup]），
    // 组与组之间留 6，不再是一排挤在一起的裸图标。
    final List<Widget> navButtons = <Widget>[
      if (onBack != null)
        FushiIconButton(
          icon: Icons.arrow_back,
          size: kDictionaryPopupTopActionIconSize,
          tooltip: backTooltip,
          constraints: _topActionConstraints,
          padding: EdgeInsets.zero,
          onTap: onBack,
        ),
      if (nav != null) ...<Widget>[
        FushiIconButton(
          key: const ValueKey<String>('popup_history_back'),
          icon: Icons.arrow_back,
          size: kDictionaryPopupTopActionIconSize,
          tooltip: t.popup_history_back,
          constraints: _topActionConstraints,
          padding: EdgeInsets.zero,
          enabled: nav.canGoBack,
          onTap: nav.onBack,
        ),
        FushiIconButton(
          key: const ValueKey<String>('popup_history_forward'),
          icon: Icons.arrow_forward,
          size: kDictionaryPopupTopActionIconSize,
          tooltip: t.popup_history_forward,
          constraints: _topActionConstraints,
          padding: EdgeInsets.zero,
          enabled: nav.canGoForward,
          onTap: nav.onForward,
        ),
      ],
    ];
    final List<Widget> textButtons = <Widget>[
      if (compact)
        _buildOverflowMenuButton(context)
      else ...<Widget>[
        _buildZoomFontButton(context, zoomIn: false),
        _buildZoomFontButton(context, zoomIn: true),
        if (kPopupTocSearchFeatureEnabled && _hasRenderableResults)
          _buildTocButton(),
      ],
      // 用户建议 #fiwDIpFep7：制卡目标（配置 / 牌组）就地切换，紧凑档也保留——
      // 它是一颗菜单键，本身就是「收起」形态。
      if (showMiningTargetSwitch)
        DictionaryPopupMiningTargetButton(constraints: _topActionConstraints),
    ];
    final Widget leftCluster = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (navButtons.isNotEmpty) ...<Widget>[
          DictionaryPopupToolGroup(children: navButtons),
          const SizedBox(width: _kTopBarGroupGap),
        ],
        DictionaryPopupToolGroup(children: textButtons),
      ],
    );

    // 右簇：关闭按钮（可选）。定宽，钉在行尾。缺省时用 0 宽占位保持 Row 结构一致。
    // M3E：关闭是独立的一颗 tonal 圆钮（与按钮组胶囊同色同高），不和动作混在一组。
    final Widget rightCluster = onClose != null
        ? FushiIconButton(
            icon: Icons.close,
            size: kDictionaryPopupTopActionIconSize,
            backgroundColor: dictionaryPopupToolGroupColor(context),
            tooltip: t.dialog_close,
            constraints: _topActionConstraints,
            // 底色画在 padding 盒上：内边距补到整个命中区，tonal 圆与命中区同大。
            padding: EdgeInsets.all(
              (_topActionExtent - kDictionaryPopupTopActionIconSize) / 2,
            ),
            onTap: onClose,
          )
        : const SizedBox.shrink();

    // 中段：header 相对**整条顶栏**居中（用户 10-09「中间的收藏句子按钮没居中」），
    // 放不下时向两簇之间的剩余区滑动，而不是缩小（BUG-3412）。
    //
    // 10-09 的实现按「较宽一簇」两侧对称预留，header 只拿到 `宽 − 2×左簇宽`：手机上左簇
    // 是 A− / A+ / 制卡目标三颗，对称预留把中段压到放不下 4 颗，header 的 FittedBox 只好
    // 整体 scaleDown 到一半大——同一条顶栏出现三种尺寸（用户 iOS 截图）。现在由
    // [_PopupTopBarLayout] 给 header 「左簇与右簇之间」的全部剩余宽，能居中就居中，
    // 不能就夹在剩余区内；只有连剩余区都放不下时才轮到内容侧 FittedBox 收缩。
    // BUG-822 / BUG-826 的不重叠不变式不变（header 永远落在两簇之间）。
    final Widget bar = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: _kTopBarInset,
        vertical: _kTopBarInset / 2,
      ),
      child: CustomMultiChildLayout(
        delegate: _PopupTopBarLayout(gap: _kTopBarGroupGap),
        children: <Widget>[
          LayoutId(id: _PopupTopBarSlot.left, child: leftCluster),
          LayoutId(id: _PopupTopBarSlot.right, child: rightCluster),
          if (headerWidget != null)
            LayoutId(id: _PopupTopBarSlot.header, child: headerWidget!),
        ],
      ),
    );

    // 顶栏高度 = 按钮边长 + 上下各 [_kTopBarInset]/2 的留白，有无 header 一致：中段
    // header 的按钮与两簇共用 [dictionaryPopupTopActionConstraints]（同一个边长），
    // 三组胶囊 / 圆钮同高（BUG-3412）。
    return SizedBox(height: _topActionExtent + _kTopBarInset, child: bar);
  }

  /// 溢出菜单项内容：图标 + 文字（菜单项本身已是 MD3 PopupMenuItem）。
  static Widget _overflowMenuLabel(IconData icon, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      // FushiIcon：Apple 设计系统下换 SF 风格字形（裸 Icon 不换）。
      FushiIcon(icon, size: 20),
      const SizedBox(width: 12),
      Flexible(child: Text(label)),
    ],
  );

  /// 窄宽顶栏的「⋯」溢出菜单：A−/A+（与独立按钮走同一条 zoomFontStep 路径）。
  Widget _buildOverflowMenuButton(BuildContext context) {
    return FushiPopupMenuButton<_PopupTopBarOverflowAction>(
      key: const ValueKey<String>('popup_topbar_overflow'),
      tooltip: MaterialLocalizations.of(context).showMenuTooltip,
      padding: EdgeInsets.zero,
      onSelected: (_PopupTopBarOverflowAction action) {
        switch (action) {
          case _PopupTopBarOverflowAction.zoomOut:
            final DictionaryPopupWebViewState? webState =
                webViewKey.webViewState;
            if (webState != null) {
              webState.zoomFontStep(zoomIn: false);
            } else {
              DictionaryPopupLayoutViewState.activeInstance?.zoomFontStep(
                zoomIn: false,
              );
            }
          case _PopupTopBarOverflowAction.zoomIn:
            final DictionaryPopupWebViewState? webState =
                webViewKey.webViewState;
            if (webState != null) {
              webState.zoomFontStep(zoomIn: true);
            } else {
              DictionaryPopupLayoutViewState.activeInstance?.zoomFontStep(
                zoomIn: true,
              );
            }
          case _PopupTopBarOverflowAction.toc:
            webViewKey.webViewState?.toggleTableOfContents();
        }
      },
      itemBuilder: (BuildContext context) =>
          <PopupMenuEntry<_PopupTopBarOverflowAction>>[
            PopupMenuItem<_PopupTopBarOverflowAction>(
              value: _PopupTopBarOverflowAction.zoomOut,
              child: _overflowMenuLabel(
                Icons.text_decrease,
                t.popup_font_size_decrease,
              ),
            ),
            PopupMenuItem<_PopupTopBarOverflowAction>(
              value: _PopupTopBarOverflowAction.zoomIn,
              child: _overflowMenuLabel(
                Icons.text_increase,
                t.popup_font_size_increase,
              ),
            ),
            if (kPopupTocSearchFeatureEnabled && _hasRenderableResults)
              PopupMenuItem<_PopupTopBarOverflowAction>(
                value: _PopupTopBarOverflowAction.toc,
                child: _overflowMenuLabel(Icons.toc, t.popup_header_button_toc),
              ),
          ],
      child: ConstrainedBox(
        constraints: _topActionConstraints,
        child: const Center(
          child: FushiIcon(
            Icons.more_horiz,
            size: kDictionaryPopupTopActionIconSize,
          ),
        ),
      ),
    );
  }

  /// TODO-1353 复诉：弹窗顶栏可见的 A−/A+ 手动字号按钮。点按经
  /// [DictionaryPopupWebViewState.zoomFontStep] 走与 Ctrl+滚轮完全同一条 JS 步进路径
  /// （同 [8,72] 夹紧、就地改 zoom 即时生效不闪烁、popupZoomFont 回调持久化到
  /// dictionaryFontSize），三端一致；WebView 未挂载（无结果占位/搜索中）时安全 no-op。
  ///
  /// BUG-1033：这里原本在 [FushiIconButton] 外面**又**套了一层 [Tooltip]，而
  /// [FushiIconButton] 自己已经为纯图标形态包了一层。两层嵌套下，更靠近 child 的内层
  /// 先命中 hover，外层那句「Ctrl+滚轮也可缩放」从来没机会显示——桌面用户看到的一直是
  /// 只有标签的单行气泡，TODO-1353 想给的提示等于没给。现在收成一层：把完整 message 直接
  /// 交给 [FushiIconButton.tooltip]，由那唯一一层负责显示（并带
  /// [kIconButtonTooltipHoverDelay] 悬停延迟，避免子弹窗落到光标下就自动冒泡盖住父层正文）。
  Widget _buildZoomFontButton(BuildContext context, {required bool zoomIn}) {
    final String label = zoomIn
        ? t.popup_font_size_increase
        : t.popup_font_size_decrease;
    // 桌面才提 Ctrl+滚轮：移动端没有滚轮，多这行只会让气泡更长。
    final String message = isDesktopPlatform
        ? '$label\n${t.dictionary_font_size_zoom_hint}'
        : label;
    return FushiIconButton(
      icon: zoomIn ? Icons.text_increase : Icons.text_decrease,
      size: kDictionaryPopupTopActionIconSize,
      tooltip: message,
      constraints: _topActionConstraints,
      padding: EdgeInsets.zero,
      onTap: () {
        final DictionaryPopupWebViewState? webState = webViewKey.webViewState;
        if (webState != null) {
          webState.zoomFontStep(zoomIn: zoomIn);
        } else {
          DictionaryPopupLayoutViewState.activeInstance?.zoomFontStep(
            zoomIn: zoomIn,
          );
        }
      },
    );
  }

  /// 「目录」：开 / 关弹窗里的总目录（全部词条 × 词典，见 popup.js 文件末「查词弹窗目录 +
  /// 内容内搜索」）。WebView 未挂载时安全 no-op。
  Widget _buildTocButton() {
    return FushiIconButton(
      key: const ValueKey<String>('popup_topbar_toc'),
      icon: Icons.toc,
      size: kDictionaryPopupTopActionIconSize,
      tooltip: t.popup_toc_button_tip,
      constraints: _topActionConstraints,
      padding: EdgeInsets.zero,
      onTap: () => webViewKey.webViewState?.toggleTableOfContents(),
    );
  }

  /// TODO-1187：本层是否有可渲染词条（词条或汉字结果）。header 与 body 之间的分隔线
  /// 只在此为真时才画（无结果/搜索中不画，消除悬空多余横线）；[_buildBody] 也据此决定
  /// 是挂 WebView 还是「未找到搜索结果」占位。单一真相源，避免两处判据漂移。
  bool get _hasRenderableResults =>
      result != null &&
      (result!.entries.isNotEmpty || result!.kanjiResults.isNotEmpty);

  Widget _buildBody(BuildContext context, Color fillColor) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    final bool hasRenderableResults = _hasRenderableResults;
    // 真实空结果（查过了、没词条）：热槽上用不透明「未找到」盖板盖住 WebView，
    // 非热槽层直接渲染同一占位（无 WebView）。
    // BUG-2784：「查过了」按**不是空闲占位单例**判定，而不是「查询词非空」。点到
    // ♡ / ♪ / ～ 这类纯符号时，查词前的清洗把它剥成空串，查询确实跑完了、只是没
    // 东西可查；旧判据把它当成占位，于是露出一个空 WebView 的白框。
    final bool isRealEmptyResult =
        !isSearching &&
        !hasRenderableResults &&
        result != null &&
        !identical(result, kPopupSearchingPlaceholderResult);

    // BUG-080: mount the WebView as soon as the lookup starts (while still
    // searching, before results arrive) so popup.html + JS + CSS cold-load in
    // PARALLEL with the synchronous FFI lookup instead of serially after it.
    // The WebView is transparent (settings) and popup.css body background
    // defaults to `transparent` until results push theme vars, so the empty
    // preload simply shows the themed popup surface behind the spinner — no
    // flash. Real results are pushed via the WebView's didUpdateWidget when
    // they arrive. A finished search with no results on a NON-warm layer falls
    // through to the placeholder below (no WebView kept).
    //
    // BUG-2588：热槽（keepWebViewWarm）的 WebView **无论结果如何都留在树上**——seed
    // 空结果、搜索中、真实空结果三态一致。此前真实空结果会落到下面的 Flutter 占位、
    // 把带 GlobalKey 的热槽 WebView 整个 unmount：视频页 Shift 悬停换词换到一个没
    // 词条的字位（助词 / 单字）时，上一词还在飞的 `Runtime.evaluate` + 60 Hz WGC 泵
    // 尚在 Tick，平台线程就同步走 `ICoreWebView2Controller::Close()` +
    // `DestroyWindow`（fork `in_app_webview.cpp` 析构），用户报整机卡死；且热槽被
    // 拆后下一次换词退化为冷建 WebView2，BUG-094 的预热白白丢掉。「别露出热槽空白
    // 壳」的诉求改由下面的不透明「未找到」盖板满足，与搜索中盖板同一手法。
    if (hasRenderableResults || isSearching || keepWebViewWarm) {
      final bool useFushiLayout =
          !keepWebViewWarm &&
          hasRenderableResults &&
          ReaderFushiSource.instance.popupRenderEngine == 'fushi_layout' &&
          FushiLayoutRuntime.isAvailable;
      // 页面的 `window.lookupPending`：查询状态（宿主传入的 isSearching = 控制器条目
      // 状态）× 本层此刻是否在屏上。停驻 / seed / 复位 ⇒ false，页面不起循环加载动画；
      // 复用热槽激活查词 ⇒ true（占位单例不变也会推，见 DictionaryPopupWebView）。
      final bool layerOnScreen = _PopupLayerVisibility.of(context);
      final bool lookupPending = popupLookupPending(
        layerVisible: layerOnScreen,
        isSearching: isSearching,
        result: result,
      );
      final Widget webViewWidget = popupWebViewOverflow(
        overflowHeight: webViewOverflowHeight,
        builder: (double? visibleHeight) => DictionaryPopupWebView(
          key: webViewKey,
          resourceSource: resourceSource,
          visibleViewportHeight: visibleHeight,
          transparentDocumentBackground: transparentDocumentBackground,
          mineShortcutAction: mineShortcutAction,
          result: result ?? kPopupSearchingPlaceholderResult,
          lookupPending: lookupPending,
          restoreScrollTop: restoreScrollTop,
          lookupSession: lookupSession,
          hasChildPopup: hasChildPopup,
          preMineSentenceEdit: preMineSentenceEdit,
          host: AppPopupBridgeHost(
            shortcutRouting: shortcutRouting,
            selection: PopupSelectionBridge(
              onTextSelected: onTextSelected,
              onLinkClick: onLinkClick,
            ),
            mining: onMineEntry == null
                ? null
                : PopupMiningBridge(
                    onMineEntry: _mineEntryReportingLookup(),
                    ownsMedia: minePolicy != null,
                    onUpdateEntry: onUpdateEntry == null
                        ? null
                        : (AnkiNoteHandle note, Map<String, String> fields) =>
                              _submit(
                                fields,
                                (Map<String, String> f) =>
                                    onUpdateEntry!(note, f),
                                overwrite: true,
                              ),
                    isSessionOnScreen: isSessionOnScreen,
                    onDuplicateCheck: onDuplicateCheck,
                    onOverwriteTargetNoteId: onOverwriteTargetNoteId,
                    onMinedCardAction: onMinedCardAction == null
                        ? null
                        : (
                            Map<String, String> fields, {
                            bool openChooser = false,
                          }) => _submit(
                            fields,
                            (Map<String, String> f) =>
                                onMinedCardAction!(f, openChooser: openChooser),
                            chooser: true,
                          ),
                    onQueueOverwrite: onQueueOverwrite == null
                        ? null
                        : _queueOverwrite,
                    onOpenInAnki: onOpenInAnki,
                    onOpenAdvancedMining: onOpenAdvancedMining,
                  ),
            favorites: onFavoriteEntry == null && onFavoriteCheck == null
                ? null
                : PopupFavoriteBridge(
                    onFavoriteEntry: onFavoriteEntry,
                    onFavoriteCheck: onFavoriteCheck,
                  ),
            sentences:
                onCopySentence == null &&
                    onAppendSentence == null &&
                    onSetSentenceContext == null &&
                    onClearSentenceDraft == null
                ? null
                : PopupSentenceBridge(
                    onCopySentence: onCopySentence,
                    onAppendSentence: onAppendSentence,
                    onSetSentenceContext: onSetSentenceContext,
                    onClearSentenceDraft: onClearSentenceDraft,
                  ),
            crossAppAudio: crossAppAudio,
            reading: null,
            browse: browseBridge == null || onOpenInBrowse == null
                ? null
                : PopupBrowseBridge(
                    links: browseBridge!,
                    onOpenInBrowse: onOpenInBrowse!,
                  ),
            layout: PopupLayoutBridge(
              onTapOutside: onTapOutside,
              onScrolledToBottom: onScrolledToBottom,
              onScrolledUnderChanged: (bool under) =>
                  _scrolledUnder.value = under,
              onRendered: onRendered,
              onContentMetrics: onContentMetrics,
              onRenderError: onRenderError,
              forwardScrollToHost: false,
              onTopPullReleased: null,
            ),
            input: onHostInputToken == null
                ? null
                : PopupInputBridge(
                    inputSpec: inputSpec,
                    onHostInputToken: onHostInputToken!,
                  ),
          ),
          layerOnScreen: layerOnScreen,
        ),
      );
      return Stack(
        children: [
          if (useFushiLayout)
            _PopupFushiLayoutFallbackHost(
              result: result!,
              resourceSource: resourceSource,
              onTextSelected: onTextSelected,
              onLinkClick: onLinkClick,
              onMineEntry: _mineEntryReportingLookup(),
              onRendered: onRendered,
              onContentMetrics: onContentMetrics,
              onRenderError: onRenderError,
              fallbackWebView: webViewWidget,
            )
          else
            webViewWidget,
          // 搜索期且还没有词条时，用一层不透明主题色盖板（带进度条）盖住 WebView。
          // 视频（mixin reuseWarmSlot）会在结果就绪前就把热槽设为可见，此刻 WebView
          // 是空载——Windows 的 inappwebview fork 不完全尊重 transparentBackground，
          // 会露出白底（用户报「白屏等一会才出字」）。盖板把这段空白替换成与弹窗同色的
          // 加载态，待词条到达即撤掉露出已渲染内容。书内查词结果就绪后才可见
          // （那时 hasRenderableResults=true 不触发）、分页 load-more 有词条也不触发，故只对
          // 视频这条「可见+搜索中+无词条」路径生效，四个表面共用同一组件、观感一致。
          //
          // 盖板常驻在树里（[FushiDeferredLoading] 撤场后是零尺寸空盒）：底色立即铺上
          // 盖住空载 WebView，加载指示器（MD3 Expressive 变形 / Apple 菊花 / 墨水屏沙漏）
          // 150ms 后才淡入——快查询不闪；一旦露出至少停 300ms 再整层淡出，结果随之淡入，
          // 不会一闪而过。查询中**绝不**出「未找到」：那只属于下面的真实空结果。
          Positioned.fill(
            child: FushiDeferredLoading(
              active: isSearching && !hasRenderableResults,
              background: fillColor,
            ),
          ),
          // BUG-2588：热槽真实空结果——盖板而不是拆 WebView（见上）。ColoredBox 命中
          // 行为 opaque，WebView 收不到穿透的指针事件。
          if (isRealEmptyResult)
            Positioned.fill(
              child: ColoredBox(
                color: fillColor,
                child: _buildNoResultsPlaceholder(context, tokens),
              ),
            ),
        ],
      );
    }

    // 非热槽层：只有查询真的结束且为空（[isRealEmptyResult]）才出「未找到」；还没有
    // 结果（null / 搜索期占位单例）是加载中，不是空——旧实现在这里一律画「未找到」，
    // 查词开始到结果落地之间会闪一下假空态。
    if (!isRealEmptyResult) {
      return FushiDeferredLoading(active: true, background: fillColor);
    }
    return _buildNoResultsPlaceholder(context, tokens);
  }

  Widget _buildNoResultsPlaceholder(
    BuildContext context,
    FushiDesignTokens tokens,
  ) {
    // M3E 空态：主题色 tonal 色块里的 search_off + 标题 + 一句建议，整体居中
    // （[FushiPlaceholderMessage] 同一实现，带弹入动效）。宿主把空结果层收成
    // `kLookupPopupEmptyHeight`（见 DictionaryPopupEntry.layoutAutoFitHeight），不再
    // 是一整块最大高度的空面板。
    // 反馈 vXYKPudf7U：空态写明查的是哪个词——取词结果和读者以为点中的词对不上
    // （漫画 OCR 粘词、点到词中间）时，一眼能看出问题在取词而不在词典。
    // 拍板台 Um72dWD9Cz：宿主支持换词时，空态里把查询词拆成可点的词块 + 「修改」，
    // OCR 多框进的词 / 认错的字就地自救。
    final void Function(String query, String refineSource)? refine =
        onRefineQuery;
    final String source = _refineSourceFor(result?.searchTerm);
    final bool showRefine = refine != null && source.isNotEmpty;
    // BUG-5489：查不到是因为词典文件不在 / 读不到时如实说，不只是「未找到」。
    final String? fileNotice = dictionaryLookupFileNotice(
      DictionaryFileHealthMonitor.instance.value,
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: FushiPlaceholderMessage(
          icon: FushiIcons.searchOff,
          message: result?.remoteUnreachable == true
              ? t.sync_err_peer_unreachable
              : dictionaryPopupNoResultsMessage(result?.searchTerm),
          detailMaxLines: fileNotice == null ? 3 : 5,
          detail:
              fileNotice ??
              (showRefine
                  ? t.dictionary_popup_refine_hint
                  : t.settings_search_empty_hint),
          action: showRefine
              ? LookupRefinePanel(
                  key: const ValueKey<String>('lookup-refine-empty'),
                  source: source,
                  currentTerm: result?.searchTerm ?? '',
                  onQuery: refine,
                  tokenizer: refineTokenizer,
                )
              : null,
        ),
      ),
    );
  }

  /// 词块来源：本页记着的来源优先（从词块点进来的页），否则就是本页查不到的词。
  String _refineSourceFor(String? searchTerm) {
    final String recorded = refineSource.trim();
    if (recorded.isNotEmpty) return recorded;
    return searchTerm?.trim() ?? '';
  }

  /// 结果页上方的一行词块（只在从词块 / 修改框点进来、且查到了的页上画）。
  /// 结构恒定：不画时是零尺寸的 [SizedBox]，下面的 WebView 永远在同一个树深度，
  /// 不会因为这一行的有无而被搬家重建（见 [popupWebViewOverflow] 同一条约束）。
  Widget _buildRefineBar(BuildContext context) {
    final void Function(String query, String refineSource)? refine =
        onRefineQuery;
    final bool show =
        refine != null &&
        refineSource.trim().isNotEmpty &&
        _hasRenderableResults;
    // 关动效时 duration 归零，SDK AnimatedSize 零时长会在布局中自我置脏，走 FushiAnimatedSize。
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      alignment: Alignment.topCenter,
      child: show
          ? LookupRefinePanel(
              key: const ValueKey<String>('lookup-refine-bar'),
              source: refineSource.trim(),
              currentTerm: result?.searchTerm ?? '',
              onQuery: refine,
              compact: true,
              tokenizer: refineTokenizer,
            )
          : const SizedBox(width: double.infinity),
    );
  }

  Widget _buildContent(BuildContext context, Color fillColor) {
    Widget body = _buildBody(context, fillColor);
    if (overlayWidget != null) {
      body = Stack(
        children: [
          body,
          Positioned.fill(child: overlayWidget!),
        ],
      );
    }
    // header 不再在此处包 Column——顶栏（header + X）由 [build] 经 [_buildTopBar]
    // 渲染并与 body 拆成上下两块，使 swipe 只裹顶栏、body 脱离滑动判定（TODO-406）。
    // 词块行（拍板台 Um72dWD9Cz）排在 WebView **之前**绘制：macOS 上画在平台视图
    // 之后的 Flutter 层会被并进命中忽略区（BUG-1692），这里不会。
    return Column(
      children: <Widget>[
        _buildRefineBar(context),
        Expanded(child: body),
      ],
    );
  }
}

/// TODO-880：弹窗本体（含顶栏）的「opaque 命中吸收 + 水平滑动关闭」收口层。
///
/// 永远是 `HitTestBehavior.opaque` 的吸收层（TODO-805：整个 `Positioned` 矩形命中真
/// 值、不下穿 barrier，按钮/WebView 不受影响）。
///
/// BUG-1242：这里不能再注册 Flutter `HorizontalDragGestureRecognizer`。Windows
/// `CustomPlatformView` 的触摸通过 raw pointer 注入 WebView2；父层横拖识别器一旦把稍带
/// 横向抖动的纵向滚动赢进 gesture arena，平台视图会收到 cancel，表现就是查词结果滑好几次
/// 才偶尔响应。改用不参与竞技场的 raw [Listener] 旁路观察触摸轨迹：只有明确横向主导才算
/// 滑关候选，纵向轨迹永不取消 WebView 的原生滚动。
///
/// 当 [enableSwipeToClose] 为真时，明确横向的触摸拖动在**抬手**时按累计 dx 是否过
/// [swipeDismissThreshold]（灵敏度取 [dismissSwipeSensitivity]，与顶栏 wrapper / 716
/// barrier 同源）判定：过了直接 [onDismiss]（关一层，与点 × 同一条路径），没过什么都不做。
/// 双向水平（左右皆可）。鼠标拖选不参与本体滑关，避免正文框选触发关闭。
///
/// BUG-4925：这一划期间 WebView 选区变成了新的非空选区（长按选字后拖动、拖选区柄调整
/// 范围）——收到子树冒泡的 [PopupSelectionChangedNotification]——本划作废、抬手不关。
/// 与覆盖窗横滑脚本 `kPopupTouchSideSwipeReleaseJs` 同一条选区判据；划之前就留着的
/// 旧选区不挡滑关。
///
/// 用户 2026-11-06：拖动期间弹窗**一动不动**，不再跟手平移 / 淡出 / 补间滑出。Android
/// 混合合成下那段跟手平移只挪了原生 WebView，Flutter 画的顶栏和卡框原地不动，看起来是
/// 「正文在框里横着滚」（录屏），让人以为弹窗能左右滚动。见 [SwipeDismissWrapper]。
class _BodySwipeDismissDetector extends StatefulWidget {
  const _BodySwipeDismissDetector({
    required this.enableSwipeToClose,
    required this.onDismiss,
    required this.child,
  });

  final bool enableSwipeToClose;
  final VoidCallback onDismiss;
  final Widget child;

  @override
  State<_BodySwipeDismissDetector> createState() =>
      _BodySwipeDismissDetectorState();
}

/// 弹窗入场淡入时长（[_PopupEntrance]）。
const Duration _kSlideDuration = Duration(milliseconds: 200);

class _BodySwipeDismissDetectorState extends State<_BodySwipeDismissDetector> {
  /// 当前仍按下的可触摸指针。出现第二根指针后，本轮手势永久失效，直到所有指针
  /// 都抬起；不能在其中一根抬起后把剩余指针重新解释成一次新的单指横滑。
  final Set<int> _activePointers = <int>{};
  int? _trackedPointer;
  Offset? _pointerStart;

  /// null=尚未判轴，true=横拖关闭候选，false=纵向/斜向滚动（交还 WebView）。
  bool? _pointerIsHorizontal;

  /// BUG-4925：本划进行中 WebView 选区变过（拖选区柄 / 长按选字），抬手不滑关。
  bool _selectionChangedDuringGesture = false;

  double get _threshold =>
      swipeDismissThreshold(ReaderFushiSource.instance.dismissSwipeSensitivity);

  void _onPointerDown(PointerDownEvent event) {
    if (!widget.enableSwipeToClose || !isTouchLikePointer(event.kind)) {
      return;
    }
    _activePointers.add(event.pointer);
    if (_trackedPointer != null || _activePointers.length != 1) {
      // BUG-1242：第二根指针必须立即取消第一根的 dismiss tracking。旧实现直接
      // return，第一根之后的 move/up 仍可越过阈值关闭弹窗。
      _clearTrackedPointer();
      return;
    }
    _trackedPointer = event.pointer;
    _pointerStart = event.position;
    _pointerIsHorizontal = null;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _trackedPointer || _pointerStart == null) return;
    if (_pointerIsHorizontal != null) return;
    final Offset delta = event.position - _pointerStart!;
    if (delta.distanceSquared < 64) return;
    // 强横向意图才滑关。其余轨迹固定判为正文滚动，后续即使偏回横向也不反抢。
    _pointerIsHorizontal = delta.dx.abs() > delta.dy.abs() * 1.5;
  }

  void _onPointerUp(PointerUpEvent event) {
    _activePointers.remove(event.pointer);
    if (event.pointer != _trackedPointer) return;
    final bool horizontal =
        _pointerIsHorizontal == true && !_selectionChangedDuringGesture;
    final double accumulated = _pointerStart == null
        ? 0
        : event.position.dx - _pointerStart!.dx;
    _clearTrackedPointer();
    if (horizontal && accumulated.abs() > _threshold) widget.onDismiss();
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _activePointers.remove(event.pointer);
    if (event.pointer != _trackedPointer) return;
    _clearTrackedPointer();
  }

  void _clearTrackedPointer() {
    _trackedPointer = null;
    _pointerStart = null;
    _pointerIsHorizontal = null;
    _selectionChangedDuringGesture = false;
  }

  bool _onSelectionChanged(PopupSelectionChangedNotification notification) {
    if (_trackedPointer != null) _selectionChangedDuringGesture = true;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: NotificationListener<PopupSelectionChangedNotification>(
        onNotification: _onSelectionChanged,
        child: widget.child,
      ),
    );
  }
}

/// 尺寸拖拽把手的边长（逻辑像素）。桌面常显、移动端可触摸拖。
const double _kResizeGripSize = 18.0;

/// 查词弹窗右下角的尺寸拖拽把手（Phase B）。渲染成常见的对角抓手纹样，接 pan 手势：
/// 起手 [onStart]（宿主存当前基准尺寸）、拖动 [onUpdate]（增量位移，宿主折算+实时预览）、
/// 松手 [onEnd]（宿主落偏好）。`HitTestBehavior.opaque` 让整块把手区域吸收命中，pan
/// 识别器在竞技场赢过下面的滑关/关窗，绝不误触。桌面附带右下拉伸鼠标指针。
class _PopupResizeGrip extends StatelessWidget {
  const _PopupResizeGrip({
    required this.onUpdate,
    this.onStart,
    this.onEnd,
    this.onCancel,
    super.key,
  });

  final VoidCallback? onStart;
  final void Function(Offset deltaPx) onUpdate;
  final VoidCallback? onEnd;

  /// pan 被手势竞技场中途夺走（不走 [onEnd]）时触发：宿主借此丢弃预览态、还原到
  /// 已落库尺寸，避免弹窗停在预览尺寸的悬挂态（偏好从不会因取消被写坏）。
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final Color color = Theme.of(
      context,
    ).colorScheme.onSurfaceVariant.withValues(alpha: 0.55);
    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpLeftDownRight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: onStart == null ? null : (_) => onStart!(),
        onPanUpdate: (DragUpdateDetails details) => onUpdate(details.delta),
        onPanEnd: onEnd == null ? null : (_) => onEnd!(),
        onPanCancel: onCancel,
        child: CustomPaint(
          size: const Size.square(_kResizeGripSize),
          painter: _ResizeGripPainter(color),
        ),
      ),
    );
  }
}

/// 把手纹样：右下角两道由长到短的对角线（越靠角越长），是跨平台通用的 resize 抓手观感。
class _ResizeGripPainter extends CustomPainter {
  const _ResizeGripPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    const double margin = 3.0;
    // 靠角的长线 + 更靠角的短线，形成阶梯状对角抓手。
    canvas.drawLine(
      Offset(size.width - margin, size.height - margin * 5),
      Offset(size.width - margin * 5, size.height - margin),
      paint,
    );
    canvas.drawLine(
      Offset(size.width - margin, size.height - margin * 3),
      Offset(size.width - margin * 3, size.height - margin),
      paint,
    );
  }

  @override
  bool shouldRepaint(_ResizeGripPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 在单次弹窗实例内优先挂载 [DictionaryPopupLayoutView]，若触发协议/宿主异常则无缝切换至
/// 传入的 [fallbackWebView]，保证不丢失查词结果。
class _PopupFushiLayoutFallbackHost extends StatefulWidget {
  const _PopupFushiLayoutFallbackHost({
    required this.result,
    required this.fallbackWebView,
    this.resourceSource,
    this.onTextSelected,
    this.onLinkClick,
    this.onMineEntry,
    this.onRendered,
    this.onContentMetrics,
    this.onRenderError,
  });

  final DictionarySearchResult result;
  final DictionaryPopupResourceSource? resourceSource;
  final Widget fallbackWebView;
  final DictionaryTextSelected? onTextSelected;
  final void Function(String query, Rect localRect)? onLinkClick;
  final Future<MinePopupResult> Function(Map<String, String> fields)?
  onMineEntry;
  final VoidCallback? onRendered;
  final void Function(double contentHeight, double viewportHeight)?
  onContentMetrics;
  final VoidCallback? onRenderError;

  @override
  State<_PopupFushiLayoutFallbackHost> createState() =>
      _PopupFushiLayoutFallbackHostState();
}

class _PopupFushiLayoutFallbackHostState
    extends State<_PopupFushiLayoutFallbackHost> {
  bool _fellBack = false;

  @override
  void didUpdateWidget(_PopupFushiLayoutFallbackHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result != widget.result && _fellBack) {
      _fellBack = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_fellBack) return widget.fallbackWebView;
    return DictionaryPopupLayoutView(
      result: widget.result,
      resourceSource: widget.resourceSource,
      onTextSelected: widget.onTextSelected,
      onLinkClick: widget.onLinkClick,
      onMineEntry: widget.onMineEntry,
      onRendered: widget.onRendered,
      onContentMetrics: widget.onContentMetrics,
      onRenderError: widget.onRenderError,
      onFallbackToWebView: () {
        if (mounted && !_fellBack) {
          setState(() => _fellBack = true);
        }
      },
    );
  }
}
