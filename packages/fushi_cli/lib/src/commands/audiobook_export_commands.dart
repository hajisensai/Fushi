import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart' show OpParam;
import 'package:fushi_cli/src/ops/specs/audiobook_export_ops.dart';

/// `audiobook` 组里的导出命令（app 侧见
/// `fushi/lib/src/ops/ctl_audiobook_export_routes.dart`）。
const List<CtlCommandSpec> audiobookExportCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'export-m4b',
    summary: '把整本有声书导出成一个 M4B（章节、封面、字幕都封在里面）',
    usage: '<key> --out <文件.m4b>',
    configure: _configureM4b,
    op: AudiobookExportOps.m4b,
    call: _callM4b,
    render: renderAudiobookExportTask,
  ),
  CtlCommandSpec(
    name: 'export-srt',
    summary: '把有声书的字幕（转录出来的 / 制作的 / 导入的）导出成一个 SRT',
    usage: '<key> --out <文件.srt>',
    configure: _configureOut,
    op: AudiobookExportOps.srt,
    call: _callSrt,
    render: _renderSrt,
  ),
  CtlCommandSpec(
    name: 'export-transcript',
    summary: '把转完、还没挂到书上的转录结果导出成 SRT',
    usage: '(<音频文件…> | --job <任务 id>) --out <文件.srt>',
    configure: _configureTranscript,
    op: AudiobookExportOps.transcript,
    call: _callTranscript,
    render: _renderTranscript,
  ),
  CtlCommandSpec(
    name: 'cues',
    summary: '列出有声书的句子（序号给 clip 用）',
    usage: '<key>',
    configure: _configureCues,
    op: AudiobookExportOps.cues,
    call: _callCues,
    render: _renderCues,
  ),
  CtlCommandSpec(
    name: 'clip',
    summary: '把几句导出成片段视频（正文 + 逐句高亮；不给 --from 就是正在放的那句）',
    usage: '<key> --out <文件.mp4>',
    configure: _configureClip,
    op: AudiobookExportOps.clip,
    call: _callClip,
    render: renderAudiobookExportTask,
  ),
];

/// `tts` 组里的漫画片段导出。
const CtlCommandSpec mangaClipCommand = CtlCommandSpec(
  name: 'clip',
  summary: '把一句漫画台词导出成片段视频（那一页 + 那句的声音；不给 --line 就是正在放的那句）',
  usage: '<key> --out <文件.mp4>',
  configure: _configureMangaClip,
  op: AudiobookExportOps.mangaClip,
  call: _callMangaClip,
  render: renderAudiobookExportTask,
);

void _configureOut(ArgParser parser) => parser
  ..addOption('out', abbr: 'o', help: '写到哪个文件（没带扩展名自动补；目录要已存在）')
  ..addFlag('overwrite', negatable: false, help: '已有同名文件时替换它');

void _configureTask(ArgParser parser) {
  _configureOut(parser);
  parser.addFlag(
    'no-wait',
    negatable: false,
    help: '起了任务就返回（之后用 audiobook task <id> 查）',
  );
}

Map<String, String> _key(CtlCommandContext c) => <String, String>{
  AudiobookExportOps.key.name: c.positional(0, 'key').trim(),
};

Map<String, Object?> _out(CtlCommandContext c, OpParam param) {
  final String? out = c.option('out');
  if (out == null || out.trim().isEmpty) {
    throw const CtlUsageError('要给 --out <文件>');
  }
  return <String, Object?>{
    param.name: ctlAbsolutePath(out),
    if (c.flag('overwrite')) AudiobookExportOps.overwrite.name: true,
  };
}

Map<String, Object?> _wait(CtlCommandContext c) => <String, Object?>{
  if (!c.flag('no-wait')) AudiobookExportOps.wait.name: true,
};

void _configureM4b(ArgParser parser) {
  _configureTask(parser);
  parser
    ..addFlag(
      'reencode',
      negatable: false,
      help: '各音频文件不能直接拼接时，同意重新编码成 AAC（更慢、有损，不动原文件）',
    )
    ..addFlag(
      'aac',
      negatable: false,
      help: '一律转成 AAC，给只认 AAC 的播放器用（含 --reencode）',
    );
}

CtlOpCall _callM4b(CtlCommandContext c) => CtlOpCall(
  pathArgs: _key(c),
  args: <String, Object?>{
    ..._out(c, AudiobookExportOps.m4bOut),
    if (c.flag('reencode') || c.flag('aac'))
      AudiobookExportOps.reencode.name: true,
    if (c.flag('aac')) AudiobookExportOps.aacCompatibility.name: true,
    ..._wait(c),
  },
);

CtlOpCall _callSrt(CtlCommandContext c) =>
    CtlOpCall(pathArgs: _key(c), args: _out(c, AudiobookExportOps.srtOut));

void _configureTranscript(ArgParser parser) {
  _configureOut(parser);
  parser
    ..addOption('job', help: '转录任务 id（audiobook jobs 里的），用它的音频')
    ..addOption('language', help: '转录时选的语言（如 ja；缺省取最近转完的那份）');
}

