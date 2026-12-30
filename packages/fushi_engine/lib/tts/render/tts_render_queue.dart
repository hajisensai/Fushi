/// 「制作有声书」任务队列：整本（或选定章节）逐句合成 → 按章编码 → 可选语音识别
/// 校对 → 作为普通有声书入库。
///
/// 形态与 `AudiobookTranscribeImportQueue` 同构：
/// - 清单是一个 JSON 文件，原子写（`.tmp` → rename）；
/// - 单并发串行（合成占满 GPU / 在线配额，编码与识别也吃 CPU）；
/// - 进程退出时 running 的任务下次 [load] 回到 queued。逐句音频在 TTS 缓存里、
///   已编码的章在任务工作目录里，重跑会跳过已完成的部分；
/// - 真正的活由注入的 [TtsRenderRunner] 做，本类不 import 任何 EPUB / 数据库 /
///   ffmpeg 代码，测试用假端口即可覆盖全部编排；
/// - 任务工作目录（`<workRoot>/<job.id>/`，按章 m4a、混音中间文件）的生命周期
///   跟着清单条目走：条目被 [TtsRenderQueue.remove] 或被同一本书的新任务取代时
///   目录一起删，[TtsRenderQueue.load] 时清掉清单里已没有的孤儿目录。清单因此
///   每本书至多一条已结束任务，不再只增不减。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show ManagedFileWrites;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_notifier.dart';
import 'package:fushi_engine/tts/tts_provider.dart' show kTtsMaxConcurrency;
import 'package:path/path.dart' as p;

/// 任务 [jobId] 的工作目录（制作流程与队列共用这一个口径）。
Directory ttsRenderJobWorkDir(Directory workRoot, String jobId) =>
    Directory(p.join(workRoot.path, jobId));

enum TtsRenderJobStatus { queued, running, done, failed, cancelled }

/// 任务来源：小说整本（EPUB 正文 → 按章 m4a）或漫画一卷（演出稿 → 每句一段音频 +
/// 成品清单，见 `manga_audio_renderer.dart`）。清单里缺省 = [book]（旧任务）。
enum TtsRenderJobKind { book, manga }

/// 补回一句未配音的台词（漫画按 `lineId` = `p<页>b<块…>`；小说可按行键）。
/// 三种补法可以叠用：换重试候选里的下一个声音、手动指定声音、手动填写要念的文字。
/// 带 [seed] = 换这个种子重出一句**已生成**的句子（漫画按角色批量重生成）。
class TtsRenderLineRequest {
  const TtsRenderLineRequest({
    required this.lineId,
    this.voice,
    this.say,
    this.nextRetryVoice = false,
    this.seed,
  });

  final String lineId;
  final String? voice;
  final String? say;
  final bool nextRetryVoice;
  final int? seed;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': lineId,
    if (voice != null) 'v': voice,
    if (say != null) 'say': say,
    if (nextRetryVoice) 'next': true,
    if (seed != null) 'seed': seed,
  };

  static TtsRenderLineRequest? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String) return null;
    final Object? v = raw['v'];
    final Object? say = raw['say'];
    final Object? seed = raw['seed'];
    return TtsRenderLineRequest(
      lineId: raw['id'] as String,
      voice: v is String && v.isNotEmpty ? v : null,
      say: say is String ? say : null,
      nextRetryVoice: raw['next'] == true,
      seed: seed is int && seed >= 0 ? seed : null,
    );
  }
}

enum TtsRenderJobPhase {
  planning,
  synthesizing,
  encoding,
  verifying,
  importing,
}

/// 校对标出的一句（识别文字不符或句尾疑似多余人声）。
class TtsRenderFlag {
  const TtsRenderFlag({
    required this.sentence,
    required this.similarity,
    required this.heard,
    this.tailVocalization = false,
  });

  /// 计划里的句序（全书下标）。
  final int sentence;

