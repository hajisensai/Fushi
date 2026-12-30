/// 改漫画识别文字的唯一写入口（操作 `library.ocr.blocks.set` 与它的撤销）：只换文字块里的
/// 字，页表、页图与文字框不动。
///
/// 三件事在一处做完：
/// - **互斥**：本地卷先占住有声产物（[MangaAudioPageUpdates.guarded]：正在标注 / 生成 /
///   导入导出就抛 [MangaAudioVolumeBusyException]，在播的先停），再拿 `manga.json` 的写锁；
///   正在识别的不写（识别收尾会整卷覆写）。
/// - **按内容算签名的卷**（mokuro 导入等，没有引擎签名）：文字变了签名就变，而演出稿与成品
///   锚在没动过的文字框上、仍然有效——签名经同一份换页日志一起换过去，断电也能接着做完。
/// - **开着的阅读器**：写完经注册表通知，它从盘上重读这一卷。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart'
    show mangaPayloadOcrSignature;

import 'package:fushi/src/media/manga/manga_json_writeback.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart'
    show MangaOcrTarget;
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';

/// 要换的一页（0 起）：盘上那一页的指纹（[mangaPageRevision]）仍是 [revision] 才换成
/// [next]（[mangaPageSignature]）。
typedef MangaPageTextRewrite = ({int page, String revision, String next});

enum MangaTextRewriteOutcome {
  written,

  /// 这一卷正在识别 / 排队等着识别。
  recognizing,

  /// 至少一页在这之后变过（或 `manga.json` 没了）：一页都没写。
  changed,
}

/// 把 [rewrites] 一次写进 [target]，要么全写要么都不写。[local] = 本地卷（在线作品的章
/// 没有有声产物）。
Future<MangaTextRewriteOutcome> rewriteMangaPageTexts({
  required FushiDatabase db,
  required MangaOcrJobRegistry registry,
  required MangaOcrTarget target,
  required bool local,
  required List<MangaPageTextRewrite> rewrites,
}) async {
  final String path = target.mangaJsonPath;
  bool recognizing() =>
      registry.isRecognizing(target.bookKey, target.directory);
  if (recognizing()) return MangaTextRewriteOutcome.recognizing;

  Future<MangaTextRewriteOutcome> write() =>
      runExclusiveOnMangaJson<MangaTextRewriteOutcome>(path, () async {
        if (recognizing()) return MangaTextRewriteOutcome.recognizing;
        if (!File(path).existsSync()) return MangaTextRewriteOutcome.changed;
        final MokuroPayload current = await readMangaJsonInBackground(path);
        final List<MokuroImage> images = List<MokuroImage>.of(current.images);
        final List<MangaJsonPagePatch> patches = <MangaJsonPagePatch>[];
        for (final MangaPageTextRewrite r in rewrites) {
          if (r.page >= images.length ||
              mangaPageRevision(images[r.page]) != r.revision) {
            return MangaTextRewriteOutcome.changed;
          }
          patches.add((
            url: images[r.page].url,
            base: mangaPageSignature(images[r.page]),
            page: r.next,
          ));
          images[r.page] = mangaPageOfSignature(r.next);
        }
        if (local) {
          await MangaAudioPageUpdates.beginInPlace(
            db,
            bookKey: target.bookKey,
            pageCount: images.length,
            oldOcrSignature: mangaPayloadOcrSignature(current),
            newOcrSignature: mangaPayloadOcrSignature(
              MokuroPayload(images: images, ocr: current.ocr),
            ),
          );
        }
        final Map<int, int> written = await patchMangaJsonPages(path, patches);
        if (written.length != patches.length) {
          throw StateError(
            'manga.json pages changed under the write lock: $path',
          );
        }
        return MangaTextRewriteOutcome.written;
      });

  final MangaTextRewriteOutcome outcome = local
      ? await MangaAudioPageUpdates.guarded(db, target.bookKey, () async {
          try {
            return await write();
          } finally {
            // 写成了就照日志把签名换完，没写成日志在这里作废。
            await MangaAudioPageUpdates.finish(db, target.bookKey);
          }
        })
      : await write();
  if (outcome == MangaTextRewriteOutcome.written) {
    registry.notifyTextEdited(target.directory);
  }
  return outcome;
}