CtlOpCall _callTranscript(CtlCommandContext c) {
  final String? job = c.option('job')?.trim();
  final String? language = c.option('language')?.trim();
  final List<String> audio = c.rest;
  if ((job == null || job.isEmpty) == audio.isEmpty) {
    throw const CtlUsageError('音频文件与 --job 恰给一样');
  }
  return CtlOpCall(
    args: <String, Object?>{
      if (audio.isEmpty)
        AudiobookExportOps.job.name: job
      else
        AudiobookExportOps.audio.name: <String>[
          for (final String path in audio) ctlAbsolutePath(path),
        ],
      if (language != null && language.isNotEmpty)
        AudiobookExportOps.language.name: language,
      ..._out(c, AudiobookExportOps.srtOut),
    },
  );
}

void _configureCues(ArgParser parser) => parser
  ..addOption('query', abbr: 'q', help: '只列含这段文字的句子')
  ..addOption('offset', help: '跳过前几条')
  ..addOption('limit', help: '最多几条（缺省 100，最多 1000）');

CtlOpCall _callCues(CtlCommandContext c) {
  final String? query = c.option('query');
  final int? offset = c.intOption('offset');
  final int? limit = c.intOption('limit');
  return CtlOpCall(
    pathArgs: _key(c),
    args: <String, Object?>{
      if (query != null && query.trim().isNotEmpty)
        AudiobookExportOps.query.name: query,
      if (offset != null) AudiobookExportOps.offset.name: offset,
      if (limit != null) AudiobookExportOps.limit.name: limit,
    },
  );
}

void _configureClip(ArgParser parser) {
  _configureTask(parser);
  parser
    ..addOption('from', help: '第一句的序号（audiobook cues 里的）')
    ..addOption('to', help: '最后一句的序号（含；缺省同 --from）');
}

CtlOpCall _callClip(CtlCommandContext c) {
  final int? from = c.intOption('from');
  final int? to = c.intOption('to');
  if (from == null && to != null) {
    throw const CtlUsageError('--to 要和 --from 一起给');
  }
  if (from != null && to != null && to < from) {
    throw const CtlUsageError('--to 不能小于 --from');
  }
  return CtlOpCall(
    pathArgs: _key(c),
    args: <String, Object?>{
      ..._out(c, AudiobookExportOps.clipOut),
      if (from != null) AudiobookExportOps.from.name: from,
      if (to != null) AudiobookExportOps.to.name: to,
      ..._wait(c),
    },
  );
}

void _configureMangaClip(ArgParser parser) {
  _configureTask(parser);
  parser.addOption('line', help: '行 id（tts page 里的）');
}

CtlOpCall _callMangaClip(CtlCommandContext c) {
  final String? line = c.option('line');
  return CtlOpCall(
    pathArgs: <String, String>{
      AudiobookExportOps.mangaKey.name: c.positional(0, 'key').trim(),
    },
    args: <String, Object?>{
      ..._out(c, AudiobookExportOps.clipOut),
      if (line != null && line.trim().isNotEmpty)
        AudiobookExportOps.lineId.name: line.trim(),
      ..._wait(c),
    },
  );
}

const Map<String, String> _statuses = <String, String>{
  'running': '进行中',
  'done': '完成',
  'failed': '失败',
  'cancelled': '已取消',
};

/// 导出结果那一行（`audiobook task` 看导出任务时也用它）。
String renderAudiobookExportResult(Map<Object?, Object?> result) =>
    '${result['path']}（${result['bytes']} 字节）';

/// 一个导出任务。
String renderAudiobookExportTask(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? result = data['result'];
  return <String>[
    '导出${_statuses['${data['status']}'] ?? data['status']}：${data['id']}'
        '${data['progress'] == null ? '' : ' ${data['progress']}%'}',
    if (result is Map) renderAudiobookExportResult(result),
    if (data['error'] != null) '错误：${data['error']}',
    if (data['status'] == 'running')
      '进度：audiobook task ${data['id']}；取消：audiobook task-cancel ${data['id']}',
  ].join('\n');
}

String _renderSrt(Object? data) => data is Map
    ? '${renderAudiobookExportResult(data)}，${data['cues']} 句'
    : renderCtlJson(data);

String _renderTranscript(Object? data) => data is Map
    ? '${renderAudiobookExportResult(data)}，语言 ${data['language']}'
    : renderCtlJson(data);

String _renderCues(Object? data) {
  if (data is! Map || data['cues'] is! List) return renderCtlJson(data);
  final List<Object?> cues = data['cues'] as List<Object?>;
  if (cues.isEmpty) return '（没有句子）';
  final Object? current = data['current'];
  return <String>[
    for (final Object? cue in cues)
      if (cue is Map)
        '${cue['index'] == current ? '▶' : ' '}${cue['index']}  '
            '#${cue['file']} ${_time(cue['startMs'])}-${_time(cue['endMs'])}  '
            '${cue['text']}',
    '共 ${data['total']} 句'
        '${data['total'] == cues.length ? '' : '，这里 ${cues.length} 句'}',
  ].join('\n');
}

String _time(Object? ms) {
  if (ms is! int) return '$ms';
  final Duration d = Duration(milliseconds: ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}'
      '.${(ms % 1000).toString().padLeft(3, '0')}';
}
