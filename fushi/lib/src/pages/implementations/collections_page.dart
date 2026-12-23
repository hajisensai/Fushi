import 'dart:async';
import 'dart:io';

import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/utils/components/fushi_swipe_action_row.dart';
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi_anki/fushi_anki_core.dart' show SubtitleTrackTexts;
import 'package:fushi_engine/foundation/engine_paths.dart' show appScratchPath;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:flutter_riverpod/flutter_riverpod.dart' show WidgetRef;
import 'package:fushi/src/utils/misc/collection_exporter.dart';
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/media/favorites/favorite_batch_mining.dart';
import 'package:fushi/src/media/favorites/favorite_visibility.dart';
import 'package:fushi/src/media/favorites/favorite_mining_item.dart';
import 'package:fushi/src/media/favorites/web_video_favorite.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/src/mining/mined_origin_navigation.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/favorites/favorite_video_origin.dart';
import 'package:fushi/src/media/video/remote_client_teardown.dart'
    show closeOwnedRemoteVideoClient;
import 'package:fushi/src/sync/remote_library_cache.dart'
    show remoteLibraryCacheProvider;
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadLongPressActions;
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart'
    show FushiMenuAction, showFushiActionMenu;

enum _CollectionType { sentence, mined, word }

/// 类型筛选页签的取值：[LibrarySectionTabs] 要非空值，「全部」= 不按类型筛
/// （[type] 为 null）。顺序即页签顺序。
enum _CollectionTypeTab {
  all(null),
  word(_CollectionType.word),
  sentence(_CollectionType.sentence),
  mined(_CollectionType.mined);

  const _CollectionTypeTab(this.type);

  final _CollectionType? type;

  static _CollectionTypeTab of(_CollectionType? type) =>
      values.firstWhere((_CollectionTypeTab tab) => tab.type == type);
}

/// 分组视图的一行（阶段 3，统计中心大改造：收藏夹按「合集 → 媒体」两级分节）。
enum CollectionGroupRowKind { collectionHeader, mediaHeader, item }

class CollectionGroupRow<T> {
  const CollectionGroupRow._(
    this.kind, {
    this.collectionId,
    this.mediaLabel,
    this.item,
  });

  final CollectionGroupRowKind kind;

  /// [CollectionGroupRowKind.collectionHeader]：所属合集 id；null = 未分组节。
  final int? collectionId;

  /// [CollectionGroupRowKind.mediaHeader]：媒体显示名（书/视频/游戏标题）。
  final String? mediaLabel;

  /// [CollectionGroupRowKind.item]：收藏行本体。
  final T? item;
}

/// 纯函数：把已按时间倒序的收藏行折成「合集节 → 媒体小节 → 行」的扁平行模型。
///
/// 排序契约：合集节按节内最新行倒序（未分组节恒殿后，且只有别的节存在时才出
/// 「未分组」头）；节内媒体小节同样按最新行倒序；行保持输入的时间倒序。媒体键
/// 为空的行不出媒体头、直接平铺在节内媒体小节之后。
@visibleForTesting
List<CollectionGroupRow<T>> groupCollectionItems<T>({
  required List<T> items,
  required int? Function(T) collectionIdOf,
  required String Function(T) mediaKeyOf,
  required String? Function(T) mediaLabelOf,
}) {
  // 树：合集 → 媒体键 → 行（Map 插入序 = 输入的时间倒序，「组内最新」即首行）。
  final Map<int?, Map<String, List<T>>> tree = <int?, Map<String, List<T>>>{};
  for (final T item in items) {
    tree
        .putIfAbsent(collectionIdOf(item), () => <String, List<T>>{})
        .putIfAbsent(mediaKeyOf(item), () => <T>[])
        .add(item);
  }
  // LinkedHashMap 键序已是「节内最新行」倒序（首见即最新）；只把未分组（null）
  // 挪到末尾。不用 sort：Dart List.sort 不稳定，比较器返回 0 会打乱首见序。
  final List<int?> collectionIds = <int?>[
    for (final int? id in tree.keys)
      if (id != null) id,
    if (tree.containsKey(null)) null,
  ];
  final List<CollectionGroupRow<T>> rows = <CollectionGroupRow<T>>[];
  final bool hasNamedSection = collectionIds.any((int? id) => id != null);
  for (final int? cid in collectionIds) {
    if (cid != null || hasNamedSection) {
      rows.add(
        CollectionGroupRow<T>._(
          CollectionGroupRowKind.collectionHeader,
          collectionId: cid,
        ),
      );
    }
    final Map<String, List<T>> byMedia = tree[cid]!;
    // 无媒体键的行殿后平铺；有媒体键的小节按首见序（= 最新行倒序）。
    for (final MapEntry<String, List<T>> media in byMedia.entries) {
      if (media.key.isEmpty) continue;
      final String? label = mediaLabelOf(media.value.first);
      if (label != null && label.isNotEmpty) {
        rows.add(
          CollectionGroupRow<T>._(
            CollectionGroupRowKind.mediaHeader,
            mediaLabel: label,
          ),
        );
      }
      for (final T item in media.value) {
        rows.add(
          CollectionGroupRow<T>._(CollectionGroupRowKind.item, item: item),
        );
      }
    }
    for (final T item in byMedia[''] ?? const <Never>[]) {
      rows.add(
        CollectionGroupRow<T>._(CollectionGroupRowKind.item, item: item),
      );
    }
  }
  return rows;
}

/// 收藏句共用的视频起点解析。
({int? episodeIndex, int? startMs}) resolveVideoFavoriteOpenTarget({
  required VideoBookRow row,
  required int? favoriteSectionIndex,
  required int? favoriteStartMs,
}) {
  final int episodeCount = playlistEpisodeCount(row.playlistJson);
  if (episodeCount <= 0) {
    return (episodeIndex: null, startMs: favoriteStartMs);
  }
  if (favoriteSectionIndex == null) {
    return (episodeIndex: null, startMs: null);
  }
  return (
    episodeIndex: favoriteSectionIndex.clamp(0, episodeCount - 1),
    startMs: favoriteStartMs,
  );
}

/// 从一条**视频来源**收藏句解析出「该截哪个文件的哪段音频」。纯函数（无 IO），可单测。
///
/// 视频收藏句保存时（[VideoFushiPage] `_toggleFavoriteSentenceForVideo` /
/// `_toggleFavoriteCueForVideo`）把 cue 时间窗直接编进收藏字段：
/// - [favoriteSectionIndex] = 集索引（`_currentEpisode`，单视频恒 0）；
/// - [favoriteStartMs] = cue 起点毫秒（存进 `normCharOffset`，**非字符偏移**）；
/// - [favoriteDurationMs] = cue 时长毫秒（存进 `normCharLength`，可空）。
///
/// 因此收藏句**自带**裁剪所需的全部信息，无需经 [CollectionAudioMatcher]：直接据此
/// 算出 `[startMs, endMs)`，并选出该集对应的视频文件路径（单视频用 [VideoBookRow.videoPath]；
/// 多集播放列表按集索引从 [VideoBookRow.playlistJson] 取那一集的绝对路径）。
///
/// 返回 null 表示无法播放（缺起点、时长非正、播放列表越界 / 解析失败）——调用方据此
/// 不显示播放按钮 / 点击后提示。
@visibleForTesting
({String filePath, int startMs, int endMs})? resolveVideoFavoriteAudioClip({
  required VideoBookRow row,
  required int? favoriteSectionIndex,
  required int? favoriteStartMs,
  required int? favoriteDurationMs,
}) {
  final int? startMs = favoriteStartMs;
  if (startMs == null || startMs < 0) return null;
  final int duration = favoriteDurationMs ?? 0;
  if (duration <= 0) return null;
  final int endMs = startMs + duration;

  final int episodeCount = playlistEpisodeCount(row.playlistJson);
  if (episodeCount <= 0) {
    // 单视频：直接用 videoPath（与播放器单视频路径一致）。
    return (
      filePath: rootRegistry.localPathOrEmpty(row.videoPath),
      startMs: startMs,
      endMs: endMs,
    );
  }

  // 多集播放列表：按收藏的集索引取那一集的绝对路径。
  final int episodeIndex = (favoriteSectionIndex ?? 0).clamp(
    0,
    episodeCount - 1,
  );
  // 那一集读不出或在本机解析不了（宿主没有该根 / 来源）：没有可截的文件。
  final String? path = rootRegistry.tryResolveElement(
    row.playlistJson![episodeIndex].path,
  );
  if (path == null || path.isEmpty) return null;
  return (filePath: path, startMs: startMs, endMs: endMs);
}

/// 用「跳回原文」所需的最小信息重建一条 [MediaItem]。
///
/// [format] 必须是**当前** `EpubBooks.format`（调用方现查），不能省略也不能默认成
/// EPUB：`mediaSourceIdentifier` 决定打开哪个阅读器，写死成 `reader_fushi` 会让漫画 /
/// PDF 书落进 EPUB 阅读器并在解析路径出错。派生走 [ReaderFushiSource.mediaSourceKeyFor]
/// 这一唯一真相源，与书架列书同一条路径。
MediaItem buildCollectionReaderMediaItem({
  required String bookKey,
  required String title,
  required BookFormat format,
}) {
  return MediaItem(
    mediaIdentifier: ReaderFushiSource.mediaIdentifierFor(bookKey),
    title: title,
    mediaTypeIdentifier: ReaderFushiSource.instance.mediaType.uniqueKey,
    mediaSourceIdentifier: ReaderFushiSource.mediaSourceKeyFor(format),
    position: 0,
    duration: 1,
    canDelete: false,
    canEdit: true,
  );
}

/// 制卡历史行的定位是否在媒体时间轴上（v132 position_ms / duration_ms）。
bool _minedIsTimeAxis(String source) =>
    source == kFavoriteSentenceSourceVideo ||
    source == kFavoriteSentenceSourceMusic ||
    source == kFavoriteSentenceSourceWeb;

class _CollectionItem {
  _CollectionItem({
    required this.type,
    required this.createdAt,
    this.bookTitle,
    this.bookKey,
    this.text,
    this.chapterLabel,
    this.sectionIndex,
    this.normCharOffset,
    this.normCharLength,
    this.pageIndex,
    this.favoriteId,
    this.minedId,
    this.wordReading,
    this.wordSourceType,
    this.source = kFavoriteSentenceSourceBook,
    this.glossary,
    this.contextSentence,
    this.headword,
    this.headwordReading,
    this.originSourceId,
    this.originLocator,
    this.subtitleTracks,
  });

  /// 收藏句表的一行（收藏夹列表与首页「收藏句子」小组件同一映射）。
  factory _CollectionItem.fromFavoriteSentence(FavoriteSentence fav) =>
      _CollectionItem(
        type: _CollectionType.sentence,
        createdAt: fav.createdAt,
        bookTitle: fav.bookTitle,
        bookKey: fav.bookKey,
        text: fav.text,
        chapterLabel: fav.chapterLabel,
        sectionIndex: fav.sectionIndex,
        normCharOffset: fav.normCharOffset,
        normCharLength: fav.normCharLength,
        favoriteId: fav.id,
        source: fav.source,
        headword: fav.expression,
        headwordReading: fav.reading,
        originSourceId: fav.originSourceId,
        originLocator: fav.originLocator,
        subtitleTracks: fav.subtitleTracks,
      );

  final _CollectionType type;
  final DateTime createdAt;
  final String? bookTitle;
  final String? bookKey;
  final String? text;
  final String? chapterLabel;
  final int? sectionIndex;

  /// 收藏句 wire 口径的锚点：书 = 章内字符偏移 / 长度；**视频 = cue 起点 / 时长毫秒**
  /// （FavoriteSentence / favorite_words 仍一列两义）。制卡历史 v132 起在 DB 里各占
  /// 一列（position_ms / duration_ms），读进本模型时在 [_load] 边界折回这一口径，
  /// 让下游视频跳转 / 抽音只认一种形状。音乐行同视频（毫秒）。
  final int? normCharOffset;
  final int? normCharLength;

  /// 漫画制卡行的页码（0 起；[_CollectionType.mined] 且来源 manga 专用）。
  final int? pageIndex;
  final String? favoriteId;

  /// 制卡历史行 id（TODO-633，[_CollectionType.mined] 专用，供删除一条用）。
  final int? minedId;

  /// 收藏词的振假名读音（[_CollectionType.word] 专用）。删除按 (expression, reading,
  /// sourceType) 复合唯一键匹配 [FushiDatabase.removeFavoriteWord]，故读音/来源都要留存。
  /// 这里 [text] 复用为 expression（词形）。
  final String? wordReading;

  /// 收藏词的释义快照（[_CollectionType.word] 专用，弹窗 ☆ 收藏时由 popup.js 按词典
  /// 分段取的纯文本）。存量行 / app 外来源可能为空。
  final String? glossary;

  /// 收藏词被收藏时所在的原句（v114 起记录）。与 [sectionIndex] / [normCharOffset] /
  /// [normCharLength] 一起构成和收藏句同口径的锚点，词行因此也能跳回原文、播原句音频。
  final String? contextSentence;

  /// 收藏句是在查哪个词时收藏的（弹窗顶栏 ★，[_CollectionType.sentence] 专用），与
  /// 读音；划选收藏 / 旧条目为 null。
  final String? headword;
  final String? headwordReading;

  /// 收藏时所在远端条目的来源身份（[FavoriteSentence.originSourceId]，收藏句专用；
  /// 制卡历史 / 收藏词没有）。视频跳回原处据此回到那一台媒体服务器（BUG-5402）。
  final String? originSourceId;

  /// 收藏时远端条目的重开规格（[FavoriteSentence.originLocator]，收藏句专用）：在线
  /// 视频源的一集据此重建播放客户端。
  final String? originLocator;

  /// 收藏那一刻冻结的主 / 副字幕原文（v187，收藏句 / 收藏词；制卡历史没有），批量制卡
  /// 原样带进 [FavoriteMiningItem.subtitleTracks]。
  final SubtitleTrackTexts? subtitleTracks;

  bool get isWord => type == _CollectionType.word;

  /// 浏览器扩展收藏的「视频本身」（KGC1ifR1a3）：网页来源、没有句子文本。标题显示视频名，
  /// 类型标「网页视频」，没有时间点。
  bool get isWebVideoFavorite =>
      !isWord &&
      source == kFavoriteSentenceSourceWeb &&
      (text == null || text!.isEmpty);

  /// 词行是否带可定位的收藏上下文（有归属 + 章节或偏移锚点）。存量词行没有锚点，
  /// 仍不可跳转、不播音频——拿词形去匹配音频会命中错句。
  bool get hasWordAnchor =>
      isWord &&
      (bookKey?.isNotEmpty ?? false) &&
      (sectionIndex != null || normCharOffset != null);

  /// 锚点对应的原文句子：词行是收藏上下文句，句 / 制卡行就是正文本身。音频匹配与
  /// 视频 cue 文本回退匹配都用它，不能拿词形去匹配。
  String? get anchorText => isWord ? contextSentence : text;

  /// 收藏词来源（'book' / 'video'，[_CollectionType.word] 专用），同上供删除匹配。
  final String? wordSourceType;

  /// 收藏句子来源（[kFavoriteSentenceSourceBook]/`Video`/`Audiobook`/`Lyrics`）。书签恒
  /// 默认书籍；句子按 [FavoriteSentence.source] 透传。视频来源句子的 [bookKey] 是视频
  /// bookUid，点击时走 [VideoFushiPage] 并按 [normCharOffset] 的 startMs seek。
  final String source;

  /// [source] 的枚举视图（BUG-1120）：UI 分支按四值穷尽 switch，未知/旧值回退
  /// [SentenceSourceKind.book]。收藏词行（[_CollectionType.word]）的 [source] 复用
  /// wordSourceType 值域，不走本 getter 的展示路径。
  SentenceSourceKind get sourceKind => sentenceSourceKindOf(source);
}

/// 收藏夹打开时预选的类型页签（首页「收藏句子」小组件从标题进来时选「句子」）。
enum CollectionsInitialFilter { all, word, sentence, mined }

class CollectionsPage extends BasePage {
  const CollectionsPage({
    super.key,
    this.initialFilter = CollectionsInitialFilter.all,
  });

