/// 把声音包接进现有的「预设 → 引擎」管线：每个声音包的每组参考音频是一份虚拟预设
/// （id 就是声音 id `pack:<packId>/<group>`，见 `irodori_voice_pack.dart`），引擎实例
/// 按需提交批量任务。小说制作和补录通过 [IrodoriRenderWindow] 合批，单句重生成、试听
/// 走缓存与调度，不另写一条路径；整卷批量合成直接用 [IrodoriBatchWorker.run]。
///
/// 这个描述符**不进** `TtsProviderRegistry`（那里的引擎会出现在「添加声音」列表里，
/// 而声音包在声音包管理页里维护），由 app 的制作侧按 [kIrodoriPackProviderId] 单独查。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_reject_split.dart';
import 'package:fushi_engine/tts/tts_silence.dart';

import 'package:fushi_engine/tts/local/irodori_batch_worker.dart';
import 'package:fushi_engine/tts/local/irodori_local_engine.dart';
import 'package:fushi_engine/tts/local/irodori_voice_pack.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart'
    show irodoriCaptionWithDelivery;
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

/// 声音包虚拟预设的引擎 id（不会持久化进预设清单）。
const String kIrodoriPackProviderId = 'irodori_pack';

/// 虚拟预设的参数键。
abstract final class IrodoriPackParams {
  static const String pack = 'pack';
  static const String group = 'group';
  static const String character = 'character';
  static const String adapter = 'adapter';

  /// JSON 数组。
  static const String refs = 'refs';
  static const String steps = 'steps';
  static const String cfgText = 'cfgText';
  static const String cfgSpeaker = 'cfgSpeaker';
  static const String seed = 'seed';
}

/// 一个声音包一组参考音频 → 虚拟预设（参数是包的快照，缓存键据此计算）。
TtsVoicePreset irodoriVoicePackPreset(
  IrodoriVoicePack pack,
  IrodoriRefGroup group,
) => TtsVoicePreset(
  id: IrodoriPackVoiceId(pack.id, group.name).wire,
  providerId: kIrodoriPackProviderId,
  name: pack.groups.length > 1
      ? '${pack.character} · ${group.name}'
      : pack.character,
  revision: pack.revision,
  params: <String, String>{
    IrodoriPackParams.pack: pack.id,
    IrodoriPackParams.group: group.name,
    IrodoriPackParams.character: pack.character,
    IrodoriPackParams.adapter: pack.adapterDir ?? '',
    IrodoriPackParams.refs: jsonEncode(group.files),
    IrodoriPackParams.steps: '${pack.sampling.steps}',
    IrodoriPackParams.cfgText: '${pack.sampling.cfgText}',
    IrodoriPackParams.cfgSpeaker: '${pack.sampling.cfgSpeaker}',
    IrodoriPackParams.seed: '${pack.sampling.seed}',
  },
);

/// 所有声音包的虚拟预设（结构不完整的包跳过）。
List<TtsVoicePreset> irodoriVoicePackPresets(
  Iterable<IrodoriVoicePack> packs,
) => <TtsVoicePreset>[
  for (final IrodoriVoicePack pack in packs)
    if (pack.validate().isEmpty)
      for (final IrodoriRefGroup g in pack.groups)
        irodoriVoicePackPreset(pack, g),
];

/// 虚拟预设 → 一句请求（纯函数）。参数坏了返回 null。
IrodoriBatchItem? irodoriBatchItemFromPreset(
  TtsVoicePreset preset, {
  required String id,
  required String text,
  required String outputPath,
}) {
  final List<String> refs;
  try {
    final Object? raw = jsonDecode(preset.param(IrodoriPackParams.refs));
    if (raw is! List) return null;
    refs = <String>[
      for (final Object? f in raw)
        if (f is String && f.isNotEmpty) f,
    ];
  } on FormatException {
    return null;
  }
  final String adapter = preset.param(IrodoriPackParams.adapter).trim();
  final int? steps = int.tryParse(preset.param(IrodoriPackParams.steps));
  final double? cfgText = double.tryParse(
    preset.param(IrodoriPackParams.cfgText),
  );
  final double? cfgSpeaker = double.tryParse(
    preset.param(IrodoriPackParams.cfgSpeaker),
  );
  final int? seed = int.tryParse(preset.param(IrodoriPackParams.seed));
  if (refs.isEmpty || steps == null || cfgText == null || cfgSpeaker == null) {
    return null;
  }
  return IrodoriBatchItem(
    id: id,
    text: text,
    refs: refs,
    outputPath: outputPath,
    adapterDir: adapter.isEmpty ? null : adapter,
    seconds: irodoriManualSeconds(text, lora: adapter.isNotEmpty),
    seed: seed ?? 0,
    steps: steps,
    cfgText: cfgText,
    cfgSpeaker: cfgSpeaker,
  );
}