  /// 0..1，归一化文本相似度。
  final double similarity;

  /// 语音识别听到的文本。
  final String heard;

  /// 声学提示，独立于文字相似度。
  final bool tailVocalization;

  Map<String, Object?> toJson() => <String, Object?>{
    'i': sentence,
    's': similarity,
    'h': heard,
    if (tailVocalization) 'tail': true,
  };

  static TtsRenderFlag? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? i = raw['i'], s = raw['s'], h = raw['h'];
    if (i is! int || s is! num || h is! String) return null;
    return TtsRenderFlag(
      sentence: i,
      similarity: s.toDouble(),
      heard: h,
      tailVocalization: raw['tail'] == true,
    );
  }
}

/// 在线声音被限流（HTTP 429）时整本书制作怎么办。
enum TtsRateLimitAction {
  /// 按服务端 `Retry-After` 退避后接着做（没给就指数退避）。
  waitRetry,

  /// 停下整个任务（已合成的句子留在缓存里，重试时从停下处接着做）。
  pause,
}

/// 制作参数「同时请求数」可选的档位（在线声音）。
const List<int> kTtsRenderOnlineConcurrencyChoices = <int>[1, 2, 4];

/// 制作参数「每句间隔」的上限（毫秒）。
const int kTtsRenderMaxSentenceGapMs = 2000;

class TtsRenderJob {
  TtsRenderJob({
    required this.id,
    required this.bookKey,
    required this.title,
    required this.presetId,
    required this.sections,
    required this.verify,
    required this.createdAt,
    required this.updatedAt,
    this.kind = TtsRenderJobKind.book,
    this.lineRequests = const <TtsRenderLineRequest>[],
    this.regenerate = const <int>[],
    this.pausePreset = 'standard',
    this.normalizeLoudness = true,
    this.opus = false,
    this.onlineConcurrency,
    this.sentenceGapMs = 0,
    this.rateLimitAction = TtsRateLimitAction.waitRetry,
    this.replaces,
    this.status = TtsRenderJobStatus.queued,
    this.phase,
    this.done = 0,
    this.total = 0,
    this.error,
    this.errorDetail,
    this.flags = const <TtsRenderFlag>[],
    this.verified = false,
    this.unvoicedCauses = const <TtsUnvoicedCause>[],
  });

  final String id;
  final String bookKey;
  final String title;

  /// 用哪份声音预设（运行时按 id 取，凭据不进任务清单）。
  final String presetId;

  final TtsRenderJobKind kind;

  /// 非空 = 这是一次「补回」：只重合成这些句子（漫画），不跑整卷。
  final List<TtsRenderLineRequest> lineRequests;

  /// 要制作的章节下标（EPUB spine）。空 = 全书。
  final List<int> sections;

  /// 制作完用语音识别校对。
  final bool verify;

  /// 开始前丢弃这些句子（全书句序）的缓存音频，强制重新合成。
  final List<int> regenerate;

  /// 停顿预设名（`TtsPausePreset.name`）。
  final String pausePreset;

  /// 编码时做响度归一化（ffmpeg 量得了响度时；量不了就如实记 [loudnessSkipped]）。
  final bool normalizeLoudness;
  final bool opus;

  /// 在线声音同时发几个请求；null = 用声音预设自己的并发（`ttsEffectiveConcurrency`）。
  /// 只作用于在线引擎（本机 / 系统声音的并发由显卡与进程决定，不受它影响）。
  final int? onlineConcurrency;

  /// 在线声音每个请求之后等多久再发下一个（毫秒；命中缓存的句子不等）。
  final int sentenceGapMs;

  /// 在线声音被限流时怎么办。
  final TtsRateLimitAction rateLimitAction;

  /// 排这个任务时，这本书已有的、会被**整组替换**的有声书（不是制作台做的那种）的内容
  /// 标识；null = 那时没有这样的有声书。渲染要跑很久，入库时现有的若不是这一份（期间同步
  /// 拉来了另一份、用户另外导入了一份），就不能照排队时的打算替换它
  /// （[kTtsAudiobookChangedCode]）。
  String? replaces;

