import 'package:flutter/widgets.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart'
    show MediaDetailMenuItem;
import 'package:fushi/src/utils/fushi_icons.dart';

/// 详情页在讲哪一种条目：决定动作表里「有声书 / 有声漫画」「管理本书 / 本卷」的叫法。
enum BookDetailKind {
  /// 小说 / 字幕书 / PDF。
  book,

  /// 本地漫画卷。
  mangaVolume,

  /// 在线漫画作品（按章，没有整卷坐标，做不了有声）。
  mangaWork,
}

/// 动作表里的一项由页面给出的部分：怎么执行、现在能不能点。文案、图标、顺序不归页面
/// 管（[buildBookDetailActions]）。
@immutable
class BookDetailActionHandler {
  const BookDetailActionHandler(
    this.onSelected, {
    this.enabled = true,
    this.busy = false,
  });

  final VoidCallback onSelected;
  final bool enabled;

  /// 正在做：图标换成转圈、点不了。
  final bool busy;
}

/// 小说与漫画详情页**共用**的动作表：名字、图标、顺序只在这里定一次。
///
/// 每一项都是 `required` 的可空参数：页面不支持某项必须显式写 `null`，漏接会编译不过。
/// 从前两页各自拼动作，小说页就这么漏了追踪和有声书，漫画页的有声入口又另起了名字。
///
/// [leading] / [trailing]：只有在线作品才有的动作（书架、下载、订阅、登录、源站）。
List<MediaDetailMenuItem> buildBookDetailActions({
  required BookDetailKind kind,
  required bool hasAudio,
  required bool scraped,
  required String? sourceLabel,
  required BookDetailActionHandler? importAudio,
  required BookDetailActionHandler? makeAudio,
  required BookDetailActionHandler? recognizeText,
  required BookDetailActionHandler? ocrSettings,
  required BookDetailActionHandler? scrape,
  required BookDetailActionHandler? banner,
  required BookDetailActionHandler? track,
  required BookDetailActionHandler? openSource,
  required BookDetailActionHandler? rescanLibrarySource,
  required BookDetailActionHandler? showLibrarySource,
  required BookDetailActionHandler? manage,
  List<MediaDetailMenuItem> leading = const <MediaDetailMenuItem>[],
  List<MediaDetailMenuItem> trailing = const <MediaDetailMenuItem>[],
}) {
  final bool manga = kind != BookDetailKind.book;
  MediaDetailMenuItem? item(
    BookDetailActionHandler? handler, {
    required String bookKey,
    required String mangaKey,
    required IconData icon,
    required String label,
  }) => handler == null
      ? null
      : MediaDetailMenuItem(
          key: ValueKey<String>(manga ? mangaKey : bookKey),
          icon: icon,
          label: label,
          enabled: handler.enabled,
          busy: handler.busy,
          onSelected: handler.onSelected,
        );

  return <MediaDetailMenuItem>[
    ...leading,
    ?item(
      importAudio,
      bookKey: 'book-detail-import-audio',
      mangaKey: 'manga_series_import_audio',
      icon: FushiIcons.audiobook,
      label: switch ((manga, hasAudio)) {
        (false, false) => t.audiobook_import,
        (false, true) => t.book_detail_audiobook_replace,
        (true, false) => t.manga_audio_import,
        (true, true) => t.book_detail_manga_audio_replace,
      },
    ),
    ?item(
      makeAudio,
      bookKey: 'book-detail-make-audio',
      mangaKey: 'manga_series_make_audio',
      icon: FushiIcons.voice,
      label: manga ? t.manga_audio_workbench_title : t.audiobook_studio_title,
    ),
    ?item(
      recognizeText,
      bookKey: 'book-detail-ocr',
      mangaKey: kind == BookDetailKind.mangaWork
          ? 'manga_series_ocr_all_downloaded'
          : 'manga_series_ocr_volume',
      icon: FushiIcons.ocr,
      label: t.book_detail_ocr_action,
    ),
    ?item(
      ocrSettings,
      bookKey: 'book-detail-ocr-settings',
      mangaKey: 'manga_series_ocr_settings',
      icon: FushiIcons.settings,
      label: t.manga_ocr_settings_open,
    ),
    ?item(
      scrape,
      bookKey: 'book-detail-scrape',
      mangaKey: 'manga-series-scrape',
      icon: FushiIcons.imageSearch,
      label: scraped
          ? t.book_detail_rescrape_action
          : t.book_detail_scrape_action,
    ),
    ?item(
      banner,
      bookKey: 'book-detail-banner',
      mangaKey: 'manga_series_banner',
      icon: FushiIcons.image,
      label: t.media_banner_action,
    ),
    ?item(
      track,
      bookKey: 'book-detail-track',
      mangaKey: 'manga_series_track',
      icon: FushiIcons.tracking,
      label: t.media_tracking_track_action,
    ),
    ?item(
      openSource,
      bookKey: 'book-detail-source-link',
      mangaKey: 'manga-series-source-link',
      icon: FushiIcons.openInNew,
      label: sourceLabel == null
          ? t.book_detail_source_open
          : '${t.book_detail_source_open} · $sourceLabel',
    ),
    ...trailing,
    ?item(
      rescanLibrarySource,
      bookKey: 'book-detail-library-source-rescan',
      mangaKey: 'manga_series_library_source_rescan',
      icon: FushiIcons.refresh,
      label: t.book_detail_library_source_rescan,
    ),
    ?item(
      showLibrarySource,
      bookKey: 'book-detail-library-source-view',
      mangaKey: 'manga_series_library_source_view',
      icon: FushiIcons.folderOpen,
      label: t.book_detail_library_source_view,
    ),
    ?item(
      manage,
      bookKey: 'book-detail-manage',
      mangaKey: 'manga_series_manage_volume',
      icon: FushiIcons.moreHoriz,
      label: switch (kind) {
        BookDetailKind.book => t.book_detail_manage_book,
        BookDetailKind.mangaVolume => t.manga_series_manage_volume,
        BookDetailKind.mangaWork => t.book_detail_manage_work,
      },
    ),
  ];
}
