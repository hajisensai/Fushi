/// 发现页要的书架快照：下一卷建议 +「已在书架」索引。只读本地库，不联网。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:transparent_image/transparent_image.dart';

import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi_engine/privacy/media_nsfw.dart';
import 'package:fushi/src/media/collections/book_continue.dart';
import 'package:fushi/src/media/collections/book_next_volume.dart';
import 'package:fushi/src/media/discovery/discovery_shelf_match.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_nav_peek.dart'
    show NavPeekNsfwJudge;
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart'
    show filterShelfEntriesByMangaSplit;

/// 「接着往下找」的一行：下一卷 + 最近读过那一卷的封面。
@immutable
class DiscoveryNextVolumeEntry {
  const DiscoveryNextVolumeEntry({
    required this.suggestion,
    this.cover,
    this.blurCover = false,
  });

  final NextVolumeSuggestion<MediaItem> suggestion;

  /// null = 这本书没有封面。
  final ImageProvider? cover;
  final bool blurCover;
}

@immutable
class DiscoveryShelfSnapshot {
  const DiscoveryShelfSnapshot({required this.index, required this.next});

  static final DiscoveryShelfSnapshot empty = DiscoveryShelfSnapshot(
    index: DiscoveryShelfIndex.empty,
    next: const <DiscoveryNextVolumeEntry>[],
  );

  final DiscoveryShelfIndex index;
  final List<DiscoveryNextVolumeEntry> next;
}

/// 读书架：[manga] = 漫画库，否则书架（含有声书）。上锁（未解锁）的条目不参与，既不
/// 出现在建议里，也不会被标「已在书架」泄露出来。
Future<DiscoveryShelfSnapshot> loadDiscoveryShelfSnapshot(
  ProviderContainer container, {
  required bool manga,
}) async {
  final AppModel appModel = container.read(appProvider);
  final MediaVisibility visibility = await MediaVisibility.load(
    appModel.database,
  );
  final List<MediaItem> books = filterShelfEntriesByMangaSplit(<MediaItem>[
    for (final MediaItem item in await container.read(
      fushiBooksProvider(JapaneseLanguage.instance).future,
    ))
      if (ReaderFushiSource.parseBookKey(item.mediaIdentifier)
          case final String? key when key == null || !visibility.hidesBook(key))
        item,
  ], mangaOnly: manga);
  final Map<String, int> lastRead = await container.read(
    bookLastReadAtProvider.future,
  );
  final Map<String, String> uidByKey = await container.read(
    epubBookUidByKeyProvider.future,
  );
  final Set<String> completed = await container.read(
    completedEpubBookKeysProvider.future,
  );
  final NavPeekNsfwJudge nsfw = await NavPeekNsfwJudge.load(appModel);
  String keyOf(MediaItem item) =>
      ReaderFushiSource.parseBookKey(item.mediaIdentifier) ??
      item.mediaIdentifier;
  DiscoveryNextVolumeEntry entryOf(NextVolumeSuggestion<MediaItem> s) {
    final ImageProvider image = ReaderFushiSource.instance
        .getDisplayThumbnailFromMediaItem(
          appModel: appModel,
          item: s.anchor.item,
        );
    final bool noCover =
        image is MemoryImage && identical(image.bytes, kTransparentImage);
    return DiscoveryNextVolumeEntry(
      suggestion: s,
      cover: noCover ? null : image,
      blurCover: nsfw(MediaNsfwTarget.book(keyOf(s.anchor.item))),
    );
  }

  return DiscoveryShelfSnapshot(
    index: DiscoveryShelfIndex(<String>[
      for (final MediaItem item in books) bookContinueDisplayTitle(item),
    ]),
    next: <DiscoveryNextVolumeEntry>[
      for (final NextVolumeSuggestion<MediaItem> s
          in nextVolumeSuggestions<MediaItem>(<NextVolumeBook<MediaItem>>[
            for (final MediaItem item in books)
              NextVolumeBook<MediaItem>(
                item: item,
                title: bookContinueDisplayTitle(item),
                facts: BookContinueFacts(
                  position: item.position,
                  duration: item.duration,
                  completed: completed.contains(keyOf(item)),
                  readAt: lastRead[uidByKey[keyOf(item)] ?? keyOf(item)] ?? 0,
                ),
              ),
          ]))
        entryOf(s),
    ],
  );
}
