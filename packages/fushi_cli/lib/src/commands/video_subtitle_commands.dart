import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ops/specs/video_subtitle_transcript_ops.dart';

/// `fushi_cli video` 组里的「生成日语字幕」命令（app 侧路由见
/// `fushi/lib/src/ops/ctl_video_subtitle_routes.dart`）：与视频页
/// 面板、合集页「整季生成日语字幕」同一个 app 服务。提交后返回任务 id（不透明串），
/// `video job <id> --wait` 等结束、`video job-cancel <id>` 取消；AI 请求失败 /
/// 专名表校验没过时任务停下，处理后同一命令再跑一次即从缓存续。
const List<CtlCommandSpec> videoSubtitleCommands = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'subtitle-gen',
    summary:
        '给一个视频条目或整个合集生成日语 / 普通话字幕（<视频名>.ja.srt / .zh.srt，--language 选；缺省 AI 校对，--no-ai 只识别）；'
        '先用 sub-fill / sub-search 找现成的，找不到再生成',
    usage: '<bookUid> | --collection <id>',
    configure: _configureGen,
    build: _buildGen,
    aiEndpoints: <String>['POST /api/admin/video/subtitle-gen'],
    render: _renderGen,
  ),
  CtlCommandSpec(
    name: 'subtitle-glossary',
    summary:
        '查看作品专名表（日语 / 普通话各一张，--language 选）；--set <json 文件> 整表替换（改过的条目重新生成时保留）',
    usage: '<bookUid> | --collection <id>',
    configure: _configureGlossary,
    build: _buildGlossary,
    render: _renderGlossary,
  ),
  CtlCommandSpec(
    name: 'transcript',
    summary:
        '读字幕稿 / 语音转录稿 / 图形字幕识别稿给外部 AI 校对：逐行 id、时间、文字、候选、已有字幕的参考行与'
        '专名表（分页，--json 的输出改完 text 可直接给 transcript-set）',
    usage: '<bookUid> | --audiobook-job <id> | --id <transcriptId>',
    configure: _configureTranscript,
    op: VideoSubtitleTranscriptOps.read,
    call: _callTranscript,
    render: _renderTranscript,
  ),
  CtlCommandSpec(
    name: 'transcript-set',
    summary:
        '按行号写回校对后的文字（只改字，行数与时间不变；只写 Fushi 生成、没被改过的字幕，'
        '原稿留备份，可用 ai undo 撤销）',
    usage:
        '<bookUid> | --audiobook-job <id> | --id <transcriptId>  --file <json 文件>',
    configure: _configureTranscriptSet,
    op: VideoSubtitleTranscriptOps.write,
    call: _callTranscriptSet,
    render: _renderTranscriptSet,
  ),
];

const String _genPath = '/api/admin/video/subtitle-gen';
const String _glossaryPath = '/api/admin/video/subtitle-glossary';

const List<String> _segmenters = <String>['auto', 'moss', 'window'];
const List<String> _mossBackends = <String>['auto', 'cuda', 'vulkan', 'cpu'];
const List<String> _languages = <String>['ja', 'zh'];

void _addTargetOption(ArgParser parser) {
  parser.addOption(
    'collection',
    valueHelp: 'id',
    help: '整季：合集 id（collection ls 查）',
  );
}

/// `<bookUid>` 与 `--collection` 恰好给一个。
Map<String, Object?> _target(CtlCommandContext context) {
  final String? book = context.optionalPositional(0)?.trim();
  final String? collection = context.option('collection');
  if ((book == null) == (collection == null)) {
    throw const CtlUsageError('给一个 <bookUid>，或用 --collection <id> 指定整季');
  }
  if (collection != null) {
    final int? id = int.tryParse(collection);
    if (id == null || id <= 0) {
      throw CtlUsageError('--collection 必须是正整数：$collection');
    }
    return <String, Object?>{'collectionId': id};
  }
  return <String, Object?>{'bookUid': book};
}

// ── subtitle-gen ─────────────────────────────────────────────────────────

