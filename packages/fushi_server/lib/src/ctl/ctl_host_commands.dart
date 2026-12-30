part of 'ctl_commands.dart';

/// 互联路径去掉 /api/ 前缀后，通过 admin 代理或直连 host 调用。
const String kHostProxy = kAdminHostProxyRoot;

const List<CtlCommandGroup> _hostCommands = <CtlCommandGroup>[
  CtlCommandGroup(
    name: 'books',
    summary: '互联图书',
    summaryEn: 'Host books',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出图书',
        summaryEn: 'List books',
        usage: '[--grep s]',
        fixed: CtlRequestSpec.get('$kHostProxy/library/books'),
        write: _renderHostRows,
      ),
      CtlCommandSpec(
        name: 'progress',
        summary: '读取或写入阅读进度',
        summaryEn: 'Read or update reading progress',
        usage: "<bookKey> [--set '<json>']",
        build: _bookProgress,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'videos',
    summary: '互联视频',
    summaryEn: 'Host videos',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出视频',
        summaryEn: 'List videos',
        usage: '[--grep s]',
        fixed: CtlRequestSpec.get('$kHostProxy/library/videos'),
        write: _renderHostRows,
      ),
      CtlCommandSpec(
        name: 'rm',
        summary: '移除视频',
        summaryEn: 'Remove a video',
        usage: '<id> --yes',
        build: _videoRemove,
      ),
      CtlCommandSpec(
        name: 'position',
        summary: '读取或写入播放位置',
        summaryEn: 'Read or set video position',
        usage: "<id> [--set '<json>']",
        build: _videoPosition,
      ),
      CtlCommandSpec(
        name: 'playback',
        summary: '读取或写入播放设置',
        summaryEn: 'Read or set playback settings',
        usage: "<id> [--set '<json>']",
        build: _videoPlayback,
      ),
      CtlCommandSpec(
        name: 'subtitle clear',
        summary: '清除字幕',
        summaryEn: 'Clear subtitles',
        usage: '<id> [--which primary|secondary|all] [--all-sidecars]',
        build: _videoClear,
        // 只清选择，外挂字幕改名备份，不删文件。
        deletion: CtlDeletion.recoverable,
      ),
      CtlCommandSpec(
        name: 'subtitle backfill',
        summary: '补全字幕',
        summaryEn: 'Backfill subtitles',
        usage: '<id> [--lang ja]',
        build: _videoBackfill,
        aiEndpoints: <String>[kHostAiBackfill],
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'audiobooks',
    summary: '互联有声书',
    summaryEn: 'Host audiobooks',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出有声书',
        summaryEn: 'List audiobooks',
        fixed: CtlRequestSpec.get('$kHostProxy/library/audiobooks'),
        write: _renderHostRows,
      ),
      CtlCommandSpec(
        name: 'position',
        summary: '读取或写入播放位置',
        summaryEn: 'Read or set audiobook position',
        usage: "<key> [--set '<json>']",
        build: _audioPosition,
      ),
      CtlCommandSpec(
        name: 'delay',
        summary: '读取或写入延迟',
        summaryEn: 'Read or set audiobook delay',
        usage: "<key> [--set '<json>']",
        build: _audioDelay,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'manga',
    summary: '互联漫画',
    summaryEn: 'Host manga',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'manifest',
        summary: '读取漫画清单',
        summaryEn: 'Read the manga manifest',
        usage: '<bookKey>',
        build: _mangaManifest,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'dict',
    summary: '互联词典',
    summaryEn: 'Host dictionaries',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '列出词典',
        summaryEn: 'List dictionaries',
        fixed: CtlRequestSpec.get('$kHostProxy/library/dictionaries'),
        write: _renderHostRows,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'metadata',
    summary: '互联元数据',
    summaryEn: 'Host metadata',
    defaultCommand: 'ls',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'ls',
        summary: '查看元数据',
        summaryEn: 'Show metadata',
        fixed: CtlRequestSpec.get('$kHostProxy/library/metadata'),
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'scrape',
    summary: '刮削',
    summaryEn: 'Scraping',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'search',
        summary: '搜索候选，合集用 --collection <名> --collection-type <类型> 代替 bookUid',
        summaryEn:
            'Search candidates, replacing bookUid with --collection <name> --collection-type <type> for collections',
        usage: '<bookUid> -q <词>',
        usageEn: '<bookUid> -q <term>',
        build: _search,
        write: _renderCandidates,
      ),
      CtlCommandSpec(
        name: 'identify',
        summary: '确认作品身份',
        summaryEn: 'Identify a work',
        usage:
            '<bookUid> --provider anidb|mal|tmdb|bangumi --external-id <id> [--media-kind tv|movie] [--episode-group g]',
        build: _identify,
      ),
      CtlCommandSpec(
        name: 'episode-groups',
        summary: '列出分集排序',
        summaryEn: 'List episode groups',
        usage: '<bookUid>',
        build: _episodeGroups,
      ),
      CtlCommandSpec(
        name: 'episode-group',
        summary: '指定分集排序',
        summaryEn: 'Set the episode group',
        usage: '<bookUid> --episode-group <g>',
        build: _episodeGroup,
      ),
      CtlCommandSpec(
        name: 'pending',
        summary: '列出待确认作品',
        summaryEn: 'List pending works',
        op: ServerOps.scrapePending,
        call: _noArgs,
        write: _renderWorks,
      ),
      CtlCommandSpec(
        name: 'sweep',
        summary: '补刮从未识别的作品',
        summaryEn: 'Scrape previously unidentified works',
        op: ServerOps.scrapeSweep,
        call: _noArgs,
      ),
      CtlCommandSpec(
        name: 'ai-identify',
        summary: '用 AI 识别待确认作品',
        summaryEn: 'Use AI to identify a pending work',
        usage: '<pending id>',
        op: ServerOps.scrapeAiIdentify,
        call: _aiIdentify,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'activity',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '查看活动',
        summaryEn: 'Show activity',
        fixed: CtlRequestSpec.get('$kHostProxy/library/activity'),
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'collections',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '查看合集',
        summaryEn: 'Show collections',
        fixed: CtlRequestSpec.get('$kHostProxy/library/collections'),
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'tags',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '查看标签',
        summaryEn: 'Show tags',
        fixed: CtlRequestSpec.get('$kHostProxy/library/tags'),
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'tombstones',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '查看删除记录',
        summaryEn: 'Show tombstones',
        fixed: CtlRequestSpec.get('$kHostProxy/tombstones'),
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'assistant',
    summary: '助手会话',
    summaryEn: 'Assistant sessions',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: 'start',
        summary: '启动会话',
        summaryEn: 'Start a session',
        usage: '--feature <f> [--locale <locale>]',
        build: _assistantStart,
        aiEndpoints: <String>[kHostAiAssistantOpen],
      ),
      CtlCommandSpec(
        name: 'show',
        summary: '查看会话',
        summaryEn: 'Show a session',
        usage: '<id> [--after n] [--wait]',
        build: _assistantShow,
      ),
      CtlCommandSpec(
        name: 'act',
        summary: '执行动作',
        summaryEn: 'Act on a session',
        usage: "<id> '<json>'",
        build: _assistantAct,
        aiEndpoints: <String>[kHostAiAssistantAct],
      ),
      CtlCommandSpec(
        name: 'stop',
        summary: '结束会话',
        summaryEn: 'Stop a session',
        usage: '<id>',
        build: _assistantStop,
        // 结束会话，不删用户数据。
        deletion: CtlDeletion.recoverable,
      ),
    ],
  ),
  CtlCommandGroup(
    name: 'host',
    commands: <CtlCommandSpec>[
      CtlCommandSpec(
        name: '',
        summary: '直调任意互联接口（DELETE 要加 --yes）',
        summaryEn:
            'Call an interconnect endpoint directly (DELETE needs --yes)',
        usage:
            "<GET|POST|PUT|DELETE> <互联路径，如 library/books> ['<json>'] [--yes]",
        usageEn:
            "<GET|POST|PUT|DELETE> <interconnect path, e.g. library/books> ['<json>'] [--yes]",
        build: _host,
        aiEndpoints: <String>[
          kHostAiBackfill,
          kHostAiJobCreate,
          kHostAiJobStart,
          kHostAiAssistantOpen,
          kHostAiAssistantAct,
          kHostAiRelayChat,
        ],
      ),
    ],
  ),
];

