/// 音乐刮削编排已迁入引擎（#5551）；这里只注入随包 AcoustID 应用 key、app 封面目录、
/// 隐私判据与界面语言 DLsite 刮削器，业务逻辑零副本。
library;

import 'package:fushi/src/media/music/acoustid_secret.dart';
import 'package:fushi/src/media/music/metadata/music_dlsite_scraper.dart';
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_engine/media/music/metadata/music_scrape_service.dart'
    as engine;

export 'package:fushi_engine/media/music/metadata/music_scrape_service.dart'
    hide MusicScrapeService, resolveMusicAcoustidApiKey;

/// AcoustID key 的生效值：用户在设置里填的优先，没填用随包的应用 key
/// （[kBuiltinAcoustidApiKey]，CI 从仓库 secret 注入、入库是空占位）；两者都空 = 不可用。
String resolveMusicAcoustidApiKey(
  String userKey, {
  String builtinKey = kBuiltinAcoustidApiKey,
}) => engine.resolveMusicAcoustidApiKey(userKey, builtinKey: builtinKey);

/// 这个包是否随带了 AcoustID 应用 key（设置页文案用）。
bool get musicAcoustidBuiltinKeyAvailable =>
    kBuiltinAcoustidApiKey.trim().isNotEmpty;

class MusicScrapeService extends engine.MusicScrapeService {
  MusicScrapeService({
    required super.database,
    required super.acoustidApiKey,
    required super.vgmdbEnabled,
    super.scraperFactory,
    super.fingerprinter,
    super.coverDirectory = AppPaths.musicCoversDirectory,
    super.clock,
    MusicDlsiteScraper? dlsite,
    super.albumsMayAutoShare = MusicTrackPrivacy.albumsMayAutoShare,
  }) : super(
         dlsite:
             dlsite ??
             MusicDlsiteScraper(
               database: database,
               locale: musicDlsiteLocaleForApp,
               coverDirectory: coverDirectory,
               clock: clock,
               albumsMayAutoShare: albumsMayAutoShare,
             ),
       );
}
