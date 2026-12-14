/// ElevenLabs 与 Fish Audio 的单句朗读。地址固定，凭据只随请求头发给相应服务。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fushi_engine/tts/providers/tts_http.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

const String kTtsBackupApiKey = 'backup_api_key';
const String _apiKey = 'api_key';
const String _modelKey = 'model';
const List<TtsParamSpec> _credentials = <TtsParamSpec>[
  TtsParamSpec(
    key: _apiKey,
    kind: TtsParamKind.secret,
    required: true,
    affectsAudio: false,
  ),
  TtsParamSpec(
    key: kTtsBackupApiKey,
    kind: TtsParamKind.secret,
    affectsAudio: false,
  ),
];

final RegExp _id = RegExp(r'^[a-zA-Z0-9_-]+$');
final RegExp _token = RegExp(r'^[!-~]+$');

typedef _SpeechRequest = ({
  Uri uri,
  Map<String, String> headers,
  Map<String, Object> body,
});

sealed class _CloudDescriptor extends TtsProviderDescriptor {
  const _CloudDescriptor();

  @override
  TtsCapabilities get capabilities => const TtsCapabilities(
    timing: TtsTimingGranularity.sentence,
    online: true,
    needsCredential: true,
  );

  @override
  List<String> validate(TtsVoicePreset preset) {
    final List<String> errors = super.validate(preset);
    for (final TtsParamSpec spec in _credentials) {
      final String key = preset.param(spec.key).trim();
      if (key.isNotEmpty && !_token.hasMatch(key)) errors.add(spec.key);
    }
    return errors;
  }

  _SpeechRequest _request(TtsVoicePreset preset, String text);
  Map<String, String> _auth(String key);

  @override
  TtsProvider create(TtsVoicePreset preset, TtsHost host) =>
      _CloudVoice(this, preset, host.httpClientFactory());
}

/// https://elevenlabs.io/docs/api-reference/text-to-speech/convert
final class ElevenLabsTtsDescriptor extends _CloudDescriptor {
  const ElevenLabsTtsDescriptor();

  static const String providerId = 'elevenlabs';
  static const String voiceIdKey = 'voice_id';
  static const String _defaultModel = 'eleven_multilingual_v2';

  @override
  String get id => providerId;

  @override
  List<TtsParamSpec> get params => const <TtsParamSpec>[
    ..._credentials,
    TtsParamSpec(key: voiceIdKey, kind: TtsParamKind.text, required: true),
    TtsParamSpec(
      key: _modelKey,
      kind: TtsParamKind.text,
      required: true,
      defaultValue: _defaultModel,
    ),
  ];

  @override
  List<String> validate(TtsVoicePreset preset) {
    final List<String> errors = super.validate(preset);
    for (final String key in const <String>[voiceIdKey, _modelKey]) {
      final String value = preset.param(key).trim();
      if (value.isNotEmpty && !_id.hasMatch(value)) errors.add(key);
    }
    return errors;
  }

  @override
  _SpeechRequest _request(TtsVoicePreset preset, String text) => (
    uri: Uri.https(
      'api.elevenlabs.io',
      '/v1/text-to-speech/${preset.param(voiceIdKey).trim()}',
      const <String, String>{'output_format': 'mp3_44100_128'},
    ),
    headers: const <String, String>{},
    body: <String, Object>{
      'text': text,
      'model_id': preset.param(_modelKey, fallback: _defaultModel).trim(),
    },
  );

  @override
  Map<String, String> _auth(String key) => <String, String>{'xi-api-key': key};
}

/// https://docs.fish.audio/api-reference/endpoint/openapi-v1/text-to-speech
final class FishAudioTtsDescriptor extends _CloudDescriptor {
  const FishAudioTtsDescriptor();

  static const String providerId = 'fish_audio';
  static const String voicesKey = 'fish_voice_ids';
  static const String speedKey = 'fish_speed';
  static const String volumeKey = 'fish_volume';
  static const String _defaultModel = 's3-pro';
  static const List<String> _models = <String>[
    _defaultModel,
    's3-pro-free',
    's2.1-pro',
    's2.1-pro-free',
    's2-pro',
    's1',
    'drama-3',
  ];

