/// 有声书制作台（小说 TTS 有声书）的操作声明。实现在 app
/// `fushi/lib/src/ops/ctl_tts_studio_routes.dart`（与制作台页面共用
/// `fushi/lib/src/media/audiobook/tts/studio/tts_studio_actions.dart` 的同一份判据与
/// 发起入口），CLI 命令在 `commands/tts_studio_commands.dart`，都引用这里的同一个对象。
/// 漫画有声是另一个域（`tts.manga.*`，`ctl_tts_routes.dart`）。
///
/// 风险与撤销：
/// - 读（voices / book / status / unvoiced）：只读，直接执行。
/// - `tts.studio.render`：irreversible。选了在线声音（默认声音或选角 / 系列指派里的
///   任一声音）就会向那家服务按句发请求（可能按量计费，撤销收不回）；做完时成品
///   替换这本书原有的有声书（制作台确认框同一句话）。所以执行前要用户确认：AI 出
///   确认卡，CLI 要 `--yes`（表态参数 `confirm`，实现读不到，由绑定时的门判）。
///   排队 / 在跑时可用 `tts.studio.cancel` 停下。
/// - `tts.studio.cancel`：write，撤销 = 重新排上（`retry`，从停下处接着做）。
/// - `tts.studio.retry`：irreversible（续跑同样会请求在线服务、做完同样替换有声书），
///   与制作台「重试」按钮一样不另要 `--yes`；AI 照不可逆操作出确认卡。
///
/// PR #4885（按章合并）合入后要改的：render 的说明里「替换原有有声书」只对导入的
/// 有声书成立，制作出来的有声书按章合并（没选的章保留）；`sections` 不给时的默认
/// 范围随制作台默认选择变成「还没有音频的章」。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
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
        'title, sentence and character counts), whether the book already has '
        'an audiobook, the voice and options a render uses when not given '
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
        'every chapter.',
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
        'finished render replaces the book\'s audiobook).',
  );

  static const OpSpec render = OpSpec(
    id: 'tts.studio.render',
    method: 'POST',
    pattern: '$book/render',
    summary:
        'Queue a text-to-speech audiobook render of an EPUB book, like Start '
        'in the Audiobook studio (same checks). Online voices send every '
        'line to that provider (may be billed). When the job finishes, the '
        'book\'s existing audiobook (imported or generated) is replaced by '
        'this run\'s chapters; chapters left out have no audio. Refused '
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
        'book\'s audiobook.',
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[key],
  );
}
