import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleCheckmark;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

/// One selectable (value, label) entry for [FushiOptionSelectionPage].
class FushiOptionSelectionOption<T> {
  const FushiOptionSelectionOption({required this.value, required this.label});

  final T value;
  final String label;
}

/// Pushes a [FushiOptionSelectionPage] and resolves to the chosen value, or
/// null when the user backs out without picking.
Future<T?> pickOption<T>(
  BuildContext context, {
  required String title,
  required List<FushiOptionSelectionOption<T>> options,
  required T? selected,
}) {
  return Navigator.of(context).push<T>(
    // Adaptive route so iOS/macOS get the Cupertino transition + swipe-back
    // gesture (the page body already adapts via SettingsKitScaffold.list).
    adaptivePageRoute<T>(
      context: context,
      builder: (_) => FushiOptionSelectionPage<T>(
        title: title,
        options: options,
        selected: selected,
      ),
    ),
  );
}

/// A bounded, full-page single-choice list. Replaces anchored overlay dropdowns
/// (DropdownMenu / MenuAnchor / CupertinoActionSheet) for option sets large
/// enough to overflow the screen: the page is a normal scrollable
/// [SettingsKitScaffold.list], so every entry is reachable and the last option
/// can never be clipped off the bottom. The selected entry shows a trailing
/// check; tapping any other entry pops the page with that entry's value.
class FushiOptionSelectionPage<T> extends StatelessWidget {
  const FushiOptionSelectionPage({
    required this.title,
    required this.options,
    required this.selected,
    super.key,
  });

  final String title;
  final List<FushiOptionSelectionOption<T>> options;
  final T? selected;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;

    // Single-choice list: the selected entry shows a trailing check, every
    // other entry is a plain tappable row. No navigation chevron — tapping an
    // option pops this page with its value, it does not drill into a subpage,
    // so a `chevron_right` would falsely imply a deeper level.
    // Apple / Fushi 选择列表：行尾是强调色细对勾（iOS 设置的单选口径）。
    final bool apple = usesAppleContentLayer(context);
    final List<Widget> rows = options.map((FushiOptionSelectionOption<T> o) {
      final bool isSelected = o.value == selected;
      return AdaptiveSettingsRow(
        title: o.label,
        trailing: !isSelected
            ? null
            : apple
            ? const FushiAppleCheckmark()
            : FushiIcon(FushiIcons.check, color: scheme.primary),
        onTap: isSelected ? null : () => Navigator.pop(context, o.value),
      );
    }).toList();

    return SettingsKitScaffold.list(
      title: title,
      children: <Widget>[AdaptiveSettingsSection(children: rows)],
    );
  }
}