void _configureGen(ArgParser parser) {
  _addTargetOption(parser);
  parser
    ..addFlag(
      'ai',
      defaultsTo: true,
      help: 'AI 校对（--no-ai 只做识别 + 拆分 + 导出，不发任何 AI 请求）',
    )
    ..addOption(
      'segmenter',
      allowed: _segmenters,
      help: '分段方式（缺省取设置里的值）：auto 能用 MOSS 就用 / moss 强制 / window 滑窗',
    )
    ..addOption(
      'moss-backend',
      allowed: _mossBackends,
      help: 'MOSS 后端（缺省取设置里的值）',
    )
    ..addOption(
      'language',
      allowed: _languages,
      help: '音频语言：ja 日语（缺省）/ zh 普通话；输出 <视频名>.<语言>.srt',
    )
    ..addFlag(
      'regen-glossary',
      negatable: false,
      help: '资料没变也重新生成专名表（编辑过的条目保留）',
    )
    ..addFlag(
      'frames',
      defaultsTo: null,
      help: 'AI 校对附上视频画面（缺省取设置里的「参考画面」，只在提供商能收图时生效；--no-frames 不发）',
    )
    ..addFlag(
      'other-subtitles',
      defaultsTo: null,
      help: 'AI 校对对照其它语言的字幕（缺省取设置，默认开；--no-other-subtitles 不对照）',
    )
    ..addFlag(
      'glossary',
      defaultsTo: null,
      help: 'AI 校对按专名表统一人名术语（缺省取设置，默认开；--no-glossary 不用）',
    )
    ..addFlag(
      'consent-ai',
      negatable: false,
      help: '同意把 ASR 文本、已有字幕的台词、专名表与视频画面发给所选 AI 提供商（首次使用 AI 校对时需要一次）',
    )
    ..addFlag('wait', negatable: false, help: '等任务结束再返回（缺省提交即返回任务号）');
}

CtlRequestSpec _buildGen(CtlCommandContext context) {
  final String? segmenter = context.option('segmenter');
  final String? backend = context.option('moss-backend');
  final String? language = context.option('language');
  return CtlRequestSpec.post(
    _genPath,
    body: <String, Object?>{
      ..._target(context),
      'proofread': context.flag('ai'),
      if (segmenter != null) 'segmenter': segmenter,
      if (backend != null) 'mossBackend': backend,
      if (language != null) 'language': language,
      if (context.flag('regen-glossary')) 'regenerateGlossary': true,
      if (context.explicitFlag('frames') != null)
        'frames': context.explicitFlag('frames'),
      if (context.explicitFlag('other-subtitles') != null)
        'otherSubtitles': context.explicitFlag('other-subtitles'),
      if (context.explicitFlag('glossary') != null)
        'glossary': context.explicitFlag('glossary'),
      if (context.flag('consent-ai')) 'consentAi': true,
      if (context.flag('wait')) 'wait': true,
    },
  );
}

String _renderGen(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final List<String> lines = <String>[
    '${data['id']} ${data['status']}  ${data['title'] ?? ''}'
        '（${data['episodes'] ?? '?'} 集）',
  ];
  if (data['scrapeHint'] == true) {
    lines.add('提示：这部作品还没刮削，专名表只能凭标题推断，建议先 video scrape');
  }
  final Object? result = data['result'];
  if (result is Map) {
    final Object? episodes = result['episodes'];
    if (episodes is List) {
      for (final Object? e in episodes) {
        if (e is! Map) continue;
        lines.add(
          '  ${e['status']}  ${e['output'] ?? e['videoPath']}'
          '${e['reason'] == null ? '' : '（${e['reason']}）'}',
        );
      }
    }
    final Object? usage = result['usage'];
    if (usage is Map) {
      lines.add(
        'AI 用量：${usage['calls']} 次请求，输入 ${usage['input']} + 缓存读 '
        '${usage['cacheRead']} + 缓存写 ${usage['cacheWrite']}，输出 ${usage['output']} token'
        '${(usage['callsWithoutUsage'] as num? ?? 0) > 0 ? '；${usage['callsWithoutUsage']} 次未报用量' : ''}',
      );
    }
  } else if (data['status'] == 'running') {
    lines.add(
      '（fushi_cli video job ${data['id']} --wait 等结束，video job-cancel ${data['id']} 取消）',
    );
  }
  return lines.join('\n');
}

// ── subtitle-glossary ────────────────────────────────────────────────────

void _configureGlossary(ArgParser parser) {
  _addTargetOption(parser);
  parser
    ..addOption(
      'language',
      allowed: _languages,
      help: '哪种语言的表：ja 日语（缺省）/ zh 普通话',
    )
    ..addOption(
      'set',
      valueHelp: 'json 文件',
      help:
          '用文件整表替换：条目数组 [{ja, reading, kind, misrecognitions, note}]，'
          '或 subtitle-glossary --json 的输出（取其 entries）',
    );
}

/// 读 `--set` 的文件：条目数组，或带 `entries` 的对象。
List<Object?> _readEntries(String path) {
  final File file = File(ctlAbsolutePath(path));
  if (!file.existsSync()) throw CtlUsageError('文件不存在：$path');
  final Object? decoded;
  try {
    decoded = jsonDecode(file.readAsStringSync());
  } on FormatException catch (e) {
    throw CtlUsageError('不是合法的 JSON：$path（${e.message}）');
  }
  final Object? entries = decoded is Map ? decoded['entries'] : decoded;
  if (entries is! List) {
    throw CtlUsageError('JSON 必须是条目数组，或带 entries 数组的对象：$path');
  }
  for (final Object? e in entries) {
    if (e is! Map || e['ja'] is! String || (e['ja'] as String).trim().isEmpty) {
      throw CtlUsageError('每个条目都必须是带非空 ja 的对象：$path');
    }
  }
  return entries;
}

