/// 漫画演出标注交给外部 AI 来做：取材与提交（`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。
/// 实现在 app `fushi/lib/src/ops/ctl_manga_annotation_routes.dart`，与 app 自己请求服务商标注
/// 用的是同一份提示词、校验与落地（引擎 `MangaAnnotateExchange`）；CLI 命令在
/// `commands/manga_annotation_commands.dart`，都引用这里的同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class MangaAnnotationOps {
  /// 与 `tts.manga.*` 同根（app 的 `kTtsMangaCtlRoot`）。
  static const String path = '/api/admin/tts/manga/:key/annotation';

  /// 一次取几页：默认 / 最多。
  static const int defaultLimit = 10;
  static const int maxLimit = 50;

  static const OpParam key = OpParam.entityRef(
    'key',
    description: 'Manga volume key book:<bookKey> (local volumes only).',
    required: true,
    inPath: true,
  );

  static const OpParam pages = OpParam.string(
    'pages',
    description:
        'Page numbers, 1-based, like "1-10,15,20-". Default: pages with text '
        'that are not annotated yet (the whole volume when OCR changed).',
  );

  static const OpParam limit = OpParam.integer(
    'limit',
    description:
        'Pages per call (default $defaultLimit, at most $maxLimit). '
        '`remaining` lists the page numbers left out.',
    min: 1,
  );

  static const OpParam withRoster = OpParam.boolean(
    'roster',
    description:
        'Also return the cast-list request (cover and first pages). Default: '
        'only while the volume has no annotated page.',
  );

  static const OpSpec input = OpSpec(
    id: 'tts.manga.annotation.input',
    method: 'GET',
    pattern: path,
    summary:
        'Everything an external AI needs to annotate a manga volume for '
        'audio: output format and rules (`instructions`), and per page the '
        'local image file, the OCR text blocks (0-based index, position, '
        'text), the lines annotated so far and the exact request text '
        '(`prompt`) the app would send to its AI provider. Protected words '
        'appear as placeholders; keep them unchanged. Send the answers back '
        'with tts.manga.annotation.submit, together with each page\'s '
        '`revision`.',
    params: <OpParam>[key, pages, limit, withRoster],
  );

  static const OpParam roster = OpParam.object(
    'roster',
    description:
        'Cast list as described in instructions.roster: {"characters": '
        '[{"name", "aliases", "gender", "age", "desc"}]}. Merged into the '
        'current cast.',
  );

  static const OpParam submitPages = OpParam.objectList(
    'pages',
    description:
        'One object per page: {"page": 1-based number, "revision": from '
        'tts.manga.annotation.input, "lines": [...], "new"?, "lead"?, '
        '"hold"?}, the last four as described in instructions.page. A '
        'submitted page replaces its AI lines; lines edited by the user stay. '
        'When the text or the annotation of any submitted page changed after '
        'it was read, the whole call is refused with 409: read that page '
        'again.',
  );

  static const OpParam dryRun = OpParam.boolean(
    'dryRun',
    description: 'Only check and report, change nothing.',
  );

  static const OpSpec submit = OpSpec(
    id: 'tts.manga.annotation.submit',
    method: 'POST',
    pattern: path,
    summary:
        'Submit cast list and / or page annotations of a manga volume made by '
        'an external AI. Goes through the same checks as the built-in AI '
        'annotation; every dropped line is returned with its reason, and a '
        'page whose lines are all dropped is not changed. Refused while the '
        'volume is being annotated, exported or imported. When OCR '
        'changed since the last annotation, the outdated lines are cleared '
        'first (`reset`). Undo restores the script.',
    risk: OpRisk.write,
    params: <OpParam>[key, roster, submitPages, dryRun],
  );
}
