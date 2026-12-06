import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/download/online_manga_download_gate.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart'
    show FushiAppleDarkTier;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:material_ui/material_ui.dart';

/// 「本章未下载」态：未下载的章在线直读失败时的退路（入队 / 换章）。
///
/// 两个出口：把本章交给下载队列（下完自动装载）、换到别的章。返回键由页面外层
/// 无条件提供，这里不再画第二个。按钮走公共组件（M3E / Apple 两套），本态恒画在
/// 黑底阅读区上，整块套 [FushiAppleDarkTier]。
class MangaChapterNotDownloadedView extends StatelessWidget {
  const MangaChapterNotDownloadedView({
    required this.loader,
    required this.navigator,
    super.key,
  });

  final MangaChapterLoader loader;
  final MangaReaderNavigator navigator;

  @override
  Widget build(BuildContext context) {
    final OnlineMangaLibraryEntry? entry = loader.shelfEntry;
    final String chapterName =
        entry != null &&
            loader.shelfChapterIndex >= 0 &&
            loader.shelfChapterIndex < entry.chapters.length
        ? entry.chapters[loader.shelfChapterIndex].name
        : '';
    // 本态恒画在黑底阅读区上：Apple 浅色 app 的主按钮是黑色强调色，压在黑底上
    // 直接隐形，整块换成恒深色档主题（MD3 / 深色 app 原样，结构不变）。
    return FushiAppleDarkTier(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const FushiIcon(
                Icons.cloud_download_outlined,
                size: 48,
                color: Colors.white70,
              ),
              const SizedBox(height: 12),
              Text(
                t.manga_chapter_not_downloaded,
                key: const ValueKey<String>('manga_chapter_not_downloaded'),
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              if (chapterName.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  chapterName,
                  style: const TextStyle(color: Colors.white54),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  // 按运行时的下载合规门（Kavita 在 iOS 只直读不下载）。
                  if (entry == null ||
                      onlineMangaChapterDownloadsAvailable(entry.runtime))
                    FushiFilledButton.icon(
                      key: const ValueKey<String>(
                        'manga_reader_enqueue_download',
                      ),
                      onPressed: () =>
                          unawaited(loader.enqueueCurrentChapterDownload()),
                      icon: const FushiIcon(Icons.download),
                      label: Text(t.manga_chapter_download_action),
                    ),
                  FushiOutlinedButton.icon(
                    key: const ValueKey<String>('manga_reader_pick_chapter'),
                    onPressed: navigator.switchingChapter
                        ? null
                        : () => unawaited(navigator.showChapterPicker()),
                    icon: const FushiIcon(Icons.list_alt_outlined),
                    label: Text(t.manga_series_chapters_action),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
