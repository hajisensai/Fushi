/// 漫画 OCR 文字块的读取与逐块修订（`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。
/// 实现在 app `fushi/lib/src/ops/ctl_manga_ocr_text_routes.dart`；校验与大模型重读同一份（引擎
/// `manga_block_text_edit.dart`）。CLI 命令 `ocr blocks` / `ocr set-blocks` 在
/// `commands/reader_commands.dart`，都引用这里的同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class MangaOcrTextOps {
  /// 与 `library.ocr.*` 同根（app 的 `kMangaOcrCtlPath`）。
  static const String path = '/api/admin/library/ocr/blocks';

  /// 一次读几页：默认 / 最多。
  static const int defaultLimit = 20;
  static const int maxLimit = 200;

  /// 一次最多改几页（撤销记录里存着每页的原样）。
  static const int maxEditPages = 50;

  static const OpParam key = OpParam.entityRef(
    'key',
    description: 'Manga key book:<bookKey> (see library ls).',
    required: true,
  );

  static const OpParam chapter = OpParam.integer(
    'chapter',
    description:
        'Chapter number in reading order (1-based, oldest first). Needed for '
        'online manga, whose chapter must be downloaded; not used for local '
        'volumes.',
    min: 1,
  );

  static const OpParam pages = OpParam.string(
    'pages',
    description:
        'Page numbers, 1-based, like "1-10,15,20-". Default: every page.',
  );

  static const OpParam limit = OpParam.integer(
    'limit',
    description:
        'Pages per call (default $defaultLimit, at most $maxLimit). '
        '`remaining` lists the page numbers left out.',
    min: 1,
  );

  static const OpSpec get = OpSpec(
    id: 'library.ocr.blocks.get',
    method: 'GET',
    pattern: path,
    summary:
        'Recognized text of a manga volume or downloaded chapter, page by '
        'page: local image file, page size and text blocks (0-based index, '
        'box in page pixels, vertical, text with \\n between lines, '
        'recognizer confidence, whether AI already reread it). `revision` '
        'identifies the page content for library.ocr.blocks.set. Protected '
        'words appear as placeholders; keep them unchanged. Such pages come '
        'without the image (textOnly).',
    params: <OpParam>[key, chapter, pages, limit],
  );

  static const OpParam editPages = OpParam.objectList(
    'pages',
    description:
        'One object per page (at most $maxEditPages): {"page": 1-based '
        'number, "revision": from library.ocr.blocks.get, "blocks": '
        '[{"index": 0-based block index, "text": corrected text}]}. Any block '
        'can be changed; use \\n to keep line breaks. Blocks not listed stay.',
    required: true,
  );

  static const OpParam dryRun = OpParam.boolean(
    'dryRun',
    description: 'Only check and report, change nothing.',
  );

  static const OpSpec set = OpSpec(
    id: 'library.ocr.blocks.set',
    method: 'PUT',
    pattern: path,
    summary:
        'Correct recognized manga text block by block. Each text passes the '
        'same check as an AI reread (not empty, fits the box, not a copy of '
        'another block); rejected ones are listed with the reason and keep '
        'their old text. Refused while this volume is being recognized. The '
        'audio script stays valid; lines whose finished audio no longer '
        'matches the text are listed in `outdatedAudio`. Recognizing the '
        'volume again overwrites corrections. Undo restores the pages unless '
        'they changed since.',
    risk: OpRisk.write,
    params: <OpParam>[key, chapter, editPages, dryRun],
  );
}