  /// 要求了响度归一化但本机 ffmpeg 不支持而跳过（UI 提示，不算失败）。
  bool loudnessSkipped = false;

  /// 合成失败、成品里先放了占位静音的句数（记在这本书的未配音账本里，可以补回）。
  /// 不算任务失败。
  int unvoiced = 0;

  /// 这次没配上的句子按（声音, 失败码）的汇总（`ttsUnvoicedCauses`）：任务完成时是成品里
  /// 占位静音的来由（与 [unvoiced] 同一批句子）；任务因某个声音一直失败而停下时
  /// （[TtsRenderStopped]）是停下前失败的句子，成品没换、旧音频照旧。
  List<TtsUnvoicedCause> unvoicedCauses;

  final int createdAt;
  int updatedAt;
  TtsRenderJobStatus status;
  TtsRenderJobPhase? phase;

  /// 当前阶段进度（句数 / 章数，按阶段而定）。
  int done;
  int total;

  /// 失败原因（稳定错误码或简短诊断，不含凭据 / 响应正文）。
  String? error;

  /// 失败的附加短参数名 / 安全细节（如 `unsupported_parameter` 对应的白名单参数名
  /// `instructions`，不含凭据与响应正文；用于 UI 提示与一键补救）。
  String? errorDetail;

  /// 校对结果：被标出的句子。
  List<TtsRenderFlag> flags;

  /// 校对确实跑过（模型不在 / 平台不支持时为 false，[flags] 为空不代表全对）。
  bool verified;

