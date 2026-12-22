import 'dart:async' show unawaited;
import 'dart:io' show Directory;

import 'package:flutter/widgets.dart' show GlobalKey, NavigatorState;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase, VideoBookRow;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

import 'package:fushi/src/media/manga/download/mokuro_volume_download.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_challenge.dart';
import 'package:fushi/src/media/manga/mihon/mihon_library_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime_factory.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_client.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_volume_downloader.dart';
import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/media/video/anime_source_book_spec.dart';
import 'package:fushi/src/media/video/online/anime_source_launch.dart';
import 'package:fushi/src/media/video/online/anime_source_library.dart';
import 'package:fushi/src/media/video/online/anime_source_library_refresh.dart';
import 'package:fushi/src/media/video/online/anime_source_video_client.dart';
import 'package:fushi/src/restricted/mihon_feature.dart';
import 'package:fushi/src/sync/remote_video_client.dart';

/// 装 Mihon / Aniyomi 扩展宿主与 mokuro.moe 目录站（[mihonFeature]）。
void installMihonFeature() => mihonFeature.install(const _MihonFeature());

class _MihonFeature implements MihonFeature {
  const _MihonFeature();

  @override
  bool get hostSupported => MihonRuntimeFactory.isSupported;

  /// 桌面 sidecar 是无头 JVM，被 Cloudflare 拦下时由宿主弹 WebView 解题；Android 有自己的
  /// CloudflareChallengeActivity，不走这条。
  @override
  void installChallengeResolver(GlobalKey<NavigatorState> navigatorKey) {
    if (MihonRuntimeFactory.usesDesktopSidecar) {
      installMihonCloudflareResolver(navigatorKey);
    }
  }

  @override
  MihonRuntimeHandle createRuntime(Directory dataDirectory) =>
      _SharedMihonRuntime(MihonRuntimeFactory.create(dataDirectory));

  @override
  MihonExtensionHost createHost({
    required MihonMediaKind kind,
    required FushiDatabase database,
    required Directory rootDirectory,
    required MihonRuntimeHandle runtime,
    required Duration coverCacheMaxAge,
  }) {
    final MihonManager manager = MihonManager(
      database: database,
      rootDirectory: rootDirectory,
      runtime: (runtime as _SharedMihonRuntime).runtime,
      kind: kind,
      ownsRuntime: false,
      coverCacheMaxAge: coverCacheMaxAge,
      // 扩展仓库不内置（2026-10-09）：新装为空，由用户自己添加。
      // 只有真实 app 去拉扩展的公开下载量（一次 5 MB 量级的 GitHub API
      // 请求）；单测构造的 manager 一律不碰外网。
      fetchDownloadCounts: true,
    );
    unawaited(manager.initialise());
    return manager;
  }

  @override
  OnlineMangaRuntimeAdapter libraryAdapter(MihonExtensionHost host) =>
      MihonLibraryAdapter(host.manager);

  @override
  MokuroVolumeDownloader createMokuroVolumeDownloader({
    required String baseUrl,
  }) => MokuroMoeVolumeDownloader(client: MokuroMoeClient(baseUrl: baseUrl));

  @override
  Future<({RemoteVideoClient client, RemoteVideoInfo info})> openAnimeEpisode({
    required MihonExtensionHost host,
    required AnimeSourceBookSpec spec,
    required String bookUid,
    String? Function()? subtitleLanguage,
  }) async {
    final ({AnimeSourceVideoClient client, RemoteVideoInfo info}) launch =
        await buildAnimeSourceEpisodeLaunch(
          spec: spec,
          bookUid: bookUid,
          manager: host.manager,
          subtitleLanguageResolver: subtitleLanguage,
        );
    return (client: launch.client, info: launch.info);
  }

  @override
  Future<AnimeSourceReopen> reopenAnimeBook({
    required MihonExtensionHost host,
    required VideoBookRow row,
    required FushiDatabase database,
    required VideoBookRepository repository,
    int? playlistCollectionId,
    String? Function()? subtitleLanguage,
  }) => buildAnimeSourceLaunch(
    row: row,
    database: database,
    repository: repository,
    manager: host.manager,
    playlistCollectionId: playlistCollectionId,
    subtitleLanguageResolver: subtitleLanguage,
  );

  @override
  Future<int> refreshAnimeLibraryWorks({
    required MihonExtensionHost host,
    required FushiDatabase database,
    required Future<void> Function(
      String workTitle,
      List<RemoteVideoInfo> added,
    )
    onAdded,
  }) => refreshAnimeSourceLibraryWorks(
    database: database,
    manager: host.manager,
    onAdded: onAdded,
  );
}

/// 桌面 sidecar 退出 app 时要主动关；Android 宿主是进程内单例。
class _SharedMihonRuntime implements MihonRuntimeHandle {
  const _SharedMihonRuntime(this.runtime);

  final MihonRuntime runtime;

  @override
  bool get needsExitShutdown => MihonRuntimeFactory.usesDesktopSidecar;

  @override
  Future<void> dispose() => runtime.dispose();
}
