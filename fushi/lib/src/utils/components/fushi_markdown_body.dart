import 'package:flutter/rendering.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:material_ui/material_ui.dart';

/// 可选中复制的 Markdown 正文，全仓唯一一处（AI 助手回复、更新日志、更新提示）。
///
/// `flutter_markdown` 自带的 `selectable: true` 把每个段落 / 列表项各渲染成一个
/// `SelectableText`，选区互不相通：长按、拖选都出不了一段（反馈 SCtEJeqCfO）；它在
/// 选区变化时还会无条件解引用 `onSelectionChanged!`（TODO-966）。这里正文一律渲染成
/// 普通文字，由外层**一个** [FushiSelectionArea] 统管选区。
///
/// 选区菜单 / 手柄 / 放大镜的三种外观由 [FushiSelectionArea] 分派；本组件自己只排
/// 内容，与设计系统无关。
class FushiMarkdownBody extends StatefulWidget {
  const FushiMarkdownBody({
    required this.data,
    required this.styleSheet,
    this.onTapLink,
    super.key,
  });

  final String data;
  final MarkdownStyleSheet styleSheet;
  final MarkdownTapLinkCallback? onTapLink;

  @override
  State<FushiMarkdownBody> createState() => _FushiMarkdownBodyState();
}

class _FushiMarkdownBodyState extends State<FushiMarkdownBody> {
  final _BlockSelectionDelegate _selection = _BlockSelectionDelegate();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FushiSelectionArea(
    child: SelectionContainer(
      delegate: _selection,
      child: MarkdownBody(
        data: widget.data,
        styleSheet: widget.styleSheet,
        onTapLink: widget.onTapLink,
      ),
    ),
  );
}

/// SDK 的选区把各块文字**直接首尾相接**，跨段复制出来是连成一行的。按版面补回分隔：
/// 下一块从上一块的下边之后才开始 → 换行；上下有重叠就是同一行（列表符号与正文、表格的
/// 单元格）→ 空格。不能比中心：同一行里正文折成好几行时，中心会落到符号的下面。
class _BlockSelectionDelegate extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final StringBuffer out = StringBuffer();
    Rect? previous;
    for (final Selectable block in selectables) {
      final String? text = block.getSelectedContent()?.plainText;
      if (text == null || text.isEmpty) continue;
      final Rect rect = MatrixUtils.transformRect(
        block.getTransformTo(null),
        Offset.zero & block.size,
      );
      if (previous != null) {
        // 半像素容差：紧挨着的两块换算到屏幕坐标有舍入误差。
        out.write(rect.top >= previous.bottom - 0.5 ? '\n' : ' ');
      }
      out.write(text);
      previous = rect;
    }
    return out.isEmpty ? null : SelectedContent(plainText: out.toString());
  }
}
