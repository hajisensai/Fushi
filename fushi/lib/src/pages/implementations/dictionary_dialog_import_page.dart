import 'package:material_ui/material_ui.dart';
import 'package:multi_value_listenable_builder/multi_value_listenable_builder.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_progress_dialog_content.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';

/// The content of the dialog used for showing dictionary import progress when
/// importing a dictionary from the dictionary menu. See the
/// [DictionaryDialogPage].
class DictionaryDialogImportPage extends BasePage {
  /// Create an instance of this page.
  const DictionaryDialogImportPage({
    required this.progressNotifier,
    required this.countNotifier,
    required this.totalNotifier,
    super.key,
  });

  /// A notifier for reporting text updates for the current progress text in
  /// the dialog.
  final ValueNotifier<String> progressNotifier;

  /// A notifier for reporting text updates for the current progress text in
  /// the dialog.
  final ValueNotifier<int?> countNotifier;

  /// The number of dictionaries being imported.
  final ValueNotifier<int?> totalNotifier;

  @override
  BasePageState createState() => _DictionaryDialogImportPageState();
}

class _DictionaryDialogImportPageState
    extends BasePageState<DictionaryDialogImportPage> {
  @override
  AppModelScope get appModelScope => AppModelScope.handleOnly;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return PopScope(
      canPop: false,
      child: FushiDialogFrame(
        maxWidth: 420,
        scrollable: false,
        child: FushiModalSheetFrame(
          bodyPadding: EdgeInsets.all(tokens.spacing.card),
          body: buildProgressMessage(),
        ),
      ),
    );
  }

  Widget buildProgressMessage() {
    return MultiValueListenableBuilder(
      valueListenables: [
        widget.countNotifier,
        widget.totalNotifier,
        widget.progressNotifier,
      ],
      builder: (context, values, _) {
        int? currentCount = values.elementAt(0);
        int? totalCount = values.elementAt(1);
        String progress = values.elementAt(2);

        final String header =
            currentCount != null && totalCount != null && totalCount != 1
            ? '${t.import_in_progress}\n$currentCount / $totalCount'
            : t.import_in_progress;

        return DictionaryProgressDialogContent(
          header: header,
          message: progress,
          progressColor: theme.colorScheme.primary,
        );
      },
    );
  }
}