  /// 打开时预选的类型页签；之后用户照常切换。
  final CollectionsInitialFilter initialFilter;

  @override
  BasePageState<CollectionsPage> createState() => _CollectionsPageState();
}

final AppModelScope _collectionsScope = AppModelScope.select(
  (AppModel model, PreferencesRepository prefs) => model.moduleVisibility,
);

class _CollectionsPageState extends BasePageState<CollectionsPage>
    with MediaVisibilityDependent<CollectionsPage> {
  @override
  AppModelScope get appModelScope => _collectionsScope;

  bool _loading = true;

  /// 最近一次带进度的重读失败了、页面没有列表可显示：错误占位的内容。
  Object? _loadError;
  List<_CollectionItem> _items = [];

  /// 分类筛选（null = 全部）。收藏夹同时装着收藏词 / 收藏句 / 制卡句三类、书 / 视频 /
  /// 有声书多来源，全部混排时找词很难——顶部筛选条按类型收窄。
  late _CollectionType? _typeFilter = switch (widget.initialFilter) {
    CollectionsInitialFilter.all => null,
    CollectionsInitialFilter.word => _CollectionType.word,
    CollectionsInitialFilter.sentence => _CollectionType.sentence,
    CollectionsInitialFilter.mined => _CollectionType.mined,
  };

  List<_CollectionItem> get _visibleItems => _typeFilter == null
      ? _items
      : _items.where((_CollectionItem i) => i.type == _typeFilter).toList();
  Map<String, String> _bookTitleMap = {};

  /// 本机此刻播得出句子的书（[AudiobookRepository.locallyPlayableReaderBooks]）：只决定行
  /// 上出不出播放按钮。cue 与音频文件在点播放那一刻才按书取（[_playItemAudio]）。
  Set<String> _playableBookKeys = const <String>{};

  /// 视频来源收藏句的 [VideoBookRow]（按 bookUid 索引），由 [_load] 填充。视频句的
  /// 播放音频不走书的 cue——收藏句字段自带 cue 时间窗，配上这里的
  /// row 即可定位「该集视频文件 + 时间段」，按需 ffmpeg 抽音（见
  /// [resolveVideoFavoriteAudioClip] / [_playVideoFavoriteAudio]）。
  Map<String, VideoBookRow> _videoRowMap = {};

  /// 阶段 3（收藏夹按合集分节）：合集归属解析。v83 成员表键是
  /// '<mediaType>|<entryKey>' 且 epub/srt 的 entryKey 是 **uid**，收藏行里的
  /// bookKey 必须先换算（此前导出面板拿 raw bookKey 试遍前缀，epub 域归组恒
  /// 失败落「未归合集」）。
  Map<String, int> _primaryCollectionByEntry = <String, int>{};
  Map<int, String> _collectionNamesById = <int, String>{};
  Map<String, String> _epubUidByBookKey = <String, String>{};
  Map<String, String> _srtUidByBookKey = <String, String>{};

  /// 正在截取/播放音频的**那一行**的列表键（[_itemKey]）；null = 无进行中播放。
  /// 旧实现是全局 bool——一行在播，全列表按钮统一变沙漏且禁点（巡检 PR-3）。
  String? _playingItemKey;

  /// 收藏日期本地化格式（巡检 PR-3）：跟随 app 语言的月日顺序，当年条目省年份、
  /// 跨年条目补年份（旧硬编码 'MM/dd HH:mm' 对 en 等 locale 月日顺序错，且去年
  /// 条目与今年同形混淆）。date symbols 已在 [_load] 里 initializeDateFormatting；
  /// 仅当 app 语言对 intl 是未知 locale（ArgumentError）时退回 intl 默认 locale。
  String _formatCreatedAt(DateTime createdAt) {
    final bool sameYear = createdAt.year == DateTime.now().year;
    final String locale = LocaleSettings.currentLocale.languageTag;
    DateFormat fmt;
    try {
      fmt = sameYear
          ? DateFormat.Md(locale).add_Hm()
          : DateFormat.yMd(locale).add_Hm();
    } on ArgumentError {
      fmt = sameYear ? DateFormat.Md().add_Hm() : DateFormat.yMd().add_Hm();
    }
    return fmt.format(createdAt);
  }

  @override
  void initState() {
    super.initState();
    schedulePostFrame((_) => _load());
    // 开着本页时同步落库、在压在上面的阅读器里又制了卡、别处取消收藏：表有写入就重读。
    ownSubscription(
      appModelNoUpdate.database.watchSavedEntriesChanged().listen(
        (_) => _onSavedEntriesChanged(),
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 订阅 notifier 而不是 `TickerMode.valuesOf(context)`：切走 / 切回不必整页重建。
    final ValueListenable<TickerModeData> values = TickerMode.getValuesNotifier(
      context,
    );
    if (identical(values, _tickerValues)) return;
    listenTo(values, _reloadIfStale, slot: #tickerValues);
    _tickerValues = values;
  }

  /// 本页此刻是否真被看着：被别的整页路由盖住时 Flutter 会关掉这里的 TickerMode。
  ValueListenable<TickerModeData>? _tickerValues;

  /// 库里的收藏 / 制卡变过、列表还没跟上。
  bool _stale = false;

  /// 被盖住时只记下来，回到本页再重读一次——在阅读器里连制十张卡不必每张都把整个收藏夹
  /// 读一遍。
  void _onSavedEntriesChanged() {
    _stale = true;
    _reloadIfStale();
  }

  void _reloadIfStale() {
    if (!_stale || !(_tickerValues?.value.enabled ?? true)) return;
    unawaited(_load(showProgress: false));
  }

  /// 解锁 / 重新上锁 / 上锁标记变了：重读（上锁作品的收藏 / 制卡不列、不导出）。
  @override
  void onMediaVisibilityChanged() => unawaited(_load());

  /// 来源作品上锁（本次会话未解锁）的行：列表、导出、批量制卡都不出现
  /// （[MediaVisibility.hidesWork]，唯一的上锁过滤入口）。网页收藏的 bookKey 是
  /// 网址，不是作品身份。
  bool _hiddenByLock({
    required String? bookKey,
    required String? title,
    required String source,
  }) => favoriteHiddenByLock(
    mediaVisibility,
    bookKey: bookKey,
    title: title,
    source: source,
  );

  /// 还有没被满足的重读请求 / 正在跑的重读。
  bool _loadRequested = false;
  Future<void>? _loadRun;

  /// 重读列表。读到一半又来请求（写入、上锁变化）时不并发再开一份，跑完当前这份接着再读
  /// 一次——并发的两份谁后到谁覆盖，可能是旧的那份。[showProgress] 为 false 时留着现有
  /// 列表（滚动位置不丢），读完就地替换。
  Future<void> _load({bool showProgress = true}) {
    if (showProgress) setState(() => _loading = true);
    _loadRequested = true;
    return _loadRun ??= _runLoads();
  }

  /// 读到没有新请求为止。某次失败时已有更新的请求，那次的错误只记日志、接着读（请求方等的
  /// 是后面这份）；没有才抛给调用方。退出循环与清掉 [_loadRun] 在同一拍，中间来的请求不会
  /// 挂到已经结束的这份上。编程错误（偏好没装载就读等 `Error`）不当成读取失败画，直接抛出。
  Future<void> _runLoads() async {
    try {
      while (_loadRequested && mounted) {
        _loadRequested = false;
        _stale = false;
        try {
          await _loadOnce();
        } on Exception catch (error, stack) {
          if (!mounted || !_loadRequested) {
            _onLoadFailed(error);
            rethrow;
          }
          ErrorLogService.instance.log('Collections.load', error, stack);
        }
      }
    } finally {
      _loadRun = null;
    }
  }

  /// 就地刷新失败留着现有列表，下次回到本页再读；带进度的失败换成错误占位，旧列表不再
  /// 亮出来——它可能是按改变之前的上锁口径筛的。
  void _onLoadFailed(Object error) {
    _stale = true;
    if (!mounted || !_loading) return;
    setState(() {
      _items = <_CollectionItem>[];
      _loadError = error;
      _loading = false;
    });
  }

  Future<void> _loadOnce() async {
    final MediaVisibility visibility = mediaVisibility;

    // 本地化日期格式（[_formatCreatedAt]）需要 intl 的 date symbols；纯内存表
    // 初始化（date_symbol_data_local，无 IO），在首次渲染行之前完成。
    await initializeDateFormatting();

    final db = appModel.database;
    final favoriteRepo = FavoriteSentenceRepository(db);
    final srtBookRepo = SrtBookRepository(db);
    final abRepo = AudiobookRepository(db);

    final allFavorites = await favoriteRepo.getAll();
    final allMined = await db.getAllMinedSentences();
    // BUG-462：弹窗 ☆ 收藏的词（FavoriteWords 表）此前只进导出管线、从不进收藏列表，
    // 用户「收藏里没有收藏的单词」。这里与书签/收藏句/制卡句同结构落 _CollectionItem。
    final allWords = await db.getAllFavoriteWords();

    final srtBooks = await srtBookRepo.listAll();
    final bookTitleMap = <String, String>{};
    // 阶段 3：合集归属解析用的换算表（v83 成员表 entryKey：epub/srt = uid）。
    final srtUidByBookKey = <String, String>{
      for (final b in srtBooks)
        if (b.bookKey.isNotEmpty) b.bookKey: b.uid,
    };
    final epubUidByBookKey = <String, String>{
      for (final EpubBookMeta r in await db.getEpubBookMetas())
        if (r.uid.isNotEmpty) r.bookKey: r.uid,
    };
    final collectionNamesById = <int, String>{
      for (final MediaCollectionRow c in await db.getAllMediaCollections())
        c.id: c.name,
    };
    final primaryCollectionByEntry = await db.getPrimaryCollectionIdByEntry();
    for (final b in srtBooks) {
      if (b.bookKey.isNotEmpty) {
        // P4：反查表的值即显示名——过 display-title 门面应用编辑弹窗写入的
        // override（bookKey 非空的 SRT/有声书行与 EPUB 共享 `hoshi://book/`
        // 身份，见 BUG-1018 A3；门面按 bookKey 优先分派）。
        bookTitleMap[b.bookKey] = displayTitleForBook(
          bookKey: b.bookKey,
          srtUid: b.uid,
          rawTitle: b.title,
        );
      }
    }

    final items = <_CollectionItem>[];

    for (final fav in allFavorites) {
      items.add(_CollectionItem.fromFavoriteSentence(fav));
    }

    // TODO-633 制卡历史：与收藏句同结构落 _CollectionItem，复用 _openBook /
    // _openVideoSentence 跳回原文（来源 book/video 由 row.source 区分）。
    for (final m in allMined) {
      items.add(
        _CollectionItem(
          type: _CollectionType.mined,
          createdAt: DateTime.fromMillisecondsSinceEpoch(m.createdAt),
          bookTitle: m.documentTitle,
          bookKey: m.bookKey,
          text: m.sentence.isNotEmpty ? m.sentence : m.expression,
          chapterLabel: m.chapterLabel,
          sectionIndex: m.sectionIndex,
          // v132：时间轴来源的定位在 position_ms / duration_ms，折回本模型的
          // 收藏句口径（见 [_CollectionItem.normCharOffset]）。
          normCharOffset: _minedIsTimeAxis(m.source)
              ? m.positionMs
              : m.normCharOffset,
          normCharLength: _minedIsTimeAxis(m.source)
              ? m.durationMs
              : m.normCharLength,
          pageIndex: m.pageIndex,
          minedId: m.id,
          source: m.source,
        ),
      );
    }

    for (final w in allWords) {
      items.add(
        _CollectionItem(
          type: _CollectionType.word,
          createdAt: DateTime.fromMillisecondsSinceEpoch(w.createdAt),
          // text=词形（标题行）、glossary=释义（副标题行）。bookKey/bookTitle
          // 是「首次收藏时的归属快照」（唯一键不含 bookKey，跨书重复收藏只留首
          // 次）——阶段 3 起用于按合集/媒体分节；仍无原文定位，跳转判据按类型
          // 排除 word。删除复合键由 wordReading/wordSourceType 保留。
          bookTitle: w.title.isNotEmpty ? w.title : null,
          bookKey: w.bookKey,
          text: w.expression,
          glossary: w.glossary.isNotEmpty ? w.glossary : null,
          // v114：收藏上下文（原句 + 与收藏句同口径的锚点）。
          contextSentence: w.sentence.isNotEmpty ? w.sentence : null,
          sectionIndex: w.sectionIndex,
          normCharOffset: w.normCharOffset,
          normCharLength: w.normCharLength,
          subtitleTracks: w.subtitleTracks,
          wordReading: w.reading,
          wordSourceType: w.sourceType,
          source: w.sourceType,
        ),
      );
    }

    items
      ..removeWhere(
        (_CollectionItem i) => _hiddenByLock(
          bookKey: i.bookKey,
          title: i.bookTitle,
          source: i.source,
        ),
      )
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final allBookKeys = <String>{};
    for (final fav in allFavorites) {
      // 网页视频收藏（KGC1ifR1a3）的 bookKey 是网页地址，不是书身份。
      if (fav.source == kFavoriteSentenceSourceWeb) continue;
      if (fav.bookKey != null && fav.bookKey!.isNotEmpty) {
        allBookKeys.add(fav.bookKey!);
      }
    }
    for (final m in allMined) {
      // 只有书域（书 / 有声书 / 歌词模式）的行按 bookKey 解析书内音频；视频 / 游戏 /
      // 漫画 / 音乐行的 bookKey 不是书身份。
      final SentenceSourceKind kind = sentenceSourceKindOf(m.source);
      if ((kind == SentenceSourceKind.book ||
              kind == SentenceSourceKind.audiobook ||
              kind == SentenceSourceKind.lyrics) &&
          m.bookKey != null &&
          m.bookKey!.isNotEmpty) {
        allBookKeys.add(m.bookKey!);
      }
    }
    // v114：带收藏上下文锚点的收藏词也能播原句音频，一并解析其书 / 视频。
    final List<FavoriteWordRow> anchoredWords = <FavoriteWordRow>[
      for (final FavoriteWordRow w in allWords)
        if ((w.bookKey?.isNotEmpty ?? false) &&
            (w.sectionIndex != null || w.normCharOffset != null))
          w,
    ];
    for (final FavoriteWordRow w in anchoredWords) {
      if (w.sourceType != kFavoriteSentenceSourceVideo) {
        allBookKeys.add(w.bookKey!);
      }
    }

    // 视频来源收藏句的 bookUid（按需查 VideoBooks 表）。视频句的 bookKey 是视频
    // bookUid，既不在 SrtBooks 也不在 Audiobooks 里，故单独解析。
    final videoBookUids = <String>{};
    for (final fav in allFavorites) {
      if (fav.source == kFavoriteSentenceSourceVideo &&
          fav.bookKey != null &&
          fav.bookKey!.isNotEmpty) {
        videoBookUids.add(fav.bookKey!);
      }
    }
    for (final m in allMined) {
      if (m.source == kFavoriteSentenceSourceVideo &&
          m.bookKey != null &&
          m.bookKey!.isNotEmpty) {
        videoBookUids.add(m.bookKey!);
      }
    }
    for (final FavoriteWordRow w in anchoredWords) {
      if (w.sourceType == kFavoriteSentenceSourceVideo) {
        videoBookUids.add(w.bookKey!);
      }
    }
    final videoRowMap = <String, VideoBookRow>{
      for (final VideoBookRow row in await VideoBookRepository(
        db,
      ).getByBookUids(videoBookUids))
        row.bookUid: row,
    };

    // 每本书的有声书按单一身份取（v183 I1）；判据与点播放时取的
    // [AudiobookRepository.playbackMaterial] 是同一条。
    final Set<String> playableBookKeys = await abRepo
        .locallyPlayableReaderBooks(allBookKeys);

    // 就地刷新读到一半又有写入（例如刚删掉一条）：这份已经旧了，等排上的那次。
    if (_loadRequested && !_loading) return;
    // 读的途中上锁口径变了：这份是按旧口径筛的，不能亮出来（重读同样已排上）。
    if (mounted && identical(visibility, mediaVisibility)) {
      setState(() {
        _items = items;
        _bookTitleMap = bookTitleMap;
        _playableBookKeys = playableBookKeys;
        _videoRowMap = videoRowMap;
        _primaryCollectionByEntry = primaryCollectionByEntry;
        _collectionNamesById = collectionNamesById;
        _epubUidByBookKey = epubUidByBookKey;
        _srtUidByBookKey = srtUidByBookKey;
        _loadError = null;
        _loading = false;
      });
    }
  }

  /// 收藏行 bookKey → 主合集 id。v83 成员表键：epub/srt 的 entryKey 是 uid
  /// （行里的 bookKey 先换算），视频行的 bookKey 就是 bookUid 直接命中；老数据
  /// entryKey 仍是 bookKey 的行走全 kind 兜底（v83 迁移前遗留）。
  int? _collectionIdForBookKey(String bookKey, {required bool isVideo}) {
    if (isVideo) {
      return _primaryCollectionByEntry[MediaKind.video.compositeKey(bookKey)];
    }
    final String? epubUid = _epubUidByBookKey[bookKey];
    if (epubUid != null) {
      final int? id =
          _primaryCollectionByEntry[MediaKind.epub.compositeKey(epubUid)];
      if (id != null) return id;
    }
    final String? srtUid = _srtUidByBookKey[bookKey];
    if (srtUid != null) {
      final int? id =
          _primaryCollectionByEntry[MediaKind.srt.compositeKey(srtUid)];
      if (id != null) return id;
    }
    for (final MediaKind kind in MediaKind.values) {
      final int? id = _primaryCollectionByEntry[kind.compositeKey(bookKey)];
      if (id != null) return id;
    }
    return null;
  }

  /// 该收藏行的 bookKey 是不是视频 bookUid（词行按 wordSourceType，句/制卡行按
  /// source）。
  bool _itemIsVideo(_CollectionItem item) => item.type == _CollectionType.word
      ? item.wordSourceType == kFavoriteSentenceSourceVideo
      : item.source == kFavoriteSentenceSourceVideo;

  int? _collectionIdForItem(_CollectionItem item) {
    final String? key = item.bookKey;
    if (key == null || key.isEmpty) return null;
    return _collectionIdForBookKey(key, isVideo: _itemIsVideo(item));
  }

  /// P4：收藏/制卡/收藏词行「所属书/视频」的显示名统一解析。
  ///
  /// 行的 `bookTitle`（收藏句 `book_title` / 制卡句 `document_title`）是落库时的
  /// **raw 身份快照**（写入端保持 raw 不动，见 chrome.part.dart / mining.part.dart），
  /// 渲染端在这里按行身份过 display-title 门面：
  /// - 视频来源句：`bookKey` 是视频 bookUid，视频改名直写 `video_books.title`
  ///   （raw 即显示名），按 [_videoRowMap] 现查行取列值（[displayTitleForVideo]）；
  ///   行已删则回落快照。
  /// - 书来源句：按 bookKey 过 override 门面（[_bookTitleMap] 的 SRT 值已 facade，
  ///   再过一次幂等）。
  /// - 无 bookKey（收藏词/老数据）：原样返回快照。
  String? _displayBookTitleFor({
    required String? bookKey,
    required String? source,
    required String? rawSnapshot,
  }) {
    final String? raw = (rawSnapshot != null && rawSnapshot.isNotEmpty)
        ? rawSnapshot
        : null;
    if (bookKey == null || bookKey.isEmpty) return raw;
    // 网页视频（KGC1ifR1a3）：bookKey 是网页地址，标题快照就是网页标题。
    if (source == kFavoriteSentenceSourceWeb) return raw ?? bookKey;
    if (source == kFavoriteSentenceSourceVideo) {
      final VideoBookRow? row = _videoRowMap[bookKey];
      return row != null ? displayTitleForVideo(row) : raw;
    }
    final String display = displayTitleForBook(
      bookKey: bookKey,
      rawTitle: _bookTitleMap[bookKey] ?? raw ?? '',
    );
    return display.isEmpty ? raw : display;
  }

  /// [_displayBookTitleFor] 的 [_CollectionItem] 便捷入口（列表副标题/详情弹窗）。
  String? _itemDisplayBookTitle(_CollectionItem item) => _displayBookTitleFor(
    bookKey: item.bookKey,
    source: item.source,
    rawSnapshot: item.bookTitle,
  );

  Future<void> _playItemAudio(_CollectionItem item) async {
    final String? bookKey = item.bookKey;
    if (bookKey == null || bookKey.isEmpty) {
      FushiToast.show(
        msg: t.srt_audio_unresolved,
        severity: ToastSeverity.error,
      );
      return;
    }

    // 巡检 PR-3：换行播放 = 先停旧后播新（其余行不再禁点）。只调整调用顺序，
    // 播放器逻辑（TtsChannel.playFile / stop）不动。
    if (_playingItemKey != null && _playingItemKey != _itemKey(item)) {
      await TtsChannel.instance.stop();
    }

    // 视频来源句：从收藏字段自带的 cue 时间窗 + 该集视频文件抽音（容器内交错，但
    // ffmpeg `-ss`/`-t` 在 `-i` 前快速输入定位，只解码这几秒，不读穿整个文件）。
    if (item.source == kFavoriteSentenceSourceVideo) {
      await _playVideoFavoriteAudio(item, bookKey);
      return;
    }

    // 先占住「正在播」再去取 cue：取的途中点了别的行，本行就不再播。
    final String itemKey = _itemKey(item);
    setState(() => _playingItemKey = itemKey);
    final AudiobookPlaybackMaterial? material;
    bool stillWanted = false;
    try {
      material = await _playbackMaterialOf(bookKey);
    } finally {
      stillWanted = mounted && _playingItemKey == itemKey;
      if (stillWanted) setState(() => _playingItemKey = null);
    }
    // 已离开本页，或换成播别的行了。
    if (!stillWanted) return;
    if (material == null) {
      FushiToast.show(
        msg: t.srt_audio_unresolved,
        severity: ToastSeverity.error,
      );
      return;
    }
    final AudiobookPlaybackFiles audioFiles = material.audioFiles;

    final AudioPlaybackRange? range = CollectionAudioMatcher.findPlaybackRange(
      cues: material.cues,
      sectionIndex: item.sectionIndex,
      normCharOffset: item.normCharOffset,
      normCharLength: item.normCharLength,
      text: item.anchorText,
    );
    if (range == null) {
      FushiToast.show(
        msg: t.srt_audio_unresolved,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (range.audioFileIndex < 0 || range.audioFileIndex >= audioFiles.length) {
      FushiToast.show(
        msg: t.srt_audio_unresolved,
        severity: ToastSeverity.error,
      );
      return;
    }
    // 这句所在的那个文件不在盘上：照实说缺文件，绝不拿别的文件顶上（BUG-6019）。
    final File? inputFile = audioFiles.fileAt(range.audioFileIndex);
    if (inputFile == null) {
      FushiToast.show(
        msg: t.audiobook_audio_missing,
        severity: ToastSeverity.error,
      );
      return;
    }

    await _extractAndPlay(
      itemKey: itemKey,
      inputPath: inputFile.path,
      startMs: range.startMs,
      endMs: range.endMs,
    );
  }

  /// 正文书 [bookKey] 此刻的 cue 与音频文件（点播放时现取，不留存：最大的一本近万条）。
  Future<AudiobookPlaybackMaterial?> _playbackMaterialOf(String bookKey) async {
    final AudiobookRepository repo = AudiobookRepository(appModel.database);
    final AudiobookSessionRecord? record = await repo.resolveReaderBook(
      bookKey,
    );
    return record == null ? null : repo.playbackMaterial(record);
  }

  /// 视频来源收藏句的音频播放：用 [resolveVideoFavoriteAudioClip] 从该集视频文件 +
  /// 收藏自带的时间窗解析出 `[startMs, endMs)`，再走 [_extractAndPlay] 抽音播放。
  /// 无法解析（缺 row / 缺起点时长 / 播放列表越界）时提示。
  Future<void> _playVideoFavoriteAudio(
    _CollectionItem item,
    String bookUid,
  ) async {
    final VideoBookRow? row = _videoRowMap[bookUid];
    if (row == null) {
      FushiToast.show(
        msg: t.srt_audio_unresolved,
        severity: ToastSeverity.error,
      );
      return;
    }
    final ({String filePath, int startMs, int endMs})? clip =
        resolveVideoFavoriteAudioClip(
          row: row,
          favoriteSectionIndex: item.sectionIndex,
          favoriteStartMs: item.normCharOffset,
          favoriteDurationMs: item.normCharLength,
        );
    if (clip == null) {
      FushiToast.show(
        msg: t.srt_audio_unresolved,
        severity: ToastSeverity.error,
      );
      return;
    }
    await _extractAndPlay(
      itemKey: _itemKey(item),
      inputPath: clip.filePath,
      startMs: clip.startMs,
      endMs: clip.endMs,
    );
  }

  /// 抽取 [inputPath] 的 `[startMs, endMs)` 段并播放。抽取失败（ffmpeg 不存在 / 损坏 /
  /// 退出非零，返回 null）时弹 [t.audio_clip_failed] 提示——BUG-252：原先 result==null
  /// 静默无反馈，用户看到「点了没用」；现在明确告知是音频截取失败而非按钮坏了。
  /// 桌面端经 [TtsChannel.extractAudioSegment] → ffmpeg；ffmpeg 可执行的「覆盖>捆绑>
  /// PATH」解析与捆绑损坏自动回退 PATH 由 ffmpeg_backend.dart 统一保证（BUG-233）。
  Future<void> _extractAndPlay({
    required String itemKey,
    required String inputPath,
    required int startMs,
    required int endMs,
  }) async {
    setState(() => _playingItemKey = itemKey);
    try {
      final String outputPath = appScratchPath(
        AppStorageArea.collectionsAudioSegmentTemp,
      );

      final String? result = await TtsChannel.instance.extractAudioSegment(
        inputPath: inputPath,
        startMs: startMs,
        endMs: endMs,
        outputPath: outputPath,
      );
      if (result != null) {
        await TtsChannel.instance.playFile(result);
      } else {
        FushiToast.show(
          msg: t.audio_clip_failed,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      // 只清自己那一次的进行中标记：期间用户已点了别的行（先停旧后播新）时，
      // 新行的 key 不能被旧 finally 抹掉。
      if (mounted && _playingItemKey == itemKey) {
        setState(() => _playingItemKey = null);
      }
    }
  }

  Future<void> _deleteItem(_CollectionItem item) async {
    final db = appModel.database;
    if (item.type == _CollectionType.mined) {
      // TODO-633：制卡历史按行 id 删一条。
      final minedId = item.minedId;
      if (minedId == null) return;
      await db.removeMinedSentence(minedId);
    } else if (item.type == _CollectionType.word) {
      // BUG-462：收藏词按 (expression, reading, sourceType) 复合唯一键删除（与
      // [FushiDatabase.addFavoriteWord] 的 uniqueKeys 对齐）。
      final String? expression = item.text;
      if (expression == null || expression.isEmpty) return;
      await db.removeFavoriteWord(
        expression: expression,
        reading: item.wordReading ?? '',
        sourceType: item.wordSourceType ?? kFavoriteSentenceSourceBook,
      );
    } else {
      final id = item.favoriteId;
      if (id == null) return;
      await FavoriteSentenceRepository(db).removeById(id);
    }
    setState(() => _items.remove(item));
  }

  /// 当前列表中出现过的收藏类型（书签/收藏句/制卡句/收藏词），按 [_CollectionType]
  /// 声明顺序稳定排序。清空面板只列出真实存在的类型——空类型不给清空入口。
  List<_CollectionType> get _presentClearTypes => _CollectionType.values
      .where((type) => _items.any((item) => item.type == type))
      .toList();

  /// 打开「清空」范围面板：勾选要清空的收藏类型（默认全不勾，避免误删），确认后再走
  /// [CollectionDeleteDialog] 二次销毁确认，最后按勾选批量清空。取代旧的「仅制卡句」
  /// 特例——书签/收藏句/收藏词现在都能批量清空。
  Future<void> _openClearSheet() async {
    final List<_CollectionType> available = _presentClearTypes;
    if (available.isEmpty) return;

    final Set<_CollectionType>? scopes =
        await adaptiveModalSheet<Set<_CollectionType>>(
          context: context,
          isScrollControlled: false,
          showDragHandle: false,
          builder: (ctx) => _ClearSheet(availableTypes: available),
        );
    if (scopes == null || scopes.isEmpty || !mounted) return;

    final bool confirmed =
        await showAppDialog<bool>(
          context: context,
          builder: (ctx) => CollectionDeleteDialog(
            message: t.collection_clear_confirm,
            onConfirm: () => Navigator.pop(ctx, true),
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    await _clearScopes(scopes);
  }

  /// 按勾选的类型批量清空 DB，再本地移除对应项刷新列表（与单条 [_deleteItem] 同样走
  /// 本地 setState；删库触发的重读随后就地对齐）。每类只删自己那张表/偏好键，互不牵连。
  Future<void> _clearScopes(Set<_CollectionType> scopes) async {
    final db = appModel.database;
    if (scopes.contains(_CollectionType.sentence)) {
      await FavoriteSentenceRepository(db).clear();
    }
    if (scopes.contains(_CollectionType.mined)) {
      await db.clearMinedSentences();
    }
    if (scopes.contains(_CollectionType.word)) {
      await db.clearAllFavoriteWords();
    }
    if (!mounted) return;
    setState(() {
      _items.removeWhere((item) => scopes.contains(item.type));
    });
  }

  /// 当前列表中是否存在可导出条目（收藏句或制卡句任一存在即显示，TODO-913）。
  /// AppBar 的「导出」按钮仅在为真时显示；收藏词单独由导出面板内的全部导出处理。
  bool get _hasExportableItems => _items.any(
    (item) =>
        item.type == _CollectionType.sentence ||
        item.type == _CollectionType.mined,
  );

  /// BUG-1906：按**身份**把当前列表里的条目归成可选来源（合集优先，未归合集的
  /// 条目单列）。
  ///
  /// 合集归属走 `getPrimaryCollectionIdByEntry()` —— 这个封装仓库里早就有
  /// （单查询 GROUP BY MIN，避免 N+1），导出链路一次都没用过。它的键是
  /// `'<mediaType>|<entryKey>'`，而收藏句只记 `source`（`book`/`video`/…）+
  /// `bookKey`，两者不是同一套词汇；与其猜一个映射，不如拿 bookKey 去**试遍**
  /// 四种 mediaType——map 已在内存里，命中即得，猜错的成本是零。
  Future<List<_ExportSourceOption>> _exportSourceOptions() async {
    // 归属映射取最新（打开导出面板时合集可能已变），换算表沿用 _load 的快照。
    _primaryCollectionByEntry = await appModel.database
        .getPrimaryCollectionIdByEntry();

    // 收藏句 + 制卡句都参与：来源列表要能覆盖两个勾选范围，否则选了合集却发现
    // 制卡句段没被过滤，就成了另一个「两端口径不一致」。
    final Map<String, String> labelByKey = <String, String>{};
    final Map<String, bool> isVideoByKey = <String, bool>{};
    for (final _CollectionItem item in _items) {
      if (item.type != _CollectionType.sentence &&
          item.type != _CollectionType.mined) {
        continue;
      }
      final String? key = item.bookKey;
      if (key == null || key.isEmpty) continue;
      labelByKey.putIfAbsent(
        key,
        () => _itemDisplayBookTitle(item) ?? t.collection_sentence,
      );
      isVideoByKey.putIfAbsent(key, () => _itemIsVideo(item));
    }

    final Map<int, Set<String>> byCollection = <int, Set<String>>{};
    final List<_ExportSourceOption> loose = <_ExportSourceOption>[];
    for (final MapEntry<String, String> e in labelByKey.entries) {
      // 阶段 3 修缺陷：旧实现拿 raw bookKey 试遍 kind 前缀，v83 后 epub/srt 成员
      // 键是 uid，书域从不命中、全落 loose——统一走带换算的解析。
      final int? collectionId = _collectionIdForBookKey(
        e.key,
        isVideo: isVideoByKey[e.key] ?? false,
      );
      if (collectionId != null) {
        byCollection.putIfAbsent(collectionId, () => <String>{}).add(e.key);
      } else {
        loose.add(
          _ExportSourceOption(
            id: 'entry:${e.key}',
            label: e.value,
            bookKeys: <String>{e.key},
            isCollection: false,
          ),
        );
      }
    }

    final List<_ExportSourceOption> collections = <_ExportSourceOption>[];
    for (final MapEntry<int, Set<String>> e in byCollection.entries) {
      final MediaCollectionRow? row = await appModel.database
          .getMediaCollectionById(e.key);
      collections.add(
        _ExportSourceOption(
          id: 'collection:${e.key}',
          // 合集行意外缺失（并发删除）时退回它任一成员的显示名，绝不显示空标题。
          label:
              row?.name ?? labelByKey[e.value.first] ?? t.collection_sentence,
          bookKeys: e.value,
          isCollection: true,
        ),
      );
    }
    collections.sort(
      (_ExportSourceOption a, _ExportSourceOption b) =>
          a.label.compareTo(b.label),
    );
    loose.sort(
      (_ExportSourceOption a, _ExportSourceOption b) =>
          a.label.compareTo(b.label),
    );
    return <_ExportSourceOption>[...collections, ...loose];
  }

  /// 打开导出面板（TODO-829 / 913 / 914）：勾选制卡句/收藏句（默认全勾）+ 去重开关
  /// （默认开），可单独导出收藏词；「全部」= 两类都勾，产出两段一份文件。
  Future<void> _openExportSheet() async {
    final List<_ExportSourceOption> sources = await _exportSourceOptions();
    if (!mounted) return;

    // BUG-1906：从 bottom sheet 换成大弹窗。旧写法是裸 showModalBottomSheet（没传
    // isScrollControlled），被默认 9/16 屏高上限卡死——sheet 内壳写的
    // maxHeightFactor: 0.82 根本够不着，来源一多就只剩一条缝可滚。
    // 同文件里 CollectionItemDialogFrame / CollectionDeleteDialog 早就是
    // FushiDialogFrame 的写法，只有导出/清空两个面板停在 sheet 上。
    final _ExportChoice? choice = await showAppDialog<_ExportChoice>(
      context: context,
      builder: (BuildContext ctx) => _ExportDialog(sources: sources),
    );
    if (choice == null || !mounted) return;

    // 收藏词独立项：与三模式并列，单独成文件（不进句料、不参与去重）。
    if (choice.includeWords) {
      await _exportAllWords(choice.format);
      if (!mounted) return;
    }

    final bool wantMined = choice.scopes.contains(ExportScope.mined);
    final bool wantFavorites = choice.scopes.contains(ExportScope.favorites);
    if (!wantMined && !wantFavorites) return; // 仅导收藏词时已处理完。

    if (wantMined && wantFavorites) {
      await _exportCombined(choice);
    } else if (wantMined) {
      await _exportMinedOnly(choice);
    } else {
      await _exportFavoritesOnly(choice);
    }
  }

  /// 读 DB 全量制卡句并映射成导出载体（与 913 口径一致）。
  ///
  /// P4：分组标题（给人看的导出）过 display-title 门面；`document_title` 快照列
  /// 保持 raw 身份不动。
  Future<List<ExportMinedSentence>> _loadMinedForExport({
    Set<String> bookKeys = const <String>{},
  }) async {
    // BUG-1906：制卡句段此前**恒是 DB 全量**，来源选择只作用于收藏句——用户选了
    // 一部作品却导出了全库制卡句，这个不对称没有任何理由。现在两段同一范围。
    final FushiDatabase db = appModel.database;
    // 历史行与释义要是同一时刻的：中间删掉一条会把它导成空释义。
    final (List<MinedSentenceRow> rows, Map<int, String> glossaries) = await db
        .transaction(() async {
          final List<MinedSentenceRow> rows = <MinedSentenceRow>[
            for (final MinedSentenceRow r in await db.getAllMinedSentences())
              if ((bookKeys.isEmpty || bookKeys.contains(r.bookKey)) &&
                  !_hiddenByLock(
                    bookKey: r.bookKey,
                    title: r.documentTitle,
                    source: r.source,
                  ))
                r,
          ];
          return (
            rows,
            await db.minedGlossariesOf(rows.map((MinedSentenceRow r) => r.id)),
          );
        });
    return rows
        .map(
          (r) => ExportMinedSentence(
            sentence: r.sentence,
            expression: r.expression,
            reading: r.reading,
            glossary: glossaries[r.id] ?? '',
            bookTitle:
                _displayBookTitleFor(
                  bookKey: r.bookKey,
                  source: r.source,
                  rawSnapshot: r.documentTitle,
                ) ??
                t.collection_export_mined_title,
            source: r.source,
            createdAt: DateTime.fromMillisecondsSinceEpoch(r.createdAt),
            bookKey: r.bookKey,
          ),
        )
        .toList();
  }

  /// 读 DB 全量收藏句并映射成导出载体（口径=DB 全量，对齐制卡句 全量；不依赖页面
  /// 内存 [_items]，避免「全部」模式两段覆盖范围隐性不一致）。可选按书过滤。
  ///
  /// P4：分组标题过 display-title 门面（给人看的导出）；`book_title` 快照列保持
  /// raw 身份不动。过滤走 [ExportSentence.bookKey] 这个**身份**键，与显示名解耦
  /// （BUG-1906）。
  Future<List<ExportSentence>> _loadFavoritesForExport({
    Set<String> bookKeys = const <String>{},
  }) async {
    final List<FavoriteSentence> all = <FavoriteSentence>[
      for (final FavoriteSentence f in await FavoriteSentenceRepository(
        appModel.database,
      ).getAll())
        if (!_hiddenByLock(
          bookKey: f.bookKey,
          title: f.bookTitle,
          source: f.source,
        ))
          f,
    ];
    final List<ExportSentence> mapped = all
        .map(
          (FavoriteSentence f) => ExportSentence(
            text: f.text,
            bookTitle:
                _displayBookTitleFor(
                  bookKey: f.bookKey,
                  source: f.source,
                  rawSnapshot: f.bookTitle,
                ) ??
                t.collection_sentence,
            chapterLabel: f.chapterLabel,
            source: f.source,
            createdAt: f.createdAt,
            bookKey: f.bookKey,
          ),
        )
        .toList();
    // BUG-1906：按**身份**过滤，不再按显示名字符串相等——那样既表达不了合集，
    // 也会让同名/改名后重名的两个条目塌成一项。
    if (bookKeys.isEmpty) return mapped;
    return mapped
        .where((ExportSentence s) => bookKeys.contains(s.bookKey))
        .toList();
  }

  Future<void> _emptyExportToast() async {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(t.collection_export_no_items)));
  }

  /// 仅制卡句（去重聚合 / 平铺二分，TODO-914）。
  Future<void> _exportMinedOnly(_ExportChoice choice) async {
    final List<ExportMinedSentence> items = await _loadMinedForExport(
      bookKeys: choice.bookKeys,
    );
    if (!mounted) return;
    if (items.isEmpty) {
      await _emptyExportToast();
      return;
    }
    final String content = choice.dedupe
        ? buildMinedGroupedExport(
            dedupeMinedBySentence(items),
            format: choice.format,
          )
        : buildMinedExport(items, format: choice.format);
    await _saveExport(
      content: content,
      format: choice.format,
      baseName: t.collection_export_mined_title,
    );
  }

  /// 仅收藏句（去重 / 平铺二分；选具体书则只导该书，TODO-914）。
  Future<void> _exportFavoritesOnly(_ExportChoice choice) async {
    final List<ExportSentence> all = await _loadFavoritesForExport(
      bookKeys: choice.bookKeys,
    );
    if (!mounted) return;
    if (all.isEmpty) {
      await _emptyExportToast();
      return;
    }
    final List<ExportSentence> rows = choice.dedupe
        ? dedupeSentences(all)
        : all;
    final String content = buildSentenceExport(rows, format: choice.format);
    await _saveExport(
      content: content,
      format: choice.format,
      // P4 判断：导出文件名属「给人看的导出」（一次性产物，无任何程序把它
      // re-parse 回书身份），随分组标题一起用门面显示名；真正的身份文件名
      // （bookKey=sanitizeTtuFilename、同步资产键）不经此路径。
      baseName: choice.source?.label ?? t.collection_export_sentences_title,
    );
  }

  /// 「全部」= 制卡句段 + 收藏句段，两段一份文件（段内各自去重，段间不互消，TODO-914）。
  Future<void> _exportCombined(_ExportChoice choice) async {
    final List<ExportMinedSentence> minedRows = await _loadMinedForExport(
      bookKeys: choice.bookKeys,
    );
    if (!mounted) return;
    final List<ExportSentence> favRows = await _loadFavoritesForExport(
      bookKeys: choice.bookKeys,
    );
    if (!mounted) return;
    if (minedRows.isEmpty && favRows.isEmpty) {
      await _emptyExportToast();
      return;
    }
    // 「全部」模式两段语义需要 words 结构，制卡段恒按句聚合（dedupe 开关对收藏段生效）。
    final List<ExportMinedSentenceGroup> mined = dedupeMinedBySentence(
      minedRows,
    );
    final List<ExportSentence> favorites = choice.dedupe
        ? dedupeSentences(favRows)
        : favRows;
    final String content = buildCombinedExport(
      mined: mined,
      favorites: favorites,
      format: choice.format,
    );
    await _saveExport(
      content: content,
      format: choice.format,
      baseName: t.dialog_export,
    );
  }

  /// 落盘/分享导出内容（统一文件名/meta 处理）。
  Future<void> _saveExport({
    required String content,
    required ExportFormat format,
    required String baseName,
  }) async {
    final ExportFileMeta meta = exportFileMeta(format);
    final String fileName =
        '${sanitizeExportFileName(baseName)}.${meta.extension}';
    if (!mounted) return;
    await saveOrShareExport(
      context: context,
      content: content,
      fileName: fileName,
      mimeType: meta.mimeType,
      subject: baseName,
    );
  }

  /// 导出全部收藏词（按 sourceType 分组）。
  Future<void> _exportAllWords(ExportFormat format) async {
    final List<FavoriteWordRow> rows = <FavoriteWordRow>[
      for (final FavoriteWordRow w
          in await appModel.database.getAllFavoriteWords())
        if (!_hiddenByLock(
          bookKey: w.bookKey,
          title: w.title,
          source: w.sourceType,
        ))
          w,
    ];
    if (!mounted) return;
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.collection_export_no_items)),
      );
      return;
    }
    final List<ExportWord> words = rows
        .map(
          (r) => ExportWord(
            expression: r.expression,
            reading: r.reading,
            glossary: r.glossary,
            sourceType: r.sourceType,
            createdAt: DateTime.fromMillisecondsSinceEpoch(r.createdAt),
          ),
        )
        .toList();
    final String content = buildWordExport(words, format: format);
    final ExportFileMeta meta = exportFileMeta(format);
    final String fileName =
        '${sanitizeExportFileName(t.collection_export_words_title)}.${meta.extension}';
    if (!mounted) return;
    await saveOrShareExport(
      context: context,
      content: content,
      fileName: fileName,
      mimeType: meta.mimeType,
      subject: t.collection_export_words_title,
    );
  }

  /// 把书名/标题清洗成安全文件名（去掉路径分隔符和保留字符），用于默认导出文件名。
  /// 行的稳定列表键（Dismissible key 与「播放中」行标记共用同一编码）。
  String _itemKey(_CollectionItem item) {
    switch (item.type) {
      case _CollectionType.mined:
        return 'mined_${item.minedId}';
      case _CollectionType.word:
        return 'word_${item.text}_${item.wordReading}_${item.wordSourceType}';
      case _CollectionType.sentence:
        return 'fav_${item.favoriteId}';
    }
  }

  /// 「跳回原文」：分派在 [FavoriteOriginNavigator]（与首页「收藏句子」小组件共用）。
  void _openOrigin(_CollectionItem item, SentenceSourceKind kind) =>
      FavoriteOriginNavigator._(
        context: context,
        ref: ref,
        appModel: appModel,
        displayTitleOf: _itemDisplayBookTitle,
      )._openOrigin(item, kind);

  /// 收藏行能否「跳回原文」的**唯一**谓词：条目菜单（[_showItemDialog]）与列表行
  /// （[_buildItem]）共用，此前是两份逐字同构的表达式。
  ///
  /// 三条判据：
  /// - 收藏词行阶段 3 起带归属 bookKey（分节用）但无原文定位，按类型显式排除；
  /// - 没有 bookKey 就没有目的地；
  /// - 目的地所属模块被用户关掉 → 不可跳（见 [_moduleOfSentenceSource]）。
  ///
  /// 判 false 不会让行消失：行照常渲染（隐藏行会让用户以为收藏数据丢了），只是
  /// 不出 chevron / 不出「阅读·视频」按钮，点行改开条目菜单（播放/复制/删除仍在），
  /// 手柄也仍能停焦点。
  bool _canNavigateTo(_CollectionItem item) =>
      _canNavigateToOrigin(item, appModel.moduleVisibility);

  bool _hasAudio(_CollectionItem item) {
    // 无锚点的收藏词没有「原句」可播。
    if (item.isWord && !item.hasWordAnchor) return false;
    // 视频来源句：有该视频的 row 且收藏自带可用 cue 时间窗即可抽音（不看书的 cue）。
    if (item.source == kFavoriteSentenceSourceVideo) {
      final VideoBookRow? row = _videoRowMap[item.bookKey];
      if (row == null) return false;
      return resolveVideoFavoriteAudioClip(
            row: row,
            favoriteSectionIndex: item.sectionIndex,
            favoriteStartMs: item.normCharOffset,
            favoriteDurationMs: item.normCharLength,
          ) !=
          null;
    }
    return _playableBookKeys.contains(item.bookKey);
  }

  /// 跳回原文按钮 / 菜单项的图标（对话框与右键菜单同一份）。
  static IconData _originIcon(SentenceSourceKind kind) => switch (kind) {
    SentenceSourceKind.video => FushiIcons.video,
    SentenceSourceKind.audiobook => FushiIcons.audio,
    SentenceSourceKind.lyrics => FushiIcons.lyrics,
    SentenceSourceKind.book => FushiIcons.books,
    SentenceSourceKind.game => FushiIcons.games,
    SentenceSourceKind.manga => FushiIcons.manga,
    SentenceSourceKind.music => FushiIcons.music,
    SentenceSourceKind.web => FushiIcons.openInNew,
  };

  /// 跳回原文按钮 / 菜单项的文字（对话框与右键菜单同一份）。
  static String _originLabel(SentenceSourceKind kind) => switch (kind) {
    SentenceSourceKind.video => t.nav_video,
    SentenceSourceKind.game => t.nav_game,
    SentenceSourceKind.music => t.nav_music,
    SentenceSourceKind.web => t.collection_web_page_open,
    SentenceSourceKind.book ||
    SentenceSourceKind.audiobook ||
    SentenceSourceKind.lyrics ||
    SentenceSourceKind.manga => t.dialog_read,
  };

  /// 桌面右键：在指针处弹统一右键菜单，动作与详情对话框底部那排按钮一一对应，
  /// 外加「详情」打开对话框本身。此前右键直接弹屏幕居中的详情对话框，与其它页面的
  /// 右键菜单不一致（同类问题见反馈 FE1HAf43Nb，守卫 `context_menu_unified_guard_test`）。
  /// 长按 / 手柄 / 点按仍进详情对话框。
  Future<void> _showItemContextMenu(
    _CollectionItem item,
    Offset globalPosition,
  ) async {
    final SentenceSourceKind kind = item.sourceKind;
    final bool canNavigate = _canNavigateTo(item);
    final FavoriteMiningItem? miningItem = _miningItemOf(item);
    final bool canMine = miningItem != null && _cardCreationEnabled;
    final bool canPlay = _hasAudio(item) && _playingItemKey != _itemKey(item);
    final String? text = item.text;
    final Color error = Theme.of(context).colorScheme.error;
    final VoidCallback? picked = await showFushiActionMenu<VoidCallback>(
      context: context,
      title: text ?? '',
      anchor: globalPosition,
      actions: <FushiMenuAction<VoidCallback>>[
        if (canNavigate)
          FushiMenuAction<VoidCallback>(
            key: const ValueKey<String>('collection-item-menu-open'),
            value: () => _openOrigin(item, kind),
            icon: _originIcon(kind),
            label: _originLabel(kind),
          ),
        FushiMenuAction<VoidCallback>(
          key: const ValueKey<String>('collection-item-menu-details'),
          value: () => unawaited(_showItemDialog(item)),
          icon: FushiIcons.info,
          label: t.collection_item_details,
        ),
        if (canPlay)
          FushiMenuAction<VoidCallback>(
            key: const ValueKey<String>('collection-item-menu-play'),
            value: () => _playItemAudio(item),
            icon: FushiIcons.volumeUp,
            label: t.dialog_play,
          ),
        if (text != null)
          FushiMenuAction<VoidCallback>(
            key: const ValueKey<String>('collection-item-menu-copy'),
            value: () => Clipboard.setData(ClipboardData(text: text)),
            icon: FushiIcons.copy,
            label: t.copy,
          ),
        if (canMine)
          FushiMenuAction<VoidCallback>(
            key: const ValueKey<String>('collection-item-menu-mine'),
            value: () => showFavoriteBatchMining(context, <FavoriteMiningItem>[
              miningItem,
            ]),
            icon: FushiIcons.ankiCard,
            label: t.collection_mine_card,
          ),
        FushiMenuAction<VoidCallback>(
          key: const ValueKey<String>('collection-item-menu-delete'),
          value: () => _deleteItem(item),
          icon: FushiIcons.delete,
          label: t.dialog_delete,
          color: error,
        ),
      ],
    );
    if (!mounted) return;
    picked?.call();
  }

  Future<void> _showItemDialog(_CollectionItem item) async {
    // BUG-1120：四值来源穷尽 switch（旧 isVideoSentence bool 把 audiobook/lyrics
    // 静默展示成书）。audiobook/lyrics 的 bookKey 共享 hoshi://book/ 身份，打开
    // 目的地仍是 _openBook（reader 内处理有声书/歌词模式），仅展示层区分。
    // 阶段 3：word 行开始携带归属 bookKey（分节用），但仍无原文定位——跳转判据
    // 显式按类型排除，不再依赖「word 行恰好没 bookKey」。
    final SentenceSourceKind kind = item.sourceKind;
    final bool canNavigate = _canNavigateTo(item);
    // 「有原文可跳，但目的地模块被用户关掉」——菜单里把原因写出来。行与菜单都
    // 保留（隐藏会让用户以为收藏丢了），少的只是「跳回原文」那一条；不说明的话
    // 就成了「这行怎么点不动」的黑盒。
    final bool blockedByModule =
        !canNavigate &&
        (!item.isWord || item.hasWordAnchor) &&
        (item.bookKey?.isNotEmpty ?? false);
    final FavoriteMiningItem? miningItem = _miningItemOf(item);
    final bool canMine = miningItem != null && _cardCreationEnabled;
    final hasAudio = _hasAudio(item);
    final displayTitle = item.isWebVideoFavorite
        ? (_itemDisplayBookTitle(item) ?? '')
        : item.text ?? '';
    // P4：副标题（所属书/视频名）过 display-title 门面（快照列保持 raw 身份）。
    final String? bookDisplayTitle = _itemDisplayBookTitle(item);
    final cs = Theme.of(context).colorScheme;

    // 词行：读音 + 释义 + 原句；句行：当时查的词。此前详情里只有词形和书名。
    final String? reading = item.isWord
        ? item.wordReading
        : item.headwordReading;
    final String? headword = item.isWord ? null : item.headword;
    final String? glossary = item.isWord ? item.glossary : null;
    final String? contextSentence = item.isWord ? item.contextSentence : null;
    final List<Widget> details = <Widget>[
      if (headword != null && headword.isNotEmpty)
        FushiSelectableText(
          (reading != null && reading.isNotEmpty && reading != headword)
              ? '$headword【$reading】'
              : headword,
          style: textTheme.titleMedium?.copyWith(color: cs.primary),
        ),
      if (item.isWord &&
          reading != null &&
          reading.isNotEmpty &&
          reading != item.text)
        FushiSelectableText(reading, style: textTheme.titleSmall),
      if (glossary != null && glossary.isNotEmpty)
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: SingleChildScrollView(
            child: FushiSelectableText(glossary, style: textTheme.bodyMedium),
          ),
        ),
      if (contextSentence != null && contextSentence.isNotEmpty)
        FushiSelectableText(
          contextSentence,
          style: textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic),
        ),
    ];

    await showAppDialog<void>(
      context: context,
      builder: (ctx) => CollectionItemDialogFrame(
        title: FushiSelectableText(displayTitle, maxLines: 3),
        content:
            details.isNotEmpty || bookDisplayTitle != null || blockedByModule
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (final Widget detail in details) ...<Widget>[
                    detail,
                    const SizedBox(height: 8),
                  ],
                  if (bookDisplayTitle != null)
                    Text(bookDisplayTitle, style: textTheme.bodyMedium),
                  if (blockedByModule)
                    Text(
                      t.module_disabled_hint,
                      style: textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                ],
              )
            : null,
        actions: [
          if (hasAudio)
            FushiTextButton.icon(
              icon: FushiIcon(
                _playingItemKey == _itemKey(item)
                    ? FushiIcons.pending
                    : FushiIcons.volumeUp,
                size: 18,
              ),
              label: Text(t.dialog_play),
              // 仅「本条」正在播时禁点；别的行在播不再连坐（点击先停旧后播新）。
              onPressed: _playingItemKey == _itemKey(item)
                  ? null
                  : () {
                      Navigator.pop(ctx);
                      _playItemAudio(item);
                    },
            ),
          if (item.text != null)
            FushiTextButton.icon(
              icon: const FushiIcon(FushiIcons.copy, size: 18),
              label: Text(t.copy),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: item.text!));
                Navigator.pop(ctx);
              },
            ),
          if (canMine)
            FushiTextButton.icon(
              icon: const FushiIcon(FushiIcons.ankiCard, size: 18),
              label: Text(t.collection_mine_card),
              onPressed: () {
                Navigator.pop(ctx);
                showFavoriteBatchMining(context, <FavoriteMiningItem>[
                  miningItem,
                ]);
              },
            ),
          FushiTextButton.icon(
            icon: FushiIcon(FushiIcons.delete, size: 18, color: cs.error),
            label: Text(t.dialog_delete, style: TextStyle(color: cs.error)),
            onPressed: () {
              Navigator.pop(ctx);
              _deleteItem(item);
            },
          ),
          if (canNavigate)
            FushiFilledButton.icon(
              icon: FushiIcon(_originIcon(kind), size: 18),
              label: Text(_originLabel(kind)),
              onPressed: () {
                Navigator.pop(ctx);
                _openOrigin(item, kind);
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 收藏句的书名按书键现查显示名。
    ref.watch(displayTitleEditsProvider);
    return FushiPageScaffold(
      masthead: true,
      title: t.collections,
      actions: <Widget>[
        // TODO-829: 仅当存在收藏句条目时显示「导出/分享」。
        if (!_loading && _hasExportableItems)
          FushiIconButton(
            tooltip: t.dialog_export,
            // 全平台统一 Material 分享图标（ios_share 是 iOS 专属视觉，巡检 PR-3）。
            icon: FushiIcons.share,
            onTap: _openExportSheet,
          ),
        // 批量制卡：收藏词 / 记着查词对象的收藏句可一键制卡（含视频 / 有声书音频）。
        if (!_loading && _cardCreationEnabled && _mineableItems.isNotEmpty)
          FushiIconButton(
            tooltip: t.collection_batch_mine,
            icon: FushiIcons.ankiCard,
            onTap: _openBatchMineSheet,
          ),
        // 只要列表非空就显示「清空」；点开可选范围面板（书签/收藏句/制卡句/收藏词），
        // 按勾选批量清空。取代旧的「仅制卡句才显示、只清制卡」特例。
        if (!_loading && _items.isNotEmpty)
          FushiIconButton(
            tooltip: t.dialog_clear,
            icon: FushiIcons.deleteSweep,
            onTap: _openClearSheet,
          ),
      ],
      // 类型筛选条原本固定在正文顶部：页头浮在正文上之后会被胶囊盖住，所以随
      // 页头一起进 headerBottom（页头 → 筛选纵向堆叠、一起收起）。
      headerBottom: !_loading && _items.isNotEmpty
          ? _buildTypeFilterBar()
          : null,
      // Builder：正文要在页头脚手架之内取 MediaQuery 顶部让位（状态栏 + 浮动页头）。
      body: Builder(
        builder: (BuildContext context) => _loading
            // 加载耗时源是逐书 cue + 音频文件存在性扫描（[_load]），可能数秒——补一行
            // 说明文案，用户知道在等什么（巡检 PR-3）。
            ? SafeArea(
                bottom: false,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      adaptiveIndicator(context: context),
                      SizedBox(
                        height: FushiDesignTokens.of(context).spacing.gap,
                      ),
                      Text(
                        t.collection_loading_hint,
                        style: textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : _loadError != null
            ? SafeArea(
                bottom: false,
                child: buildError(
                  error: _loadError,
                  refresh: () => unawaited(_load()),
                ),
              )
            : _items.isEmpty || _visibleItems.isEmpty
            ? SafeArea(
                bottom: false,
                child: Center(
                  child: FushiPlaceholderMessage(
                    icon: FushiIcons.collection,
                    message: t.no_collections,
                  ),
                ),
              )
            : _buildGroupedListView(context),
      ),
    );
  }

  /// 阶段 3（统计中心大改造）：收藏列表按「合集 → 媒体」两级分节（合集名在左作
  /// 节头；未分组殿后；节/小节按最新收藏倒序，行保持时间倒序）。
  Widget _buildGroupedListView(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<CollectionGroupRow<_CollectionItem>> rows = groupCollectionItems(
      items: _visibleItems,
      collectionIdOf: _collectionIdForItem,
      // 媒体键：有 bookKey 按身份分组；legacy 无身份行按标题快照回退；两者皆无
      // 不出媒体头（平铺）。前缀区分两个键空间，杜绝 bookKey 与标题恰好同串。
      mediaKeyOf: (_CollectionItem item) {
        final String? key = item.bookKey;
        if (key != null && key.isNotEmpty) return 'k|$key';
        final String? title = item.bookTitle;
        return (title != null && title.isNotEmpty) ? 't|$title' : '';
      },
      mediaLabelOf: _itemDisplayBookTitle,
    );
    // 2026-10-04 收藏夹重做：两个节头之间连续的收藏行读作一个分组（MD3 分段卡 /
    // Apple inset grouped）。预先算出每行在所在分组里的位置与组长，行外壳按它
    // 定圆角、缝与分隔线。
    final List<int> groupIndex = List<int>.filled(rows.length, 0);
    final List<int> groupCount = List<int>.filled(rows.length, 0);
    int runStart = -1;
    for (int i = 0; i <= rows.length; i++) {
      final bool isItem =
          i < rows.length && rows[i].kind == CollectionGroupRowKind.item;
      if (isItem) {
        if (runStart < 0) runStart = i;
      } else if (runStart >= 0) {
        for (int j = runStart; j < i; j++) {
          groupIndex[j] = j - runStart;
          groupCount[j] = i - runStart;
        }
        runStart = -1;
      }
    }
    // M3E 错峰进场：首屏的节头与收藏行按序弹入，滚动带出的行瞬间出现。
    return FushiEntranceScope(
      child: ListView.builder(
        // 正文滚到浮动页头底下：顶部让出「状态栏 + 页头（含筛选条）」。
        padding: EdgeInsets.only(
          top: MediaQuery.paddingOf(context).top,
          bottom: tokens.spacing.card,
        ),
        itemCount: rows.length,
        itemBuilder: (BuildContext context, int index) =>
            FushiStaggeredEntrance(
              index: index,
              child: _buildGroupedRow(rows, index, groupIndex, groupCount),
            ),
      ),
    );
  }

  Widget _buildGroupedRow(
    List<CollectionGroupRow<_CollectionItem>> rows,
    int index,
    List<int> groupIndex,
    List<int> groupCount,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double page = tokens.spacing.page;
    final CollectionGroupRow<_CollectionItem> row = rows[index];
    switch (row.kind) {
      case CollectionGroupRowKind.collectionHeader:
        final String name = row.collectionId == null
            ? t.stat_detail_ungrouped
            : (_collectionNamesById[row.collectionId] ??
                  t.stat_detail_ungrouped);
        // 合集名 = 内容区块标题（MD3 titleLarge / Apple Title 2 粗体），
        // 不再是主色文件夹图标 + 小号字。
        return FushiSectionTitle(
          name,
          padding: EdgeInsets.fromLTRB(
            page,
            index == 0 ? tokens.spacing.gap : tokens.spacing.card + 8,
            page,
            tokens.spacing.gap / 2,
          ),
        );
      case CollectionGroupRowKind.mediaHeader:
        // 所属书 / 视频 = 分组小标题（MD3 titleSmall 主色 / Apple 13 号
        // 灰字），与分组行的文字起点对齐。
        return FushiSectionTitle.group(
          row.mediaLabel!,
          padding: EdgeInsets.fromLTRB(
            page + tokens.spacing.rowHorizontal,
            tokens.spacing.gap,
            page,
            tokens.spacing.gap / 2,
          ),
        );
      case CollectionGroupRowKind.item:
        final _CollectionItem item = row.item!;
        return FushiGroupedListItem(
          key: ValueKey<String>('favorite-row-${_itemKey(item)}'),
          index: groupIndex[index],
          count: groupCount[index],
          margin: EdgeInsets.symmetric(horizontal: page),
          child: _buildItem(item),
        );
    }
  }

  /// 收藏行副标题：可截断的[metadata]（书名/章节/来源前缀）+ **恒可见**的收藏日期。
  ///
  /// BUG-469：窄屏（12.4" 平板横向空间不足）下用户「看不到收藏日期，全被书名和章节
  /// 挤跑了」。根因=旧实现把元数据与日期拼成一个单行 [Text] 共用同一截断预算，日期排
  /// 末尾被省略号吃掉。这里拆成 [Row]：[metadata] 走 [Flexible]+[TextOverflow.ellipsis]
  /// 优先收缩让位，日期是定宽尾随段（不进 Flexible，故永不被裁），两段间隔仍用 ' · '。
  /// 无 [metadata] 时只渲染日期。整行 [TextStyle] 由 [FushiListItem] 的
  /// [DefaultTextStyle]（listSubtitle）注入，故此处不重复指定样式。
  Widget _buildSubtitle({
    required String? metadata,
    required DateTime createdAt,
  }) {
    final String date = _formatCreatedAt(createdAt);
    final bool hasMetadata = metadata != null && metadata.isNotEmpty;
    if (!hasMetadata) {
      return Text(date, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    // mainAxisSize 用默认 max：撑满 [FushiListItem] 给副标题的整行宽度，[Flexible]
    // 才会收缩让位（min 时 Row 取子项固有宽 → 溢出，日期反而被挤出）。日期不进
    // [Flexible]，作为定宽尾随段永远显示。
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(
            metadata,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            softWrap: false,
          ),
        ),
        const Text(' · '),
        Text(date, maxLines: 1, overflow: TextOverflow.ellipsis),
      ],
    );
  }

  /// 「制卡」模块关掉时批量 / 单条制卡入口整颗不出现（与弹窗 + 按钮同一判据）。
  bool get _cardCreationEnabled =>
      appModel.moduleVisibility.isEnabled(ModuleId.cardCreation);

  /// 收藏行 → 批量制卡输入。收藏词以词条本身制卡、原句作例句；收藏句只有记着查词
  /// 对象（顶栏 ★ 收藏）时才有词可制；制卡句本来就是制过的卡，不再进。
  FavoriteMiningItem? _miningItemOf(_CollectionItem item) {
    switch (item.type) {
      case _CollectionType.word:
        final String expression = item.text ?? '';
        if (expression.isEmpty) return null;
        return FavoriteMiningItem(
          expression: expression,
          reading: item.wordReading ?? '',
          sentence: item.contextSentence ?? '',
          source: item.wordSourceType ?? kFavoriteSentenceSourceBook,
          bookKey: item.bookKey,
          bookTitle: _itemDisplayBookTitle(item),
          sectionIndex: item.sectionIndex,
          normCharOffset: item.normCharOffset,
          normCharLength: item.normCharLength,
          subtitleTracks: item.subtitleTracks,
        );
      case _CollectionType.sentence:
        final String? headword = item.headword;
        if (headword == null || headword.isEmpty) return null;
        return FavoriteMiningItem(
          expression: headword,
          reading: item.headwordReading ?? '',
          sentence: item.text ?? '',
          source: item.source,
          bookKey: item.bookKey,
          bookTitle: _itemDisplayBookTitle(item),
          sectionIndex: item.sectionIndex,
          normCharOffset: item.normCharOffset,
          normCharLength: item.normCharLength,
          subtitleTracks: item.subtitleTracks,
        );
      case _CollectionType.mined:
        return null;
    }
  }

  /// 当前筛选下可制卡的收藏行。
  List<_CollectionItem> get _mineableItems => _visibleItems
      .where((_CollectionItem i) => _miningItemOf(i) != null)
      .toList();

  /// 批量制卡：勾选要制卡的收藏（默认全选当前筛选下全部可制卡条目），逐条串行
  /// 写进 Anki。视频 / 有声书来源自动带该句音频（与截图）。
  Future<void> _openBatchMineSheet() async {
    final List<_CollectionItem> candidates = _mineableItems;
    if (candidates.isEmpty) {
      FushiToast.show(
        msg: t.collection_batch_mine_empty,
        severity: ToastSeverity.info,
      );
      return;
    }
    final List<_CollectionItem>? picked =
        await adaptiveModalSheet<List<_CollectionItem>>(
          context: context,
          showDragHandle: false,
          builder: (BuildContext ctx) => _BatchMineSheet(
            candidates: candidates,
            titleOf: (_CollectionItem i) =>
                i.isWord ? (i.text ?? '') : (i.headword ?? ''),
            subtitleOf: (_CollectionItem i) =>
                i.isWord ? i.contextSentence : i.text,
          ),
        );
    if (picked == null || picked.isEmpty || !mounted) return;
    await showFavoriteBatchMining(context, <FavoriteMiningItem>[
      for (final _CollectionItem i in picked) _miningItemOf(i)!,
    ]);
    // 制卡成功会写制卡历史（制卡句），重载让它们出现在列表里。
    if (mounted) await _load();
  }

  Widget _buildTypeFilterBar() {
    // 重设计外壳（页头大字）：页名下一行与库页二级页签同一组件——
    // [LibrarySectionTabs] 在页头下方一行（`FushiMastheadScope` secondary）里
    // 画成连体按钮组，焦点 / 方向键切换 / Semantics 同库页。墨水屏照旧 chip 行。
    if (shellRedesignActive(context)) {
      return LibrarySectionTabs<_CollectionTypeTab>(
        tabs: <LibrarySectionTab<_CollectionTypeTab>>[
          for (final _CollectionTypeTab tab in _CollectionTypeTab.values)
            LibrarySectionTab<_CollectionTypeTab>(
              value: tab,
              label: switch (tab) {
                _CollectionTypeTab.all => t.collection_filter_all,
                _CollectionTypeTab.word => t.collection_word,
                _CollectionTypeTab.sentence => t.collection_sentence,
                _CollectionTypeTab.mined => t.collection_mined,
              },
            ),
        ],
        selected: _CollectionTypeTab.of(_typeFilter),
        onChanged: (_CollectionTypeTab tab) =>
            setState(() => _typeFilter = tab.type),
        focusIdPrefix: 'collections-type-tab',
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    Widget chip(_CollectionType? type, String label) => Padding(
      padding: EdgeInsets.only(right: tokens.spacing.gap / 2),
      child: FushiChoiceChip(
        label: Text(label),
        selected: _typeFilter == type,
        onSelected: (_) => setState(() => _typeFilter = type),
      ),
    );
    return HorizontalDragScrollable(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        // 挂在页头 headerBottom 里：页头已有左右内边距，这里不再叠加。
        child: Row(
          children: <Widget>[
            chip(null, t.collection_filter_all),
            chip(_CollectionType.word, t.collection_word),
            chip(_CollectionType.sentence, t.collection_sentence),
            chip(_CollectionType.mined, t.collection_mined),
          ],
        ),
      ),
    );
  }

  /// 释义快照的列表预览：只取第一段（第一部词典），换行压成空格。
  String? _glossaryPreview(String? glossary) {
    if (glossary == null || glossary.isEmpty) return null;
    final int newline = glossary.indexOf('\n');
    return newline < 0 ? glossary : glossary.substring(0, newline);
  }

  /// 收藏行标题：句行若记着查的词，词以强调色标在句子上方；词行在词形下方补一行
  /// 收藏时的原句。
  Widget _buildItemTitle({
    required _CollectionItem item,
    required String title,
    required String? secondLine,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String? headword = item.headword;
    final bool hasHeadword = headword != null && headword.isNotEmpty;
    final bool hasSecondLine = secondLine != null && secondLine.isNotEmpty;
    if (!hasHeadword && !hasSecondLine) {
      return Text(title, maxLines: 2, overflow: TextOverflow.ellipsis);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (hasHeadword)
          Text(
            headword,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.labelLarge?.copyWith(color: scheme.primary),
          ),
        Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        if (hasSecondLine)
          Text(
            secondLine,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  Widget _buildItem(_CollectionItem item) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool isMined = item.type == _CollectionType.mined;
    final bool isWord = item.type == _CollectionType.word;
    final bool isWebVideo = item.isWebVideoFavorite;
    final IconData icon = isMined
        ? FushiIcons.ankiCard
        : isWord
        ? FushiIcons.star
        : isWebVideo
        ? FushiIcons.video
        : FushiIcons.quote;
    final String typeLabel = isMined
        ? t.collection_mined
        : isWord
        ? t.collection_word
        : isWebVideo
        ? t.collection_web_video
        : t.collection_sentence;

    final String title;
    final String? subtitle;

    // BUG-1120：句子/制卡行的来源枚举（旧 isVideoSentence bool 把 audiobook/lyrics
    // 归并进书，来源前缀丢失）。收藏词行的 source 是 wordSourceType 值域，不进
    // kind 展示路径，按书路径兜底（词行无 bookKey，实际不可跳转）。
    // 带上下文锚点的收藏词（v114）按自身来源跳转；存量词行不可跳转，按书兜底。
    final SentenceSourceKind kind = isWord && !item.hasWordAnchor
        ? SentenceSourceKind.book
        : item.sourceKind;

    // 行标题下的第二行：收藏词 = 收藏时所在的原句；收藏句 = 当时查的那个词。此前
    // 词行只有词形、句行看不出是为哪个词收藏的。
    final String? secondLine;
    if (isWord) {
      // BUG-462：收藏词标题=词形，副标题=读音 · 释义首行。
      title = item.text ?? '';
      secondLine = item.contextSentence;
      subtitle = [
        if (item.wordReading != null && item.wordReading!.isNotEmpty)
          item.wordReading,
        _glossaryPreview(item.glossary),
      ].where((s) => s != null && s.isNotEmpty).join(' · ');
    } else {
      secondLine = null;
      // 非书来源标注来源前缀（视频/有声书/歌词），与书内来源区分；书来源无前缀
      // （复用现有 i18n 键 nav_video / section_audiobook / lyrics_mode）。
      final String? sourcePrefix = switch (kind) {
        SentenceSourceKind.video => t.nav_video,
        SentenceSourceKind.audiobook => t.section_audiobook,
        SentenceSourceKind.lyrics => t.lyrics_mode,
        SentenceSourceKind.game => t.nav_game,
        SentenceSourceKind.manga => t.manga_library,
        SentenceSourceKind.music => t.nav_music,
        // 网页视频：来源网站名在 chapterLabel（YouTube / niconico / 域名）。
        SentenceSourceKind.web => isWebVideo ? null : t.collection_web_video,
        SentenceSourceKind.book => null,
      };
      final int? webPosition = kind == SentenceSourceKind.web && !isWebVideo
          ? item.normCharOffset
          : null;
      title = isWebVideo
          ? (_itemDisplayBookTitle(item) ?? '')
          : item.text ?? '';
      subtitle = [
        sourcePrefix,
        // 阶段 3：所属书/视频名升级为媒体小节头（[_buildGroupedListView]），
        // 行副标题不再重复拼书名，只留来源前缀 + 章节。
        item.chapterLabel,
        if (webPosition != null) formatWebVideoPosition(webPosition),
      ].where((s) => s != null && s.isNotEmpty).join(' · ');
    }

    final bool canNavigate = _canNavigateTo(item);

    final String key = _itemKey(item);
    final bool playingThis = _playingItemKey == key;

    return FushiSwipeActionRow(
      rowKey: Key(key),
      icon: FushiIcons.delete,
      label: t.dialog_delete,
      // M3E 滑动删除底：errorContainer 圆角块（与行高亮同形），Apple 系统红。
      background: const FushiSwipeActionBackground(
        icon: FushiIcons.delete,
        destructive: true,
        borderRadius: FushiM3eShape.smallRadius,
      ),
      confirm: () async {
        final String message = item.text ?? '';
        return await showAppDialog<bool>(
              context: context,
              builder: (ctx) => CollectionDeleteDialog(
                message: message,
                onConfirm: () => Navigator.pop(ctx, true),
              ),
            ) ??
            false;
      },
      onAction: () => _deleteItem(item),
      child: GamepadLongPressActions(
        // Gamepad: hold-A opens the same item menu a mouse long-press does.
        onLongPress: () => _showItemDialog(item),
        child: ContextMenuTrigger(
          // 桌面右键在指针处弹条目菜单（动作同详情对话框，外加「详情」），长按 / 手柄
          // 进详情对话框。右键菜单改由绑定表决定唤出键（默认仍是右键）；右键被别的
          // 动作占用时自动让位。
          onInvoke: (Offset position) =>
              unawaited(_showItemContextMenu(item, position)),
          child: GestureDetector(
            onLongPress: () => _showItemDialog(item),
            child: FushiListItem(
              leading: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  FushiIcon(
                    icon,
                    size: 20,
                    color: _CollectionItemRowStyle.of(context).typeIconColor,
                  ),
                  Text(
                    typeLabel,
                    style: textTheme.labelSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              title: _buildItemTitle(
                item: item,
                title: title,
                secondLine: secondLine,
              ),
              // BUG-469：副标题=可截断的元数据（书名/章节/来源） + **恒可见**的收藏日期。
              // 旧实现把两者用 ' · ' 拼成一个 Text(maxLines:1, ellipsis)，窄屏（如 12.4"
              // 平板横向空间不足）时书名+章节占满整行，排在末尾的日期被省略号吃掉看不见。
              // 根因=两段不同截断语义（元数据可截、日期不可截）共用同一行宽预算。修=拆成
              // Row：元数据 Flexible+ellipsis 优先让位，日期固定宽不参与收缩永远显示。
              subtitle: _buildSubtitle(
                metadata: subtitle,
                createdAt: item.createdAt,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 巡检 PR-3：仅正在播的那一行显示小转圈，其余行保持可点（点即
                  // 先停旧后播新，见 [_playItemAudio]）。
                  if (_hasAudio(item))
                    playingThis
                        ? Padding(
                            padding: EdgeInsets.all(tokens.spacing.gap / 2),
                            child: const SizedBox(
                              width: 18,
                              height: 18,
                              child: FushiCircularProgressIndicator(
                                strokeWidth: 2,
                              ),
                            ),
                          )
                        : FushiIconButton(
                            tooltip: t.dialog_play,
                            icon: FushiIcons.volumeUp,
                            size: 18,
                            padding: EdgeInsets.all(tokens.spacing.gap / 2),
                            onTap: () => _playItemAudio(item),
                          ),
                  if (item.text != null)
                    FushiIconButton(
                      tooltip: t.copy,
                      icon: FushiIcons.copy,
                      size: 18,
                      padding: EdgeInsets.all(tokens.spacing.gap / 2),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: item.text!));
                      },
                    ),
                  if (canNavigate)
                    FushiIcon(
                      FushiIcons.chevronRight,
                      size: _CollectionItemRowStyle.of(context).chevronSize,
                      color: FushiRoleColors.of(context).tertiaryLabel,
                    ),
                ],
              ),
              // Non-navigable rows still get an onTap so they are a gamepad focus
              // stop (otherwise hold-A / the item menu can never be reached).
              onTap: canNavigate
                  ? () => _openOrigin(item, kind)
                  : () => _showItemDialog(item),
            ),
          ),
        ),
      ),
    );
  }
}

/// 收藏句「跳回原文」的目的地所属功能模块。
///
/// 视频句进视频播放页；书 / 有声书 / 歌词三种句共享 `hoshi://book/` 身份，落地
/// 都是阅读器（有声书与歌词模式是阅读器内的形态，不是独立页面），所以统一挂
/// [ModuleId.books]。
///
/// ⚠️ 漫画收藏行也走 [ModuleId.books]：本行只有 bookKey，判不出
/// `EpubBooks.format=='manga'`（要现查库，[_openBook] 里才拿得到）。宁可在
/// 「books 关 + manga 开」时少跳一条漫画句，也不能在 books 关掉后还把 EPUB
/// 阅读器打开。
ModuleId _moduleOfSentenceSource(SentenceSourceKind kind) => switch (kind) {
  SentenceSourceKind.video => ModuleId.video,
  SentenceSourceKind.game => ModuleId.games,
  SentenceSourceKind.manga => ModuleId.manga,
  SentenceSourceKind.music => ModuleId.music,
  // 网页视频收藏归视频模块（[_canNavigateTo] 对它另判：打开的是系统浏览器，不受模块开关限制）。
  SentenceSourceKind.web => ModuleId.video,
  SentenceSourceKind.book ||
  SentenceSourceKind.audiobook ||
  SentenceSourceKind.lyrics => ModuleId.books,
};

/// [_CollectionsPageState._canNavigateTo] 的本体（收藏夹与首页小组件共用）。
bool _canNavigateToOrigin(_CollectionItem item, ModuleVisibility visibility) {
  // 收藏词只有带收藏上下文锚点（v114 起）才能跳回原文；存量词行没有定位。
  if (item.isWord && !item.hasWordAnchor) return false;
  final String? bookKey = item.bookKey;
  if (bookKey == null || bookKey.isEmpty) return false;
  // 网页视频（KGC1ifR1a3）回到系统浏览器里的原网页，与 App 内模块开关无关。
  if (item.sourceKind == SentenceSourceKind.web) {
    return webVideoJumpTarget(bookKey, null) != null;
  }
  return visibility.isEnabled(_moduleOfSentenceSource(item.sourceKind));
}

/// 收藏句能不能「跳回原文」（首页「收藏句子」小组件用；与收藏夹列表同一判据）。
bool favoriteSentenceOriginReachable(
  FavoriteSentence favorite,
  ModuleVisibility visibility,
) => _canNavigateToOrigin(
  _CollectionItem.fromFavoriteSentence(favorite),
  visibility,
);

/// 视频收藏跳不回去时弹出具体原因（收藏夹 / 首页「收藏句子」共用，文案见
/// [FavoriteVideoOriginFailure.message]，与手机遥控同一份）。
void showVideoFavoriteUnavailable(FavoriteVideoOriginFailure failure) {
  FushiToast.show(msg: failure.message, severity: ToastSeverity.error);
}

/// 收藏句 / 制卡句 / 带锚点收藏词「跳回原文」的唯一实现：收藏夹（列表行与条目菜单）
/// 与首页「收藏句子」小组件（[HomeWidgetKind.favorites]）共用同一份分派，不各写一套。
///
/// 只依赖 [context]（导航 / 提示）、[ref]（打开媒体）、[appModel]（数据库），不持有
/// 收藏夹页的状态；书名展示由调用方经 [displayTitleOf] 解析（收藏夹走它的门面表，
/// 首页传已解析好的显示名）。
class FavoriteOriginNavigator {
  FavoriteOriginNavigator._({
    required this.context,
    required this.ref,
    required this.appModel,
    required this.displayTitleOf,
  });

  final BuildContext context;
  final WidgetRef ref;
  final AppModel appModel;
  final String? Function(_CollectionItem item) displayTitleOf;

  /// 打开一条收藏句的来源（[displayTitle] 只用于阅读器标题展示，身份走 bookKey）。
  static void openFavoriteSentence({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
    required FavoriteSentence favorite,
    String? displayTitle,
  }) {
    final _CollectionItem item = _CollectionItem.fromFavoriteSentence(favorite);
    FavoriteOriginNavigator._(
      context: context,
      ref: ref,
      appModel: appModel,
      displayTitleOf: (_CollectionItem i) => displayTitle ?? i.bookTitle,
    )._openOrigin(item, item.sourceKind);
  }

  /// 「跳回原文」的唯一分派（收藏夹条目菜单 / 列表行与首页「收藏句子」小组件共用）：每种来源落到自己模块已有的
  /// 出口（漫画 / 游戏 / 音乐经 `mined_origin_navigation.dart`，与复习卡片的来源
  /// 链接同一组出口）。
  void _openOrigin(_CollectionItem item, SentenceSourceKind kind) {
    final String? key = item.bookKey;
    switch (kind) {
      case SentenceSourceKind.video:
        unawaited(_openVideoSentence(item));
      case SentenceSourceKind.game:
        if (key == null || key.isEmpty) return;
        unawaited(
          openGameOrigin(
            navigator: Navigator.of(context),
            db: appModel.database,
            gameId: key,
          ),
        );
      case SentenceSourceKind.manga:
        if (key == null || key.isEmpty) return;
        unawaited(
          openMangaOriginAtPage(
            ref: ref,
            bookKey: key,
            // 收藏句以页码为 section、稳定章键为 locator。制卡历史单独存页码。
            pageIndex: item.type == _CollectionType.sentence
                ? item.sectionIndex
                : item.pageIndex,
            chapterKey: item.type == _CollectionType.sentence
                ? item.originLocator
                : null,
          ),
        );
      case SentenceSourceKind.music:
        if (key == null || key.isEmpty) return;
        unawaited(
          playMusicOriginClip(
            app: appModel,
            trackUid: key,
            positionMs: item.normCharOffset ?? 0,
          ),
        );
      case SentenceSourceKind.web:
        unawaited(_openWebOrigin(item));
      case SentenceSourceKind.book:
      case SentenceSourceKind.audiobook:
      case SentenceSourceKind.lyrics:
        // audiobook/lyrics 的 bookKey 共享 hoshi://book/ 身份，reader 是正确目的地
        // （内部处理有声书/歌词模式）。
        unawaited(_openBook(item));
    }
  }

  /// 网页视频收藏（KGC1ifR1a3）跳回原网页：支持时间参数的站点直接从收藏的时间点起播
  /// （YouTube `t=` / niconico `from=` / bilibili `t=`），其余站点只打开原网页并告诉用户
  /// 这句在第几分几秒。
  Future<void> _openWebOrigin(_CollectionItem item) async {
    final String? url = item.bookKey;
    if (url == null) return;
    final int? position = item.isWebVideoFavorite ? null : item.normCharOffset;
    final WebVideoJumpTarget? target = webVideoJumpTarget(url, position);
    bool opened = false;
    if (target != null) {
      try {
        opened = await launchUrl(
          target.uri,
          mode: LaunchMode.externalApplication,
        );
      } on Object catch (error, stack) {
        ErrorLogService.instance.log('Collections.openWebOrigin', error, stack);
      }
    }
    if (!context.mounted) return;
    final String? message = !opened
        ? t.collection_web_page_open_failed
        : (target != null && !target.timed && position != null)
        ? t.collection_web_page_untimed(time: formatWebVideoPosition(position))
        : null;
    if (message == null) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(message)));
  }

  Future<void> _openBook(_CollectionItem item) async {
    final String? bookKey = item.bookKey;
    if (bookKey == null || bookKey.isEmpty) return;

    // 阅读器路由的真相源是**当前** `EpubBooks.format`，这里只有 bookKey，必须现查。
    // 书行查不到（书已删、收藏还在）时按 EPUB 回退，与路由层 parseOrEpub 的既有
    // 回退一致——反正随后阅读器自己会报「书不存在」，不在这里造第二种失败形态。
    final EpubBookRow? book = await appModel.database.getEpubBook(bookKey);
    final BookFormat format = BookFormat.parseOrEpub(book?.format);

    // 标题仅作展示（身份走 mediaIdentifier=bookKey），过门面显示改名后书名。
    final String title = displayTitleOf(item) ?? '';

    final MediaItem mediaItem = buildCollectionReaderMediaItem(
      bookKey: bookKey,
      title: title,
      format: format,
    );

    // BUG-459: 三类行的 normCharOffset 计量不同——
    //   bookmark：0-10000 章内进度分数（reader `_addBookmarkAtCurrentPosition` 写）。
    //   sentence/mined：`getNormalizedOffset` 的章节内绝对可匹配字符索引（0..数千，
    //                   收藏 `_toggleFavoriteSentence` / 制卡 `_recordMinedSentence` 写）。
    // 旧代码把后者也塞进 Bookmark.normCharOffset，跳转端按分数 `/10000≈0` 还原 → 恒
    // 跳章首。这里按行类型分流：句子/制卡走绝对字符锚（charAnchor）让阅读器精确恢复，
    // 且标 preserveSavedPosition——临时浏览跳转不覆盖用户真实阅读进度。
    // v114：带上下文锚点的收藏词与收藏句同口径（锚点就是收藏时那句）。
    final bool isSentenceJump =
        item.type == _CollectionType.sentence ||
        item.type == _CollectionType.mined ||
        item.hasWordAnchor;
    final Bookmark? bookmark = item.sectionIndex != null
        ? Bookmark(
            sectionIndex: item.sectionIndex!,
            normCharOffset: isSentenceJump ? 0 : (item.normCharOffset ?? 0),
            charAnchor: isSentenceJump ? item.normCharOffset : null,
            // BUG-461: 句子/制卡跳转把句长一并透传，连续模式横排据此整句对齐进可见区，
            // 句尾不被阅读底栏切（句子行才有 normCharLength；制卡行/老收藏可能为 null）。
            charAnchorLength: isSentenceJump ? item.normCharLength : null,
            preserveSavedPosition: isSentenceJump,
            label: '',
            createdAt: item.createdAt,
          )
        : null;

    if (!context.mounted) return;
    await appModel.openMedia(
      ref: ref,
      // 由 item 自己的 mediaSourceIdentifier 反查源，不写死 EPUB 阅读器。
      mediaSource: mediaItem.getMediaSource(appModel: appModel),
      item: mediaItem,
      initialBookmarkJump: bookmark,
    );
  }

  Future<void> _openVideoSentence(_CollectionItem item) async {
    final String? bookUid = item.bookKey;
    if (bookUid == null || bookUid.isEmpty) {
      showVideoFavoriteUnavailable(FavoriteVideoOriginFailure.noLink);
      return;
    }

    final VideoBookRepository repo = VideoBookRepository(appModel.database);
    final VideoBookRow? row = await repo.getByBookUid(bookUid);
    if (row == null) {
      // 没有本机库行：在远端条目上收藏的句子（媒体服务器直接串流 / 互联对端 / 云盘 /
      // 在线源），bookKey 是该来源内的条目 id，按收藏时记下的来源回去（BUG-5402）。
      await _openRemoteOriginVideoSentence(repo, bookUid, item);
      return;
    }

    final int? startMs = await _resolveVideoFavoriteStartMs(repo, row, item);
    final target = resolveVideoFavoriteOpenTarget(
      row: row,
      favoriteSectionIndex: item.sectionIndex,
      favoriteStartMs: startMs,
    );
    // BUG-1067：本集若属于某 playlist 合集，必须带上主合集 id 进播放器——否则
    // 视频初始化时系列级音轨/字幕调轴记忆分支（video_fushi_page 1884-1894，
    // schema v52）被整段跳过，退回读本集 per-book 默认值（音轨 null / 调轴 0），
    // 表现为「从收藏跳转后音轨与调好的字幕轴又被重置」。解析口径与书架/首页
    // dashboard 续播一致（getPrimaryCollectionIdByEntry，key='video|<bookUid>'）。
    final int? playlistCollectionId = await _resolveVideoPlaylistCollectionId(
      row.bookUid,
    );
    if (!context.mounted) return;
    Navigator.push(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => VideoFushiPage.neutralized(
          bookUid: row.bookUid,
          repo: repo,
          playlistCollectionId: playlistCollectionId,
          initialCueStartMs: target.startMs,
          initialEpisodeIndex: target.episodeIndex,
          initialSubtitleListVisible: true,
        ),
      ),
    );
  }

  /// 远端条目（没入库）的收藏句：按收藏时记下的来源身份
  /// （[_CollectionItem.originSourceId]）与重开规格（[_CollectionItem.originLocator]）
  /// 回到那个来源（媒体服务器 / 互联对端 / 云盘 / 在线源，[resolveFavoriteVideoOrigin]）
  /// 取回条目、以远端播放页打开，起播后按收藏的起点 + 原文对到那一句（与手机遥控跳
  /// 收藏同一条 `initialRemoteFavorite` 路径）。找不回来一律按原因给提示，不静默。
  Future<void> _openRemoteOriginVideoSentence(
    VideoBookRepository repo,
    String itemId,
    _CollectionItem item,
  ) async {
    final FavoriteVideoOriginResult result;
    try {
      result = await resolveFavoriteVideoOrigin(
        itemId: itemId,
        originSourceId: item.originSourceId,
        originLocator: item.originLocator,
        expectedTitle: item.bookTitle ?? '',
        sources: appModel.onlineSourcesHost.favoriteVideoOriginSources(
          cache: ref.read(remoteLibraryCacheProvider),
        ),
      );
    } on Object catch (error, stack) {
      // 读来源配置本身失败（数据库出错）：不知道该去哪儿，按旧收藏的笼统提示。
      ErrorLogService.instance.log(
        'FavoriteOriginNavigator.openRemoteOriginVideo',
        error,
        stack,
      );
      showVideoFavoriteUnavailable(FavoriteVideoOriginFailure.originUnknown);
      return;
    }
    final FavoriteVideoOriginLaunch? launch = result.launch;
    if (launch == null) {
      showVideoFavoriteUnavailable(result.failure!);
      return;
    }
    if (!context.mounted) {
      if (launch.ownsClient) closeOwnedRemoteVideoClient(launch.client);
      return;
    }
    final FavoriteSentence favorite = FavoriteSentence(
      text: item.anchorText ?? item.text ?? '',
      bookTitle: item.bookTitle ?? itemId,
      createdAt: item.createdAt,
      bookKey: itemId,
      sectionIndex: item.sectionIndex,
      normCharOffset: item.normCharOffset,
      normCharLength: item.normCharLength,
      source: kFavoriteSentenceSourceVideo,
      originSourceId: item.originSourceId,
      originLocator: item.originLocator,
    );
    unawaited(
      Navigator.push(
        context,
        adaptivePageRoute<void>(
          context: context,
          builder: (_) => VideoFushiPage.neutralizedRemote(
            info: launch.info,
            repo: repo,
            client: launch.client,
            ownsRemoteClient: launch.ownsClient,
            initialRemoteFavorite: favorite,
            initialSubtitleListVisible: true,
          ),
        ),
      ),
    );
  }

  /// 解析该视频条目所属的主 playlist 合集 id（无归属返回 null → 按散卡单视频打开）。
  /// 与书架 [_open]（`collection.id`）、首页 dashboard 续播（`_primaryCollectionByEntry`）
  /// 同口径，确保系列级音轨/字幕调轴记忆命中同一 collectionId（BUG-1067）。
  Future<int?> _resolveVideoPlaylistCollectionId(String bookUid) async {
    final Map<String, int> primaryByEntry = await appModel.database
        .getPrimaryCollectionIdByEntry();
    return primaryByEntry[MediaKind.video.compositeKey(bookUid)];
  }

  Future<int?> _resolveVideoFavoriteStartMs(
    VideoBookRepository repo,
    VideoBookRow row,
    _CollectionItem item,
  ) async {
    if (_isPlaylistVideo(row) && item.sectionIndex == null) {
      return null;
    }
    if (item.normCharOffset != null) return item.normCharOffset;
    final String? text = item.anchorText?.trim();
    final String? bookUid = item.bookKey;
    if (text == null || text.isEmpty || bookUid == null || bookUid.isEmpty) {
      return null;
    }
    final List<AudioCue> cues = await repo.loadCues(bookUid);
    for (final AudioCue cue in cues) {
      if (cue.text.trim() == text) return cue.startMs;
    }
    return null;
  }

  bool _isPlaylistVideo(VideoBookRow row) =>
      playlistEpisodeCount(row.playlistJson) > 0;
}

@visibleForTesting
class CollectionItemDialogFrame extends StatelessWidget {
  const CollectionItemDialogFrame({
    required this.title,
    required this.content,
    required this.actions,
    super.key,
  });

  final Widget title;
  final Widget? content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 440,
      maxHeightFactor: 0.78,
      child: FushiModalSheetFrame(
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.card,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            DefaultTextStyle.merge(
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: tokens.type.listTitle.copyWith(
                fontWeight: FontWeight.w600,
              ),
              child: title,
            ),
            if (content != null) ...<Widget>[
              SizedBox(height: tokens.spacing.gap),
              DefaultTextStyle.merge(
                style: tokens.type.listSubtitle,
                child: content!,
              ),
            ],
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: actions,
        ),
      ),
    );
  }
}