  bool get isTerminal =>
      status == TtsRenderJobStatus.done ||
      status == TtsRenderJobStatus.failed ||
      status == TtsRenderJobStatus.cancelled;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'bookKey': bookKey,
    'title': title,
    'presetId': presetId,
    if (kind != TtsRenderJobKind.book) 'kind': kind.name,
    if (lineRequests.isNotEmpty)
      'lines': <Object?>[
        for (final TtsRenderLineRequest r in lineRequests) r.toJson(),
      ],
    'sections': sections,
    'verify': verify,
    'regenerate': regenerate,
    'pause': pausePreset,
    'loudnorm': normalizeLoudness,
    if (opus) 'opus': true,
    'onlineConcurrency': ?onlineConcurrency,
    if (sentenceGapMs > 0) 'gapMs': sentenceGapMs,
    if (rateLimitAction != TtsRateLimitAction.waitRetry)
      'onRateLimit': rateLimitAction.name,
    'replaces': ?replaces,
    'loudnessSkipped': loudnessSkipped,
    if (unvoiced > 0) 'unvoiced': unvoiced,
    if (unvoicedCauses.isNotEmpty)
      'unvoicedBy': <Object?>[
        for (final TtsUnvoicedCause c in unvoicedCauses) c.toJson(),
      ],
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'status': status.name,
    'phase': phase?.name,
    'done': done,
    'total': total,
    'error': error,
    if (errorDetail != null) 'errorDetail': errorDetail,
    'flags': <Object?>[for (final TtsRenderFlag f in flags) f.toJson()],
    'verified': verified,
  };

  static TtsRenderJob fromJson(Map<String, Object?> json) {
    List<int> ints(Object? raw) => <int>[
      if (raw is List)
        for (final Object? v in raw)
          if (v is int) v,
    ];
    T byName<T extends Enum>(List<T> values, Object? raw, T fallback) {
      for (final T v in values) {
        if (v.name == raw) return v;
      }
      return fallback;
    }

    final Object? phase = json['phase'];
    final Object? flags = json['flags'];
    final Object? lines = json['lines'];
    final Object? unvoicedBy = json['unvoicedBy'];
    return TtsRenderJob(
        id: json['id']! as String,
        bookKey: json['bookKey']! as String,
        title: (json['title'] as String?) ?? '',
        presetId: (json['presetId'] as String?) ?? '',
        kind: byName(
          TtsRenderJobKind.values,
          json['kind'],
          TtsRenderJobKind.book,
        ),
        lineRequests: <TtsRenderLineRequest>[
          if (lines is List)
            for (final Object? l in lines)
              if (TtsRenderLineRequest.fromJson(l)
                  case final TtsRenderLineRequest r)
                r,
        ],
        sections: ints(json['sections']),
        verify: json['verify'] == true,
        regenerate: ints(json['regenerate']),
        pausePreset: (json['pause'] as String?) ?? 'standard',
        normalizeLoudness: json['loudnorm'] != false,
        opus: json['opus'] == true,
        onlineConcurrency: json['onlineConcurrency'] is int
            ? (json['onlineConcurrency']! as int).clamp(1, kTtsMaxConcurrency)
            : null,
        sentenceGapMs: json['gapMs'] is int
            ? (json['gapMs']! as int).clamp(0, kTtsRenderMaxSentenceGapMs)
            : 0,
        rateLimitAction: byName(
          TtsRateLimitAction.values,
          json['onRateLimit'],
          TtsRateLimitAction.waitRetry,
        ),
        replaces: json['replaces'] as String?,
        createdAt: (json['createdAt'] as int?) ?? 0,
        updatedAt: (json['updatedAt'] as int?) ?? 0,
        status: byName(
          TtsRenderJobStatus.values,
          json['status'],
          TtsRenderJobStatus.failed,
        ),
        phase: phase == null
            ? null
            : byName(
                TtsRenderJobPhase.values,
                phase,
                TtsRenderJobPhase.planning,
              ),
        done: (json['done'] as int?) ?? 0,
        total: (json['total'] as int?) ?? 0,
        error: json['error'] as String?,
        errorDetail: json['errorDetail'] as String?,
        flags: <TtsRenderFlag>[
          if (flags is List)
            for (final Object? f in flags)
              if (TtsRenderFlag.fromJson(f) case final TtsRenderFlag flag) flag,
        ],
        verified: json['verified'] == true,
        unvoicedCauses: <TtsUnvoicedCause>[
          if (unvoicedBy is List)
            for (final Object? c in unvoicedBy)
              if (TtsUnvoicedCause.fromJson(c)
                  case final TtsUnvoicedCause cause)
                cause,
        ],
      )
      ..loudnessSkipped = json['loudnessSkipped'] == true
      ..unvoiced = json['unvoiced'] is int ? json['unvoiced']! as int : 0;
  }
}

class TtsRenderCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final void Function() l in List<void Function()>.of(_listeners)) {
      l();
    }
    _listeners.clear();
  }

  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void throwIfCancelled() {
    if (_cancelled) throw const TtsRenderCancelled();
  }
}

class TtsRenderCancelled implements Exception {
  const TtsRenderCancelled();
}

/// 失败原因（[code] 进清单，UI 按它出文案）。
class TtsRenderFailure implements Exception {
  const TtsRenderFailure(this.code, [this.detail]);
  final String code;
  final String? detail;

  @override
  String toString() => detail == null
      ? 'TtsRenderFailure($code)'
      : 'TtsRenderFailure($code: $detail)';
}

/// 制作因为没配上的句子停下（判据见 `tts_unvoiced.dart`）：某个声音连续失败到熔断线、
/// 一句任务级失败，或整卷大半句子都没配上。成品没换，旧音频照旧可播。
///
/// [code] 照常进任务清单的失败码；[voice] 是让任务停下的声音（判不出是哪一个时为
/// null）；[causes] 是停下前这次失败的句子汇总，队列把它记进
/// [TtsRenderJob.unvoicedCauses]。
class TtsRenderStopped extends TtsRenderFailure {
  const TtsRenderStopped(
    String code, {
    String? detail,
    this.voice,
    this.causes = const <TtsUnvoicedCause>[],
  }) : super(code, detail);

