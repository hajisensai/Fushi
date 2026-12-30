import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';

/// 视频发现的一组筛选条件。
@immutable
class VideoDiscoveryFilters {
  const VideoDiscoveryFilters({
    required this.sort,
    this.category,
    this.year = 0,
    this.region = '',
    this.genre = '',
  });

  /// null = 全部。
  final VideoDiscoveryCategory? category;
  final VideoDiscoverySort sort;

  /// 0 = 全部。
  final int year;

  /// 空串 = 全部。
  final String region;
  final String genre;

  @override
  bool operator ==(Object other) =>
      other is VideoDiscoveryFilters &&
      other.category == category &&
      other.sort == sort &&
      other.year == year &&
      other.region == region &&
      other.genre == genre;

  @override
  int get hashCode => Object.hash(category, sort, year, region, genre);
}

/// 可选年份：后年起往回到 1900。
Iterable<int> videoDiscoveryYears() sync* {
  for (int year = DateTime.now().year + 2; year >= 1900; year--) {
    yield year;
  }
}

/// 手机筛选面板（浏览页定稿 p6）：五组条件各一排胶囊，底部整宽一颗「查看结果」。
/// 改动只落在面板自己的草稿上，按下「查看结果」才随返回值交出去；划走 = null。
///
/// @design 胶囊与按钮是公共组件，三种外观跟随它们；面板底由 `adaptiveModalSheet` 画。
class VideoDiscoveryFilterSheet extends StatefulWidget {
  const VideoDiscoveryFilterSheet({
    required this.initial,
    required this.defaultSort,
    required this.sorts,
    required this.regions,
    required this.genres,
    required this.categoryLabel,
    required this.sortLabel,
    required this.regionLabel,
    super.key,
  });

  final VideoDiscoveryFilters initial;

  /// 「重置」回到的排序（没搜索 = 热度，搜索时 = 相关度）。
  final VideoDiscoverySort defaultSort;
  final List<VideoDiscoverySort> sorts;
  final List<String> regions;
  final List<String> genres;
  final String Function(VideoDiscoveryCategory? category) categoryLabel;
  final String Function(VideoDiscoverySort sort) sortLabel;
  final String Function(String region) regionLabel;

  @override
  State<VideoDiscoveryFilterSheet> createState() =>
      _VideoDiscoveryFilterSheetState();
}

class _VideoDiscoveryFilterSheetState extends State<VideoDiscoveryFilterSheet> {
  late VideoDiscoveryCategory? _category = widget.initial.category;
  late VideoDiscoverySort _sort = widget.initial.sort;
  late int _year = widget.initial.year;
  late String _region = widget.initial.region;
  late String _genre = widget.initial.genre;

  void _reset() => setState(() {
    _category = null;
    _sort = widget.defaultSort;
    _year = 0;
    _region = '';
    _genre = '';
  });

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final EdgeInsets page = EdgeInsets.symmetric(
      horizontal: tokens.spacing.page,
    );
    return SafeArea(
      top: false,
      child: Column(
        key: const ValueKey<String>('video-discovery-filter-sheet'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: page,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    t.game_filter,
                    style: context.fushiType.titleLargeEmphasized,
                  ),
                ),
                FushiTextButton(
                  key: const ValueKey<String>('video-discovery-reset-filters'),
                  onPressed: _reset,
                  child: Text(t.reset),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _group<VideoDiscoveryCategory?>(
                    label: t.video_discovery_category,
                    keyPrefix: 'video-discovery-category',
                    values: <VideoDiscoveryCategory?>[
                      null,
                      ...VideoDiscoveryCategory.values,
                    ],
                    idOf: (VideoDiscoveryCategory? c) => c?.name ?? 'all',
                    labelOf: widget.categoryLabel,
                    selected: _category,
                    onSelected: (VideoDiscoveryCategory? c) => _category = c,
                  ),
                  _group<VideoDiscoverySort>(
                    label: t.sort_by,
                    keyPrefix: 'video-discovery-filter-sort',
                    values: widget.sorts,
                    idOf: (VideoDiscoverySort s) => s.name,
                    labelOf: widget.sortLabel,
                    selected: _sort,
                    onSelected: (VideoDiscoverySort s) => _sort = s,
                  ),
                  _group<int>(
                    label: t.video_filter_year,
                    keyPrefix: 'video-discovery-filter-year',
                    values: <int>[0, ...videoDiscoveryYears()],
                    idOf: (int year) => year == 0 ? 'all' : '$year',
                    labelOf: (int year) =>
                        year == 0 ? t.home_filter_all : '$year',
                    selected: _year,
                    onSelected: (int year) => _year = year,
                  ),
                  _group<String>(
                    label: t.video_work_countries,
                    keyPrefix: 'video-discovery-filter-region',
                    values: <String>['', ...widget.regions],
                    idOf: (String region) => region.isEmpty ? 'all' : region,
                    labelOf: (String region) => region.isEmpty
                        ? t.home_filter_all
                        : widget.regionLabel(region),
                    selected: _region,
                    onSelected: (String region) => _region = region,
                  ),
                  _group<String>(
                    label: t.video_work_genres,
                    keyPrefix: 'video-discovery-filter-genre',
                    values: <String>['', ...widget.genres],
                    idOf: (String genre) => genre.isEmpty ? 'all' : genre,
                    labelOf: (String genre) =>
                        genre.isEmpty ? t.home_filter_all : genre,
                    selected: _genre,
                    onSelected: (String genre) => _genre = genre,
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.page,
              tokens.spacing.page,
              tokens.spacing.page,
            ),
            child: FushiPressScale(
              child: FushiFilledButton(
                key: const ValueKey<String>('video-discovery-apply-filters'),
                size: FushiButtonSize.m,
                onPressed: () => Navigator.pop(
                  context,
                  VideoDiscoveryFilters(
                    category: _category,
                    sort: _sort,
                    year: _year,
                    region: _region,
                    genre: _genre,
                  ),
                ),
                child: Text(t.video_discovery_filter_apply),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 一组条件：小标题 + 一排可横滑的胶囊（年份有一百多档，懒构建）。
  Widget _group<T>({
    required String label,
    required String keyPrefix,
    required List<T> values,
    required String Function(T value) idOf,
    required String Function(T value) labelOf,
    required T selected,
    required ValueChanged<T> onSelected,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
            child: Text(
              label,
              style: context.fushiType.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          SizedBox(
            height: 48,
            child: HorizontalDragScrollable(
              child: ListView.separated(
                primary: false,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
                itemCount: values.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (BuildContext context, int index) {
                  final T value = values[index];
                  final String id = '$keyPrefix-${idOf(value)}';
                  return Center(
                    child: FushiSelectableChip(
                      key: ValueKey<String>(id),
                      focusId: FushiFocusId(id),
                      label: labelOf(value),
                      selected: value == selected,
                      onSelected: (_) => setState(() => onSelected(value)),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
