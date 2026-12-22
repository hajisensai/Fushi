/// 首页页名旁的更新胶囊（设计稿 2026-12-22）：「已更新到 X」，点开看本版新内容，
/// 尾部 × 收起。取代首屏整条横幅。
///
/// 内容层控件，Fushi 与 Apple 设计同一份 Cupertino 胶囊（[FushiPlainButton]）；墨水屏
/// 的首页仍用横幅卡（`WhatsNewHomeCard`）。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/apple/apple_text_style.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

class HomeUpdatePill extends StatelessWidget {
  const HomeUpdatePill({
    super.key,
    required this.label,
    required this.onOpen,
    required this.onDismiss,
  });

  final String label;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  static const double _height = 32;
  static const BorderRadius _radius = BorderRadius.all(
    Radius.circular(_height / 2),
  );

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color on = scheme.onPrimaryContainer;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: scheme.primaryContainer,
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: FushiPlainButton(
                key: const ValueKey<String>('home-update-pill-open'),
                onPressed: onOpen,
                borderRadius: _radius,
                child: SizedBox(
                  height: _height,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 12,
                      end: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        FushiIcon(FushiIcons.celebration, size: 16, color: on),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: appleTextStyle(
                              context,
                              size: 13 * FushiAppleMetrics.of(context).scale,
                              weight: FontWeight.w600,
                              height: 1.2,
                              color: on,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            FushiTooltip(
              message: t.home_updates_dismiss,
              child: FushiPlainButton(
                key: const ValueKey<String>('home-update-pill-dismiss'),
                onPressed: onDismiss,
                borderRadius: _radius,
                child: SizedBox.square(
                  dimension: _height,
                  child: Center(
                    child: FushiIcon(FushiIcons.close, size: 14, color: on),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