  final String? voice;
  final List<TtsUnvoicedCause> causes;

  @override
  String toString() => 'TtsRenderStopped($code, voice: $voice)';
}

/// 没配上的句子的一类：哪个声音（null = 不是合成的句子：有声书片段 / 本地音频）、
/// 什么失败码、几句。
class TtsUnvoicedCause {
  const TtsUnvoicedCause({
    required this.voice,
    required this.code,
    required this.lines,
  });

  final String? voice;
  final String code;
  final int lines;

  Map<String, Object?> toJson() => <String, Object?>{
    'voice': ?voice,
    'code': code,
    'lines': lines,
  };

  static TtsUnvoicedCause? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? voice = raw['voice'],
        code = raw['code'],
        lines = raw['lines'];
    if (code is! String || lines is! int || lines <= 0) return null;
    return TtsUnvoicedCause(
      voice: voice is String && voice.isNotEmpty ? voice : null,
      code: code,
      lines: lines,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TtsUnvoicedCause &&
      other.voice == voice &&
      other.code == code &&
      other.lines == lines;

  @override
  int get hashCode => Object.hash(voice, code, lines);

  @override
  String toString() => 'TtsUnvoicedCause($voice, $code, $lines)';
}

/// 进度回报：阶段 + 本阶段完成 / 总数。
typedef TtsRenderProgress =
    void Function(TtsRenderJobPhase phase, int done, int total);

/// 制作端口：跑完返回校对结果（没校对返回 null）。
abstract interface class TtsRenderRunner {
  Future<({bool verified, List<TtsRenderFlag> flags})> run(
    TtsRenderJob job, {
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  });
}

/// [TtsRenderQueue.enqueue] 拒收：这本书现在被别处占着（[reason] 是原因码，由装配方的
/// [TtsRenderAdmission] 给出）。
class TtsRenderRejected implements Exception {
  const TtsRenderRejected(this.bookKey, this.reason);

  final String bookKey;
  final String reason;

  @override
  String toString() => 'TtsRenderRejected($bookKey, $reason)';
}

/// 排新任务 / 重试前的准入判据：返回原因码 = 拒收，null = 放行。
typedef TtsRenderAdmission = String? Function(String bookKey);

/// 这本书此刻有没有会被制作结果**整组替换**的有声书：有就返回它的内容标识，没有（没有有声
/// 书，或是制作台做的、按章合并）返回 null。
typedef TtsReplacedAudiobook = Future<String?> Function(String bookKey);

/// 失败码：渲染期间这本书的有声书换成了另一份，照原打算入库会整组盖掉它，所以没入库。
const String kTtsAudiobookChangedCode = 'audiobook_changed';

class TtsRenderQueue extends EngineChangeNotifier {
  TtsRenderQueue({
    required File store,
    required Directory workRoot,
    required TtsRenderRunner runner,
    DateTime Function()? now,
    TtsRenderAdmission? admission,
    TtsReplacedAudiobook? replacedAudiobook,
  }) : _store = store,
       _workRoot = workRoot,
       _runner = runner,
       _now = now ?? DateTime.now,
       _admission = admission,
       _replacedAudiobook = replacedAudiobook;

  /// 排新任务前的准入判据（null = 一律放行）。
  final TtsRenderAdmission? _admission;

  /// 排任务时取 [TtsRenderJob.replaces]（null = 宿主没有这回事）。
  final TtsReplacedAudiobook? _replacedAudiobook;

  Future<String?> _replacedBy(TtsRenderJobKind kind, String bookKey) async =>
      kind == TtsRenderJobKind.book
      ? await _replacedAudiobook?.call(bookKey)
      : null;

  final File _store;

  /// 各任务工作目录的根（每个任务一个 `<id>` 子目录）。
  final Directory _workRoot;
  final TtsRenderRunner _runner;
  final DateTime Function() _now;

