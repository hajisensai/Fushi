/// 两种在线朗读服务共用的凭据与校验规则。
library;

import 'package:fushi_engine/tts/providers/tts_http.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

export 'elevenlabs_tts_provider.dart' show ElevenLabsTtsDescriptor;
export 'fish_audio_tts_provider.dart' show FishAudioTtsDescriptor;

const String kTtsBackupApiKey = 'backup_api_key';
const TtsParamSpec backupApiKeySpec = TtsParamSpec(
  key: kTtsBackupApiKey,
  kind: TtsParamKind.secret,
  affectsAudio: false,
);
final RegExp cloudVoiceId = RegExp(r'^[a-zA-Z0-9_-]+$');
final RegExp _token = RegExp(r'^[!-~]+$');

abstract class CloudVoiceDescriptor extends TtsProviderDescriptor {
  const CloudVoiceDescriptor();
  @override
  List<String> validate(TtsVoicePreset preset) {
    final List<String> errors = super.validate(preset);
    for (final TtsParamSpec spec in params.where(
      (TtsParamSpec s) => s.kind == TtsParamKind.secret,
    )) {
      final String key = preset.param(spec.key).trim();
      if (key.isNotEmpty && !_token.hasMatch(key)) errors.add(spec.key);
    }
    return errors;
  }
}

/// 只认明确的密钥失效，不因额度、限速、权限或网络错误换密钥。
/// 同一实例只向备用切一次，并发中的旧请求各自最多补发一次。
final class CloudVoiceCredentials {
  CloudVoiceCredentials(String primary, String backup)
    : _primary = primary.trim(),
      _backup = backup.trim();
  final String _primary;
  final String _backup;
  bool _usingBackup = false;
  String get current => _usingBackup ? _backup : _primary;
  Future<T> send<T>(
    TtsCancelToken? cancel,
    Future<T> Function() request,
  ) async {
    final String key = current;
    try {
      return await request();
    } on TtsInvalidApiKey {
      if (key != _primary || _backup.isEmpty || _backup == _primary) rethrow;
      cancel?.throwIfCancelled();
      _usingBackup = true;
      return request();
    }
  }
}
