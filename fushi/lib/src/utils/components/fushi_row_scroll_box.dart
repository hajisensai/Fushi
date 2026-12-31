import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:material_ui/material_ui.dart';

/// 表单里的一段等高行列表：最多露出 [maxVisibleRows] 行，再多就在框内滚动。
///
/// 行高固定，所以「放不放得下」在 build 时就知道：放不下时整个列表是一个焦点停靠点，
/// ↑ / ↓ 一行、PageUp / PageDown 一屏、Home / End 到头尾地滚动；已经滚到头时不吃这个
/// 方向键，焦点照常移到相邻控件。放得下时不占 Tab 位。
///
/// 纯布局 / 内容层，与设计系统无关（滚动条由 [FushiScrollbar] 分两套）。
class FushiRowScrollBox extends StatefulWidget {
  const FushiRowScrollBox({
    required this.rowExtent,
    required this.rowCount,
    required this.semanticsLabel,
    required this.builder,
    this.maxVisibleRows = 8.5,
    super.key,
  });

  final double rowExtent;
  final int rowCount;

  /// 半行露头提示还能滚，所以取 x.5。
  final double maxVisibleRows;
  final String semanticsLabel;

  /// 造可滚动的内容，必须接上给它的控制器。
  final Widget Function(ScrollController controller) builder;

  @override
  State<FushiRowScrollBox> createState() => _FushiRowScrollBoxState();
}

class _FushiRowScrollBoxState extends State<FushiRowScrollBox> {
  final ScrollController _controller = ScrollController();
  late final FocusNode _focusNode = FocusNode(
    debugLabel: 'fushi-row-scroll-box',
    onKeyEvent: _onKeyEvent,
  );
  bool _focused = false;

  @override
  void dispose() {
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_controller.hasClients) return KeyEventResult.ignored;
    final ScrollPosition position = _controller.position;
    final double page = position.viewportDimension - widget.rowExtent;
    final double? target = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => position.pixels + widget.rowExtent,
      LogicalKeyboardKey.arrowUp => position.pixels - widget.rowExtent,
      LogicalKeyboardKey.pageDown => position.pixels + page,
      LogicalKeyboardKey.pageUp => position.pixels - page,
      LogicalKeyboardKey.home => position.minScrollExtent,
      LogicalKeyboardKey.end => position.maxScrollExtent,
      _ => null,
    };
    if (target == null) return KeyEventResult.ignored;
    final double clamped = target.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    // 已在这一头：把键还给方向导航（焦点离开列表），不吞掉。
    if (clamped == position.pixels) return KeyEventResult.ignored;
    _controller.jumpTo(clamped);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final double fullHeight = widget.rowExtent * widget.rowCount;
    final double maxHeight = widget.rowExtent * widget.maxVisibleRows;
    final bool scrolls = fullHeight > maxHeight;
    return Semantics(
      container: true,
      label: widget.semanticsLabel,
      child: Focus(
        focusNode: _focusNode,
        canRequestFocus: scrolls,
        skipTraversal: !scrolls,
        onFocusChange: (bool value) => setState(() => _focused = value),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: FushiBorderRadius.control,
            border: _focused
                ? Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                  )
                : null,
          ),
          child: SizedBox(
            height: scrolls ? maxHeight : fullHeight,
            child: FushiScrollbar(
              controller: _controller,
              child: widget.builder(_controller),
            ),
          ),
        ),
      ),
    );
  }
}
