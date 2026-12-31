import 'package:args/args.dart';

import 'package:fushi_cli/src/commands/json_file_input.dart';
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/manga_annotation_ops.dart';

/// `tts` 组里交给外部 AI 标注漫画的两条命令（声明见 [MangaAnnotationOps]）。
const List<CtlCommandSpec> mangaAnnotationCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'annotation-input',
    summary: '取外部 AI 标注这一卷要的材料：说明与输出格式、页图、文字块、角色表、已有标注',
    usage: '<key>',
    configure: _configureInput,
    op: MangaAnnotationOps.input,
    call: _callInput,
  ),
  CtlCommandSpec(
    name: 'annotation-submit',
    summary: '提交外部 AI 标好的角色表与各页标注（与内置标注同一套校验；--dry-run 只检查）',
    usage: '<key> --file <json>',
    configure: _configureSubmit,
    op: MangaAnnotationOps.submit,
    call: _callSubmit,
    render: _renderSubmit,
  ),
];

Map<String, String> _key(CtlCommandContext c) => <String, String>{
  MangaAnnotationOps.key.name: c.positional(0, 'key').trim(),
};

void _configureInput(ArgParser parser) => parser
  ..addOption('pages', help: '页码（1 起），如 1-10,15,20-；不给 = 还没标的页')
  ..addOption(
    'limit',
    help:
        '一次几页（默认 ${MangaAnnotationOps.defaultLimit}，'
        '最多 ${MangaAnnotationOps.maxLimit}）',
  )
  ..addFlag('roster', defaultsTo: null, help: '连角色表那一步的材料一起取（不给 = 一页都还没标过时才取）');

CtlOpCall _callInput(CtlCommandContext c) => CtlOpCall(
  pathArgs: _key(c),
  args: <String, Object?>{
    MangaAnnotationOps.pages.name: c.option('pages'),
    MangaAnnotationOps.limit.name: c.intOptionFor(
      'limit',
      MangaAnnotationOps.limit,
    ),
    MangaAnnotationOps.withRoster.name: c.args['roster'],
  },
);

void _configureSubmit(ArgParser parser) => parser
  ..addOption(
    'file',
    valueHelp: 'json 文件',
    help:
        '{"roster"?: {...}, "pages": [{"page", "revision", "lines", ...}]}，或只有 pages 数组',
  )
  ..addFlag('dry-run', negatable: false, help: '只检查、列出会丢弃的行，不写入');

CtlOpCall _callSubmit(CtlCommandContext c) {
  final Map<String, Object?> input = readJsonFileInput(
    c.option('file'),
    option: 'file',
    listKey: MangaAnnotationOps.submitPages.name,
    keys: <String>{MangaAnnotationOps.roster.name},
  );
  return CtlOpCall(
    pathArgs: _key(c),
    args: <String, Object?>{
      ...input,
      if (c.flag('dry-run')) MangaAnnotationOps.dryRun.name: true,
    },
    recordUndo: !c.flag('dry-run'),
  );
}

String _renderSubmit(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final StringBuffer out = StringBuffer(
    data['dryRun'] == true
        ? '只检查，没有写入'
        : data['saved'] == true
        ? '已写入'
        : '一项都没通过校验，没有写入',
  );
  if (data['reset'] == true) out.write('（OCR 变过，旧标注先清掉）');
  if (data['roster'] case final Map<Object?, Object?> roster) {
    out.write(
      '\n角色表：${roster['landed'] == true ? '${roster['characters']} 人' : roster['code']}',
    );
  }
  for (final Object? page in data['pages'] as List<Object?>? ?? const []) {
    if (page is! Map) continue;
    out.write(
      '\n第 ${page['page']} 页：'
      '${page['landed'] == true ? '${page['lines']} 句' : '没写入（${page['code']}）'}',
    );
    for (final Object? d in page['dropped'] as List<Object?>? ?? const []) {
      if (d is! Map) continue;
      final Object? index = d['index'];
      out.write('\n  丢弃第 ${index is int ? index + 1 : index} 条：${d['reason']}');
      if (d['detail'] != null) out.write('（${d['detail']}）');
    }
  }
  return out.toString();
}