const List<CtlCommandSpec> _hostJobs = <CtlCommandSpec>[
  CtlCommandSpec(
    name: 'submit asr',
    summary: '提交语音识别任务',
    summaryEn: 'Submit a speech recognition job',
    usage:
        '<音频> [-l ja] [--profile cleanSpeech|mixedAudio] [-o x.srt [--force]] [--wait]',
    usageEn:
        '<audio> [-l ja] [--profile cleanSpeech|mixedAudio] [-o x.srt [--force]] [--wait]',
    run: _submitAsr,
  ),
  CtlCommandSpec(
    name: 'submit video_subtitle',
    summary: '提交视频字幕任务',
    summaryEn: 'Submit a video subtitle job',
    usage:
        '[<视频>] [--video-id id [--episode n | --disc-title t] [--audio-track n] | --collection-id n] [--no-ai] [--segmenter auto|moss|window] [--moss-backend auto|cuda|vulkan|cpu] [--suffix ja] [--regen-glossary] [--title T] [-o 产物 [--force]] [--wait]',
    usageEn:
        '[<video>] [--video-id id [--episode n | --disc-title t] [--audio-track n] | --collection-id n] [--no-ai] [--segmenter auto|moss|window] [--moss-backend auto|cuda|vulkan|cpu] [--suffix ja] [--regen-glossary] [--title T] [-o output [--force]] [--wait]',
    run: _submitVideoSubtitleJob,
    aiEndpoints: <String>[kHostAiJobCreate, kHostAiJobStart],
  ),
  CtlCommandSpec(
    name: 'get',
    summary: '查看互联任务状态',
    summaryEn: 'Show a host job',
    usage: '<id>',
    run: _getJob,
  ),
  CtlCommandSpec(
    name: 'result',
    summary: '读取任务产物',
    summaryEn: 'Read a job result',
    usage: '<id> [产物名] [-o 文件 [--force]]',
    usageEn: '<id> [output name] [-o file [--force]]',
    run: _jobResult,
  ),
];

