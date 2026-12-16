/// Fish Audio 官方 REST TTS（用户自填 API key）：
/// - `POST https://api.fish.audio/v1/tts`，`Authorization: Bearer <key>`，请求头
///   `model` 选模型，JSON 体 `{text, reference_id, format, mp3_bitrate, latency,
///   prosody: {speed, volume}}` → 音频字节；
/// - `GET https://api.fish.audio/model?self=true` → 自己工作区的声音；不带 `self` 是
///   公共声音库（按热度取前一页，其余靠手填 id，见 [TtsParamSpec.allowsCustomValue]）。
///
/// 免费与付费是**同一个接口**，区别只在模型与账户余额：`s2.1-pro-free` 与 `s2.1-pro`
/// 是同一个模型，前者 0 元、按服务方的合理使用限制限流；余额为 0 时调付费模型回
/// 402（[TtsFailureCode.quotaExceeded]），并发超限回 429（无 `Retry-After`，按默认退避）。
/// 接口文档：https://docs.fish.audio/api-reference/endpoint/openapi-v1/text-to-speech
///
/// 逐句语气：语速（`prosody.speed`，倍率 0.5–2）与音量（`prosody.volume`，dB）原生；
/// 情绪由 [effectiveTtsDirection] 折成这两项。音高接口不收。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_engine/tts/providers/cloud_voice_providers.dart'
    show
        CloudVoiceDescriptor,
        CloudVoiceCredentials,
        cloudVoiceId,
        backupApiKeySpec,
        kTtsBackupApiKey;
import 'package:fushi_engine/tts/providers/tts_http.dart';
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

class FishAudioTtsDescriptor extends CloudVoiceDescriptor {
  const FishAudioTtsDescriptor();

  static const String providerId = 'fish_audio';
  static const String apiKeyKey = 'api_key';
  static const String modelKey = 'model';
  static const String voiceKey = 'voice';
  static const String voicesKey = 'fish_voice_ids';
  static const String speedKey = 'fish_speed';
  static const String volumeKey = 'fish_volume';

  /// 付费主力模型（服务端默认值）。
  static const String defaultModel = 's2.1-pro';

  /// 免费模型（与 [defaultModel] 同一个模型，0 元、合理使用限流）。
  static const String freeModel = 's2.1-pro-free';

  /// 请求头 `model` 的取值（2026-11 文档枚举；`s1` 2026-12-31 退役，服务端届时改用
  /// s2.1-pro；同时保留多声线预设的 S3 选项）。
  static const List<String> models = <String>[
    defaultModel,
    freeModel,
    's3-pro',
    's3-pro-free',
    's2-pro',
    'drama-3',
    's1',
  ];

  @override
  String get id => providerId;

  @override
  TtsCapabilities get capabilities => const TtsCapabilities(
    timing: TtsTimingGranularity.sentence,
    online: true,
    needsCredential: true,
    // 最低一档（Starter）并发 5；免费模型的合理使用额度没公开，默认保守 2 路。
    maxConcurrency: 2,
    maxInputLength: 300,
  );

  @override
  List<TtsParamSpec> get params => const <TtsParamSpec>[
    TtsParamSpec(
      key: apiKeyKey,
      kind: TtsParamKind.secret,
      required: true,
      affectsAudio: false,
    ),
    backupApiKeySpec,
    TtsParamSpec(
      key: modelKey,
      kind: TtsParamKind.choice,
      required: true,
      defaultValue: defaultModel,
      choices: models,
    ),
    // 自己的声音 + 公共库热门一页；公共库里别的声音从网页复制 id 手填。
    TtsParamSpec(
      key: voiceKey,
      kind: TtsParamKind.voice,
      allowsCustomValue: true,
    ),
    TtsParamSpec(key: voicesKey, kind: TtsParamKind.multiline),
    TtsParamSpec(
      key: speedKey,
      kind: TtsParamKind.text,
      required: true,
      defaultValue: '1',
    ),
    TtsParamSpec(
      key: volumeKey,
      kind: TtsParamKind.text,
      required: true,
      defaultValue: '0',
    ),
  ];

  List<String> _voices(TtsVoicePreset preset) => <String>{
    preset.param(voiceKey).trim(),
    ...const LineSplitter()
        .convert(preset.param(voicesKey))
        .map((String id) => id.trim()),
  }.where((String id) => id.isNotEmpty).toList();