@visibleForTesting
class CollectionDeleteDialog extends StatelessWidget {
  const CollectionDeleteDialog({
    required this.message,
    required this.onConfirm,
    super.key,
  });

  final String message;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 420,
      maxHeightFactor: 0.72,
      child: FushiModalSheetFrame(
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.card,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // 中性方底 + 错误色单色图标（不再是 errorContainer 彩色方块）。
            FushiNeutralIconBadge(
              icon: FushiIcons.delete,
              size: 20 + tokens.spacing.gap * 2,
              iconSize: 20,
              circle: false,
              color: fushiStatusColor(context, FushiStatusTone.error),
            ),
            SizedBox(width: tokens.spacing.gap + 4),
            Expanded(child: Text(message, style: tokens.type.listSubtitle)),
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            FushiDialogAction(
              label: t.dialog_close,
              onPressed: () => Navigator.pop(context, false),
            ),
            FushiDialogAction(
              label: t.dialog_delete,
              kind: FushiDialogActionKind.destructive,
              onPressed: onConfirm,
            ),
          ],
        ),
      ),
    );
  }
}

/// 导出面板的选择结果（TODO-914：可勾选多选 + 去重）。
/// BUG-1906：导出范围里的一个可选**来源**。
///
/// 用户报了三件事：这个面板是个挤在屏幕下半截的 bottom sheet、文案叫「选择书籍」
/// 但列出来的其实是视频剧集、而且**没办法按合集导出**。
///
/// 前两件是表面，第三件是结构问题：过滤此前按 `ExportSentence.bookTitle` 这个
/// **显示名字符串**相等做，而合集归属只能由**身份**反查
/// （`media_collection_items.entry_key` → `collection_id`），显示名里根本没有这个
/// 信息。所以范围的单位从「一个书名」改成「一组 bookKey」：合集 = 它成员的 key 集合，
/// 单个条目 = 只含自己的一元集合，全部 = 空集合（不过滤）。
///
/// 顺带修掉一个既有缺陷：同名或改名后重名的两个条目此前会塌成同一项。
class _ExportSourceOption {
  const _ExportSourceOption({
    required this.id,
    required this.label,
    required this.bookKeys,
    required this.isCollection,
  });