/// 往 `ctl` 参数表里补本文件用到的选项。
void addCtlHostOptions(ArgParser parser) {
  parser
    ..addOption(
      'set',
      help: tr(
        'progress / position / delay / playback：写入的 JSON（不给则读取）',
        'progress / position / delay / playback: JSON to write (read when omitted)',
      ),
    )
    ..addOption(
      'query',
      abbr: 'q',
      help: tr('scrape search：搜索词', 'scrape search: search term'),
    )
    ..addOption(
      'collection',
      help: tr(
        'scrape：按合集定位作品（合集名）',
        'scrape: locate the work by collection (collection name)',
      ),
    )
    ..addOption(
      'collection-type',
      help: tr(
        'scrape：合集类型（配合 --collection）',
        'scrape: collection type (used with --collection)',
      ),
    )
    ..addOption(
      'provider',
      help: tr(
        'scrape identify / downloads add：anidb | mal | tmdb | bangumi',
        'scrape identify / downloads add: anidb | mal | tmdb | bangumi',
      ),
    )
    ..addOption(
      'external-id',
      help: tr(
        'scrape identify / downloads add：该来源的作品 id',
        'scrape identify / downloads add: the work id at that provider',
      ),
    )
    ..addOption(
      'which',
      help: tr(
        'videos subtitle clear：primary | secondary | all',
        'videos subtitle clear: primary | secondary | all',
      ),
      defaultsTo: 'primary',
    )
    ..addFlag(
      'all-sidecars',
      negatable: false,
      help: tr(
        'videos subtitle clear：视频旁全部 sidecar 字幕都备份挪走',
        'videos subtitle clear: back up and move away all sidecar subtitles next to the video',
      ),
    )
    ..addOption(
      'lang',
      help: tr(
        'videos subtitle backfill：要的字幕语言（如 ja），缺省按 host 设置',
        'videos subtitle backfill: subtitle language wanted (e.g. ja), defaults to the host setting',
      ),
    )
    ..addOption(
      'episode-group',
      help: tr(
        'scrape identify / episode-group：TMDB 分集排序 id',
        'scrape identify / episode-group: TMDB episode group id',
      ),
    )
    ..addOption(
      'feature',
      help: tr('assistant start：功能名', 'assistant start: feature name'),
    )
    ..addOption(
      'locale',
      help: tr('assistant start：界面语言', 'assistant start: UI language'),
      defaultsTo: 'zh-CN',
    )
    ..addOption(
      'after',
      help: tr(
        'assistant show：只要比这个 revision 新的视图；ai pending：从这个编号之后开始',
        'assistant show: only views newer than this revision; ai pending: start after this number',
      ),
    )
    ..addMultiOption(
      'keys',
      help: tr(
        'ai pending-done：只答了其中这几项，不给 = 整份',
        'ai pending-done: only these entries are settled; omit for the whole question',
      ),
    )
    ..addFlag(
      'wait',
      negatable: false,
      help: tr(
        'assistant show：长轮询等新视图；jobs submit：等任务结束',
        'assistant show: long-poll for a new view; jobs submit: wait for the job to finish',
      ),
    )
    ..addOption(
      'language',
      abbr: 'l',
      help: tr('jobs submit asr：语言 tag', 'jobs submit asr: language tag'),
      defaultsTo: 'ja',
    )
    ..addOption(
      'profile',
      help: tr(
        'jobs submit asr：cleanSpeech | mixedAudio（缺省按文件扩展名，视频 → mixedAudio）',
        'jobs submit asr: cleanSpeech | mixedAudio (defaults by file extension, video -> mixedAudio)',
      ),
      allowed: <String>['cleanSpeech', 'mixedAudio'],
    )
    ..addOption(
      'out',
      abbr: 'o',
      help: tr(
        'jobs submit / result：产物写到这里',
        'jobs submit / result: write the output here',
      ),
    )
    ..addFlag(
      'force',
      negatable: false,
      help: tr(
        'jobs submit / result：-o 的文件已存在时覆盖',
        'jobs submit / result: overwrite the -o file if it exists',
      ),
    )
    ..addOption(
      'video-id',
      help: tr(
        'jobs submit video_subtitle：host 库里的视频 id（不上传文件）',
        'jobs submit video_subtitle: video id in the host library (no file upload)',
      ),
    )
    ..addOption(
      'episode',
      help: tr(
        'jobs submit video_subtitle：配合 --video-id，播放列表第几集（从 0 起）',
        'jobs submit video_subtitle: with --video-id, the playlist episode index (from 0)',
      ),
    )
    ..addOption(
      'disc-title',
      help: tr(
        'jobs submit video_subtitle：配合 --video-id，同一张原盘上的另一条 title（相对盘根：'
            '蓝光 BDMV/PLAYLIST/00005.mpls，多角度 title 的第 N 个角度写角度成员路径 '
            'BDMV/PLAYLIST/00001.a2.mpls，DVD 写 VIDEO_TS/TITLE_03.dvdtitle、它的第 N 个角度写 '
            'VIDEO_TS/TITLE_03.a2.dvdtitle）；不与 --episode 同给',
        'jobs submit video_subtitle: with --video-id, another title on the same disc (relative to '
            'the disc root: Blu-ray BDMV/PLAYLIST/00005.mpls, angle N of a multi-angle title as the '
            'angle member path BDMV/PLAYLIST/00001.a2.mpls, DVD VIDEO_TS/TITLE_03.dvdtitle, its angle N '
            'VIDEO_TS/TITLE_03.a2.dvdtitle); not with --episode',
      ),
    )
    ..addOption(
      'audio-track',
      help: tr(
        'jobs submit video_subtitle：配合 --video-id，识别第几条音轨（从 0 起，ffmpeg 0:a:N）；'
            '缺省按识别语言挑',
        'jobs submit video_subtitle: with --video-id, which audio track to recognize (from 0, '
            'ffmpeg 0:a:N); defaults to picking by recognition language',
      ),
    )
    ..addOption(
      'collection-id',
      help: tr(
        'jobs submit video_subtitle：整季（合集 id）',
        'jobs submit video_subtitle: whole season (collection id)',
      ),
    )
    ..addFlag(
      'ai',
      defaultsTo: true,
      help: tr(
        'jobs submit video_subtitle：AI 校对（--no-ai 关）',
        'jobs submit video_subtitle: AI proofreading (--no-ai turns it off)',
      ),
    )
    ..addOption(
      'segmenter',
      help: tr(
        'jobs submit video_subtitle：auto | moss | window',
        'jobs submit video_subtitle: auto | moss | window',
      ),
      defaultsTo: 'auto',
    )
    ..addOption(
      'moss-backend',
      help: tr(
        'jobs submit video_subtitle：auto | cuda | vulkan | cpu',
        'jobs submit video_subtitle: auto | cuda | vulkan | cpu',
      ),
      defaultsTo: 'auto',
    )
    ..addOption(
      'suffix',
      help: tr(
        'jobs submit video_subtitle：输出 <视频名>.<后缀>.srt',
        'jobs submit video_subtitle: output <video name>.<suffix>.srt',
      ),
      defaultsTo: 'ja',
    )
    ..addFlag(
      'regen-glossary',
      negatable: false,
      help: tr(
        'jobs submit video_subtitle：重新生成专名表',
        'jobs submit video_subtitle: regenerate the proper-noun glossary',
      ),
    );
}

