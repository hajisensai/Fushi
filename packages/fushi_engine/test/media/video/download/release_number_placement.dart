import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_download_organizer.dart';
import 'package:fushi_engine/media/video/download/video_download_path_mapping.dart';
import 'package:fushi_engine/media/video/download/video_library_presence.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';

/// 下载任务要的是第 [season] 季时，整理器把 [file] 放进第几季。
Future<int> placedSeason(
  FushiDatabase db, {
  required String provider,
  required String externalId,
  required String title,
  required List<String> aliases,
  required int? season,
  required String file,
}) async => const VideoDownloadOrganizer()
    .plan(
      VideoOrganizationRequest(
        torrentId: 't',
        title: title,
        kind: VideoOrganizationKind.episodic,
        defaultSeasonNumber: season,
        sourceRoot: '/v',
        releaseSeasons: (await resolveVideoLibraryPresence(
          db,
          metadataProvider: provider,
          externalId: externalId,
          mediaKind: VideoMetadataMediaKind.tv,
          mainTitles: <String>[title],
          aliases: aliases,
        )).releaseSeasons,
        pathMapping: VideoDownloadPathMapping(
          remoteRoot: '/v',
          localRoot: '/v',
        ),
      ),
      <TorrentFileEntry>[
        TorrentFileEntry(name: file, size: 4, progress: 1, index: 0),
      ],
    )
    .files
    .single
    .seasonNumber!;