  /// 稳定身份（`all` / `collection:<id>` / `entry:<bookKey>`），radio 的 value。
  final String id;

  /// 显示名（合集名 / 条目显示名）。
  final String label;

  /// 命中的 `bookKey` 集合；空集合 = 不过滤（「全部」）。
  final Set<String> bookKeys;

  /// 合集项排在单条目之前，UI 也据此给不同图标。
  final bool isCollection;
}

class _ExportChoice {
  const _ExportChoice({
    required this.scopes,
    required this.includeWords,
    required this.dedupe,
    required this.format,
    this.source,
  });

  /// 勾选的内容范围（制卡句 / 收藏句）；空集合且未勾收藏词时导出按钮 disabled。
  final Set<ExportScope> scopes;

  /// 是否额外导出全部收藏词（独立成文件，不进句料、不去重）。
  final bool includeWords;

  /// 句级去重开关（默认 on）。
  final bool dedupe;
  final ExportFormat format;

  /// BUG-1906：选中的来源（合集 / 单个条目）；null 或 `bookKeys` 为空 = 全部。
  final _ExportSourceOption? source;

  /// 本次导出要保留的 `bookKey` 集合；空 = 不过滤。
  Set<String> get bookKeys => source?.bookKeys ?? const <String>{};
}

/// 导出面板（TODO-829 + 913 MD3 + 914 可勾选去重）：勾选制卡句/收藏句（默认全勾）
/// + 去重开关（默认开）+ 可选收藏词 + 选格式（默认 Markdown）→ 确认返回 [_ExportChoice]。
/// 外壳走 [FushiModalSheetFrame] + [FushiDesignTokens]。焦点驱动可达：勾选项与去重
/// 均为共享 [FushiListItem]（leading [Checkbox] / trailing [Switch]，整行 Tab → Enter
/// 翻转），格式是 [ChoiceChip]，确认是 [FilledButton]（勾选集空且未勾收藏词时
/// `onPressed: null` 灰掉）。
class _ExportDialog extends StatefulWidget {
  const _ExportDialog({required this.sources});