  @override
  String get id => providerId;

  @override
  List<TtsParamSpec> get params => const <TtsParamSpec>[
    ..._credentials,
    TtsParamSpec(key: voicesKey, kind: TtsParamKind.multiline, required: true),
    TtsParamSpec(
      key: _modelKey,
      kind: TtsParamKind.choice,
      required: true,
      defaultValue: _defaultModel,
      choices: _models,
    ),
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

  List<String> _voices(TtsVoicePreset preset) => const LineSplitter()
      .convert(preset.param(voicesKey))
      .map((String id) => id.trim())
      .where((String id) => id.isNotEmpty)
      .toSet()
      .toList();

  @override
  List<String> validate(TtsVoicePreset preset) {
    final List<String> errors = super.validate(preset);
    if (_voices(preset).any((String id) => !_id.hasMatch(id))) {
      errors.add(voicesKey);
    }
    if (!_models.contains(
      preset.param(_modelKey, fallback: _defaultModel).trim(),
    )) {
      errors.add(_modelKey);
    }
    void checkNumber(String key, String fallback, double min, double max) {
      final double? value = double.tryParse(
        preset.param(key, fallback: fallback),
      );
      if (value == null || !value.isFinite || value < min || value > max) {
        errors.add(key);
      }
    }

    checkNumber(speedKey, '1', 0.5, 2);
    checkNumber(volumeKey, '0', -20, 20);
    return errors.toSet().toList();
  }

  @override
  _SpeechRequest _request(TtsVoicePreset preset, String text) {
    final List<String> voices = _voices(preset);
    return (
      uri: Uri.https('api.fish.audio', '/v1/tts'),
      headers: <String, String>{
        'model': preset.param(_modelKey, fallback: _defaultModel).trim(),
      },
      body: <String, Object>{
        'text': text,
        'reference_id': voices[Random().nextInt(voices.length)],
        'format': 'mp3',
        'prosody': <String, double>{
          'speed': double.parse(preset.param(speedKey, fallback: '1')),
          'volume': double.parse(preset.param(volumeKey, fallback: '0')),
        },
      },
    );
  }

  @override
  Map<String, String> _auth(String key) => <String, String>{
    HttpHeaders.authorizationHeader: 'Bearer $key',
  };
}

final class _CloudVoice extends TtsProvider {
  _CloudVoice(this.descriptor, this.preset, this.client);

  final _CloudDescriptor descriptor;
  final TtsVoicePreset preset;
  final HttpClient client;
  bool _usingBackup = false;

  @override
  TtsCapabilities get capabilities => descriptor.capabilities;

  @override
  Future<TtsResult> synthesize(
    String text, {
    required String outputPath,
    required TtsCancelToken cancel,
  }) async {
    cancel.throwIfCancelled();
    if (descriptor.validate(preset).isNotEmpty) {
      throw const TtsFailure(TtsFailureCode.notConfigured);
    }
    // 仅在首次合成时选一次声线，同一句切换凭据不变声。
    final _SpeechRequest request = descriptor._request(preset, text);
    final List<int> data = utf8.encode(jsonEncode(request.body));
    final String primary = preset.param(_apiKey).trim();
    final String backup = preset.param(kTtsBackupApiKey).trim();
    final String key = _usingBackup ? backup : primary;
    Future<int> send(String credential) => ttsSendToFile(
      client: client,
      method: 'POST',
      uri: request.uri,
      outputPath: outputPath,
      cancel: cancel,
      body: data,
      headers: <String, String>{
        HttpHeaders.contentTypeHeader: 'application/json',
        ...request.headers,
        ...descriptor._auth(credential),
      },
    );
    try {
      await send(key);
    } on TtsInvalidApiKey {
      // 只认明确的密钥失效，不把配额、限速、权限或网络错误当作换密钥的理由。
      // 此实例只向备用切一次，后续句子沿用。多个并行请求各自只补发一次。
      if (key != primary || backup.isEmpty || backup == primary) rethrow;
      cancel.throwIfCancelled();
      _usingBackup = true;
      await send(backup);
    }
    return const TtsResult(format: TtsAudioFormat.mp3);
  }

  @override
  Future<void> dispose() async => client.close(force: true);
}
