import 'dart:convert';
import 'dart:io';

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
    summary: '有声书制作台（小说 TTS）：章节 / 声音 / 分角色配音 / 发起制作 / 取消 / 重试 / 未配音的句子',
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
      CtlCommandSpec(
        name: 'cast',
        summary: '角色表：每个角色的台词数与声音、旁白声音、已标注的章、标注任务进度',
        usage: '<key>',
        op: TtsStudioOps.cast,
        call: _callKey,
        render: _renderCast,
      ),
      CtlCommandSpec(
        name: 'cast-lines',
        summary: '每句是谁说的（行 id / 说话人 / 情绪 / 要不要复核）',
        usage: '<key>',
        configure: _configureCastLines,
        op: TtsStudioOps.castLines,
        call: _callCastLines,
        render: _renderCastLines,
      ),
      CtlCommandSpec(
        name: 'annotate',
        summary: '后台发起「AI 标注说话人」（正文会发给指派的 AI 提供商，可能计费；需 --consent-upload）',
        usage: '<key>',
        configure: _configureAnnotate,
        op: TtsStudioOps.annotate,
        call: _callAnnotate,
        render: _renderAnnotate,
      ),
      CtlCommandSpec(
        name: 'annotate-cancel',
        summary: '停下正在跑的标注（已标完的章保留）',
        usage: '<key>',
        op: TtsStudioOps.annotateCancel,
        call: _callKey,
        render: _renderAnnotate,
      ),
      CtlCommandSpec(
        name: 'cast-voice',
        summary: '给一个角色选声音（角色名用 narrator = 旁白，unknown = 不明说话人）',
        usage: '<key> <角色名>',
        configure: _configureCastVoice,
        op: TtsStudioOps.setVoice,
        call: _callCastVoice,
        render: _renderCastVoice,
      ),
      CtlCommandSpec(
        name: 'cast-line',
        summary: '改一句的说话人（行 id 见 cast-lines；改过的句子重新标注时保留）',
        usage: '<key> <行 id>',
        configure: _configureCastLine,
        op: TtsStudioOps.setLine,
        call: _callCastLine,
        render: _renderCastLine,
      ),
      CtlCommandSpec(
        name: 'cast-lines-set',
        summary:
            '按文件一次改多句的说话人，可带 emotion（表情图与下次合成的语气都跟着它）；'
            '--annotation = 外部 AI 自己标注整章。不经 AI 提供商，有一条认不出就整批不改，'
            '读取之后被改过的句子单独退回',
        usage: '<key> <json 文件>',
        configure: _configureCastLinesSet,
        op: TtsStudioOps.setLines,
        call: _callCastLinesSet,
        render: _renderCastLinesSet,
      ),
      CtlCommandSpec(
        name: 'cue-lines',
        summary: '有声书里没对上正文的字幕（报幕 / 加词 / 漏配的对白）各是谁说的',
        usage: '<key>',
        configure: _configureCueLines,
        op: TtsStudioOps.cueLines,
        call: _callCueLines,
        render: _renderCueLines,
      ),
      CtlCommandSpec(
        name: 'cue-lines-set',
        summary: '按文件一次给多条没对上正文的字幕定说话人（播放时的名字、气泡与头像跟着它；不影响合成）',
        usage: '<key> <json 文件>',
        configure: _configureCueLinesSet,
        op: TtsStudioOps.setCueLines,
        call: _callCueLinesSet,
        render: _renderCueLinesSet,
      ),
      CtlCommandSpec(
        name: 'cast-images',
        summary: '书内插画（编号 / 所在章 / 尺寸 / 图片文件），用来给角色框头像',
        usage: '<key>',
        configure: _configureCastImages,
        op: TtsStudioOps.illustrations,
        call: _callCastImages,
        render: _renderCastImages,
      ),
      CtlCommandSpec(
        name: 'cast-avatar',
        summary: '给一个角色设头像：本机图片或书内插画，可以裁剪、指定从哪一卷哪一章起用',
        usage: '<key> <角色名>',
        configure: _configureCastAvatar,
        op: TtsStudioOps.setAvatar,
        call: _callCastAvatar,
        render: _renderCastAvatar,
      ),
      CtlCommandSpec(
        name: 'cast-avatar-rm',
        summary: '移除一张头像（连同它的表情图；可以撤销）',
        usage: '<key> <角色名>',
        configure: _configureAvatarOption,
        op: TtsStudioOps.removeAvatar,
        call: _callCastAvatarRemove,
        render: _renderCastAvatar,
      ),
      CtlCommandSpec(
        name: 'cast-mood',
        summary: '给一张头像设表情图（smile / laugh / sad / angry），台词有这种情绪时换上',
        usage: '<key> <角色名> <表情>',
        configure: _configureCastMood,
        op: TtsStudioOps.setMood,
        call: _callCastMood,
        render: _renderCastAvatar,
      ),
      CtlCommandSpec(
        name: 'cast-mood-rm',
        summary: '移除一张头像的一种表情图（可以撤销）',
        usage: '<key> <角色名> <表情>',
        configure: _configureAvatarOption,
        op: TtsStudioOps.removeMood,
        call: _callCastMoodRemove,
        render: _renderCastAvatar,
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

List<String> _sections(CtlCommandContext c) {
  final List<String> sections = <String>[
    for (final String part in (c.option('sections') ?? '').split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];
  for (final String s in sections) {
    if (int.tryParse(s) == null) {
      throw CtlUsageError('--sections 应为逗号分隔的章编号，收到「$s」');
    }
  }
  return sections;
}

void _configureCastLines(ArgParser parser) => parser
  ..addOption('section', help: '只看这一章（编号见 tts-studio book）')
  ..addOption('speaker', help: '只看这个角色的句子（narrator = 旁白，unknown = 不明）')
  ..addFlag('review', negatable: false, help: '只看需要复核的（不明 / 把握低 / 没有提示靠推断）')
  ..addFlag('all', negatable: false, help: '连普通叙述句也列（默认只列标注过的和带引号的）')
  ..addOption('offset', help: '跳过前几句（翻页）')
  ..addOption(
    'limit',
    help:
        '每页几句（默认 ${TtsStudioOps.castLinesDefaultLimit}，'
        '最多 ${TtsStudioOps.castLinesMaxLimit}）',
  );

CtlOpCall _callCastLines(CtlCommandContext c) => CtlOpCall(
  pathArgs: _key(c),
  args: <String, Object?>{
    TtsStudioOps.castSection.name: c.intOptionFor(
      'section',
      TtsStudioOps.castSection,
    ),
    TtsStudioOps.castSpeaker.name: c.option('speaker'),
    if (c.flag('review')) TtsStudioOps.castReview.name: true,
    if (c.flag('all')) TtsStudioOps.castAll.name: true,
    TtsStudioOps.castOffset.name: c.intOptionFor(
      'offset',
      TtsStudioOps.castOffset,
    ),
    TtsStudioOps.castLimit.name: c.intOptionFor(
      'limit',
      TtsStudioOps.castLimit,
    ),
  },
);

void _configureAnnotate(ArgParser parser) => parser
  ..addOption('sections', help: '只标这些章（tts-studio book 列出的编号，逗号分隔）；不给 = 还没标过的章')
  ..addFlag('again', negatable: false, help: '已标过的章也重标（手改过的句子保留）')
  ..addFlag(
    'consent-upload',
    negatable: false,
    help: '同意把这些章的正文发给 AI 提供商（可能计费；每次都要）',
  );

CtlOpCall _callAnnotate(CtlCommandContext c) {
  final List<String> sections = _sections(c);
  return CtlOpCall(
    pathArgs: _key(c),
    args: <String, Object?>{
      if (sections.isNotEmpty) TtsStudioOps.annotateSections.name: sections,
      if (c.flag('again')) TtsStudioOps.annotateAgain.name: true,
      if (c.flag('consent-upload')) TtsStudioOps.consentUpload.name: true,
    },
  );
}

void _configureCastVoice(ArgParser parser) => parser
  ..addOption('voice', help: '声音 id（见 tts-studio voices）')
  ..addFlag('clear', negatable: false, help: '清掉这一层的声音，回到默认')
  ..addOption(
    'scope',
    allowed: TtsStudioOps.voiceScopes,
    help: 'series 同系列各卷都用（属于系列时的默认）/ book 只这一本',
  );

CtlOpCall _callCastVoice(CtlCommandContext c) {
  final String name = c.positional(1, '角色名').trim();
  final String? voice = c.option('voice');
  if ((voice == null) != c.flag('clear')) {
    throw const CtlUsageError('--voice 与 --clear 要给一个，且只能给一个');
  }
  return CtlOpCall(
    pathArgs: <String, String>{..._key(c), TtsStudioOps.character.name: name},
    args: <String, Object?>{
      TtsStudioOps.castVoice.name: voice ?? '',
      TtsStudioOps.scope.name: c.option('scope'),
    },
  );
}

void _configureCastLine(ArgParser parser) => parser
  ..addOption('speaker', help: '角色名或别名（narrator = 旁白，unknown = 不明）')
  ..addFlag('new-character', negatable: false, help: '--speaker 是角色表里还没有的新角色');

CtlOpCall _callCastLine(CtlCommandContext c) {
  final String line = c.positional(1, '行 id').trim();
  final String? speaker = c.option('speaker');
  if (speaker == null) throw const CtlUsageError('要给 --speaker');
  return CtlOpCall(
    pathArgs: <String, String>{..._key(c), TtsStudioOps.line.name: line},
    args: <String, Object?>{
      TtsStudioOps.speaker.name: speaker,
      if (c.flag('new-character')) TtsStudioOps.newCharacter.name: true,
    },
  );
}

void _configureCastLinesSet(ArgParser parser) => parser
  ..addMultiOption(
    'new-character',
    splitCommas: false,
    help: '文件里角色表还没有的新角色（可重复）',
  )
  ..addFlag(
    'annotation',
    negatable: false,
    help: '当 AI 标注存（把握低的进复核，用户手改过的句子不动），连演出字段一起收；不给 = 当手改存',
  )
  ..addOption('finished-sections', help: '已经整章读完的章（逗号分隔）：标成已标注，没标的台词记成不明待复核')
  ..addFlag('dry-run', negatable: false, help: '只检查，列出会退回的句子和角色，不写入');

/// 每句照抄的字段；`--annotation` 时再带演出字段（不带的声明里会拒收）。
const List<String> _castLineFields = <String>['rev', 'speaker', 'emotion'];
const List<String> _castAnnotationFields = <String>[
  'kind',
  'intensity',
  'beat',
  'tone',
  'confidence',
  'evidence',
];

/// 文件：`[{"line": 行 id, "rev": 读取时的指纹, "speaker": 角色名, "emotion": 情绪}]`
/// （`emotion` 可省，省了不改，none / null 清掉），或带 `lines`、`characters`（角色表操作）的
/// 对象。`cast-lines --json` 的输出改完 `speaker` 可以直接用（它的行 id 字段叫 `lineId`）。
CtlOpCall _callCastLinesSet(CtlCommandContext c) {
  final String path = c.positional(1, 'json 文件');
  final File file = File(ctlAbsolutePath(path));
  if (!file.existsSync()) throw CtlUsageError('文件不存在：$path');
  final Object? decoded;
  try {
    decoded = jsonDecode(file.readAsStringSync());
  } on FormatException catch (e) {
    throw CtlUsageError('不是合法的 JSON：$path（${e.message}）');
  }
  final Object? characters = decoded is Map ? decoded['characters'] : null;
  final Object? items = decoded is Map ? decoded['lines'] : decoded;
  if (items is! List && (items != null || characters == null)) {
    throw CtlUsageError('JSON 必须是数组，或带 lines / characters 数组的对象：$path');
  }
  if (characters != null &&
      (characters is! List || characters.any((Object? e) => e is! Map))) {
    throw CtlUsageError('characters 必须是对象数组：$path');
  }
  final bool annotation = c.flag('annotation');
  final List<String> finished = <String>[
    for (final String s in (c.option('finished-sections') ?? '').split(','))
      if (s.trim().isNotEmpty) s.trim(),
  ];
  return CtlOpCall(
    pathArgs: _key(c),
    args: <String, Object?>{
      if (items is List)
        TtsStudioOps.assignments.name: <Object?>[
          for (final Object? item in items)
            if (item is Map)
              <String, Object?>{
                'line': item['line'] ?? item['lineId'],
                for (final String field in <String>[
                  ..._castLineFields,
                  if (annotation) ..._castAnnotationFields,
                ])
                  if (item.containsKey(field)) field: item[field],
              }
            else
              throw CtlUsageError('每一项都要是 {"line", "rev", "speaker"} 对象：$path'),
        ],
      if (c.multiOption('new-character') case final List<String> names
          when names.isNotEmpty)
        TtsStudioOps.newCharacters.name: names,
      TtsStudioOps.castEdits.name: ?characters,
      if (annotation) TtsStudioOps.annotation.name: true,
      if (finished.isNotEmpty) TtsStudioOps.finishedSections.name: finished,
      if (c.flag('dry-run')) TtsStudioOps.castDryRun.name: true,
    },
    // 经操作目录执行，留下撤销记录。
    recordUndo: !c.flag('dry-run'),
  );
}

void _configureCueLines(ArgParser parser) => parser
  ..addOption('section', help: '只看这一章里播到的（编号见 tts-studio book）')
  ..addFlag('all', negatable: false, help: '连对上正文的字幕也列，看前后文用')
  ..addOption('offset', help: '跳过前几条（翻页）')
  ..addOption(
    'limit',
    help:
        '每页几条（默认 ${TtsStudioOps.castLinesDefaultLimit}，'
        '最多 ${TtsStudioOps.castLinesMaxLimit}）',
  );

CtlOpCall _callCueLines(CtlCommandContext c) => CtlOpCall(
  pathArgs: _key(c),
  args: <String, Object?>{
    TtsStudioOps.cueSection.name: c.intOptionFor(
      'section',
      TtsStudioOps.cueSection,
    ),
    if (c.flag('all')) TtsStudioOps.cueAll.name: true,
    TtsStudioOps.castOffset.name: c.intOptionFor(
      'offset',
      TtsStudioOps.castOffset,
    ),
    TtsStudioOps.castLimit.name: c.intOptionFor(
      'limit',
      TtsStudioOps.castLimit,
    ),
  },
);

void _configureCueLinesSet(ArgParser parser) => parser
  ..addMultiOption('new-character', help: '文件里的这个说话人是还没有的新角色（可重复）')
  ..addFlag('dry-run', negatable: false, help: '只检查、不写入');

/// `cue-lines --json` 的输出改完 `speaker` 可以直接用（只取要写的字段）。没写 `speaker` 的不改，写 null 的清掉。
CtlOpCall _callCueLinesSet(CtlCommandContext c) {
  final String path = c.positional(1, 'json 文件');
  final File file = File(ctlAbsolutePath(path));
  if (!file.existsSync()) throw CtlUsageError('文件不存在：$path');
  final Object? decoded;
  try {
    decoded = jsonDecode(file.readAsStringSync());
  } on FormatException catch (e) {
    throw CtlUsageError('不是合法的 JSON：$path（${e.message}）');
  }
  final Object? items = decoded is Map ? decoded['cues'] : decoded;
  if (items is! List || items.any((Object? e) => e is! Map)) {
    throw CtlUsageError('JSON 必须是对象数组，或带 cues 数组的对象：$path');
  }
  final List<String> added = c.multiOption('new-character');
  return CtlOpCall(
    pathArgs: _key(c),
    args: <String, Object?>{
      TtsStudioOps.cueAssignments.name: <Object?>[
        for (final Map<Object?, Object?> item
            in items.cast<Map<Object?, Object?>>())
          // 对上正文的是 `--all` 列出来看前后文的。
          if (item['aligned'] != true && item.containsKey('speaker'))
            <String, Object?>{
              for (final String field in const <String>[
                'cue',
                'rev',
                'speaker',
                'emotion',
              ])
                if (item.containsKey(field)) field: item[field],
            },
      ],
      if (added.isNotEmpty) TtsStudioOps.newCueCharacters.name: added,
      if (c.flag('dry-run')) TtsStudioOps.castDryRun.name: true,
    },
    recordUndo: !c.flag('dry-run'),
  );
}

void _configureCastImages(ArgParser parser) =>
    parser.addOption('volume', help: '看同系列另一卷的插画（book:<bookKey>，不给 = 这本书）');

CtlOpCall _callCastImages(CtlCommandContext c) => CtlOpCall(
  pathArgs: _key(c),
  args: <String, Object?>{
    if (c.option('volume') case final String volume)
      TtsStudioOps.illustrationVolume.name: volume,
  },
);

void _configurePicture(ArgParser parser) => parser
  ..addOption('image', help: '本机图片文件（会复制一份）')
  ..addOption('illustration', help: '书内插画的编号（见 cast-images）')
  ..addOption('volume', help: '插画在同系列的哪一卷（book:<bookKey>，不给 = 这本书）')
  ..addOption('crop', help: '裁剪框 <x>,<y>,<边长>，按源图像素；不给 = 正中最大的正方形');

void _configureAvatarOption(ArgParser parser) =>
    parser.addOption('avatar', help: '哪一张头像（cast 列出的 avatar）；只有一张时可以不给');

void _configureCastMood(ArgParser parser) {
  _configurePicture(parser);
  _configureAvatarOption(parser);
}

void _configureCastAvatar(ArgParser parser) {
  _configurePicture(parser);
  parser
    ..addOption(
      'start-volume',
      help: '从同系列哪一卷起用（book:<bookKey>；不给 = 插画所在的卷，本机图片则是这本书）',
    )
    ..addOption(
      'start-section',
      help: '从那一卷的哪一章起用（不给 = 插画所在的章，本机图片则从头）；同一起点原有的头像会被换掉',
    )
    ..addOption(
      'scope',
      allowed: TtsStudioOps.voiceScopes,
      help: 'series 同系列各卷都用（属于系列时的默认）/ book 只这一本',
    );
}

Map<String, Object?> _picture(CtlCommandContext c) {
  final String? image = c.option('image');
  if ((image == null) == (c.option('illustration') == null)) {
    throw const CtlUsageError('--image 与 --illustration 要给一个，且只能给一个');
  }
  return <String, Object?>{
    if (image != null) TtsStudioOps.avatarImage.name: ctlAbsolutePath(image),
    TtsStudioOps.illustration.name: c.intOptionFor(
      'illustration',
      TtsStudioOps.illustration,
    ),
    TtsStudioOps.illustrationVolume.name: c.option('volume'),
    TtsStudioOps.crop.name: c.option('crop'),
  };
}

Map<String, String> _characterPath(CtlCommandContext c) => <String, String>{
  ..._key(c),
  TtsStudioOps.character.name: c.positional(1, '角色名').trim(),
};

Map<String, String> _moodPath(CtlCommandContext c) {
  final String mood = c.positional(2, '表情').trim();
  if (!TtsStudioOps.moods.contains(mood)) {
    throw CtlUsageError('表情只能是 ${TtsStudioOps.moods.join(' / ')}：$mood');
  }
  return <String, String>{..._characterPath(c), TtsStudioOps.mood.name: mood};
}

Map<String, Object?> _avatarOption(CtlCommandContext c) => <String, Object?>{
  if (c.option('avatar') case final String avatar)
    TtsStudioOps.avatar.name: avatar,
};

CtlOpCall _callCastAvatar(CtlCommandContext c) => CtlOpCall(
  pathArgs: _characterPath(c),
  args: <String, Object?>{
    ..._picture(c),
    TtsStudioOps.startVolume.name: c.option('start-volume'),
    TtsStudioOps.startSection.name: c.intOptionFor(
      'start-section',
      TtsStudioOps.startSection,
    ),
    TtsStudioOps.avatarScope.name: c.option('scope'),
  },
);

CtlOpCall _callCastAvatarRemove(CtlCommandContext c) =>
    CtlOpCall(pathArgs: _characterPath(c), args: _avatarOption(c));

CtlOpCall _callCastMood(CtlCommandContext c) => CtlOpCall(
  pathArgs: _moodPath(c),
  args: <String, Object?>{..._picture(c), ..._avatarOption(c)},
);

CtlOpCall _callCastMoodRemove(CtlCommandContext c) =>
    CtlOpCall(pathArgs: _moodPath(c), args: _avatarOption(c));

CtlOpCall _callRender(CtlCommandContext c) {
  final List<String> sections = _sections(c);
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

String _annotateTask(Object? task) {
  if (task is! Map) return '没有跑过';
  final Object? error = task['error'];
  final String phase = switch (task['phase']) {
    'roster' => '（抽角色表）',
    'lines' => '（逐句归属）',
    _ => '',
  };
  return '${task['status']}$phase ${task['done']}/${task['total']} 章'
      '${error == null ? '' : '：$error'}'
      '${task['detail'] == null ? '' : '（${task['detail']}）'}';
}

String _renderAnnotate(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? sections = data['sections'];
  return '标注：${_annotateTask(data['annotate'])}'
      '${sections is List ? '\n要标的章：${sections.join(',')}' : ''}';
}

String _voice(Object? data) {
  if (data is! Map || data['voice'] == null) return '默认声音';
  return '${data['voice']}'
      '${switch (data['voiceFrom']) {
        'series' => '（系列）',
        'member' => '（跟其中一人）',
        _ => '',
      }}';
}

String _renderCast(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? unknown = data['unknown'];
  final Object? pending = data['pendingSections'];
  final Object? annotated = data['annotatedSections'];
  final Object? characters = data['characters'];
  final StringBuffer out = StringBuffer('${data['title']}（${data['key']}）\n');
  if (data['series'] != null) out.writeln('系列：${data['series']}');
  if (data['aiAssigned'] != true) {
    out.writeln('没有指派「有声书选角」的 AI 提供商（设置 › AI），只能由外部 AI 自己标');
  }
  out
    ..writeln(
      '已标注 ${annotated is List ? annotated.length : 0} 章；'
      '没标的章：${pending is List && pending.isNotEmpty ? pending.join(',') : '无'}；'
      '要复核 ${data['review']} 句',
    )
    ..writeln('标注：${_annotateTask(data['annotate'])}')
    ..writeln('旁白：${_voice(data['narrator'])}')
    ..writeln(
      '不明说话人：${unknown is Map ? unknown['lines'] : 0} 句，${_voice(unknown)}',
    )
    ..write(
      renderCtlTable(
        <Object?>[
          if (characters is List)
            for (final Object? c in characters)
              if (c is Map)
                <Object?, Object?>{
                  ...c,
                  'voice': _voice(c),
                  'avatars': _avatarCount(c['avatars']),
                },
        ],
        const <(String, String)>[
          ('角色', 'name'),
          ('句', 'lines'),
          ('声音', 'voice'),
          ('头像', 'avatars'),
          ('性别', 'gender'),
          ('年龄', 'age'),
          ('说明', 'description'),
        ],
        empty: '还没有角色（标注：tts-studio annotate，或 cast-lines-set --annotation）',
      ),
    );
  return out.toString();
}

/// 头像几张、表情图几张；没有为「无」。
String _avatarCount(Object? avatars) {
  if (avatars is! List || avatars.isEmpty) return '无';
  final int moods = avatars.fold(
    0,
    (int n, Object? a) =>
        n +
        switch (a) {
          {'moods': final List<Object?> list} => list.length,
          _ => 0,
        },
  );
  return '${avatars.length} 张${moods == 0 ? '' : '，表情 $moods'}';
}

String _renderCastImages(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final String images = renderCtlTable(
    data,
    const <(String, String)>[
      ('编号', 'illustration'),
      ('章', 'section'),
      ('宽', 'width'),
      ('高', 'height'),
      ('文件', 'path'),
    ],
    listKey: 'illustrations',
    empty: '这本书没有能用的插画',
  );
  final Object? volumes = data['volumes'];
  if (volumes is! List || volumes.length < 2) return images;
  final String others = renderCtlTable(volumes, const <(String, String)>[
    ('卷', 'volume'),
    ('书名', 'title'),
  ]);
  return '$images\n同系列各卷（--volume）：\n$others';
}

String _renderCastAvatar(Object? data) {
  final Object? character = data is Map ? data['character'] : null;
  if (character is! Map) return renderCtlJson(data);
  final Object? avatars = character['avatars'];
  final List<Object?> rows = <Object?>[
    if (avatars is List)
      for (final Object? a in avatars)
        if (a is Map)
          <Object?, Object?>{
            ...a,
            'start':
                '${a['startVolume'] ?? '未导入：${a['pendingVolume']}'} '
                '第 ${a['startSection']} 章',
            'moods': (a['moods'] as List<Object?>).join(' '),
          },
  ];
  final String table = renderCtlTable(rows, const <(String, String)>[
    ('avatar', 'avatar'),
    ('起用', 'start'),
    ('写在', 'from'),
    ('表情', 'moods'),
    ('文件', 'path'),
  ], empty: '没有头像');
  return '${character['name']} 的头像：\n$table';
}

const List<(String, String)> _castLineColumns = <(String, String)>[
  ('id', 'lineId'),
  ('rev', 'rev'),
  ('说话人', 'speaker'),
  ('情绪', 'emotion'),
  ('来源', 'source'),
  ('复核', 'review'),
  ('文字', 'text'),
];

String _renderCastLines(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? next = data['nextOffset'];
  return '共 ${data['total']} 句\n'
      '${renderCtlTable(data, _castLineColumns, listKey: 'lines', empty: '没有句子')}'
      '${next == null ? '' : '\n下一页：--offset $next'}';
}

const List<(String, String)> _cueLineColumns = <(String, String)>[
  ('cue', 'cue'),
  ('rev', 'rev'),
  ('章', 'section'),
  ('说话人', 'speaker'),
  ('字幕', 'text'),
];

String _renderCueLines(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? next = data['nextOffset'];
  return '共 ${data['total']} 条\n'
      '${renderCtlTable(data, _cueLineColumns, listKey: 'cues', empty: '没有这样的字幕')}'
      '${next == null ? '' : '\n下一页：--offset $next'}';
}

String _renderCueLinesSet(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  return <String>[
    '${data['dryRun'] == true ? '只检查，没有写入：会写' : '写了'} ${data['set']} 条'
        '（${data['changed']} 条有变化）',
    for (final Object? item in data['rejected']! as List<Object?>)
      if (item is Map) '退回 ${item['cue']}：${item['reason']}',
  ].join('\n');
}

String _renderCastVoice(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final Object? character = data['character'];
  return '${character is Map ? character['name'] : ''}：${_voice(character)}'
      '（写进${data['scope'] == 'series' ? '系列' : '本书'}）';
}

String _renderCastLine(Object? data) => data is Map
    ? renderCtlTable(<Object?>[data['line']], _castLineColumns)
    : renderCtlJson(data);

String _renderCastLinesSet(Object? data) {
  if (data is! Map) return renderCtlJson(data);
  final StringBuffer out = StringBuffer(
    '${data['dryRun'] == true ? '只检查，没有写入：会写' : '写了'} ${data['set']} 句'
    '（${data['changed']} 句有变化），还要复核 ${data['review']} 句',
  );
  if (data['characters'] != null) {
    out.write('\n角色：收下 ${data['characters']} 条');
  }
  if (data['finishedSections'] case final List<Object?> done) {
    out.write(
      '\n标成已标注的章：${done.isEmpty ? '无' : done.join(',')}'
      '（${data['unlabelled']} 句台词没标，记成不明）',
    );
  }
  for (final Object? item
      in data['rejectedCharacters'] as List<Object?>? ?? const <Object?>[]) {
    if (item is Map) {
      out.write('\n没收的角色 ${item['name']}：${item['reason']}');
    }
  }
  for (final Object? item
      in data['rejected'] as List<Object?>? ?? const <Object?>[]) {
    if (item is! Map) continue;
    final Object? now = item['current'];
    out.write(
      '\n退回 ${item['line']}：${item['reason']}'
      '${now is Map ? '（现在是 ${now['speaker']}，rev ${now['rev']}）' : ''}',
    );
  }
  return out.toString();
}