  /// BUG-1906：可选来源（合集在前、未归合集的条目在后）。空 = 只有「全部」。
  final List<_ExportSourceOption> sources;

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  // 默认「全部」= 制卡句 + 收藏句都勾。
  final Set<ExportScope> _scopes = <ExportScope>{
    ExportScope.mined,
    ExportScope.favorites,
  };
  bool _includeWords = false;
  bool _dedupe = true;
  // 二级范围：null = 全部来源；否则某个合集 / 某个条目（BUG-1906）。
  _ExportSourceOption? _targetSource;
  ExportFormat _format = ExportFormat.markdown;

  static const Map<ExportFormat, String> _formatLabels = <ExportFormat, String>{
    ExportFormat.markdown: 'Markdown',
    ExportFormat.txt: 'TXT',
    ExportFormat.csv: 'CSV',
    ExportFormat.json: 'JSON',
  };

  bool get _canExport => _scopes.isNotEmpty || _includeWords;

  void _toggleScope(ExportScope scope, bool? on) {
    setState(() {
      if (on ?? false) {
        _scopes.add(scope);
      } else {
        _scopes.remove(scope);
      }
    });
  }

  void _confirm() {
    final _ExportChoice choice = _ExportChoice(
      scopes: Set<ExportScope>.of(_scopes),
      includeWords: _includeWords,
      dedupe: _dedupe,
      format: _format,
      source: _targetSource,
    );
    Navigator.pop(context, choice);
  }