/// 按演出参数改写一句请求（[direction] 已按 [irodoriPackDirectionSupport] 过滤）：
/// - 种子：给了就用它的，否则保留 [item] 的；
/// - 时长：给了就用它的（定长优先，不再按语速缩放）；否则保留 [item] 自带的短句规则
///   结果，有语速偏移时按 `秒数 / (1 + rateOffset)` 缩短 / 拉长；走时长预测时语速偏移
///   变成 `duration_scale = 1 / (1 + rateOffset)`（与官方服务处理 `speed` 同一换算，
///   `Irodori-TTS-Server` app.py `_build_sampling_request`）；
/// - 情绪 / 语气说明：[ttsDeliveryInstruction] 作为 Voice Design caption（v4-Large
///   模型卡：caption 与参考音频同时用时，参考定音色，caption 定情绪 / 风格）。
/// 没有演出参数时原样返回同样的字段。
IrodoriBatchItem irodoriDirectedItem(
  IrodoriBatchItem item,
  TtsDirection direction,
) {
  final double? rate = direction.rateOffset;
  final double speed = rate == null
      ? 1
      : (1 + rate).clamp(kIrodoriPackMinSpeed, kIrodoriPackMaxSpeed).toDouble();
  final bool scaled = (speed - 1).abs() > 1e-9;
  final double? seconds =
      direction.durationSeconds ??
      (item.seconds == null || !scaled ? item.seconds : item.seconds! / speed);
  final String caption = irodoriCaptionWithDelivery(
    item.caption ?? '',
    ttsDeliveryInstruction(direction),
  );
  return IrodoriBatchItem(
    id: item.id,
    text: item.text,
    refs: item.refs,
    outputPath: item.outputPath,
    adapterDir: item.adapterDir,
    seconds: seconds,
    seed: direction.seed ?? item.seed,
    steps: item.steps,
    cfgText: item.cfgText,
    cfgSpeaker: item.cfgSpeaker,
    caption: caption.isEmpty ? null : caption,
    durationScale: seconds == null && scaled
        ? (1 / speed * 1000).round() / 1000
        : item.durationScale,
  );
}

/// 声音包语速倍率的范围：与语速偏移的标注范围（[CastLineLimits]）一致，再宽也没有
/// 意义（时长预测缩放到 0.5 / 2 倍以外音质明显变差）。
const double kIrodoriPackMinSpeed = 0.5;
const double kIrodoriPackMaxSpeed = 2.0;

/// 声音包虚拟预设能表达的演出字段：种子、给定时长、情绪 + 语气说明（caption）、语速
/// （时长缩放）；音高 / 音量模型没有控制，不声明。挂没挂 LoRA 看 adapter 参数。
TtsDirectionSupport irodoriPackDirectionSupport(TtsVoicePreset preset) =>
    TtsDirectionSupport(
      seed: true,
      duration: true,
      adapter: preset.param(IrodoriPackParams.adapter).trim().isNotEmpty,
      emotion: true,
      tone: true,
      rate: true,
    );

/// 声音包引擎描述符（见库注释：不进注册表）。
class IrodoriVoicePackTtsDescriptor extends TtsProviderDescriptor {
  const IrodoriVoicePackTtsDescriptor(this.engine);

  final IrodoriLocalEngine engine;

  @override
  String get id => kIrodoriPackProviderId;

  @override
  Map<String, Object?> audioIdentity(TtsVoicePreset preset) =>
      <String, Object?>{...super.audioIdentity(preset), 'utterancePolicy': 1};

  @override
  TtsCapabilities get capabilities => const TtsCapabilities(
    timing: TtsTimingGranularity.sentence,
    online: false,
    needsCredential: false,
    // 显存只够一个模型实例，worker 串行合成。
    maxConcurrency: 1,
    maxInputLength: kIrodoriMaxLineChars,
  );

  @override
  TtsProviderCategory get category => TtsProviderCategory.external;

