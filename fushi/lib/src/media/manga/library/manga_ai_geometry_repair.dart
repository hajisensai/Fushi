/// 修旧书：大模型改过字、丢了逐字热区的块（BUG-7092），拿整卷识别的本地原件
/// （`manga_ocr_out/manga.json`）里同一个框的几何重新锚一遍。文字不动，也不重新识别、
/// 不发请求。修过的块带上热区后不再满足判据；斜行块修完仍没有热区（倾角不落盘），再来时
/// 分行已经一致，不会重复写盘。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart'
    show MangaAudioVolumeBusyException;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show readAtomicallyWrittenBytesIfExists;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/manga/library/manga_block_text_store.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart'
    show MangaOcrTarget;
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';

/// 修 [target] 这一卷，返回修了几页。正在识别、有声产物正忙、或期间别人改过时这次不修，
/// 下次开书再来。写盘与通知阅读器走 [rewriteMangaPageTexts]（同一把锁、同一套有声产物
/// 签名迁移）。
Future<int> repairMangaAiVolumeGeometry({
  required FushiDatabase db,
  required MangaOcrJobRegistry registry,
  required MangaOcrTarget target,
  required bool local,
}) async {
  final String path = target.mangaJsonPath;
  final String original = p.join(
    target.directory,
    kMangaOcrOutDirName,
    kMangaOcrOutputFileName,
  );
  final List<MangaPageTextRewrite> rewrites =
      await runIsolateWithRoots<List<MangaPageTextRewrite>>(
        () => _planRepairs(path, original),
        debugName: 'manga-ai-geometry-repair',
      );
  if (rewrites.isEmpty) return 0;
  try {
    final MangaTextRewriteOutcome outcome = await rewriteMangaPageTexts(
      db: db,
      registry: registry,
      target: target,
      local: local,
      rewrites: rewrites,
    );
    return outcome == MangaTextRewriteOutcome.written ? rewrites.length : 0;
  } on MangaAudioVolumeBusyException {
    return 0;
  }
}

Future<List<MangaPageTextRewrite>> _planRepairs(
  String path,
  String original,
) async {
  final Uint8List? source = await readAtomicallyWrittenBytesIfExists(
    File(original),
  );
  final Uint8List? current = source == null
      ? null
      : await readAtomicallyWrittenBytesIfExists(File(path));
  if (source == null || current == null) return const <MangaPageTextRewrite>[];
  final MangaJsonDocument locals = MangaJsonDocument.scan(source);
  final MangaJsonDocument volume = MangaJsonDocument.scan(current);
  final Map<String, int> localAt = <String, int>{
    for (int i = 0; i < locals.pageCount; i++) locals.urls[i]: i,
  };
  final List<MangaPageTextRewrite> rewrites = <MangaPageTextRewrite>[];
  for (int i = 0; i < volume.pageCount; i++) {
    final int? at = localAt[volume.urls[i]];
    if (at == null || !volume.hasBlocks(i)) continue;
    final MokuroImage page = volume.page(i);
    if (!page.blocks.any(mangaAiBlockLostAnchors)) continue;
    final MokuroImage? next = repairMangaAiOcrGeometry(page, locals.page(at));
    if (next == null) continue;
    rewrites.add((
      page: i,
      revision: mangaPageRevision(page),
      next: mangaPageSignature(next),
    ));
  }
  return rewrites;
}