void _renderHostRows(Object? response, StringSink out) => response is List
    ? _renderRows(response, out)
    : _renderGeneric(response, out);
void _renderCandidates(Object? data, StringSink out) =>
    _renderList('candidates', data, out);
void _renderWorks(Object? data, StringSink out) =>
    _renderList('works', data, out);

CtlRequestSpec _readOrWrite(
  CtlCommandContext ctx,
  String collection,
  String field,
) {
  final String path = '$kHostProxy/library/$collection/${_segment(ctx)}/$field';
  final String? set = ctx.args['set'] as String?;
  return set == null
      ? CtlRequestSpec.get(path)
      : CtlRequestSpec.put(path, body: _jsonObject(set));
}

CtlRequestSpec _bookProgress(CtlCommandContext ctx) =>
    _readOrWrite(ctx, 'books', 'progress');
CtlRequestSpec _videoPosition(CtlCommandContext ctx) =>
    _readOrWrite(ctx, 'videos', 'position');
CtlRequestSpec _videoPlayback(CtlCommandContext ctx) =>
    _readOrWrite(ctx, 'videos', 'playback');
CtlRequestSpec _audioPosition(CtlCommandContext ctx) =>
    _readOrWrite(ctx, 'audiobooks', 'position');
CtlRequestSpec _audioDelay(CtlCommandContext ctx) =>
    _readOrWrite(ctx, 'audiobooks', 'delay');