  /// BUG-1906：来源单选行。
  ///
  /// 用共享 [FushiListItem] + 裸 [Radio]，与同面板的勾选/开关行同构；此前这里是
  /// 裸 [RadioListTile]。MD3 静态守卫扫的是几个**字面 token**（[ListTile] 及其
  /// Checkbox/Switch 变体的构造调用），而 `RadioListTile<String?>` 中间夹了泛型
  /// 参数，字面上凑不出那个 token —— 它是漏网，不是被有意豁免。
  ///
  /// 注：本注释刻意不写出那几个 token 的字面形式。该守卫按原文扫描、**不剥注释**，
  /// 写出来会把自己误判成违规（守卫的盲点只会造成误报，故此处绕开而不改守卫——
  /// 它的 allowlist 还带「无死条目」断言，动它的匹配面会牵连既有条目）。
  Widget _exportSourceRow({
    required String label,
    required IconData icon,
    required _ExportSourceOption? option,
  }) {
    final bool selected = _targetSource?.id == option?.id;
    return FushiListItem(
      selected: selected,
      onTap: () => setState(() => _targetSource = option),
      leading: FushiRadio<String?>(
        value: option?.id,
        groupValue: _targetSource?.id,
        onChanged: (_) => setState(() => _targetSource = option),
      ),
      title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: FushiIcon(icon, size: 18),
    );
  }

