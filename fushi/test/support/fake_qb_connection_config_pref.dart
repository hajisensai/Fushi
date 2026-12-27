import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';

/// 假偏好仓库里顶替下载后端配置。读写口是扩展（`media/downloads/download_preferences.dart`），
/// 覆写不了，所以在它读的那个偏好键上顶替。
mixin FakeQbConnectionConfigPref on PreferencesRepository {
  /// 要顶替成的配置；null = 没配过。
  QbConnectionConfig? get fakeQbConnectionConfig;

  @override
  Object? getPref(String key, {Object? defaultValue}) {
    if (key != kQbConnectionConfigPrefKey) {
      return super.getPref(key, defaultValue: defaultValue);
    }
    final QbConnectionConfig? config = fakeQbConnectionConfig;
    return config == null ? '' : encodeQbConnectionConfig(config);
  }
}
