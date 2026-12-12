import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/tts_studio_ops.dart';

/// `fushi_cli tts-studio …`：有声书制作台（小说 EPUB 的 TTS 有声书；app 侧见
/// `fushi/lib/src/ops/ctl_tts_studio_routes.dart`）。条目键用 `book:<bookKey>`（见
/// library ls）。漫画有声是 `fushi_cli tts …`。
///
/// `render` 要 `--yes`：在线声音会按句请求服务商（可能计费）；做完时制作出来的有声书
/// 按章合并（只换这次做的章），导入的有声书整本被替换。
const List<CtlCommandGroup> ttsStudioCommandGroups = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'tts-studio',
    summary: '有声书制作台（小说 TTS）：章节 / 声音 / 发起制作 / 取消 / 重试 / 未配音的句子',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'voices',
        summary: '可用于制作的声音（声音预设 + 声音包）：是否在线服务、现在能不能用',
        op: TtsStudioOps.voices,
        call: _callVoices,
        render: _renderVoices,
      ),
      CtlCommandSpec(
        name: 'book',
        summary: '一本书在制作台里的样子：章节（编号 / 句数 / 字数）、默认声音与选项、是否已有有声书',
        usage: '<key>',
        op: TtsStudioOps.overview,
        call: _callKey,
        render: _renderBook,
      ),
      CtlCommandSpec(
        name: 'status',
        summary: '这本书最近一次制作任务的状态与未配音句数',
        usage: '<key>',
        op: TtsStudioOps.status,
        call: _callKey,
        render: _renderStatus,
      ),
      CtlCommandSpec(
        name: 'unvoiced',
        summary: '没配上音的句子（成品里是占位静音）',
        usage: '<key>',
        configure: _configureUnvoiced,
        op: TtsStudioOps.unvoiced,
        call: _callUnvoiced,
        render: _renderUnvoiced,
      ),
      CtlCommandSpec(
        name: 'render',
        summary:
            '发起制作（与制作台「开始」同一套校验；在线声音可能计费；做完换掉所做章的音频，'
            '导入的有声书整本替换；需 --yes）',
        usage: '<key>',
        configure: _configureRender,
        op: TtsStudioOps.render,
        call: _callRender,
        render: _renderJob,
      ),
      CtlCommandSpec(
        name: 'cancel',
        summary: '取消排队 / 在跑的制作任务（已编码的章保留，重试时接着做）',
        usage: '<key>',
        op: TtsStudioOps.cancel,
        call: _callKey,
        render: _renderJob,
      ),
      CtlCommandSpec(
        name: 'retry',
        summary: '重试失败 / 已取消的制作任务（从停下处接着做，同一声音与选项）',
        usage: '<key>',
        op: TtsStudioOps.retry,
        call: _callKey,
        render: _renderJob,
      ),
    ],
  ),
];

CtlOpCall _callVoices(CtlCommandContext c) => const CtlOpCall();

Map<String, String> _key(CtlCommandContext c) => <String, String>{
  TtsStudioOps.key.name: c.positional(0, 'key').trim(),
};

CtlOpCall _callKey(CtlCommandContext c) => CtlOpCall(pathArgs: _key(c));

void _configureUnvoiced(ArgParser parser) => parser
  ..addOption('offset', help: '跳过前几句（翻页）')
  ..addOption(
    'limit',
    help:
        '每页几句（默认 ${TtsStudioOps.unvoicedDefaultLimit}，'
        '最多 ${TtsStudioOps.unvoicedMaxLimit}）',
  );

CtlOpCall _callUnvoiced(CtlCommandContext c) => CtlOpCall(
  pathArgs: _key(c),
  args: <String, Object?>{
    TtsStudioOps.unvoicedOffset.name: c.intOptionFor(
      'offset',
      TtsStudioOps.unvoicedOffset,
    ),
    TtsStudioOps.unvoicedLimit.name: c.intOptionFor(
      'limit',
      TtsStudioOps.unvoicedLimit,
    ),
  },
);

void _configureRender(ArgParser parser) => parser
  ..addOption(
    'sections',
    help:
        '只做这些章（tts-studio book 列出的编号，逗号分隔）；不给 = 制作台默认（已有制作的章时只做还没有音频的章，否则全部章）',
  )
  ..addOption(
    'voice',
    help: '默认声音 id（tts-studio voices；不给 = tts-studio book 显示的默认）',
  )
  ..addFlag('verify', defaultsTo: null, help: '做完用本机语音识别校对（不给 = 能用时开）')
  ..addOption(
    'pause',
    allowed: TtsStudioOps.pausePresets,
    help: '停顿风格（不给 = 沿用上次）',
  )
  ..addFlag('loudness', defaultsTo: null, help: '编码时做响度归一化（不给 = 沿用上次）')
  ..addOption('online-concurrency', help: '在线声音同时请求数：1 / 2 / 4（不给 = 沿用上次）')
  ..addOption(
    'sentence-gap-ms',
    help: '在线声音每个请求后等多少毫秒（0..${TtsStudioOps.maxSentenceGapMs}）',
  )
  ..addOption(
    'on-rate-limit',
    allowed: TtsStudioOps.rateLimitActions,
    help: '在线声音被限流（429）时：waitRetry 等一等接着做 / pause 停下任务',
  )
  ..addFlag(
    'yes',
    abbr: 'y',
    negatable: false,
    help: '确认发起（在线声音可能计费；做完换掉所做章的音频，导入的有声书整本替换）',
  );