CtlRequestSpec _videoRemove(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$kHostProxy/library/videos/${_segment(ctx)}');
CtlRequestSpec _videoClear(CtlCommandContext ctx) {
  final String which = ctx.args['which'] as String;
  if (!const <String>{'primary', 'secondary', 'all'}.contains(which)) {
    throw CtlUsageError(tr('无效的 --which', 'Invalid --which'));
  }
  return CtlRequestSpec.delete(
    '$kHostProxy/library/videos/${_segment(ctx)}/subtitle',
    query: <String, String>{
      'which': which,
      if (ctx.flag('all-sidecars')) 'sidecars': 'all',
    },
  );
}

CtlRequestSpec _videoBackfill(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$kHostProxy/library/videos/${_segment(ctx)}/subtitle/backfill',
  body: <String, Object?>{'language': ?ctx.option('lang')},
);
CtlRequestSpec _mangaManifest(CtlCommandContext ctx) =>
    CtlRequestSpec.get('$kHostProxy/library/manga/${_segment(ctx)}/manifest');

String _requiredOption(CtlCommandContext ctx, String key) {
  final String? value = ctx.option(key);
  if (value == null) throw CtlUsageError(tr('缺少 --$key', 'Missing --$key'));
  return value;
}

Map<String, Object?> _workKey(CtlCommandContext ctx) {
  final String? collection = ctx.args['collection'] as String?;
  if (collection != null) {
    return <String, Object?>{
      'collection': <String, Object?>{
        'name': collection,
        'collectionType': _requiredOption(ctx, 'collection-type'),
      },
    };
  }
  return <String, Object?>{'bookUid': ctx.positional(0, 'bookUid')};
}

CtlRequestSpec _search(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$kHostProxy/library/metadata/candidates',
  body: <String, Object?>{
    'key': _workKey(ctx),
    'query': _requiredOption(ctx, 'query'),
  },
);
CtlRequestSpec _identify(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$kHostProxy/library/metadata/scrape',
  body: <String, Object?>{
    'key': _workKey(ctx),
    'lookup': <String, Object?>{
      'provider': _requiredOption(ctx, 'provider'),
      'externalId': _requiredOption(ctx, 'external-id'),
      // 与 downloads add 共用选项，刮削动画缺省按 tv。
      'mediaKind': ctx.args.wasParsed('media-kind')
          ? ctx.args['media-kind']
          : 'tv',
      'episodeGroupId': ?ctx.args['episode-group'],
    },
  },
);
CtlRequestSpec _episodeGroups(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$kHostProxy/library/metadata/episode-groups',
  body: <String, Object?>{'key': _workKey(ctx)},
);
CtlRequestSpec _episodeGroup(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$kHostProxy/library/metadata/episode-group',
  body: <String, Object?>{
    'key': _workKey(ctx),
    'episodeGroupId': _requiredOption(ctx, 'episode-group'),
  },
);
CtlOpCall _aiIdentify(CtlCommandContext ctx) =>
    CtlOpCall(args: <String, Object?>{'id': ctx.positional(0, 'pending id')});

const String _sessions = '$kHostProxy/assistant/sessions';
CtlRequestSpec _assistantStart(CtlCommandContext ctx) => CtlRequestSpec.post(
  _sessions,
  body: <String, Object?>{
    'feature': _requiredOption(ctx, 'feature'),
    'locale': ctx.args['locale'],
  },
);
CtlRequestSpec _assistantShow(CtlCommandContext ctx) => CtlRequestSpec.get(
  '$_sessions/${_segment(ctx)}',
  query: <String, String>{
    'after': ?(ctx.args['after'] as String?),
    if (ctx.flag('wait')) 'wait': '1',
  },
);
CtlRequestSpec _assistantAct(CtlCommandContext ctx) => CtlRequestSpec.post(
  '$_sessions/${_segment(ctx)}/actions',
  body: _jsonObject(ctx.positional(1, 'json')),
);
CtlRequestSpec _assistantStop(CtlCommandContext ctx) =>
    CtlRequestSpec.delete('$_sessions/${_segment(ctx)}');

Future<ExitCode> _getJob(
  CtlCommandContext ctx,
  CtlConnect connect,
  CommandIo io,
) async {
  final String path = '$kHostProxy/jobs/${_segment(ctx)}';
  final Object? result = await (await connect()).call('GET', path);
  io.writeJson(result);
  return kExitOk;
}

Future<ExitCode> _jobResult(
  CtlCommandContext ctx,
  CtlConnect connect,
  CommandIo io,
) async {
  final String name = ctx.positionalCount > 1 ? '/${_segment(ctx, 1)}' : '';
  final String id = ctx.positional(0, 'id');
  final String path = '$kHostProxy/jobs/${_segment(ctx)}/result$name';
  final ExitCode? refused = _refuseJobOutput(ctx, io);
  if (refused != null) return refused;
  final Object? result = await (await connect()).call('GET', path);
  return _writeResult(id, result, ctx, io);
}

/// `-o` 写不了就在提交 / 上传之前拒绝。
ExitCode? _refuseJobOutput(CtlCommandContext ctx, CommandIo io, {File? input}) {
  final String? out = ctx.args['out'] as String?;
  return out == null
      ? null
      : refuseCliOutputs(
          io,
          <String>[p.absolute(out)],
          force: ctx.flag('force'),
          inputs: <String>[?input?.path],
        );
}

Future<ExitCode> _submitAsr(
  CtlCommandContext ctx,
  CtlConnect connect,
  CommandIo io,
) async {
  final File audio = File(ctx.positional(0, 'audio'));
  if (!audio.existsSync()) {
    return io.fail(
      kExitNoInput,
      tr('找不到文件: ${audio.path}', 'File not found: ${audio.path}'),
    );
  }
  final ExitCode? refused = _refuseJobOutput(ctx, io, input: audio);
  if (refused != null) return refused;
  // 上传后的输入名固定为 audio，服务端不能从扩展名识别素材档位。
  final Map<String, Object?> params = <String, Object?>{
    'language': ctx.args['language'],
    'input': 'audio',
    'audioProfile': asrAudioProfileForJob(
      explicit: ctx.args['profile'] as String?,
      path: audio.path,
    ).name,
  };
  return _submitJob(
    await connect(),
    ctx,
    io,
    kind: 'asr',
    file: audio,
    params: params,
  );
}

/// `jobs submit video_subtitle`：参数映射到 `VideoSubtitleJobParams`（host 端同一份
/// 解析，这边先在本地校一遍，拼错的选项不用等上传完才 400）。给了视频文件就上传
/// （输入名保留原文件名：管线缓存按文件名 + 字节数认，重提交才能续上）；否则按
/// `--video-id` / `--collection-id` 处理 host 库里的视频。
Future<ExitCode> _submitVideoSubtitleJob(
  CtlCommandContext ctx,
  CtlConnect connect,
  CommandIo io,
) async {
  final ArgResults command = ctx.args;
  final File? video = ctx.positionalCount == 0
      ? null
      : File(ctx.positional(0, ctx.text('视频', 'video')));
  if (video != null && !video.existsSync()) {
    return io.fail(
      kExitNoInput,
      tr('找不到文件: ${video.path}', 'File not found: ${video.path}'),
    );
  }
  final Map<String, Object?> params = <String, Object?>{
    if (command['video-id'] != null) 'videoId': command['video-id'],
    if (command['episode'] != null) 'episode': command['episode'],
    if (command['disc-title'] != null) 'discTitle': command['disc-title'],
    if (command['audio-track'] != null) 'audioTrack': command['audio-track'],
    if (command['collection-id'] != null)
      'collectionId': command['collection-id'],
    if (command['title'] != null) 'title': command['title'],
    'proofread': command['ai'] as bool,
    'segmenter': command['segmenter'],
    'mossBackend': command['moss-backend'],
    'suffix': command['suffix'],
    'regenerateGlossary': command['regen-glossary'] as bool,
    if (video != null) 'input': p.basename(video.path),
  };
  if (video == null &&
      command['video-id'] == null &&
      command['collection-id'] == null) {
    throw CtlUsageError(
      tr(
        '请指定视频文件、--video-id 或 --collection-id',
        'Specify a video file, --video-id or --collection-id',
      ),
    );
  }
  try {
    VideoSubtitleJobParams.parse(params);
  } on FormatException catch (e) {
    return io.fail(kExitUsage, e.message);
  }
  final ExitCode? refused = _refuseJobOutput(ctx, io, input: video);
  if (refused != null) return refused;
  return _submitJob(
    await connect(),
    ctx,
    io,
    kind: kVideoSubtitleJobKind,
    file: video,
    params: params,
  );
}

/// [transport] 底下那条 admin 连接（会用到 AI 的命令拿到的是包过一层的）。
AdminClient _adminClientOf(CtlTransport transport) => switch (transport) {
  final AiRouteTransport routed => _adminClientOf(routed.inner),
  final InterconnectAiGate gated => gated.client,
  _ => transport as AdminClient,
};

/// 提交 → 可选上传 → 启动 → 可选等待及提取产物，两种任务共用同一套状态处理。
///
/// 建任务与启动经 [transport]（带上「AI 由谁做」的选择），上传与查询直接用底下的 admin 连接。
Future<ExitCode> _submitJob(
  CtlTransport transport,
  CtlCommandContext ctx,
  CommandIo io, {
  required String kind,
  required File? file,
  required Map<String, Object?> params,
}) async {
  final ArgResults command = ctx.args;
  final AdminClient client = _adminClientOf(transport);
  final Object? created = await transport.call(
    'POST',
    '$kHostProxy/jobs',
    body: <String, Object?>{'kind': kind, 'params': params},
  );
  final String? id = created is Map ? created['jobId']?.toString() : null;
  if (id == null) {
    throw AdminApiException(
      1,
      tr(
        '服务端没返回 jobId: $created',
        'The server did not return a jobId: $created',
      ),
    );
  }
  final String base = '$kHostProxy/jobs/${Uri.encodeComponent(id)}';
  if (file != null) {
    io.err.writeln(
      tr('任务 $id：上传 ${file.path}…', 'Job $id: uploading ${file.path}…'),
    );
    await client.sendFile(
      'PUT',
      '$base/input/${Uri.encodeComponent(params['input'] as String)}',
      file: file,
    );
  }

  final Object? started = await transport.call('POST', '$base/start');
  final Object? pending = started is Map ? started[kAiPendingKey] : null;
  final bool wait = command['wait'] as bool || command['out'] != null;
  if (!wait) {
    io.emit(<String, Object?>{'jobId': id, kAiPendingKey: ?pending}, id);
    return kExitOk;
  }
  while (true) {
    final Object? job = await client.get(base);
    final String state = job is Map ? '${job['state']}' : '?';
    final Object? progress = job is Map ? job['progress'] : null;
    final Object? message = job is Map ? job['message'] : null;
    io.err.write(
      '\r$id  $state  ${progress is num ? '${(progress * 100).toStringAsFixed(1)}%' : ''}  ${message ?? ''}   ',
    );
    if (state == 'done') {
      io.err.writeln();
      final Object? result = await client.get('$base/result');
      return _writeResult(id, result, ctx, io);
    }
    if (state == 'error' || state == 'cancelled') {
      io.err.writeln();
      return io.fail(
        kExitFailure,
        tr(
          '任务 $state: ${job is Map ? job['error'] ?? job['message'] ?? '' : ''}',
          'Job $state: ${job is Map ? job['error'] ?? job['message'] ?? '' : ''}',
        ),
      );
    }
    await Future<void>.delayed(const Duration(seconds: 2));
  }
}

/// 任务结果：文本原样（`--json` 时包成 `{jobId, result}`）；结构化结果是机器可读输出，走统一的
/// JSON 渲染（写文件时同一份文本）。
Future<ExitCode> _writeResult(
  String id,
  Object? result,
  CtlCommandContext ctx,
  CommandIo io,
) async {
  final String? outPath = ctx.args['out'] as String?;
  if (outPath == null) {
    if (result is String) {
      io.emit(<String, Object?>{'jobId': id, 'result': result}, result);
    } else {
      io.writeJson(result);
    }
  } else {
    final ExitCode? failed = await writeCliOutputs(
      io,
      <String>[p.absolute(outPath)],
      force: ctx.flag('force'),
      produce: (List<File> drafts) async {
        await drafts.single.writeAsString(
          result is String ? result : formatJson(result),
          flush: true,
        );
        return null;
      },
    );
    if (failed != null) return failed;
    io.emit(<String, Object?>{
      'jobId': id,
      'file': outPath,
    }, tr('已写入 $outPath', 'Written to $outPath'));
  }
  return kExitOk;
}
