import 'package:fushi/src/models/app_model.dart' show mediaHistoryProvider;
import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// The content of the dialog used for managing and viewing items in the Stash.
class OpenStashDialogPage extends BasePage {
  /// Create an instance of this page.
  const OpenStashDialogPage({
    required this.onSelect,
    required this.onSearch,
    super.key,
  });

  /// The callback to be called when a selection has been made.
  final Function(String)? onSelect;

  /// The callback to be called for a selection to perform a search on.
  final Function(String)? onSearch;

  @override
  BasePageState createState() => _OpenStashDialogPage();
}

final AppModelScope _openStashScope = AppModelScope.following(
  mediaHistoryProvider,
);

class _OpenStashDialogPage extends BasePageState<OpenStashDialogPage> {
  @override
  AppModelScope get appModelScope => _openStashScope;

  final ScrollController _scrollController = ScrollController();

  final ValueNotifier<int?> _selectionNotifier = ValueNotifier<int?>(null);

  @override
  void dispose() {
    _scrollController.dispose();
    _selectionNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return OpenStashDialogFrame(
      content: buildContent(),
      actions: appModel.mediaHistoryRepo.getStash().isEmpty ? null : actions,
    );
  }

  Widget buildEmptyMessage() {
    return Padding(
      padding: EdgeInsets.only(
        bottom: FushiDesignTokens.of(context).spacing.gap,
      ),
      child: FushiPlaceholderMessage(
        icon: Icons.inventory_2_outlined,
        message: t.stash_placeholder,
      ),
    );
  }

  Widget buildContent() {
    return SizedBox(
      width: double.maxFinite,
      child: FushiScrollbar(
        controller: _scrollController,
        child: SingleChildScrollView(
          controller: _scrollController,
          child: appModel.mediaHistoryRepo.getStash().isEmpty
              ? buildEmptyMessage()
              : Wrap(children: getTextWidgets().reversed.toList()),
        ),
      ),
    );
  }

  List<Widget> getTextWidgets() {
    List<Widget> widgets = [];

    appModel.mediaHistoryRepo.getStash().forEachIndexed((index, segment) {
      // 共享可选 chip（MD3 Expressive / Apple 中性灰选中 + 强调色字），
      // 替换原先 GestureDetector + 手搭圆角方块：后者既不跟设计系统走，也不是
      // 焦点停靠点（键盘 / 手柄选不中暂存词）。
      Widget widget = ValueListenableBuilder<int?>(
        valueListenable: _selectionNotifier,
        builder: (context, value, child) {
          final FushiDesignTokens tokens = FushiDesignTokens.of(context);
          return Padding(
            padding: EdgeInsets.only(
              top: tokens.spacing.gap,
              right: tokens.spacing.gap,
            ),
            child: FushiSelectableChip(
              label: segment,
              selected: index == value,
              onSelected: (_) {
                if (_selectionNotifier.value == index) {
                  _selectionNotifier.value = null;
                } else {
                  _selectionNotifier.value = index;
                }
              },
            ),
          );
        },
      );

      widgets.add(widget);
    });

    return widgets;
  }

  List<Widget> get actions => [
    buildClearButton(),
    buildExportButton(),
    buildSearchButton(),
    buildSelectButton(),
  ];

  Widget buildClearButton() {
    return adaptiveDialogAction(
      context: context,
      onPressed: executeClear,
      child: Text(t.dialog_clear),
    );
  }

  Widget buildExportButton() {
    return adaptiveDialogAction(
      context: context,
      onPressed: executeExport,
      child: Text(t.dialog_share),
    );
  }

  Widget buildSearchButton() {
    return adaptiveDialogAction(
      context: context,
      onPressed: executeSearch,
      child: Text(t.dialog_search),
    );
  }

  Widget buildSelectButton() {
    return adaptiveDialogAction(
      context: context,
      onPressed: executeSelect,
      child: Text(t.dialog_select),
    );
  }

  void executeExport() async {
    String exportText = appModel.mediaHistoryRepo
        .getStash()
        .reversed
        .toList()
        .join('\n');
    await FushiShare.shareText(exportText);
  }

  void executeSelect() {
    if (_selectionNotifier.value != null) {
      String selection = appModel.mediaHistoryRepo
          .getStash()[_selectionNotifier.value!];
      widget.onSelect?.call(selection);
      Navigator.pop(context);
    }
  }

  void executeSearch() {
    if (_selectionNotifier.value != null) {
      String selection = appModel.mediaHistoryRepo
          .getStash()[_selectionNotifier.value!];
      widget.onSearch?.call(selection);
    }
  }

  void executeClear() async {
    await showAppDialog(
      context: context,
      builder: (context) => OpenStashClearDialog(
        onConfirm: () {
          appModel.mediaHistoryRepo.clearStash();
          Navigator.pop(context);
          setState(() {});
        },
      ),
    );
  }
}

@visibleForTesting
class OpenStashDialogFrame extends StatelessWidget {
  const OpenStashDialogFrame({required this.content, this.actions, super.key});

  final Widget content;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 520,
      maxHeightFactor: 0.82,
      child: FushiModalSheetFrame(
        title: t.creator_enhancement_open_stash,
        leadingIcon: Icons.inventory_2_outlined,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: content,
        footer: actions == null
            ? null
            : Wrap(
                alignment: WrapAlignment.end,
                spacing: tokens.spacing.gap,
                runSpacing: tokens.spacing.gap,
                children: actions!,
              ),
      ),
    );
  }
}

@visibleForTesting
class OpenStashClearDialog extends StatelessWidget {
  const OpenStashClearDialog({required this.onConfirm, super.key});

  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 420,
      maxHeightFactor: 0.72,
      child: FushiModalSheetFrame(
        title: t.stash_clear_title,
        leadingIcon: Icons.delete_sweep_outlined,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Text(t.stash_clear_description, style: tokens.type.listSubtitle),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            adaptiveDialogAction(
              context: context,
              child: Text(t.dialog_close),
              onPressed: () => Navigator.pop(context),
            ),
            adaptiveDialogAction(
              context: context,
              isDestructiveAction: true,
              child: Text(t.dialog_clear),
              onPressed: onConfirm,
            ),
          ],
        ),
      ),
    );
  }
}
