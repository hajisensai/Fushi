import 'package:fushi/src/media/video/scraper/tmdb_default_key.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';

/// 发现 / 刮削的全局配置（TMDB key 解析 + 资料语言）。首页缓存的发现控制器与 host
/// 会话自建的发现服务共用这一份判据。
VideoSourceScrapeGlobalConfig videoDiscoveryScrapeConfig(
  PreferencesRepository prefs, {
  required String uiLocaleTag,
}) {
  final String configuredTmdbKey = prefs.prefOf<String>(
    kVideoScraperTmdbApiKeyPref,
    '',
  );
  return VideoSourceScrapeGlobalConfig.fromPreferences(
    prefs,
    resolvedTmdbApiKey: resolveTmdbApiKey(configuredTmdbKey),
    uiLocaleTag: uiLocaleTag,
  );
}