  /// 导出范围复选行（MD3）：共享 [FushiListItem] + 裸 [Checkbox] 为 leading，
  /// 整行 `onTap` 翻转勾选——等价旧 [CheckboxListTile] 的勾选/回调/标题，外观
  /// 走设计令牌而非框架默认行。焦点驱动可达（Tab → Enter）。
  Widget _exportCheckRow({
    required String label,
    required bool checked,
    required ValueChanged<bool> onChanged,
  }) {
    return FushiListItem(
      selected: checked,
      onTap: () => onChanged(!checked),
      leading: FushiCheckbox(
        value: checked,
        onChanged: (bool? v) => onChanged(v ?? false),
      ),
      title: Text(label),
    );
  }

  /// 去重开关行（MD3）：共享 [FushiListItem] + 裸 [Switch] 为 trailing，整行
  /// `onTap` 翻转——等价旧 [SwitchListTile] 的开关/回调/标题。
  Widget _exportSwitchRow({
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return FushiListItem(
      selected: value,
      onTap: () => onChanged(!value),
      title: Text(label),
      trailing: FushiSwitch(value: value, onChanged: onChanged),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final EdgeInsets sectionPad = EdgeInsets.symmetric(
      horizontal: tokens.spacing.card,
    );

    // BUG-1906：大弹窗外壳。同文件的 CollectionItemDialogFrame /
    // CollectionDeleteDialog 早就是这个写法，只有导出/清空两个面板还停在
    // showModalBottomSheet 上——而那条路没传 isScrollControlled，被默认 9/16 屏高
    // 上限卡死，来源一多就只剩一条缝可滚。宽度取 520：来源名（番剧标题带季集号）
    // 比这个面板原有的勾选项长得多。
    return FushiDialogFrame(
      maxWidth: 520,
      maxHeightFactor: 0.86,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.dialog_export,
        maxHeightFactor: 0.86,
        scrollable: true,
        bodyPadding: EdgeInsets.fromLTRB(
          0,
          tokens.spacing.gap,
          0,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // ── 导出范围（可勾选多选）──
            Padding(
              padding: sectionPad,
              child: Text(
                t.collection_export_scope,
                style: tokens.type.listSubtitle.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            _exportCheckRow(
              label: t.collection_export_all_mined,
              checked: _scopes.contains(ExportScope.mined),
              onChanged: (bool v) => _toggleScope(ExportScope.mined, v),
            ),
            _exportCheckRow(
              label: t.collection_export_favorites_scope,
              checked: _scopes.contains(ExportScope.favorites),
              onChanged: (bool v) => _toggleScope(ExportScope.favorites, v),
            ),
            _exportCheckRow(
              label: t.collection_export_all_words,
              checked: _includeWords,
              onChanged: (bool v) => setState(() => _includeWords = v),
            ),
            // BUG-1906：来源二级。此前标题写死「选择书籍」，列出来的却是视频剧集；
            // 而且只有收藏句受它约束、制卡句恒全量。现在它对两段同时生效，所以不再
            // 与「勾没勾收藏句」绑定。
            if (widget.sources.isNotEmpty) ...<Widget>[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.card,
                  0,
                  tokens.spacing.card,
                  tokens.spacing.gap,
                ),
                child: Text(
                  t.collection_export_pick_source,
                  style: tokens.type.listSubtitle,
                ),
              ),
              _exportSourceRow(
                label: t.collection_export_all_sources,
                icon: FushiIcons.selectAll,
                option: null,
              ),
              for (final _ExportSourceOption option in widget.sources)
                _exportSourceRow(
                  label: option.label,
                  icon: option.isCollection
                      ? FushiIcons.collection
                      : FushiIcons.file,
                  option: option,
                ),
            ],
            SizedBox(height: tokens.spacing.gap),
            // ── 去重开关 ──
            _exportSwitchRow(
              label: t.collection_export_dedupe,
              value: _dedupe,
              onChanged: (bool v) => setState(() => _dedupe = v),
            ),
            FushiDividerControl(
              height: 1,
              thickness: 1,
              color: tokens.surfaces.outline,
            ),
            SizedBox(height: tokens.spacing.gap),
            // ── 格式 ──
            Padding(
              padding: sectionPad,
              child: Text(
                t.collection_export_format,
                style: tokens.type.listSubtitle.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacing.card,
                tokens.spacing.gap,
                tokens.spacing.card,
                0,
              ),
              child: Wrap(
                spacing: tokens.spacing.gap,
                runSpacing: tokens.spacing.gap,
                children: <Widget>[
                  for (final ExportFormat f in ExportFormat.values)
                    FushiChoiceChip(
                      label: Text(_formatLabels[f]!),
                      selected: _format == f,
                      onSelected: (_) => setState(() => _format = f),
                    ),
                ],
              ),
            ),
          ],
        ),
        footer: Align(
          alignment: Alignment.centerRight,
          child: FushiFilledButton.icon(
            icon: const FushiIcon(FushiIcons.share, size: 18),
            label: Text(t.dialog_export),
            onPressed: _canExport ? _confirm : null,
          ),
        ),
      ),
    );
  }
}