  // 早期多声线预设未指定模型时使用 S3，单声线预设沿用现有默认值。
  String _model(TtsVoicePreset preset) => preset
      .param(
        modelKey,
        fallback: preset.param(voicesKey).trim().isEmpty
            ? defaultModel
            : 's3-pro',
      )
      .trim();

  @override
  Map<String, Object?> audioIdentity(TtsVoicePreset preset) =>
      <String, Object?>{
        ...super.audioIdentity(preset),
        modelKey: _model(preset),
      };

  @override
  List<String> validate(TtsVoicePreset preset) {
    final List<String> errors = super.validate(preset);
    final List<String> voices = _voices(preset);
    if (voices.isEmpty) errors.add(voiceKey);
    if (voices.any((String id) => !cloudVoiceId.hasMatch(id))) {
      errors.add(voicesKey);
    }
    if (!models.contains(_model(preset))) errors.add(modelKey);
    void checkNumber(String key, String fallback, double min, double max) {
      final double? value = double.tryParse(
        preset.param(key, fallback: fallback),
      );
      if (value == null || !value.isFinite || value < min || value > max) {
        errors.add(key);
      }
    }

    checkNumber(speedKey, '1', kFishAudioMinSpeed, kFishAudioMaxSpeed);
    checkNumber(volumeKey, '0', -20, 20);
    return errors.toSet().toList();
  }

  @override
  TtsProvider create(TtsVoicePreset preset, TtsHost host) =>
      FishAudioTtsProvider(
        apiKey: preset.param(apiKeyKey),
        backupApiKey: preset.param(kTtsBackupApiKey),
        configured: validate(preset).isEmpty,
        model: _model(preset),
        voice: preset.param(voiceKey),
        voices: _voices(preset),
        speed: double.tryParse(preset.param(speedKey)) ?? 1,
        volume: double.tryParse(preset.param(volumeKey)) ?? 0,
        host: host,
      );
}

class FishAudioTtsProvider extends TtsProvider implements TtsDirectedSynthesis {
  FishAudioTtsProvider({
    required String apiKey,
    String backupApiKey = '',
    bool configured = true,
    required String model,
    required String voice,
    List<String>? voices,
    double speed = 1,
    double volume = 0,
    required TtsHost host,
    Uri? apiBase,
  }) : _credentials = CloudVoiceCredentials(apiKey, backupApiKey),
       _configured = configured,
       _model = model.trim(),
       _voices = voices ?? <String>[if (voice.trim().isNotEmpty) voice.trim()],
       _speed = speed,
       _volume = volume,
       _base = apiBase ?? kFishAudioApiBase,
       _client = host.httpClientFactory();

  final CloudVoiceCredentials _credentials;
  final bool _configured;
  String get _apiKey => _credentials.current;
  final String _model;
  final List<String> _voices;
  final double _speed;
  final double _volume;
  final Uri _base;
  final HttpClient _client;

  @override
  TtsCapabilities get capabilities =>
      const FishAudioTtsDescriptor().capabilities;

  @override
  TtsDirectionSupport get directionSupport =>
      const TtsDirectionSupport(rate: true, volume: true);

  Map<String, String> get _auth => <String, String>{
    HttpHeaders.authorizationHeader: 'Bearer $_apiKey',
    HttpHeaders.userAgentHeader: 'Fushi',
  };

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

  @override
  Future<TtsResult> synthesizeDirected(
    String text, {
    required String outputPath,
    required TtsCancelToken cancel,
    required TtsDirection direction,
  }) async {
    cancel.throwIfCancelled();
    if (!_configured || _apiKey.isEmpty || _voices.isEmpty) {
      throw const TtsFailure(TtsFailureCode.notConfigured);
    }
    final List<int> body = utf8.encode(
      jsonEncode(
        fishAudioSpeechRequest(
          text: text,
          // 一句只选一次，切换凭据复用相同的音频请求。
          voice: _voices.length == 1
              ? _voices.single
              : _voices[math.Random().nextInt(_voices.length)],
          speed: _speed,
          baseVolume: _volume,
          direction: direction,
        ),
      ),
    );
    await _credentials.send(
      cancel,
      () => ttsSendToFile(
        client: _client,
        method: 'POST',
        uri: _base.replace(path: '/v1/tts'),
        outputPath: outputPath,
        cancel: cancel,
        body: body,
        headers: <String, String>{
          ..._auth,
          HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
          'model': _model.isEmpty
              ? FishAudioTtsDescriptor.defaultModel
              : _model,
        },
      ),
    );
    return const TtsResult(format: TtsAudioFormat.mp3);
  }

