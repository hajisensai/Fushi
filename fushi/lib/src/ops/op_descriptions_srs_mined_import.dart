import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/ops/ctl_srs_mined_import_routes.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 「从制卡历史导入」的操作描述；路由见 `ctl_srs_mined_import_routes.dart`。
///
/// irreversible：一次建出几百上千条笔记，导入后马上就能复习、产生复习记录，按 guid
/// 删回去会连复习记录一起删掉；界面同样先确认。支持按语言 / 起止时间 / 来源筛选，未传
/// `confirm` 或传 `dryRun=true` 时仅预览条数不写入。重复导入按内容 guid 去重，不会重复建卡。
List<OpDescription> describeSrsMinedImportOps(OpDescribeKit kit) {
  return <OpDescription>[
    OpDescription(
      id: 'srs.import-mined',
      method: 'POST',
      pattern: kSrsMinedImportCtlPath,
      summary:
          'Turn card-mining history into review notes in the current '
          'profile\'s default deck (like "Import from mining history"). '
          'Optionally filter by language(s), time range (since/until), or '
          'source(s). Omit confirm (or set dryRun=true) to preview counts '
          'without writing. Already imported records are skipped.',
      risk: OpRisk.irreversible,
      params: const <OpParam>[
        OpParam.string(
          'language',
          description:
              'Only import history matching this BCP-47 language (e.g. ja, '
              'en, zh, zh-Hans). Matched by media language first, then '
              'unambiguous phonetic script (kana/hangul).',
        ),
        OpParam.stringList(
          'languages',
          description:
              'Only import history matching any of these BCP-47 languages '
              '(merged with language when both are given).',
        ),
        OpParam.string(
          'since',
          description:
              'Include only records mined at or after this time (inclusive; '
              'YYYY-MM-DD or ISO-8601 timestamp).',
        ),
        OpParam.string(
          'until',
          description:
              'Include only records mined at or before this time (inclusive; '
              'YYYY-MM-DD covers the full local day, or ISO-8601 timestamp).',
        ),
        OpParam.string(
          'source',
          description: 'Only import history from this source kind.',
          enumValues: kSrsMinedImportSources,
        ),
        OpParam.stringList(
          'sources',
          description:
              'Only import history from any of these source kinds '
              '(book, video, audiobook, lyrics, game, manga, music, web).',
        ),
        OpParam.boolean(
          'dryRun',
          description:
              'Preview matching and importable counts without writing notes '
              '(also the default when confirm is omitted).',
        ),
        OpParam.userGate(
          'confirm',
          description:
              'User confirmed importing the matched mining history into the '
              'default deck.',
        ),
      ],
    ),
  ];
}
