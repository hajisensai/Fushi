/// 有声书制作台（小说 TTS 有声书）的操作声明。实现在 app
/// `fushi/lib/src/ops/ctl_tts_studio_routes.dart`（与制作台页面共用
/// `fushi/lib/src/media/audiobook/tts/studio/tts_studio_actions.dart` 的同一份判据与
/// 发起入口），CLI 命令在 `commands/tts_studio_commands.dart`，都引用这里的同一个对象。
/// 漫画有声是另一个域（`tts.manga.*`，`ctl_tts_routes.dart`）。
///
/// 风险与撤销：
/// - 读（voices / book / status / unvoiced）：只读，直接执行。
/// - `tts.studio.render`：irreversible。选了在线声音（默认声音或选角 / 系列指派里的
///   任一声音）就会向那家服务按句发请求（可能按量计费，撤销收不回）；做完时制作
///   出来的有声书按章合并（只换这次做的章，没选的章保留），导入的有声书整本被替换
///   （制作台确认框同一句话）。所以执行前要用户确认：AI 出
///   确认卡，CLI 要 `--yes`（表态参数 `confirm`，实现读不到，由绑定时的门判）。
///   排队 / 在跑时可用 `tts.studio.cancel` 停下。
/// - `tts.studio.cancel`：write，撤销 = 重新排上（`retry`，从停下处接着做）。
/// - `tts.studio.cast` / `tts.studio.cast.lines`：角色表与逐句说话人，只读。
/// - `tts.studio.cast.annotate`：write + 先确认。把所选章的正文发给指派给「有声书选角」的 AI
///   提供商（按量计费），每次都要用户表态（`consentUpload`）；撤销 = 停下并把选角表退回标注
///   前（发出去的正文收不回；系列角色表里学到的人名保留，只增不改）。外部 AI 发起时先问用户
///   用 API 还是外部 AI 自己标（[annotate] 的 `aiUses`）；自己标走 `tts.studio.cast.lines` 读、
///   `tts.studio.cast.lines.set` 写，与内置标注同一套校验。
/// - `tts.studio.cast.annotate-cancel`：停下标注，没有可撤销的内容（已标完的章保留）。
/// - `tts.studio.cast.voice.set` / `tts.studio.cast.line.set` /
///   `tts.studio.cast.lines.set`（一次改多句，可顺带写情绪；`annotation` = 整章标注，连角色表
///   一起交；都不经 AI 提供商）：write，条件撤销，只退自己改过的那几条。逐句带读取时的
///   `rev`，读取之后被改过的句子单独退回，不覆盖。
/// - `tts.studio.cast.cues` / `tts.studio.cast.cues.set`：有声书里没对上正文的字幕是谁说的（读 / write，条件撤销）。
///   没有正文坐标，记在选角表的 `cues` 里，只管播放时的名字、气泡与头像。
/// - `tts.studio.cast.illustrations`：书内插画，只读。
/// - `tts.studio.cast.avatar.set` / `.remove` / `.mood.set` / `.mood.remove`：角色头像与
///   表情图，write，条件撤销；换下来的图片留 30 天供撤销放回。
/// - 互斥：一本书同时只有一处 AI 在改选角表；标注期间不能制作 / 重试 / 改选角，导入导出
///   有声书包期间不能改选角，制作在排队时不能标注（判据在 app 的 `ttsCastEditBlocker` /
///   `ttsRenderAdmissionCode`，与制作台页面同一份）。
/// - `tts.studio.retry`：irreversible（续跑同样会请求在线服务、做完同样换掉所做章的音频），
///   与制作台「重试」按钮一样不另要 `--yes`；AI 照不可逆操作出确认卡。
///
/// 按章合并（PR #4885 接手）：`sections` 不给时的默认范围与制作台默认选择同一规则
/// （已有制作出来的章时只做还没有音频的章），`tts.studio.book` 列出各章 `hasAudio`
/// 与 `defaultSections`。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class TtsStudioOps {
  /// 路由根。
  static const String root = '/api/admin/tts/studio';

  /// 一本书。
  static const String book = '$root/books/:key';

  /// 停顿预设名（与 app `TtsPausePreset` 的 name 一致，app 测试对齐）。
  static const List<String> pausePresets = <String>[
    'none',
    'standard',
    'literary',
    'brisk',
  ];

  /// 在线声音被限流时怎么办（与 app `TtsRateLimitAction` 的 name 一致）。
  static const List<String> rateLimitActions = <String>['waitRetry', 'pause'];

  /// 在线声音同时请求数的档位与每句间隔上限（与 app `kTtsRenderOnlineConcurrencyChoices`
  /// / `kTtsRenderMaxSentenceGapMs` 一致，app 测试对齐；校验在 app 的发起入口）。
  static const List<int> onlineConcurrencyChoices = <int>[1, 2, 4];
  static const int maxSentenceGapMs = 2000;

  /// 未配音列表一页默认 / 最多几句。
  static const int unvoicedDefaultLimit = 100;
  static const int unvoicedMaxLimit = 500;

  static const OpParam key = OpParam.entityRef(
    'key',
    description: 'Book key book:<bookKey> (see library ls; EPUB books only).',
    required: true,
    inPath: true,
  );

  static const OpSpec voices = OpSpec(
    id: 'tts.studio.voices',
    method: 'GET',
    pattern: '$root/voices',
    summary:
        'Voices usable for a novel audiobook render (voice presets and '
        'voice-pack reference groups): id, name, engine, whether it is an '
        'online service (requests may be billed by the provider) and whether '
        'it is usable now (missing settings are listed).',
  );

  static const OpSpec overview = OpSpec(
    id: 'tts.studio.book',
    method: 'GET',
    pattern: book,
    summary:
        'Audiobook studio overview of an EPUB book: chapters (section number, '
        'title, sentence and character counts, whether it has audio), the '
        'book\'s audiobook (none / generated: renders merge by chapter / '
        'imported: a render replaces it), the chapters a render does when '
        'none are given, the voice and options a render uses when not given '
        '(the last run\'s choices), the online voices such a render would '
        'call, the number of unvoiced lines and the latest render job.',
    params: <OpParam>[key],
  );

  static const OpSpec status = OpSpec(
    id: 'tts.studio.status',
    method: 'GET',
    pattern: '$book/status',
    summary:
        'Latest render job of a book (null = none): status, phase, progress, '
        'error code, lines left unvoiced; plus the unvoiced line count.',
    params: <OpParam>[key],
  );

  static const OpParam unvoicedOffset = OpParam.integer(
    'offset',
    description: 'Skip this many lines (paging).',
    min: 0,
  );

  static const OpParam unvoicedLimit = OpParam.integer(
    'limit',
    description:
        'Lines per page (default $unvoicedDefaultLimit, at most '
        '$unvoicedMaxLimit).',
    min: 1,
  );

  static const OpSpec unvoiced = OpSpec(
    id: 'tts.studio.unvoiced',
    method: 'GET',
    pattern: '$book/unvoiced',
    summary:
        'Lines a render left unvoiced (silence placeholders in the audiobook): '
        'line id (<section>:<offset>), text, last failure code, attempts.',
    params: <OpParam>[key, unvoicedOffset, unvoicedLimit],
  );

  static const OpParam sections = OpParam.stringList(
    'sections',
    description:
        'Chapters to render: section numbers from tts.studio.book. Omit for '
        'the studio default: the chapters without audio when the book has a '
        'generated audiobook, else every chapter (defaultSections in '
        'tts.studio.book).',
  );

  static const OpParam voice = OpParam.string(
    'voice',
    description:
        'Default voice id (tts.studio.voices) for lines without a cast '
        'assignment. Omit for the default shown by tts.studio.book.',
  );

  static const OpParam verify = OpParam.boolean(
    'verify',
    description:
        'Check the result with on-device speech recognition and flag lines '
        'that sound wrong (default on where supported).',
  );

  static const OpParam pause = OpParam.string(
    'pause',
    description: 'Pause style between sentences / paragraphs / scenes.',
    enumValues: pausePresets,
  );

  static const OpParam loudness = OpParam.boolean(
    'loudness',
    description: 'Normalize loudness when encoding.',
  );

  static const OpParam onlineConcurrency = OpParam.integer(
    'onlineConcurrency',
    description:
        'Online voices: parallel requests, 1, 2 or 4 (omit = the last run\'s '
        'choice, else the voice preset\'s own setting).',
    min: 1,
  );

  static const OpParam sentenceGapMs = OpParam.integer(
    'sentenceGapMs',
    description:
        'Online voices: wait after each request, milliseconds '
        '(0..$maxSentenceGapMs).',
    min: 0,
  );

  static const OpParam onRateLimit = OpParam.string(
    'onRateLimit',
    description:
        'Online voices on HTTP 429: waitRetry (back off and continue) or '
        'pause (stop the job; retry resumes).',
    enumValues: rateLimitActions,
  );

  static const OpParam confirm = OpParam.userGate(
    'confirm',
    description:
        'User agreed to start the render (online voices may be billed; the '
        'finished render replaces the audio of the chapters it renders, or '
        'the whole audiobook when it was imported).',
  );

  static const OpSpec render = OpSpec(
    id: 'tts.studio.render',
    method: 'POST',
    pattern: '$book/render',
    summary:
        'Queue a text-to-speech audiobook render of an EPUB book, like Start '
        'in the Audiobook studio (same checks). Online voices send every '
        'line to that provider (may be billed). When the job finishes, a '
        'generated audiobook keeps the chapters this run left out and gets '
        'the rendered ones (merge by chapter); an imported audiobook is '
        'replaced whole by this run\'s chapters. Refused '
        'while a job of the book is queued or running. Options not given '
        'keep the last run\'s choices. tts.studio.cancel stops it.',
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[
      key,
      sections,
      voice,
      verify,
      pause,
      loudness,
      onlineConcurrency,
      sentenceGapMs,
      onRateLimit,
      confirm,
    ],
  );

  static const OpSpec cancel = OpSpec(
    id: 'tts.studio.cancel',
    method: 'POST',
    pattern: '$book/render/cancel',
    summary:
        'Cancel the queued / running render of a book. Chapters already '
        'encoded are kept for a later retry. Undo queues it again.',
    risk: OpRisk.write,
    params: <OpParam>[key],
  );

  static const OpSpec retry = OpSpec(
    id: 'tts.studio.retry',
    method: 'POST',
    pattern: '$book/render/retry',
    summary:
        'Retry the failed or cancelled render of a book, resuming after the '
        'chapters already encoded (same voice and options). Like render: '
        'online voices are called again and the finished job replaces the '
        'audio of the chapters it renders (an imported audiobook whole).',
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[key],
  );

  /// 选角表。
  static const String castRoot = '$book/cast';

  /// 旁白 / 不明说话人在线上的名字（与漫画有声 `tts.manga.*` 相同）。
  static const String narrator = 'narrator';
  static const String unknown = 'unknown';

  /// 角色声音写到哪一层。
  static const List<String> voiceScopes = <String>['book', 'series'];

  /// 逐句说话人一页默认 / 最多几句。
  static const int castLinesDefaultLimit = 100;
  static const int castLinesMaxLimit = 500;

  static const OpSpec cast = OpSpec(
    id: 'tts.studio.cast',
    method: 'GET',
    pattern: castRoot,
    summary:
        'Cast of an EPUB book for multi-voice audiobooks: characters '
        '(aliases, gender, age, description, line count, voice and whether '
        'it comes from the book or its series, portraits with their image '
        'file, first volume / chapter and mood images; fromSeries = known '
        'from other volumes, no line here yet), the narrator and unknown '
        'speakers, who tells each first-person chapter (narrators), '
        'annotated chapters, lines worth reviewing, '
        'whether an AI provider is assigned and the latest AI annotation '
        'task. voice null = the default voice of the render.',
    params: <OpParam>[key],
  );

  static const OpParam castSection = OpParam.integer(
    'section',
    description: 'Only this chapter (section number from tts.studio.book).',
    min: 0,
  );

  static const OpParam castSpeaker = OpParam.string(
    'speaker',
    description: 'Only lines of this character, or narrator / unknown.',
  );

  static const OpParam castReview = OpParam.boolean(
    'review',
    description:
        'Only lines worth checking: unknown speaker, low confidence or '
        'guessed without any cue.',
  );

  static const OpParam castAll = OpParam.boolean(
    'all',
    description:
        'Also list plain narration (default: labelled lines and lines with '
        'quotation marks).',
  );

  static const OpParam castOffset = OpParam.integer(
    'offset',
    description: 'Skip this many lines (paging).',
    min: 0,
  );

  static const OpParam castLimit = OpParam.integer(
    'limit',
    description:
        'Lines per page (default $castLinesDefaultLimit, at most '
        '$castLinesMaxLimit).',
    min: 1,
  );

  static const OpSpec castLines = OpSpec(
    id: 'tts.studio.cast.lines',
    method: 'GET',
    pattern: '$castRoot/lines',
    summary:
        'Who speaks each line of a book, in reading order: line id '
        '(<section>:<offset>), rev (fingerprint of the line, needed by '
        'tts.studio.cast.lines.set), text, dialogue (inside quotation '
        'marks), speaker, kind, emotion, intensity, beat and acting note '
        '(tone) when labelled, whether the user or the AI set it, confidence '
        'and whether it is worth reviewing. Words the user masked appear as '
        '[[SETTING_...]] markers: keep them as they are.',
    params: <OpParam>[
      key,
      castSection,
      castSpeaker,
      castReview,
      castAll,
      castOffset,
      castLimit,
    ],
  );

  static const OpParam annotateSections = OpParam.stringList(
    'sections',
    description:
        'Chapters to annotate: section numbers from tts.studio.book. Omit '
        'for every chapter not annotated yet.',
  );

  static const OpParam annotateAgain = OpParam.boolean(
    'again',
    description:
        'Also redo chapters that are already annotated (lines the user '
        'edited are kept).',
  );

  static const OpParam consentUpload = OpParam.userGate(
    'consentUpload',
    description:
        'User agreed to send the text of these chapters to the AI provider '
        'assigned to audiobook casting (may be billed).',
  );

  static const OpSpec annotate = OpSpec(
    id: 'tts.studio.cast.annotate',
    method: 'POST',
    pattern: '$castRoot/annotate',
    summary:
        'Start AI speaker annotation of a book in the background, like '
        'Annotate speakers in the Audiobook studio: builds the character '
        'list, then assigns every line. Sends the chapter text to the AI '
        'provider assigned to audiobook casting (may be billed). Refused '
        'while a render of the book is queued or its audiobook package is '
        'being imported / exported. Undo stops it and restores the cast from '
        'before (until the app restarts).',
    risk: OpRisk.write,
    confirm: true,
    longRunning: true,
    aiUses: <OpAiUse>[OpAiUse.primary('audiobookCast')],
    params: <OpParam>[key, annotateSections, annotateAgain, consentUpload],
  );

  static const OpSpec annotateCancel = OpSpec(
    id: 'tts.studio.cast.annotate-cancel',
    method: 'POST',
    pattern: '$castRoot/annotate/cancel',
    summary:
        'Stop the running speaker annotation of a book (chapters already '
        'annotated are kept).',
    risk: OpRisk.irreversible,
    params: <OpParam>[key],
  );

  static const OpParam character = OpParam.string(
    'name',
    description:
        'Character name or alias from tts.studio.cast, or narrator / unknown.',
    required: true,
    inPath: true,
  );

  static const OpParam castVoice = OpParam(
    'voice',
    OpParamType.string,
    description:
        'Voice id from tts.studio.voices; empty string clears the assignment '
        'of that scope.',
    required: true,
    blankIsValue: true,
  );

  static const OpParam scope = OpParam.string(
    'scope',
    description:
        'Where the assignment goes: series (default when the book belongs to '
        'one: every volume uses it) or book (this book only).',
    enumValues: voiceScopes,
  );

  static const OpSpec setVoice = OpSpec(
    id: 'tts.studio.cast.voice.set',
    method: 'PUT',
    pattern: '$castRoot/voices/:name',
    summary:
        'Choose the voice of a character (or the narrator / unknown '
        'speakers) in a book\'s audiobook. Used by the next render; chapters '
        'whose voices changed have to be rendered again.',
    risk: OpRisk.write,
    params: <OpParam>[key, character, castVoice, scope],
  );

  static const OpParam line = OpParam.string(
    'line',
    description: 'Line id <section>:<offset> from tts.studio.cast.lines.',
    required: true,
    inPath: true,
  );

  static const OpParam speaker = OpParam.string(
    'speaker',
    description:
        'Character name or alias from tts.studio.cast, or narrator / unknown.',
    required: true,
  );

  static const OpParam newCharacter = OpParam.boolean(
    'newCharacter',
    description: 'speaker is a new character that is not in the cast yet.',
  );

  static const OpSpec setLine = OpSpec(
    id: 'tts.studio.cast.line.set',
    method: 'PUT',
    pattern: '$castRoot/lines/:line',
    summary:
        'Set who speaks one line. The line is marked as user-edited: later '
        'annotation keeps it. Used by the next render.',
    risk: OpRisk.write,
    params: <OpParam>[key, line, speaker, newCharacter],
  );

  static const OpParam assignments = OpParam.objectList(
    'lines',
    description:
        'Lines to set: [{"line": "<section>:<offset>", "rev": "<rev>", '
        '"speaker": "<name>", "emotion": "joy"}]. line and rev come from '
        'tts.studio.cast.lines; a line changed since then is returned in '
        'rejected (changed_since_read) with its current content instead of '
        'being overwritten. speaker is a character name or alias, or '
        'narrator / unknown. emotion is optional: neutral, joy, sadness, '
        'anger, surprise, fear, disgust, embarrassment, tenderness or '
        'tension; omit it to keep the current one, none (or null) clears it. '
        'It picks the character\'s expression picture during playback (joy, '
        'sadness, anger) and also changes how the line is voiced by the next '
        'render. With annotation also accepted: kind (spoken, shout, mutter, '
        'thought or monologue), intensity (0-100, of the emotion), beat '
        '(extra pause after the line in ms, 0-10000), tone (short acting '
        'note in the language of the book), confidence (0-1) and evidence '
        '(explicit, anaphoric or implicit); fields left out are cleared.',
  );

  static const OpParam newCharacters = OpParam.stringList(
    'newCharacters',
    description:
        'Speakers in lines that are new characters, not in the cast yet.',
  );

  static const OpParam castEdits = OpParam.objectList(
    'characters',
    description:
        'Cast changes applied before lines, checked like those of the '
        'built-in annotation: {"op": "add" or "update", "name", "aliases": '
        '[], "gender": "female" / "male", "age": "child" / "teen" / "adult" '
        '/ "elderly", "desc": one short phrase about persona and way of '
        'speaking} fills in what is missing and never overwrites; {"op": '
        '"merge", "name", "into"} when two names are one person. Use names as '
        'the book writes them; words like "I" are not names. When a chapter '
        'is told in the first person add "pov": true, "self": ["<word used '
        'for I>"] and "section": <chapter> to the narrator; the narrators of '
        'that chapter are replaced by the ones given in this call.',
  );

  static const OpParam annotation = OpParam.boolean(
    'annotation',
    description:
        'Save lines as AI annotation instead of user edits: unsure ones go '
        'to review, a later annotation may replace them, and lines the user '
        'edited are left alone (rejected as edited_by_user). Use it when you '
        'annotate the book in place of tts.studio.cast.annotate.',
  );

  static const OpParam finishedSections = OpParam.stringList(
    'finishedSections',
    description:
        'Chapters now read to the end: they are marked as annotated, lines '
        'in quotation marks nobody labelled become unknown (to review) and '
        'other unlabelled lines the narrator\'s. A chapter with a line '
        'returned as changed_since_read in this call stays open.',
  );

  static const OpParam castDryRun = OpParam.boolean(
    'dryRun',
    description: 'Only check and report, change nothing.',
  );

  static const OpSpec setLines = OpSpec(
    id: 'tts.studio.cast.lines.set',
    method: 'PUT',
    pattern: '$castRoot/lines',
    summary:
        'Set who speaks many lines at once, and optionally the emotion of '
        'each line, after reading the chapter with tts.studio.cast.lines '
        '(all = true). No AI provider is called. With annotation, characters '
        'and finishedSections it does the whole job of '
        'tts.studio.cast.annotate chapter by chapter. An unknown line, '
        'speaker, kind or emotion refuses the whole batch; lines changed '
        'since they were read are returned in rejected and the rest is '
        'written. Without annotation the lines are marked as user-edited: '
        'later annotation keeps them. Used by the next render.',
    risk: OpRisk.write,
    params: <OpParam>[
      key,
      assignments,
      newCharacters,
      castEdits,
      annotation,
      finishedSections,
      castDryRun,
    ],
  );

  static const OpParam cueAll = OpParam.boolean(
    'all',
    description:
        'Also list the subtitle lines that match the book text, for context '
        '(their speaker comes from tts.studio.cast.lines).',
  );

  static const OpParam cueSection = OpParam.integer(
    'section',
    description:
        'Only lines played in this chapter (section number from '
        'tts.studio.book).',
    min: 0,
  );

  static const OpSpec cueLines = OpSpec(
    id: 'tts.studio.cast.cues',
    method: 'GET',
    pattern: '$castRoot/cues',
    summary:
        'Subtitle lines of the audiobook that match no text of the book '
        '(announcements, added words, dialogue the matching missed), in '
        'playing order: cue id, rev (needed by tts.studio.cast.cues.set), '
        'time in the audio file, chapter, text, aligned, speaker (null = '
        'not set: playback guesses narration or dialogue from quotation '
        'marks) and emotion. Words the user masked appear as '
        '[[SETTING_...]] markers: keep them as they are.',
    params: <OpParam>[key, cueSection, cueAll, castOffset, castLimit],
  );

  static const OpParam cueAssignments = OpParam.objectList(
    'cues',
    description:
        'Subtitle lines to set: [{"cue": "<id>", "rev": "<rev>", "speaker": '
        '"<name>", "emotion": "joy"}]. cue and rev come from '
        'tts.studio.cast.cues. speaker is a character name or alias, '
        'narrator (announcements) or unknown; null clears it. emotion is '
        'optional: omit it to keep the current one, none (or null) clears '
        'it; it picks the expression picture during playback.',
    required: true,
  );

  static const OpParam newCueCharacters = OpParam.stringList(
    'newCharacters',
    description:
        'Speakers in cues that are new characters, not in the cast yet.',
  );

  static const OpSpec setCueLines = OpSpec(
    id: 'tts.studio.cast.cues.set',
    method: 'PUT',
    pattern: '$castRoot/cues',
    summary:
        'Set who speaks subtitle lines that match no text of the book, after '
        'reading them with tts.studio.cast.cues. Only changes who is shown '
        'while the audiobook plays (name, bubble, portrait); renders do not '
        'use it. An unknown cue or speaker refuses the whole batch; lines '
        'changed since they were read, and lines that match the book by now '
        '(aligned: use tts.studio.cast.lines.set), are returned in rejected '
        'and the rest is written.',
    risk: OpRisk.write,
    params: <OpParam>[key, cueAssignments, newCueCharacters, castDryRun],
  );

  /// 表情图的四种表情（与 app `BookMood` 的 name 一致，app 测试对齐）。
  static const List<String> moods = <String>['smile', 'laugh', 'sad', 'angry'];

  static const OpParam illustrationVolume = OpParam.entityRef(
    'volume',
    description:
        'Volume to take illustrations from: item key book:<bookKey> of a book '
        'in the same series (default: this book).',
  );

  static const OpSpec illustrations = OpSpec(
    id: 'tts.studio.cast.illustrations',
    method: 'GET',
    pattern: '$castRoot/illustrations',
    summary:
        'Illustrations inside a book that can be used as character portraits: '
        'number, image file, chapter and pixel size, plus the volumes of its '
        'series. Look at the image files to find a face and its crop square.',
    params: <OpParam>[key, illustrationVolume],
  );

  static const OpParam avatarImage = OpParam.readPath(
    'image',
    description:
        'Absolute path of a local image file (it is copied, the original is '
        'not needed afterwards). Give either image or illustration.',
  );

  static const OpParam illustration = OpParam.integer(
    'illustration',
    description:
        'Number of an illustration from tts.studio.cast.illustrations (of '
        'volume). Give either image or illustration.',
    min: 1,
  );

  static const OpParam crop = OpParam.string(
    'crop',
    description:
        'Square to cut out, in pixels of the source image: "<x>,<y>,<size>" '
        '(top left corner and side). Default: the largest centred square.',
  );

  static const OpParam startVolume = OpParam.entityRef(
    'startVolume',
    description:
        'Volume the portrait is used from: item key book:<bookKey> of a book '
        'in the series. Default: the volume of the illustration (scope '
        'series), else this book.',
  );

  static const OpParam startSection = OpParam.integer(
    'startSection',
    description:
        'Chapter of that volume the portrait is used from (section number). '
        'Default: the chapter of the illustration, else 0. A portrait that '
        'already starts at the same place is replaced.',
    min: 0,
  );

  static const OpParam avatarScope = OpParam.string(
    'scope',
    description:
        'Where the portrait goes: series (default when the book belongs to '
        'one: every volume uses it) or book (this book only).',
    enumValues: voiceScopes,
  );

  static const OpSpec setAvatar = OpSpec(
    id: 'tts.studio.cast.avatar.set',
    method: 'POST',
    pattern: '$castRoot/avatars/:name',
    summary:
        'Give a character (or the narrator / unknown speakers) a portrait '
        'from a local image or an illustration of the book, shown while the '
        'audiobook plays. A character can have several, each used from a '
        'given volume and chapter on. Mood images belong to one portrait: a '
        'new portrait starts without them.',
    risk: OpRisk.write,
    params: <OpParam>[
      key,
      character,
      avatarImage,
      illustration,
      illustrationVolume,
      crop,
      startVolume,
      startSection,
      avatarScope,
    ],
  );

  static const OpParam avatar = OpParam.entityRef(
    'avatar',
    description:
        'Which portrait: its avatar id from tts.studio.cast. Can be omitted '
        'when the character has only one.',
  );

  static const OpSpec removeAvatar = OpSpec(
    id: 'tts.studio.cast.avatar.remove',
    method: 'DELETE',
    pattern: '$castRoot/avatars/:name',
    summary:
        'Remove a portrait of a character together with its mood images. '
        'Undo puts them back.',
    risk: OpRisk.write,
    params: <OpParam>[key, character, avatar],
  );

  static const OpParam mood = OpParam(
    'mood',
    OpParamType.string,
    description: 'Mood of the image.',
    required: true,
    inPath: true,
    enumValues: moods,
  );

  static const OpSpec setMood = OpSpec(
    id: 'tts.studio.cast.avatar.mood.set',
    method: 'PUT',
    pattern: '$castRoot/avatars/:name/moods/:mood',
    summary:
        'Add or replace the mood image of a portrait (smile, laugh, sad, '
        'angry): shown instead of the portrait on lines with that mood. Has '
        'to show the same character.',
    risk: OpRisk.write,
    params: <OpParam>[
      key,
      character,
      mood,
      avatar,
      avatarImage,
      illustration,
      illustrationVolume,
      crop,
    ],
  );

  static const OpSpec removeMood = OpSpec(
    id: 'tts.studio.cast.avatar.mood.remove',
    method: 'DELETE',
    pattern: '$castRoot/avatars/:name/moods/:mood',
    summary:
        'Remove the mood image of a portrait; lines with that mood show the '
        'portrait again. Undo puts it back.',
    risk: OpRisk.write,
    params: <OpParam>[key, character, mood, avatar],
  );
}