  final List<TtsRenderJob> _jobs = <TtsRenderJob>[];
  TtsRenderCancelToken? _runningCancel;
  String? _runningId;
  Future<void>? _drainFuture;
  Future<void> _persistChain = Future<void>.value();
  Future<void>? _loadFuture;
  int _idSeq = 0;
  bool _closed = false;

  List<TtsRenderJob> get jobs => List<TtsRenderJob>.unmodifiable(_jobs);

  /// 这本书最近的一个任务（UI 展示用）。
  TtsRenderJob? latestFor(String bookKey) {
    for (final TtsRenderJob job in _jobs.reversed) {
      if (job.bookKey == bookKey) return job;
    }
    return null;
  }

  Future<void> load() => _loadFuture ??= _load();

  Future<void> _load() async {
    if (await _store.exists()) {
      try {
        final Object? decoded = jsonDecode(await _store.readAsString());
        for (final Object? raw in decoded! as List<Object?>) {
          final TtsRenderJob job = TtsRenderJob.fromJson(
            Map<String, Object?>.from(raw! as Map<Object?, Object?>),
          );
          if (job.status == TtsRenderJobStatus.running) {
            job
              ..status = TtsRenderJobStatus.queued
              ..phase = null;
          }
          _jobs.add(job);
        }
      } catch (e, stack) {
        engineLog.log('TtsRenderQueue.load', e, stack);
        await _store.rename('${_store.path}.corrupt');
      }
    }
    await _deleteOrphanWorkDirs();
    notifyListeners();
    _kick();
  }

  /// 工作根下名字不是清单里任务 id 的子目录（任务条目早已不在、清单损坏被挪走、
  /// 或旧版本留下的）没有任何人会再用，删掉。只在 [_load] 里跑：此时还没有任务
  /// 在运行，不会删到正在写的目录。
  Future<void> _deleteOrphanWorkDirs() async {
    if (!await _workRoot.exists()) return;
    final Set<String> ids = <String>{
      for (final TtsRenderJob job in _jobs) job.id,
    };
    // listSync：await for 遍历 list() 的完成事件在 widget 测试的 fake-async 里
    // 送不到，会把整页测试挂住；工作根只有每本书一层子目录，同步列举代价可忽略。
    try {
      for (final FileSystemEntity entity in _workRoot.listSync()) {
        if (entity is! Directory) continue;
        if (ids.contains(p.basename(entity.path))) continue;
        await _deleteWorkDir(entity);
      }
    } on FileSystemException catch (e, stack) {
      engineLog.log('TtsRenderQueue.orphanScan', e, stack);
    }
  }

  /// 删一个任务的工作目录。删不掉（Windows 上文件被占用）只记日志：条目已不在
  /// 清单里，下次 [load] 的孤儿扫描会再删一次，不会永久泄漏。
  Future<void> _deleteWorkDir(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException catch (e, stack) {
      engineLog.log('TtsRenderQueue.deleteWorkDir', e, stack);
    }
  }