CtlRequestSpec _buildGlossary(CtlCommandContext context) {
  final Map<String, Object?> target = <String, Object?>{
    ..._target(context),
    if (context.option('language') case final String language)
      'language': language,
  };
  final String? set = context.option('set');
  if (set == null) {
    return CtlRequestSpec.get(
      _glossaryPath,
      query: <String, String>{
        for (final MapEntry<String, Object?> e in target.entries)
          e.key: '${e.value}',
      },
    );
  }
  return CtlRequestSpec.put(
    _glossaryPath,
    body: <String, Object?>{...target, 'entries': _readEntries(set)},
  );
}

String _renderGlossary(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String header =
      '${data['japaneseTitle'] ?? data['title']}  ${data['workKey']}'
      '${data['hasScrapedData'] == true ? '' : '（未刮削）'}';
  final Object? entries = data['entries'];
  final List<Map<String, Object?>> rows = <Map<String, Object?>>[
    if (entries is List)
      for (final Object? e in entries)
        if (e is Map)
          <String, Object?>{
            'ja': e['ja'],
            'reading': e['reading'],
            'kind': e['kind'],
            'misrecognitions': e['misrecognitions'],
            'note': e['note'],
            'edited': e['userEdited'] == true ? '✓' : '',
          },
  ];
  return '$header\n${renderCtlTable(rows, const <(String, String)>[('正式写法', 'ja'), ('读音', 'reading'), ('类别', 'kind'), ('误写', 'misrecognitions'), ('说明', 'note'), ('已编辑', 'edited')], empty: '（专名表为空：第一次 AI 校对时生成，或用 --set 手填）')}';
}

// ── transcript ───────────────────────────────────────────────────────────

void _addTranscriptTarget(ArgParser parser) => parser
  ..addOption(
    'audiobook-job',
    valueHelp: 'id',
    help: '有声书转录任务产出的转录稿（audiobook jobs 查）',
  )
  ..addOption(
    'id',
    valueHelp: 'transcriptId',
    help:
        '语音转录稿 / 图形字幕识别稿的 id（transcript --json 输出或 sub-ocr 任务结果里的 '
        'transcriptId）',
  )
  ..addOption('episode', valueHelp: 'n', help: '条目有多集时第几集（从 1 起）')
  ..addOption(
    'language',
    allowed: _languages,
    help: '哪种语言的字幕稿：ja 日语（缺省）/ zh 普通话；转录稿不看它',
  );

/// 三种目标恰好给一个。
Map<String, Object?> _transcriptTarget(CtlCommandContext c) {
  final String? book = c.optionalPositional(0)?.trim();
  final String? job = c.option('audiobook-job');
  final String? id = c.option('id');
  if (<String?>[book, job, id].nonNulls.length != 1) {
    throw const CtlUsageError('<bookUid>、--audiobook-job、--id 必须且只能给一个');
  }
  return <String, Object?>{
    VideoSubtitleTranscriptOps.bookUid.name: book,
    VideoSubtitleTranscriptOps.audiobookJobId.name: job,
    VideoSubtitleTranscriptOps.transcriptId.name: id,
    VideoSubtitleTranscriptOps.episode.name: c.intOptionFor(
      'episode',
      VideoSubtitleTranscriptOps.episode,
    ),
    VideoSubtitleTranscriptOps.language.name: c.option('language'),
  }..removeWhere((String _, Object? value) => value == null);
}

void _configureTranscript(ArgParser parser) {
  _addTranscriptTarget(parser);
  parser
    ..addOption(
      'offset',
      valueHelp: 'n',
      help: '从第几行起（缺省 0，翻页用上一页的 nextOffset）',
    )
    ..addOption(
      'limit',
      valueHelp: 'n',
      help:
          '一页几行（缺省 ${VideoSubtitleTranscriptOps.defaultLimit}，'
          '最多 ${VideoSubtitleTranscriptOps.maxLimit}）',
    );
}

CtlOpCall _callTranscript(CtlCommandContext c) => CtlOpCall(
  args: <String, Object?>{
    ..._transcriptTarget(c),
    VideoSubtitleTranscriptOps.offset.name: c.intOptionFor(
      'offset',
      VideoSubtitleTranscriptOps.offset,
    ),
    VideoSubtitleTranscriptOps.limit.name: c.intOptionFor(
      'limit',
      VideoSubtitleTranscriptOps.limit,
    ),
  },
);