/// 「清空」范围面板（镜像 [_ExportDialog] 的可勾选多选 + 底部确认按钮范式）：只列出
/// 当前收藏夹里真实存在的类型（书签/收藏句/制卡句/收藏词），默认**全不勾**（销毁操作
/// 需用户显式勾选，杜绝一进面板就误清全部），底部「清空」按钮红色破坏性样式、未勾时
/// `onPressed: null` 灰掉。确认返回勾选的 [_CollectionType] 集合（取消返回 null）。
/// 焦点驱动可达：勾选项是共享 [FushiListItem]（leading [Checkbox]，整行 Tab → Enter
/// 翻转），确认是 [FilledButton]。
class _ClearSheet extends StatefulWidget {
  const _ClearSheet({required this.availableTypes});

  final List<_CollectionType> availableTypes;

  @override
  State<_ClearSheet> createState() => _ClearSheetState();
}

class _ClearSheetState extends State<_ClearSheet> {
  final Set<_CollectionType> _selected = <_CollectionType>{};

  bool get _canClear => _selected.isNotEmpty;

  String _labelFor(_CollectionType type) {
    switch (type) {
      case _CollectionType.sentence:
        return t.collection_sentence;
      case _CollectionType.mined:
        return t.collection_mined;
      case _CollectionType.word:
        return t.collection_word;
    }
  }

  void _toggle(_CollectionType type, bool on) {
    setState(() {
      if (on) {
        _selected.add(type);
      } else {
        _selected.remove(type);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;

    return FushiModalSheetFrame(
      title: t.dialog_clear,
      maxHeightFactor: 0.72,
      scrollable: true,
      bodyPadding: EdgeInsets.fromLTRB(
        0,
        tokens.spacing.gap,
        0,
        tokens.spacing.gap,
      ),
      footerPadding: EdgeInsets.fromLTRB(
        tokens.spacing.card,
        tokens.spacing.gap,
        tokens.spacing.card,
        tokens.spacing.card,
      ),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacing.card),
            child: Text(
              t.collection_clear_scope,
              style: tokens.type.listSubtitle.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final _CollectionType type in widget.availableTypes)
            FushiListItem(
              selected: _selected.contains(type),
              onTap: () => _toggle(type, !_selected.contains(type)),
              leading: FushiCheckbox(
                value: _selected.contains(type),
                onChanged: (bool? v) => _toggle(type, v ?? false),
              ),
              title: Text(_labelFor(type)),
            ),
        ],
      ),
      footer: Align(
        alignment: Alignment.centerRight,
        child: FushiFilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: colors.error,
            foregroundColor: colors.onError,
          ),
          icon: const FushiIcon(FushiIcons.deleteSweep, size: 18),
          label: Text(t.dialog_clear),
          onPressed: _canClear
              ? () => Navigator.pop(context, Set<_CollectionType>.of(_selected))
              : null,
        ),
      ),
    );
  }
}

/// 批量制卡勾选面板：列出当前筛选下可制卡的收藏（词 + 原句预览），默认全选。
class _BatchMineSheet extends StatefulWidget {
  const _BatchMineSheet({
    required this.candidates,
    required this.titleOf,
    required this.subtitleOf,
  });

  final List<_CollectionItem> candidates;
  final String Function(_CollectionItem item) titleOf;
  final String? Function(_CollectionItem item) subtitleOf;

  @override
  State<_BatchMineSheet> createState() => _BatchMineSheetState();
}

class _BatchMineSheetState extends State<_BatchMineSheet> {
  late final Set<_CollectionItem> _selected = Set<_CollectionItem>.identity()
    ..addAll(widget.candidates);

  bool get _allSelected => _selected.length == widget.candidates.length;

  void _toggle(_CollectionItem item, bool on) {
    setState(() {
      if (on) {
        _selected.add(item);
      } else {
        _selected.remove(item);
      }
    });
  }

  void _toggleAll() {
    setState(() {
      if (_allSelected) {
        _selected.clear();
      } else {
        _selected.addAll(widget.candidates);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiModalSheetFrame(
      title: t.collection_batch_mine,
      maxHeightFactor: 0.85,
      scrollable: true,
      bodyPadding: EdgeInsets.fromLTRB(
        0,
        tokens.spacing.gap,
        0,
        tokens.spacing.gap,
      ),
      footerPadding: EdgeInsets.fromLTRB(
        tokens.spacing.card,
        tokens.spacing.gap,
        tokens.spacing.card,
        tokens.spacing.card,
      ),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          FushiListItem(
            onTap: _toggleAll,
            leading: FushiCheckbox(
              value: _allSelected,
              onChanged: (_) => _toggleAll(),
            ),
            title: Text(t.batch_select_all),
          ),
          for (final _CollectionItem item in widget.candidates)
            FushiListItem(
              selected: _selected.contains(item),
              onTap: () => _toggle(item, !_selected.contains(item)),
              leading: FushiCheckbox(
                value: _selected.contains(item),
                onChanged: (bool? v) => _toggle(item, v ?? false),
              ),
              title: Text(
                widget.titleOf(item),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: _subtitle(item),
            ),
        ],
      ),
      footer: Align(
        alignment: Alignment.centerRight,
        child: FushiFilledButton.icon(
          icon: const FushiIcon(FushiIcons.ankiCard, size: 18),
          label: Text(t.collection_batch_mine_start(n: _selected.length)),
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(context, <_CollectionItem>[
                  for (final _CollectionItem i in widget.candidates)
                    if (_selected.contains(i)) i,
                ]),
        ),
      ),
    );
  }

  Widget? _subtitle(_CollectionItem item) {
    final String? text = widget.subtitleOf(item);
    if (text == null || text.isEmpty) return null;
    return Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
  }
}

/// 合集条目行的样式契约。类型图标：MD3 tertiary；Apple 色板里 tertiary 是系统橙
/// （warning），类型图标走单色 secondaryLabel，不给内容行上彩。行尾 chevron：Apple
/// 小号 16（iOS disclosure indicator 观感）；MD3 维持默认 24 号。
@immutable
class _CollectionItemRowStyle implements FushiSkinStyle {
  const _CollectionItemRowStyle({
    required this.typeIconColor,
    required this.chevronSize,
  });

  factory _CollectionItemRowStyle.of(BuildContext context) =>
      fushiStyleBySkin<_CollectionItemRowStyle>(
        context,
        material: () => _CollectionItemRowStyle(
          typeIconColor: Theme.of(context).colorScheme.tertiary,
          chevronSize: null,
        ),
        apple: () => _CollectionItemRowStyle(
          typeIconColor: appleColorsOf(context).secondaryLabel,
          chevronSize: 16,
        ),
      );

  final Color typeIconColor;
  final double? chevronSize;
}
