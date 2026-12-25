/// 头像起用的那一卷「是哪本书」的跨设备标识（[CastAvatarOrigin]），以及那一卷后来进了本机
/// 系列时把等着的头像对上去。
library;

import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart' show ffcSha256Bytes;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/cast/cast_avatar_package.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_package.dart'
    show mangaPayloadContentSignature;
import 'package:fushi_engine/utils/archive/media_package.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';

/// [bookKey] 的书名与内容标识；书不在书库里时为 null。
Future<CastAvatarOrigin?> castAvatarOriginOf(
  AudioProductionHost host,
  String bookKey,
) async {
  final EpubBookRow? row = await host.database.getEpubBook(bookKey);
  return row == null
      ? null
      : CastAvatarOrigin(title: row.title, content: await _contentOf(row));
}

/// 漫画取 OCR 内容签名（一个识别块都没有时它只剩页数，不算标识），EPUB 取正文摘要；其余
/// 格式、读不出来的为 null（只看书名）。
Future<String?> _contentOf(EpubBookRow row) async {
  final String dir = rootRegistry.localPathOrEmpty(row.extractDir);
  if (dir.isEmpty) return null;
  try {
    switch (BookFormat.parseOrEpub(row.format)) {
      case BookFormat.manga:
        final File json = File(p.join(dir, row.epubPath));
        if (!await json.exists()) return null;
        final MokuroPayload payload = await readMangaJsonInBackground(
          json.path,
        );
        return mangaCastOriginContent(
          blocks: payload.images.fold(
            0,
            (int n, MokuroImage image) => n + image.blocks.length,
          ),
          signature: mangaPayloadContentSignature(payload),
        );
      case BookFormat.epub:
        return await computeWithRoots(epubCastOriginContent, dir);
      case BookFormat.pdf:
        return null;
    }
  } on FormatException {
    return null;
  } on FileSystemException {
    return null;
  }
}

/// 漫画卷的内容标识；包清单里的 `blocks` / `content` 也按它换算。
String? mangaCastOriginContent({
  required int blocks,
  required String signature,
}) => blocks > 0 ? signature : null;

/// isolate 入口：解压目录 [extractDir] 里 EPUB 正文（书脊各章的路径与字节）的摘要。
String? epubCastOriginContent(String extractDir) {
  final Map<String, String> digests = <String, String>{};
  final EpubBook book = EpubParser.parseFromExtracted(extractDir);
  for (final EpubChapter chapter in book.chapters) {
    final String? path = chapter.filePath;
    if (path == null) return null;
    digests[chapter.href] = ffcSha256Bytes(File(path).readAsBytesSync());
  }
  return digests.isEmpty ? null : 'epub:${mediaPackageFilesDigest(digests)}';
}

/// [books]（bookKey）里可能是 [pending] 中某一卷的那些书的标识。先比书名，书名对得上的才去
/// 算内容标识（要读整本书）。
Future<Map<String, CastAvatarOrigin>> castAvatarOriginCandidates(
  AudioProductionHost host,
  Iterable<String> books,
  Set<CastAvatarOrigin> pending,
) async {
  final Map<String, CastAvatarOrigin> out = <String, CastAvatarOrigin>{};
  if (pending.isEmpty) return out;
  for (final String bookKey in books) {
    final EpubBookRow? row = await host.database.getEpubBook(bookKey);
    if (row == null) continue;
    final CastAvatarOrigin byTitle = CastAvatarOrigin(title: row.title);
    if (!pending.any((CastAvatarOrigin o) => o.matches(byTitle))) continue;
    out[bookKey] = CastAvatarOrigin(
      title: row.title,
      content: await _contentOf(row),
    );
  }
  return out;
}

/// 系列里等着的头像，那一卷已经在 [members]（系列各卷）里的对上并存盘；[series] 是调用方
/// 手里的拷贝，跟着换成新的。只认系列成员：不在系列里的书没有先后，对上也排不了序。返回因为
/// 本机同一起点已有而作废的图片名（没有别处引用，调用方删掉）。
Future<Set<String>> resolvePendingSeriesAvatars(
  AudioProductionHost host,
  SeriesCastProfile series,
  List<String> members,
) async {
  final Map<String, CastAvatarOrigin> books = await castAvatarOriginCandidates(
    host,
    members,
    pendingCastAvatarOrigins(series.voices.avatars),
  );
  if (books.isEmpty ||
      !resolvePendingCastAvatars(series.voices.avatars, books)) {
    return const <String>{};
  }
  Set<String> dropped = const <String>{};
  final SeriesCastProfile saved = await seriesCastStoreFor(host).update(
    series.seriesKey,
    (SeriesCastProfile fresh) {
      final Set<String> before = castAvatarFiles(<CastAvatars>[
        fresh.voices.avatars,
      ]);
      resolvePendingCastAvatars(fresh.voices.avatars, books);
      dropped = before.difference(
        castAvatarFiles(<CastAvatars>[fresh.voices.avatars]),
      );
    },
  );
  series.voices.avatars
    ..clear()
    ..addAll(saved.voices.copy().avatars);
  return dropped;
}
