import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';

@visibleForTesting
class BookDragTarget extends StatefulWidget {
  const BookDragTarget({
    required this.bookId,
    required this.onTagDropped,
    required this.child,
    super.key,
  });

  /// Drag-target identity marker (EPUB bookKey String, SRT srtBookId int, or
  /// video bookUid String). Only used to distinguish targets; the drop action is
  /// carried by [onTagDropped], so the concrete type is irrelevant here.
  final Object bookId;
  final void Function(BookTagRow tag) onTagDropped;
  final Widget child;

  @override
  State<BookDragTarget> createState() => _BookDragTargetState();
}

class _BookDragTargetState extends State<BookDragTarget> {
  bool _isHovering = false;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color hoverColor = tokens.surfaces.primary;
    return DragTarget<BookTagRow>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (DragTargetDetails<BookTagRow> details) {
        setState(() => _isHovering = false);
        widget.onTagDropped(details.data);
      },
      onMove: (_) {
        if (!_isHovering) setState(() => _isHovering = true);
      },
      onLeave: (_) {
        if (_isHovering) setState(() => _isHovering = false);
      },
      builder:
          (
            BuildContext context,
            List<BookTagRow?> candidateData,
            List<dynamic> rejectedData,
          ) {
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                widget.child,
                if (_isHovering)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: fushiDropHoverFill(context, hoverColor),
                        borderRadius: tokens.radii.cardRadius,
                        border: Border.all(
                          color: hoverColor,
                          width: tokens.spacing.gap / 4,
                        ),
                      ),
                      child: Center(
                        child: FushiIcon(
                          Icons.add_circle_outline,
                          color: hoverColor,
                          size: tokens.spacing.gap * 4,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
    );
  }
}