  @override
  List<TtsParamSpec> get params => const <TtsParamSpec>[
    TtsParamSpec(
      key: IrodoriPackParams.pack,
      kind: TtsParamKind.text,
      required: true,
      affectsAudio: false,
    ),
    TtsParamSpec(
      key: IrodoriPackParams.group,
      kind: TtsParamKind.text,
      required: true,
      affectsAudio: false,
    ),
    TtsParamSpec(key: IrodoriPackParams.adapter, kind: TtsParamKind.text),
    TtsParamSpec(
      key: IrodoriPackParams.refs,
      kind: TtsParamKind.text,
      required: true,
    ),
    TtsParamSpec(key: IrodoriPackParams.steps, kind: TtsParamKind.text),
    TtsParamSpec(key: IrodoriPackParams.cfgText, kind: TtsParamKind.text),
    TtsParamSpec(key: IrodoriPackParams.cfgSpeaker, kind: TtsParamKind.text),
    TtsParamSpec(key: IrodoriPackParams.seed, kind: TtsParamKind.text),
  ];

  /// 桌面端、本机 Irodori 环境装好且 v4-Large 已下载。
  @override
  bool get isAvailable => engine.isSupported && engine.batchModelReady;

  @override
  TtsProvider create(TtsVoicePreset preset, TtsHost host) =>
      _IrodoriVoicePackProvider(engine.batchWorker, preset, capabilities);
}

class _IrodoriVoicePackProvider extends TtsProvider
    implements TtsDirectedSynthesis {
  _IrodoriVoicePackProvider(this._worker, this._preset, this.capabilities);

  final IrodoriBatchWorker _worker;
  final TtsVoicePreset _preset;

  @override
  final TtsCapabilities capabilities;

  @override
  TtsDirectionSupport get directionSupport =>
      irodoriPackDirectionSupport(_preset);

  static int _seq = 0;

  @override
  Future<TtsResult> synthesize(
    String text, {
    required String outputPath,
    required TtsCancelToken cancel,
  }) => synthesizeDirected(
    text,
    outputPath: outputPath,
    cancel: cancel,
    direction: TtsDirection.none,
  );

  /// 单句也走 worker（一句一个任务）；种子 / 时长 / 语气按 [direction] 改写请求。整卷
  /// 批量合成由漫画生成端直接调 [IrodoriBatchWorker.run]（按参考音频组成批）。
  @override
  Future<TtsResult> synthesizeDirected(
    String text, {
    required String outputPath,
    required TtsCancelToken cancel,
    required TtsDirection direction,
  }) async {
    final IrodoriBatchItem? base = irodoriBatchItemFromPreset(
      _preset,
      id: 'single',
      text: text,
      // worker 写 wav（按扩展名选格式）；调用方的路径可能是临时名，写完再搬过去。
      outputPath: '$outputPath.irodori.wav',
    );
    if (base == null) throw const TtsFailure(TtsFailureCode.notConfigured);
    final IrodoriBatchItem item = irodoriDirectedItem(base, direction);
    final IrodoriBatchResult r = await _worker.run(
      IrodoriBatchJob(id: 'single-${_seq++}', items: <IrodoriBatchItem>[item]),
      cancel: cancel,
    );
    return _publish(r, 'single', outputPath, cancel);
  }
}

Future<TtsResult> _publish(
  IrodoriBatchResult r,
  String id,
  String outputPath,
  TtsCancelToken cancel,
) async {
  if (r.cancelled || cancel.isCancelled) {
    throw const TtsFailure(TtsFailureCode.cancelled);
  }
  final IrodoriBatchFailure? failure = r.failure;
  if (failure != null && r.lines[id]?.ok != true) {
    throw irodoriBatchFailureAsTts(failure);
  }
  final IrodoriBatchLineResult? line = r.lines[id];
  if (line == null || !line.ok || line.outputPath == null) {
    // 异常原文只进 worker 日志尾（可能带文本片段），这里只给错误码。
    throw const TtsFailure(TtsFailureCode.rejected);
  }
  await File(line.outputPath!).rename(outputPath);
  return const TtsResult(format: TtsAudioFormat.wav);
}

/// 已按声音、文本和演出计算过缓存键的制作请求。
typedef IrodoriRenderLine = ({
  String key,
  TtsProvider provider,
  String text,
  TtsDirection direction,
});

/// 每个顺序消费的制作队列持有一个窗口。只在缓存未命中时启动下一批，
/// 不占用额外的并发闸门。临时结果仍逐句经过原来的拒收拆句、缓存校验和记账。
class IrodoriRenderWindow {
  IrodoriRenderWindow(this.cache);

  final TtsAudioCache cache;
  static const int capacity = 64;
  Directory? _scratch;
  final Map<String, IrodoriBatchResult> _pending = {};

