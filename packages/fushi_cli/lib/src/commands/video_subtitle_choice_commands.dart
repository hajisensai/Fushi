import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/video_subtitle_choice_ops.dart';

/// `fushi_cli video sub-choices` / `sub-ask` / `sub-check`：用户对配字幕的固定选项、在 Fushi
/// 窗口里问用户、核对字幕。声明在 [VideoSubtitleChoiceOps]。
const List<CtlCommandSpec> videoSubtitleChoiceCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'sub-choices',
    summary: '看用户长期固定的字幕选项：优先格式、找不到时怎么办',
    op: VideoSubtitleChoiceOps.read,
    call: _callRead,
    render: renderSubtitleChoices,
  ),
  CtlCommandSpec(
    name: 'sub-ask',
    summary: '在 Fushi 窗口里问用户：format = 优先哪种格式，missing = 找不到现成字幕怎么办（最多等 2 分钟）',
    usage: 'format | missing <bookUid> [<bookUid> …]',
    op: VideoSubtitleChoiceOps.ask,
    call: _callAsk,
    render: renderSubtitleAnswer,
  ),
  CtlCommandSpec(
    name: 'sub-skip-search',
    summary: '绕过「先找现成的字幕」：点名的视频直接允许识别。只在用户明确说不用找时用',
    usage: '<bookUid> [<bookUid> …]',
    op: VideoSubtitleChoiceOps.skipSearch,
    call: _callSkip,
    render: renderSubtitleSkip,
  ),
  CtlCommandSpec(
    name: 'sub-check',
    summary: '核对字幕：时间轴整体偏移、大段没有字幕的地方、哪几集没有字幕（单个视频才比对声音）',
    usage: '<bookUid> | --collection <id>',
    configure: _configureCheck,
    op: VideoSubtitleChoiceOps.check,
    call: _callCheck,
    render: renderSubtitleCheck,
  ),
];

CtlOpCall _callRead(CtlCommandContext c) => const CtlOpCall();

CtlOpCall _callAsk(CtlCommandContext c) {
  final String question = c.positional(0, 'format | missing');
  final List<String> uids = c.rest.skip(1).toList();
  return CtlOpCall(
    args: <String, Object?>{
      VideoSubtitleChoiceOps.question.name: question,
      if (uids.isNotEmpty) VideoSubtitleChoiceOps.bookUids.name: uids,
    },
  );
}

CtlOpCall _callSkip(CtlCommandContext c) {
  if (c.rest.isEmpty) throw const CtlUsageError('要给 <bookUid>（可以多个）');
  return CtlOpCall(
    args: <String, Object?>{
      VideoSubtitleChoiceOps.skipBookUids.name: c.rest.toList(),
    },
  );
}

String renderSubtitleSkip(Object? data) => data is Map
    ? '这 ${data['count']} 个视频可以不先找字幕、直接识别（到 Fushi 关闭为止）'
    : renderCtlJson(data);

void _configureCheck(ArgParser parser) {
  parser
    ..addOption('collection', valueHelp: 'id', help: '核对整个合集（不比对声音）')
    ..addOption('lang', valueHelp: 'ja', help: '只看这种语言的字幕');
}

CtlOpCall _callCheck(CtlCommandContext c) {
  final String? collection = c.option('collection');
  final String? lang = c.option('lang');
  final int? id = collection == null ? null : int.tryParse(collection);
  if (collection != null && id == null) {
    throw CtlUsageError('--collection 必须是合集 id：$collection');
  }
  return CtlOpCall(
    args: <String, Object?>{
      if (id != null)
        VideoSubtitleChoiceOps.collectionId.name: id
      else
        VideoSubtitleChoiceOps.bookUid.name: c.positional(0, 'bookUid'),
      if (lang != null) VideoSubtitleChoiceOps.language.name: lang,
    },
  );
}

const Map<String, String> _formatLabels = <String, String>{
  'any': '不挑格式',
  'ass': 'ASS 优先',
  'srt': 'SRT 优先',
};
const Map<String, String> _missingLabels = <String, String>{
  'recognize': '识别',
  'leave': '先空着',
};

String renderSubtitleChoices(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return '优先格式：${_formatLabels[data['format']] ?? '没固定，每次问'}\n'
      '找不到时：${_missingLabels[data['missing']] ?? '没固定，每次问'}';
}

String renderSubtitleAnswer(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? choice = data['choice'];
  final String label =
      _formatLabels[choice] ?? _missingLabels[choice] ?? '$choice';
  return data['permanent'] == true ? '用户固定选：$label' : '用户这次选：$label';
}

String _clock(Object? ms) {
  if (ms is! int) return '?';
  final Duration d = Duration(milliseconds: ms);
  String two(int n) => n.toString().padLeft(2, '0');
  final String tail = '${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  return d.inHours == 0 ? tail : '${d.inHours}:$tail';
}

String renderSubtitleCheck(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? videos = data['videos'];
  final List<String> lines = <String>[
    '共 ${data['total']} 个视频，${data['withSubtitle']} 个有字幕',
  ];
  for (final Object? v in videos is List ? videos : const <Object?>[]) {
    if (v is! Map) continue;
    lines.add('\n${v['title']}');
    if (v['status'] != 'ok') {
      lines.add('  ${_statusLabels[v['status']] ?? v['status']}');
      continue;
    }
    lines.add(
      '  ${v['file']}：${v['lines']} 句，'
      '${_clock(v['firstMs'])} - ${_clock(v['lastMs'])}'
      '${v['videoMs'] == null ? '' : '，视频长 ${_clock(v['videoMs'])}'}',
    );
    if (v['problem'] != null) lines.add('  问题：${v['problem']}');
    final Object? gaps = v['gaps'];
    if (gaps is List && gaps.isNotEmpty) {
      lines.add(
        '  没有字幕的时段：${gaps.whereType<Map<Object?, Object?>>().map((Map<Object?, Object?> g) => '${_clock(g['startMs'])}-${_clock(g['endMs'])}').join('、')}',
      );
    }
    final Object? timing = v['timing'];
    if (timing is Map) {
      lines.add(switch (timing['verdict']) {
        'aligned' => '  时间轴：整体对得上（偏 ${timing['offsetMs']} 毫秒）',
        'shifted' => '  时间轴：整体偏了，要移 ${timing['offsetMs']} 毫秒',
        'drifts' =>
          '  时间轴：前后偏移不一样（前半 ${timing['firstHalfMs']}、'
              '后半 ${timing['secondHalfMs']} 毫秒），可能不是这个版本',
        _ => '  时间轴：测不出来，要打开视频看',
      });
    }
  }
  return lines.join('\n');
}

const Map<String, String> _statusLabels = <String, String>{
  'missing': '没有字幕',
  'embedded': '用的是视频自带的字幕轨，没有单独核对',
  'unreadable': '字幕文件读不出来',
  'unavailable': '视频文件不在本机',
};
