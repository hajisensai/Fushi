/// Mihon / Aniyomi 扩展宿主与内置漫画目录站的登记槽（漫画 / 视频在线源）。
///
/// 公共代码只经这里的窄接口用它们；页面类的在 `mihon_pages_feature.dart`。本文件不 import
/// AppModel（`online_source_kind` 等底层文件也读它，见 `import_cycle_guard_test`）。
library;

import 'dart:io' show Directory;

import 'package:flutter/widgets.dart' show GlobalKey, NavigatorState;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase, VideoBookRow;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

import 'package:fushi/src/media/manga/download/mokuro_volume_download.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/video/anime_source_book_spec.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi/src/sync/remote_video_client.dart';

final RestrictedSlot<MihonFeature> mihonFeature = RestrictedSlot<MihonFeature>(
  'mihon',
);

/// 一个生态（漫画 / 视频）的扩展宿主：通用宿主契约之外，在线源域服务
/// （`OnlineSourcesHost`）装配书架、管生命周期要用的几件事。
abstract interface class MihonExtensionHostContract<
  C,
  I,
  P extends VerifiedInstallProposal
>
    extends VerifiedInstallSourceHost<C, I, P> {
  /// 宿主握着的这一代连接。
  FushiDatabase get database;

  /// 扩展 / 封面缓存 / 旧书架条目的落盘根。
  Directory get rootDirectory;

  /// 这个宿主上的在线漫画书架契约实现。
  OnlineMangaRuntimeAdapter get libraryAdapter;

  /// 改封面磁盘缓存的保鲜期，对下一次读取生效。
  set coverCacheMaxAge(Duration value);

  void dispose();
}

/// 不关心具体扩展类型时的宿主。
typedef MihonExtensionHost =
    MihonExtensionHostContract<Object?, Object?, VerifiedInstallProposal>;

/// 两个生态共用的扩展运行时（桌面一个 sidecar 进程，Android 是进程内单例）。
abstract interface class MihonRuntimeHandle {
  /// 退出 app 时要主动关（桌面 sidecar 是子进程）。
  bool get needsExitShutdown;

  Future<void> dispose();
}

/// 媒体库里的在线视频行重开出来的起播材料：[client] 是现建的、归调用方关。
typedef AnimeSourceReopen = ({
  RemoteVideoClient client,
  RemoteVideoInfo info,
  List<RemoteVideoInfo> members,
  int startIndex,
});

abstract interface class MihonFeature {
  /// 本平台有没有扩展运行时（不含合规判据；组合在 `OnlineSourceKind.availability`）。
  bool get hostSupported;

  /// app 根 navigator 就绪后调一次：宿主要用户过浏览器验证时在它上面弹页。
  void installChallengeResolver(GlobalKey<NavigatorState> navigatorKey);

  MihonRuntimeHandle createRuntime(Directory dataDirectory);

  /// 建一个生态的宿主并在后台初始化。[runtime] 归调用方管，宿主不关它。
  MihonExtensionHost createHost({
    required MihonMediaKind kind,
    required FushiDatabase database,
    required Directory rootDirectory,
    required MihonRuntimeHandle runtime,
    required Duration coverCacheMaxAge,
  });

  /// 内置漫画目录站的默认地址（设置页显示用）。
  String get defaultMangaCatalogBaseUrl;

  /// mokuro 整卷下载器（一个只跑一次）；[baseUrl] 是目录站地址。
  MokuroVolumeDownloader createMokuroVolumeDownloader({
    required String baseUrl,
  });

  /// 按重开规格起播一集没入库的在线视频（收藏跳回）。扩展没装 / 停用抛
  /// `AnimeSourceLaunchUnavailable`。
  Future<({RemoteVideoClient client, RemoteVideoInfo info})> openAnimeEpisode({
    required MihonExtensionHost host,
    required AnimeSourceBookSpec spec,
    required String bookUid,
    String? Function()? subtitleLanguage,
  });

  /// 从媒体库重开一集在线行，合集里同一作品的其它在线行作连播成员。扩展没装 / 停用抛
  /// `AnimeSourceLaunchUnavailable`。
  Future<AnimeSourceReopen> reopenAnimeBook({
    required MihonExtensionHost host,
    required VideoBookRow row,
    required FushiDatabase database,
    required VideoBookRepository repository,
    int? playlistCollectionId,
    String? Function()? subtitleLanguage,
  });

  /// 逐部重取媒体库里在线视频作品的集清单、补上新集，每部补到的集交给 [onAdded]；返回
  /// 补上的总集数。
  Future<int> refreshAnimeLibraryWorks({
    required MihonExtensionHost host,
    required FushiDatabase database,
    required Future<void> Function(
      String workTitle,
      List<RemoteVideoInfo> added,
    )
    onAdded,
  });
}
