import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// Used by the Reader Lyrics Source.
class LyricsDialogPage extends BasePage {
  /// Create an instance of this page.
  const LyricsDialogPage({
    required this.title,
    required this.artist,
    required this.onSearch,
    super.key,
  });

  /// Media title.
  final String title;

  /// Media artist.
  final String artist;

  /// On search action.
  final Function(String, String) onSearch;

  @override
  BasePageState createState() => _LyricsDialogPageState();
}

class _LyricsDialogPageState extends BasePageState<LyricsDialogPage> {
  @override
  AppModelScope get appModelScope => AppModelScope.handleOnly;

  late final TextEditingController _titleController;
  late final TextEditingController _artistController;
  final ScrollController _contentScrollController = ScrollController();

  @override
  void initState() {
    super.initState();

    _titleController = TextEditingController(text: widget.title);
    _artistController = TextEditingController(text: widget.artist);
  }

  @override
  void dispose() {
    _contentScrollController.dispose();
    _titleController.dispose();
    _artistController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 520,
      maxHeightFactor: 0.76,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.lyrics_mode,
        leadingIcon: FushiIcons.lyrics,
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
        body: buildContent(),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: actions,
        ),
      ),
    );
  }

  List<Widget> get actions => [buildSearchButton()];

  Widget buildContent() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiScrollbar(
      controller: _contentScrollController,
      child: SingleChildScrollView(
        controller: _contentScrollController,
        child: SizedBox(
          width: desktopDialogContentWidth(MediaQuery.sizeOf(context).width),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FushiTextField(
                autofocus: true,
                controller: _titleController,
                labelText: t.lyrics_title,
                suffixIcon: FushiIconButton(
                  size: 18,
                  tooltip: t.clear,
                  onTap: _titleController.clear,
                  icon: FushiIcons.close,
                ),
              ),
              SizedBox(height: tokens.spacing.gap),
              FushiTextField(
                controller: _artistController,
                labelText: t.lyrics_artist,
                suffixIcon: FushiIconButton(
                  size: 18,
                  tooltip: t.clear,
                  onTap: _artistController.clear,
                  icon: FushiIcons.close,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget buildSearchButton() {
    return adaptiveDialogAction(
      context: context,
      onPressed: executeSearch,
      child: Text(t.dialog_search),
    );
  }

  void executeSearch() async {
    widget.onSearch(_titleController.text, _artistController.text);
  }
}