  /// 排一个任务。同一本书已有未结束的任务时直接返回那个；准入判据拒收时抛
  /// [TtsRenderRejected]（判据与入队在同一个同步段里，不会判完放行又被别处占走）。
  ///
  /// 新任务取代这本书之前所有已结束的任务（失败 / 取消 / 完成）：它们的清单条目与
  /// 工作目录一起删掉——新任务换了 id 与目录，旧目录里的按章成品再也不会被读到。
  Future<TtsRenderJob> enqueue({
    required String bookKey,
    required String title,
    required String presetId,
    TtsRenderJobKind kind = TtsRenderJobKind.book,
    List<TtsRenderLineRequest> lineRequests = const <TtsRenderLineRequest>[],
    List<int> sections = const <int>[],
    bool verify = false,
    List<int> regenerate = const <int>[],
    String pausePreset = 'standard',
    bool normalizeLoudness = true,
    bool opus = false,
    int? onlineConcurrency,
    int sentenceGapMs = 0,
    TtsRateLimitAction rateLimitAction = TtsRateLimitAction.waitRetry,
  }) async {
    await load();
    // 所有入口（制作台、系列批量、补回、控制通道）都从这里排，前提只在这里取一次。
    final String? replaces = await _replacedBy(kind, bookKey);
    for (final TtsRenderJob job in _jobs) {
      if (!job.isTerminal && job.bookKey == bookKey) return job;
    }
    // 制作成品落在数据目录里（并随后登记进库）：与库同一道存储只读门。
    ManagedFileWrites.ensureWritable('tts render $bookKey');
    final String? rejected = _admission?.call(bookKey);
    if (rejected != null) throw TtsRenderRejected(bookKey, rejected);
    final int now = _now().millisecondsSinceEpoch;
    final TtsRenderJob job = TtsRenderJob(
      id: '$now-${_idSeq++}',
      bookKey: bookKey,
      title: title,
      presetId: presetId,
      kind: kind,
      lineRequests: List<TtsRenderLineRequest>.unmodifiable(lineRequests),
      sections: List<int>.unmodifiable(sections),
      verify: verify,
      regenerate: List<int>.unmodifiable(regenerate),
      pausePreset: pausePreset,
      normalizeLoudness: normalizeLoudness,
      opus: opus,
      onlineConcurrency: onlineConcurrency,
      sentenceGapMs: sentenceGapMs.clamp(0, kTtsRenderMaxSentenceGapMs),
      rateLimitAction: rateLimitAction,
      replaces: replaces,
      createdAt: now,
      updatedAt: now,
    );
    final List<TtsRenderJob> superseded = <TtsRenderJob>[
      for (final TtsRenderJob old in _jobs)
        if (old.bookKey == bookKey) old,
    ];
    _jobs
      ..removeWhere(superseded.contains)
      ..add(job);
    await _persist();
    notifyListeners();
    _kick();
    for (final TtsRenderJob old in superseded) {
      await _deleteWorkDir(ttsRenderJobWorkDir(_workRoot, old.id));
    }
    return job;
  }

  Future<void> cancel(String id) async {
    final TtsRenderJob? job = _find(id);
    if (job == null || job.isTerminal) return;
    if (_runningId == id) {
      _runningCancel?.cancel();
      return;
    }
    _finish(job, TtsRenderJobStatus.cancelled);
    await _persist();
    notifyListeners();
  }

  /// 重新排上失败 / 已取消的任务。与 [enqueue] 过同一道准入，被拒抛
  /// [TtsRenderRejected]。
  Future<void> retry(String id) async {
    final TtsRenderJob? job = _find(id);
    if (job == null ||
        (job.status != TtsRenderJobStatus.failed &&
            job.status != TtsRenderJobStatus.cancelled)) {
      return;
    }
    String? replaces = job.replaces;
    if (job.error == kTtsAudiobookChangedCode) {
      // 失败文案已经说明「现有的有声书变了，重试会用新做的章替换它」：重试就是用户对
      // 现在这一份的选择。别的失败重试不更新前提，免得替用户答应。
      replaces = await _replacedBy(job.kind, job.bookKey);
      if (_find(id) != job || !job.isTerminal) return;
    }
    // 判据与排上在同一个同步段里，不会判完放行又被别处占走。
    final String? rejected = _admission?.call(job.bookKey);
    if (rejected != null) throw TtsRenderRejected(job.bookKey, rejected);
    job
      ..replaces = replaces
      ..status = TtsRenderJobStatus.queued
      ..phase = null
      ..error = null
      ..errorDetail = null
      ..unvoicedCauses = const <TtsUnvoicedCause>[]
      ..updatedAt = _now().millisecondsSinceEpoch;
    await _persist();
    notifyListeners();
    _kick();
  }