  /// 自己工作区的声音在前，再接公共库按热度排的一页（同一个 id 只留一份）。
  @override
  Future<List<TtsVoice>> listVoices({TtsCancelToken? cancel}) async {
    if (_apiKey.isEmpty) throw const TtsFailure(TtsFailureCode.notConfigured);
    Future<List<TtsVoice>> page(Map<String, String> query) async =>
        parseFishAudioVoices(
          await _credentials.send(
            cancel,
            () => ttsGetJson(
              client: _client,
              uri: _base.replace(path: '/model', queryParameters: query),
              headers: _auth,
              cancel: cancel,
            ),
          ),
        );
    final List<TtsVoice> own = await page(<String, String>{
      'self': 'true',
      'page_size': '$kFishAudioVoicePageSize',
      'sort_by': 'created_at',
    });
    final List<TtsVoice> library = await page(<String, String>{
      'page_size': '$kFishAudioVoicePageSize',
      'sort_by': 'task_count',
    });
    final Set<String> seen = <String>{};
    return <TtsVoice>[
      for (final TtsVoice v in <TtsVoice>[...own, ...library])
        if (seen.add(v.id)) v,
    ];
  }

  @override
  Future<void> dispose() async => _client.close(force: true);
}

/// 官方接口根（测试换成本机假服务）。
final Uri kFishAudioApiBase = Uri.https('api.fish.audio');

/// 列声音每页条数（接口上限 100）。
const int kFishAudioVoicePageSize = 100;

/// `prosody.speed` 的合法范围（文档：倍率 0.5–2.0）。
const double kFishAudioMinSpeed = 0.5;
const double kFishAudioMaxSpeed = 2.0;

/// `POST /v1/tts` 的请求体（纯函数，测试直接调）。没有语气偏移时不带 `prosody`，
/// 用服务端默认（倍速 1、音量 0 dB、S2 系列自动响度归一）。
Map<String, Object?> fishAudioSpeechRequest({
  required String text,
  required String voice,
  TtsDirection direction = TtsDirection.none,
  double speed = 1,
  double baseVolume = 0,
}) {
  final double? rate = direction.rateOffset;
  final double? volume = direction.volumeOffset;
  double round2(double v) => (v * 100).roundToDouble() / 100;
  return <String, Object?>{
    'text': text,
    'reference_id': voice,
    'format': 'mp3',
    'mp3_bitrate': 128,
    'latency': 'normal',
    if (rate != null || volume != null || speed != 1 || baseVolume != 0)
      'prosody': <String, Object?>{
        if (rate != null || speed != 1)
          'speed': round2(
            math.min(
              kFishAudioMaxSpeed,
              math.max(kFishAudioMinSpeed, speed + (rate ?? 0)),
            ),
          ),
        if (volume != null || baseVolume != 0)
          'volume': round2(
            (baseVolume + (volume ?? 0)).clamp(-20.0, 20.0).toDouble(),
          ),
      },
  };
}

/// `GET /model` → 声音（只收能合成的 `tts` 型、已训练好的条目；缺 id 跳过）。
/// [TtsVoice.locale] 取声音的第一种语言。
List<TtsVoice> parseFishAudioVoices(Object? raw) {
  final Object? items = raw is Map ? raw['items'] : null;
  if (items is! List) return const <TtsVoice>[];
  String str(Map<Object?, Object?> m, String key) =>
      m[key] is String ? (m[key] as String).trim() : '';
  return <TtsVoice>[
    for (final Object? item in items)
      if (item is Map &&
          str(item, '_id').isNotEmpty &&
          (str(item, 'type').isEmpty || str(item, 'type') == 'tts') &&
          (str(item, 'state').isEmpty || str(item, 'state') == 'trained'))
        TtsVoice(
          id: str(item, '_id'),
          displayName: str(item, 'title').isEmpty
              ? str(item, '_id')
              : str(item, 'title'),
          locale: switch (item['languages']) {
            final List<Object?> langs
                when langs.isNotEmpty && langs.first is String =>
              (langs.first as String).trim(),
            _ => '',
          },
        ),
  ];
}