  /// 进程中途退出、没拿到成品的句子：改为逐句单独合成。让进程崩掉的往往只是其中
  /// 一句，照原样再合批会带着它反复崩，把同窗口的好句子也拖成失败。
  final Set<String> _isolated = {};

  Future<void> close() async {
    _pending.clear();
    _isolated.clear();
    final Directory? scratch = _scratch;
    _scratch = null;
    if (scratch != null) await cache.releaseBatchScratch(scratch);
  }

  Future<TtsResult> synthesize(
    IrodoriRenderLine line, {
    required String outputPath,
    required TtsCancelToken cancel,
    required Iterable<IrodoriRenderLine> Function() following,
  }) async {
    final TtsProvider provider = line.provider;
    Future<TtsResult> firstAttempt() async {
      cancel.throwIfCancelled();
      if (!_pending.containsKey(line.key) && !_isolated.contains(line.key)) {
        await close();
        await _prepare(line, following(), cancel);
      }
      if (_isolated.contains(line.key)) {
        return synthesizeWithDirection(
          provider,
          line.text,
          outputPath: outputPath,
          cancel: cancel,
          direction: line.direction,
        );
      }
      final IrodoriBatchResult? result = _pending.remove(line.key);
      if (result == null) throw const TtsFailure(TtsFailureCode.notConfigured);
      return _publish(result, line.key, outputPath, cancel);
    }

    return ttsSynthesizeSplittingOnReject(
      provider,
      line.text,
      outputPath: outputPath,
      cancel: cancel,
      direction: line.direction,
      firstAttempt: provider is _IrodoriVoicePackProvider ? firstAttempt : null,
    );
  }

  Future<void> _prepare(
    IrodoriRenderLine first,
    Iterable<IrodoriRenderLine> following,
    TtsCancelToken cancel,
  ) async {
    final TtsProvider provider = first.provider;
    if (provider is! _IrodoriVoicePackProvider) return;
    final Directory scratch = _scratch = await cache.createBatchScratch();
    final List<IrodoriBatchItem> items = [];
    final Set<String> seen = {};
    Future<void> add(IrodoriRenderLine line) async {
      cancel.throwIfCancelled();
      final TtsProvider current = line.provider;
      if (current is! _IrodoriVoicePackProvider ||
          !identical(current._worker, provider._worker) ||
          !seen.add(line.key) ||
          ttsTextIsSilent(line.text)) {
        return;
      }
      if (line.key != first.key && await cache.lookup(line.key) != null) return;
      final IrodoriBatchItem? base = irodoriBatchItemFromPreset(
        current._preset,
        id: line.key,
        text: line.text,
        outputPath: p.join(scratch.path, '${items.length}.wav'),
      );
      if (base != null) items.add(irodoriDirectedItem(base, line.direction));
    }

    await add(first);
    if (items.isEmpty) return;
    for (final IrodoriRenderLine line in following.take(capacity - 1)) {
      await add(line);
    }
    final IrodoriBatchResult result = await provider._worker.run(
      IrodoriBatchJob(id: p.basename(scratch.path), items: items),
      cancel: cancel,
    );
    final bool exited = result.failure == IrodoriBatchFailure.exited;
    for (final IrodoriBatchItem item in items) {
      if (exited && result.lines[item.id]?.ok != true) {
        _isolated.add(item.id);
      } else {
        _pending[item.id] = result;
      }
    }
  }
}

/// worker 层面的失败 → 合成失败。声音包逐句合成与漫画整批预合成共用这一份映射（纯
/// 函数，测试直接调）。
TtsFailure irodoriBatchFailureAsTts(IrodoriBatchFailure failure) =>
    switch (failure) {
      IrodoriBatchFailure.notInstalled => const TtsFailure(
        TtsFailureCode.notConfigured,
        'notInstalled',
      ),
      // 进程中途退出：下一次会重新拉起，值得重试。
      IrodoriBatchFailure.exited => const TtsFailure(
        TtsFailureCode.serverError,
        'exited',
      ),
      // 一直没就绪（起不来 / 加载失败 / 协议不对 / 等不到）：每一句都一样，任务停下
      // （不让重试循环反复拉起 13 GB 模型，也不把每一句写成静音占位，BUG-6286）。
      IrodoriBatchFailure.spawnFailed ||
      IrodoriBatchFailure.loadFailed ||
      IrodoriBatchFailure.protocolMismatch ||
      IrodoriBatchFailure.timeout => TtsFailure(
        TtsFailureCode.localServiceUnavailable,
        failure.name,
      ),
    };
