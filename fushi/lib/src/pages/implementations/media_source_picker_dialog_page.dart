import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/media_type.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_divider.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';

/// The content of the dialog used for picking a source for a media type.
class MediaSourcePickerDialogPage extends BasePage {
  /// Create an instance of this page.
  const MediaSourcePickerDialogPage({required this.mediaType, super.key});

  /// What media type is being picked for a source in the dialog.
  final MediaType mediaType;

  @override
  BasePageState createState() => _MediaSourcePickerDialogPageState();
}

class _MediaSourcePickerDialogPageState
    extends BasePageState<MediaSourcePickerDialogPage> {
  /// 列出全部来源并标记当前来源，只在打开期间存在。
  @override
  AppModelScope get appModelScope => AppModelScope.everything;

  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 520,
      maxHeightFactor: 0.82,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.change_source,
        leadingIcon: Icons.source_outlined,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: buildContent(),
      ),
    );
  }

  Widget buildContent() {
    List<MediaSource> mediaSources = appModel
        .mediaSources[widget.mediaType]!
        .values
        .toList();

    return SizedBox(
      width: double.maxFinite,
      child: buildSourceTiles(mediaSources),
    );
  }

  Widget buildSourceTiles(List<MediaSource> mediaSources) {
    return FushiScrollbar(
      controller: _scrollController,
      child: ListView.separated(
        controller: _scrollController,
        shrinkWrap: true,
        itemCount: mediaSources.length,
        separatorBuilder: (_, __) => const FushiDivider(),
        itemBuilder: (context, index) => buildSourceTile(mediaSources[index]),
      ),
    );
  }

  bool _isCurrentSource(MediaSource mediaSource) =>
      mediaSource.uniqueKey ==
      appModel
          .getCurrentSourceForMediaType(mediaType: widget.mediaType)
          .uniqueKey;

  Widget buildSourceTile(MediaSource mediaSource) {
    return KeyedSubtree(
      key: ValueKey(mediaSource.uniqueKey),
      child: FushiListItem(
        // M3E 行首形状底：当前来源 = cookie 形 primary 色块，其余圆形
        // secondaryContainer。
        leading: FushiListLeadingIcon(
          mediaSource.icon,
          shape: _isCurrentSource(mediaSource)
              ? FushiLeadingShape.cookie
              : FushiLeadingShape.circle,
          tone: _isCurrentSource(mediaSource)
              ? FushiCardTone.primary
              : FushiCardTone.secondary,
        ),
        selected: _isCurrentSource(mediaSource),
        title: Text(mediaSource.getLocalisedSourceName(appModel)),
        subtitle: Text(mediaSource.getLocalisedDescription(appModel)),
        onTap: () {
          unawaited(
            appModel.prefsRepo.setCurrentSourceKey(
              widget.mediaType.uniqueKey,
              mediaSource.uniqueKey,
            ),
          );
          Navigator.pop(context);
        },
      ),
    );
  }
}