String _transcriptTime(Object? ms) {
  final int value = ms is num ? ms.toInt() : 0;
  final String minutes = '${value ~/ 60000}'.padLeft(2, '0');
  final String seconds = ((value % 60000) / 1000)
      .toStringAsFixed(2)
      .padLeft(5, '0');
  return '$minutes:$seconds';
}

String _renderTranscript(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? lines = data['lines'];
  final List<String> out = <String>[
    '${data['title'] ?? data['transcriptId']}  ${data['subtitle']}',
    'revision ${data['revision']}  共 ${data['total']} 行'
        '${data['notWritable'] == null ? '' : '（现在不能写回：${data['notWritable']}）'}',
    if (lines is List)
      for (final Object? l in lines)
        if (l is Map) ...<String>[
          '${l['id']}\t${l['rev']}\t[${_transcriptTime(l['startMs'])}] ${l['text']}',
          if (l['alternatives'] case final List<Object?> alternatives)
            for (final Object? a in alternatives) '\t  候选: $a',
          if (l['references'] case final List<Object?> references)
            for (final Object? r in references)
              if (r is Map) '\t  参考(${r['language'] ?? '?'}): ${r['text']}',
          if (l['suspects'] case final List<Object?> suspects)
            '\t  疑似: ${suspects.join('、')}',
        ],
    if (data['nextOffset'] case final Object next) '下一页：--offset $next',
  ];
  return out.join('\n');
}

// ── transcript-set ───────────────────────────────────────────────────────

void _configureTranscriptSet(ArgParser parser) {
  _addTranscriptTarget(parser);
  parser
    ..addOption(
      'file',
      valueHelp: 'json 文件',
      help:
          '改后的行：[{id, text, rev}] 数组，或带 lines 的对象（改过 text 的 transcript '
          '--json 输出可直接用，revision 也从里面取）。rev 用读到的那个；读取之后被人改过的行'
          '不会被盖掉，单独退回来',
    )
    ..addOption('revision', help: '读取时给的 revision（文件里已有就不用给）')
    ..addFlag('dry-run', negatable: false, help: '只检查哪些行会被采用，不写');
}

CtlOpCall _callTranscriptSet(CtlCommandContext c) {
  final String? path = c.option('file');
  if (path == null) throw const CtlUsageError('缺少 --file <json 文件>');
  final File file = File(ctlAbsolutePath(path));
  if (!file.existsSync()) throw CtlUsageError('文件不存在：$path');
  final Object? decoded;
  try {
    decoded = jsonDecode(file.readAsStringSync());
  } on FormatException catch (e) {
    throw CtlUsageError('不是合法的 JSON：$path（${e.message}）');
  }
  final Object? lines = decoded is Map ? decoded['lines'] : decoded;
  if (lines is! List || lines.isEmpty) {
    throw CtlUsageError('JSON 必须是非空的行数组，或带 lines 数组的对象：$path');
  }
  final Object? revision =
      c.option('revision') ?? (decoded is Map ? decoded['revision'] : null);
  if (revision is! String || revision.trim().isEmpty) {
    throw const CtlUsageError('缺少 --revision（transcript 输出里的 revision）');
  }
  return CtlOpCall(
    // 经操作目录执行，留下撤销记录。
    recordUndo: !c.flag('dry-run'),
    args: <String, Object?>{
      ..._transcriptTarget(c),
      VideoSubtitleTranscriptOps.revision.name: revision,
      VideoSubtitleTranscriptOps.lines.name: <Object?>[
        for (final Object? line in lines)
          switch (line) {
            {
              'id': final int id,
              'text': final String text,
              'rev': final String rev,
            } =>
              <String, Object?>{'id': id, 'text': text, 'rev': rev},
            _ => throw CtlUsageError('每一行都要有整数 id、字符串 text 和读取时给的 rev：$path'),
          },
      ],
      if (c.flag('dry-run')) VideoSubtitleTranscriptOps.dryRun.name: true,
    },
  );
}

String _renderTranscriptSet(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? changes = data['changes'];
  final Object? rejected = data['rejected'];
  return <String>[
    '${data['dryRun'] == true ? '会改' : '改了'} ${data['changed']} 行，'
        '${data['unchanged']} 行没有变化'
        '${rejected is List && rejected.isNotEmpty ? '，${rejected.length} 行没采用' : ''}',
    if (changes is List)
      for (final Object? c in changes)
        if (c is Map) '  ${c['id']}: ${c['before']} -> ${c['after']}',
    if (rejected is List)
      for (final Object? r in rejected)
        if (r is Map)
          '  没采用 ${r['id']}: ${r['reason']}'
              '${r['text'] == null ? '' : '（现在是「${r['text']}」，rev ${r['rev']}）'}',
    if (data['written'] case final List<Object?> written)
      for (final Object? path in written) '写入 $path',
  ].join('\n');
}