CtlOpCall _callRender(CtlCommandContext c) {
  final List<String> sections = <String>[
    for (final String part in (c.option('sections') ?? '').split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];
  for (final String s in sections) {
    if (int.tryParse(s) == null) {
      throw CtlUsageError('--sections 应为逗号分隔的章编号，收到「$s」');
    }
  }
  return CtlOpCall(
    pathArgs: _key(c),
    args: <String, Object?>{
      if (sections.isNotEmpty) TtsStudioOps.sections.name: sections,
      TtsStudioOps.voice.name: c.option('voice'),
      TtsStudioOps.verify.name: c.explicitFlag('verify'),
      TtsStudioOps.pause.name: c.option('pause'),
      TtsStudioOps.loudness.name: c.explicitFlag('loudness'),
      TtsStudioOps.onlineConcurrency.name: c.intOptionFor(
        'online-concurrency',
        TtsStudioOps.onlineConcurrency,
      ),
      TtsStudioOps.sentenceGapMs.name: c.intOptionFor(
        'sentence-gap-ms',
        TtsStudioOps.sentenceGapMs,
      ),
      TtsStudioOps.onRateLimit.name: c.option('on-rate-limit'),
      if (c.flag('yes')) TtsStudioOps.confirm.name: true,
    },
  );
}

String _renderVoices(Object? data) => renderCtlTable(
  data,
  const <(String, String)>[
    ('id', 'id'),
    ('名称', 'name'),
    ('引擎', 'provider'),
    ('在线', 'online'),
    ('可用', 'usable'),
  ],
  listKey: 'voices',
  empty: '没有可用于制作的声音（先在朗读设置里添加）',
);

String _job(Object? job) {
  if (job is! Map) return '无';
  final Object? error = job['error'];
  final Object? unvoiced = job['unvoiced'];
  return '${job['status']}'
      '${job['phase'] == null ? '' : '（${job['phase']}）'} '
      '${job['done']}/${job['total']}'
      '${error == null ? '' : '：$error'}'
      '${unvoiced == null ? '' : '，未配音 $unvoiced 句'}';
}

String _renderJob(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return '制作任务：${_job(data['job'])}';
}

String _renderStatus(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return '制作任务：${_job(data['job'])}\n未配音：${data['unvoiced']} 句';
}

String _renderBook(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? defaults = data['defaults'];
  final List<Object?> online = data['onlineVoices'] is List
      ? data['onlineVoices']! as List<Object?>
      : const <Object?>[];
  final StringBuffer out = StringBuffer('${data['title']}（${data['key']}）\n');
  out.writeln(switch (data['audiobook']) {
    'generated' => '已有制作的有声书：只换这次做的章，其余章保留',
    'imported' => '已有导入的有声书：制作完成后整本被替换',
    _ => '还没有有声书',
  });
  final Object? defaultSections = data['defaultSections'];
  if (defaultSections is List) {
    out.writeln(
      '不给 --sections 时做：'
      '${defaultSections.isEmpty ? '无（每章都有音频）' : defaultSections.join(',')}',
    );
  }
  if (defaults is Map) {
    out.writeln(
      '默认声音：${defaults['voice'] ?? '无'}；停顿 ${defaults['pause']}；'
      '响度归一化 ${defaults['loudness'] == true ? '开' : '关'}；'
      '校对 ${defaults['verify'] == true ? '开' : '关'}',
    );
  }
  if (online.isNotEmpty) out.writeln('会用到的在线声音：${online.join('、')}');
  out.writeln('未配音：${data['unvoiced']} 句；最近任务：${_job(data['job'])}');
  out.write(
    renderCtlTable(data['chapters'], const <(String, String)>[
      ('编号', 'section'),
      ('章', 'label'),
      ('句', 'sentences'),
      ('字', 'chars'),
      ('有音频', 'hasAudio'),
    ], empty: '没有可朗读的正文'),
  );
  return out.toString();
}

String _renderUnvoiced(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String table = renderCtlTable(
    data,
    const <(String, String)>[
      ('id', 'lineId'),
      ('失败码', 'code'),
      ('次数', 'attempts'),
      ('文字', 'text'),
    ],
    listKey: 'lines',
    empty: '没有未配音的句子',
  );
  final Object? next = data['nextOffset'];
  return '共 ${data['total']} 句\n$table'
      '${next == null ? '' : '\n下一页：--offset $next'}';
}
