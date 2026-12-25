/// 书页空闲时的「接着往下找」：按书架上各系列读到哪，列出下一卷；点一下用
/// 「作品名 + 卷号」搜索。
///
/// 与设计系统无关：只有封面、文字与分隔线；可点面是 [FushiCard]，封面框是
/// [ShelfCoverFrame]。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/collections/book_continue.dart';
import 'package:fushi/src/media/collections/book_next_volume.dart';
import 'package:fushi/src/media/collections/book_read_progress.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_cover_tile.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_resource_row.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_shelf_snapshot.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/nsfw_cover_blur.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show ShelfReadStatus, shelfReadFraction;

/// 一屏列得下的条数；再多就成了第二个书架。
const int _kMaxEntries = 8;

/// 「25 读完」/「1 读到 91%」。
String nextVolumeProgressLabel(NextVolumeSuggestion<Object?> suggestion) {
  final BookContinueFacts facts = suggestion.anchor.facts;
  final String volume = bookVolumeSlotLabel(suggestion.anchorSlot);
  if (facts.status == ShelfReadStatus.finished) {
    return t.discovery_next_finished(volume: volume);
  }
  return t.discovery_next_reading(
    volume: volume,
    progress: bookReadProgressLabel(
      shelfReadFraction(
        completed: facts.completed,
        position: facts.position,
        duration: facts.duration,
      ),
    ),
  );
}

class DiscoveryNextVolumes extends StatelessWidget {
  const DiscoveryNextVolumes({
    required this.entries,
    required this.onSearch,
    required this.twoColumns,
    super.key,
  });

  final List<DiscoveryNextVolumeEntry> entries;
  final ValueChanged<String> onSearch;
  final bool twoColumns;

  @override
  Widget build(BuildContext context) {
    final List<DiscoveryNextVolumeEntry> shown = entries
        .take(_kMaxEntries)
        .toList();
    final List<Widget> rows = <Widget>[
      for (int i = 0; i < shown.length; i++)
        FushiStaggeredEntrance(
          index: i,
          child: _NextVolumeRow(
            entry: shown[i],
            index: i,
            compact: !twoColumns,
            onTap: () => onSearch(shown[i].suggestion.query),
          ),
        ),
    ];
    return ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyBook,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          DiscoveryBlockHeader(
            title: t.discovery_next_title,
            caption: t.discovery_next_hint,
          ),
          const SizedBox(height: 8),
          if (twoColumns)
            for (int i = 0; i < rows.length; i += 2)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 28,
                children: <Widget>[
                  Expanded(child: rows[i]),
                  Expanded(
                    child: i + 1 < rows.length
                        ? rows[i + 1]
                        : const SizedBox.shrink(),
                  ),
                ],
              )
          else
            ...rows,
        ],
      ),
    );
  }
}

class _NextVolumeRow extends StatelessWidget {
  const _NextVolumeRow({
    required this.entry,
    required this.index,
    required this.compact,
    required this.onTap,
  });

  final DiscoveryNextVolumeEntry entry;
  final int index;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final NextVolumeSuggestion<Object?> suggestion = entry.suggestion;
    final double width = compact ? 48 : 58;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: 1,
          child: ColoredBox(color: discoveryRuleColor(context)),
        ),
        FushiCard(
          key: ValueKey<String>('discovery_next_$index'),
          focusId: FushiFocusId('discovery-next-$index'),
          color: Colors.transparent,
          borderColor: discoveryFlatBorder(context),
          borderRadius: BorderRadius.circular(FushiRadii.controlValue),
          padding: EdgeInsets.symmetric(vertical: compact ? 10 : 12),
          pressScale: false,
          onTap: onTap,
          child: Row(
            spacing: compact ? 14 : 18,
            children: <Widget>[
              SizedBox(
                width: width,
                height: width / kDiscoveryBookCoverAspectRatio,
                child: ShelfCoverFrame(
                  density: ShelfCoverDensity.compact,
                  child: NsfwCoverBlur(
                    blur: entry.blurCover,
                    showIcon: false,
                    child: DiscoveryImageCover(
                      image: entry.cover,
                      shape: DiscoveryCoverShape.book,
                      title: suggestion.anchor.title,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: <Widget>[
                    Text(
                      suggestion.query,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.titleMedium.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      nextVolumeProgressLabel(suggestion),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.bodyMedium.tabular.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              // 整行就是一个「搜索」按钮，这里只是它的字面提示。
              ExcludeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: <Widget>[
                    FushiIcon(
                      FushiIcons.search,
                      size: 18,
                      color: scheme.primary,
                    ),
                    if (!compact)
                      Text(
                        t.dialog_search,
                        style: context.fushiType.labelLarge.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