  Future<void> remove(String id) async {
    final TtsRenderJob? job = _find(id);
    if (job == null || !job.isTerminal) return;
    _jobs.remove(job);
    await _persist();
    notifyListeners();
    await _deleteWorkDir(ttsRenderJobWorkDir(_workRoot, job.id));
  }

  Future<void> close() async {
    _closed = true;
    _runningCancel?.cancel();
    await _drainFuture;
    await _persistChain;
  }

  void _kick() {
    if (_closed || _drainFuture != null) return;
    _drainFuture = _drain().whenComplete(() => _drainFuture = null);
  }

  Future<void> _drain() async {
    while (!_closed) {
      TtsRenderJob? next;
      for (final TtsRenderJob job in _jobs) {
        if (job.status == TtsRenderJobStatus.queued) {
          next = job;
          break;
        }
      }
      if (next == null) return;
      await _runOne(next);
    }
  }

  Future<void> _runOne(TtsRenderJob job) async {
    final TtsRenderCancelToken cancel = TtsRenderCancelToken();
    _runningCancel = cancel;
    _runningId = job.id;
    job
      ..status = TtsRenderJobStatus.running
      ..phase = TtsRenderJobPhase.planning
      ..done = 0
      ..total = 0
      ..error = null
      ..errorDetail = null
      ..unvoiced = 0
      ..unvoicedCauses = const <TtsUnvoicedCause>[]
      ..updatedAt = _now().millisecondsSinceEpoch;
    await _persist();
    notifyListeners();
    try {
      // 排队期间存储转成只读的任务（含从清单恢复的）同样不写成品。
      ManagedFileWrites.ensureWritable('tts render ${job.bookKey}');
      final ({bool verified, List<TtsRenderFlag> flags}) result = await _runner
          .run(
            job,
            onProgress: (TtsRenderJobPhase phase, int done, int total) {
              final bool phaseChanged = job.phase != phase;
              job
                ..phase = phase
                ..done = done
                ..total = total;
              if (phaseChanged) unawaited(_persist());
              notifyListeners();
            },
            cancel: cancel,
          );
      job
        ..verified = result.verified
        ..flags = result.flags;
      _finish(job, TtsRenderJobStatus.done);
    } on TtsRenderCancelled {
      if (_closed) {
        job
          ..status = TtsRenderJobStatus.queued
          ..phase = null;
      } else {
        _finish(job, TtsRenderJobStatus.cancelled);
      }
    } on TtsRenderFailure catch (e) {
      job.error = e.code;
      job.errorDetail = e.detail;
      if (e is TtsRenderStopped) job.unvoicedCauses = e.causes;
      _finish(job, TtsRenderJobStatus.failed);
    } catch (e, stack) {
      engineLog.log('TtsRenderQueue.run(${job.bookKey})', e, stack);
      job.error = 'internal';
      _finish(job, TtsRenderJobStatus.failed);
    } finally {
      _runningCancel = null;
      _runningId = null;
    }
    await _persist();
    notifyListeners();
  }

  void _finish(TtsRenderJob job, TtsRenderJobStatus status) {
    job
      ..status = status
      ..phase = null
      ..updatedAt = _now().millisecondsSinceEpoch;
  }

  TtsRenderJob? _find(String id) {
    for (final TtsRenderJob job in _jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  Future<void> _persist() {
    final String snapshot = jsonEncode(<Map<String, Object?>>[
      for (final TtsRenderJob job in _jobs) job.toJson(),
    ]);
    return _persistChain = _persistChain.then((_) async {
      try {
        await _store.parent.create(recursive: true);
        final File tmp = File('${_store.path}.tmp');
        await tmp.writeAsString(snapshot, flush: true);
        await tmp.rename(_store.path);
      } catch (e, stack) {
        engineLog.log('TtsRenderQueue.persist', e, stack);
      }
    });
  }
}
