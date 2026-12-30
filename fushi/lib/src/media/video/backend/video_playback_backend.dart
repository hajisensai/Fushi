/// 视频播放页「这一页在放什么来源」是一个对象（架构重构 H7）。
///
/// 原先播放页用几组彼此独立的字段拼出后端：`_effectiveRemoteInfo != null` 就是远端
/// （`_activeRemoteMember ?? widget.remoteInfo ?? _resolvedStreamInfo` 三处来源）、
/// `_webSession != null` 就是网页档、`widget.remoteDisc != null` 就是流式原盘，远端客户端
/// 归谁关又是另外两个字段（`_resolvedStreamClient` / `widget.ownsRemoteClient`）。每个功能
/// 自己拿这些字段判断「现在是哪种后端」，同一个判断散在几十处。
///
/// 现在：页面只持有一个 [VideoPlaybackBackend]，它在一页的生命周期里只在「解析出来」的那
/// 一刻换一次（书架流媒体书 / 媒体服务器入库条目 / 在线源入库集解析出远端客户端、网页档
/// 接上站点页面），之前是 [LocalVideoPlaybackBackend]。
///
/// - 后端特有的句柄只在它自己的类型上：远端的条目 / 客户端 / 合集成员 / 当前成员在
///   [RemoteVideoPlaybackBackend]，网页档的站点会话在 [WebVideoPlaybackBackend]，流式原盘
///   在 [RemoteDiscVideoPlaybackBackend]。拿句柄就是拿到了那种后端，不会出现「判了是远端
///   却拿到空客户端」。
/// - 「画面从哪来」（视频区透明、全屏是窗口全屏、制卡进重放队列……）要动页面状态，不在
///   这里：播放页的 `_VideoPlaybackDriver`（本机播放器 / 网页档控制器）按画面来源各实现
///   一份（H7 第二步）。
/// - 按后端不同的决策写在后端里一次（[progressKeyOf]、[subtitleAppliesInMemory]、
///   [subtitleStore]、[RemoteVideoPlaybackBackend.episodeIdentity]、
///   [RemoteVideoPlaybackBackend.subtitleSources]……），sealed 保证新加一种后端时每一项都要
///   回答。
/// - 后端持有的资源由后端收尾（[release]）：本页现建的远端客户端等退出收尾用完再关
///   （BUG-5012），换上新的后端时旧的那只同样收尾。
///
/// 守卫：`test/media/video/backend/video_playback_backend_test.dart`。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show VideoBookRow;

import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

import 'package:fushi/src/media/video/disc/remote_disc_menu_source.dart';
import 'package:fushi/src/media/video/netflix_metadata.dart'
    show WebVideoCoverFetcher;
import 'package:fushi/src/media/video/remote_client_teardown.dart';
import 'package:fushi/src/media/video/backend/video_subtitle_source_provider.dart';
import 'package:fushi/src/media/video/backend/video_subtitle_store.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/web_video_session.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 互联 host 上一条远端视频的定位：`(后端, 视频 id, host 集序号)`。
typedef InterconnectHostVideoTarget = (
  InterconnectSyncBackend,
  String,
  HostEpisodeIndex,
);

/// 播放页的来源后端。见库注释。
sealed class VideoPlaybackBackend {
  const VideoPlaybackBackend();

  /// 远端流后端（互联 host / 媒体服务器 / 流媒体书 / 在线视频源）；其余后端为 null。
  RemoteVideoPlaybackBackend? get remote => null;

  /// 流式原盘会话的盘（盘在已配对 host 上）；其余后端为 null。
  RemoteDiscMenuSource? get remoteDisc => null;

  /// 生成 / 转录 / 重定时 / 导入得到的字幕只在内存里应用、不落本机库：本机没有这一集
  /// 的库行（远端流、流式原盘会话）。
  bool get subtitleAppliesInMemory => false;

  /// 字幕选择存在哪（[VideoSubtitleStore]，H7 第二步）：本机库书写库行，远端写偏好并把副
  /// 字幕上报 host，流式原盘会话只在内存。每种后端都要回答（不给默认）。
  VideoSubtitleStore subtitleStore(VideoSubtitleStoreDeps deps);

  /// 断点 / 字幕 / 调轴偏好键：远端按这一程的身份（合集成员 id、host 集下标），其余后端
  /// 按书（[bookKey]，本地每集是独立的库行）。
  EpisodeProgressKey progressKeyOf(
    EpisodeIdentity identity, {
    required EpisodeProgressKey bookKey,
  }) => bookKey;

  /// 来源的可选能力：画质档（[RemoteVideoQualityLimit]）、线路
  /// （[RemoteVideoStreamVariants]）、同步上报（[RemoteVideoPlaybackSync]）、指纹
  /// （[RemoteVideoFingerprintSource]）、弹幕键、标题身份、封面取图器
  /// （[RemoteCoverFetcher]）、防盗链头（[RemoteVideoStreamHeaders]）……来源实现了 [T]
  /// 就返回它，否则 null。
  ///
  /// 页面按能力取、拿到就用，不问「现在是哪种后端」再伸手拿客户端做类型判断；同一种
  /// 能力换了提供方（如封面取图器网页档给站点取图器）页面无感。
  T? capability<T extends Object>() => null;

  /// 本页写收藏时记下的远端来源身份（[RemoteVideoClient.remoteLibrarySourceId]，
  /// BUG-5402）：只有调用方随路由交进来的远端客户端（媒体服务器浏览页直接串流 / 互联
  /// 对端 / 在线源……）才有，此时收藏的 bookKey 只是该来源内的条目 id；本机库条目
  /// （含按库行解析出客户端的入库流）= null。
  String? get favoriteOriginSourceId => null;

  /// 本页收藏 [bookKey] 那一集时记下的重开规格（v180）：只有来源身份 + 条目 id 找不回
  /// 条目的来源（在线视频源，[RemoteVideoReopenSpec]）才有，其余 null。
  String? favoriteOriginLocatorFor(String bookKey) => null;

  /// 这一页放的是媒体库里的在线条目（粘贴链接 / YouTube / 在线视频源剧集）：远端流，但
  /// 客户端是本页按库行解析出来的、不是调用方随路由交进来的。这类条目的库身份就是内容
  /// 本身（BUG-3490），制卡照样带来源链接。
  bool get streamsLibraryEntry => false;

  /// 退页（或被新的后端取代）时收尾本后端持有的资源；用到资源的退出收尾都登记在
  /// [teardown] 上，等它们结束再关。
  void release(RemoteClientTeardown teardown) {}
}

/// 本机库里的视频（本地文件、本机原盘、torrent 等经播放器直接打开的路径）。
///
/// 书架流媒体书 / 媒体服务器入库条目 / 在线源入库集在解析出客户端之前也是它（那时还
/// 只有库行），解析完成即换成 [RemoteVideoPlaybackBackend]。
final class LocalVideoPlaybackBackend extends VideoPlaybackBackend {
  const LocalVideoPlaybackBackend();

  @override
  VideoSubtitleStore subtitleStore(VideoSubtitleStoreDeps deps) =>
      LibraryVideoSubtitleStore(deps);
}

/// 网页档：站点页面在 WebView 里放，播放器状态来自页面快照。
final class WebVideoPlaybackBackend extends VideoPlaybackBackend {
  const WebVideoPlaybackBackend(this.session);

  final WebVideoSession session;

  /// 网页档的每一集有自己的库行（`_webEpisodeBookUid`），选择记在库行上。
  @override
  VideoSubtitleStore subtitleStore(VideoSubtitleStoreDeps deps) =>
      LibraryVideoSubtitleStore(deps);

  /// 剧集剧照来自站点公开 CDN（Netflix metadata），用站点取图器。
  static const WebVideoCoverFetcher _coverFetcher = WebVideoCoverFetcher();

  @override
  T? capability<T extends Object>() {
    const Object fetcher = _coverFetcher;
    return fetcher is T ? fetcher : null;
  }
}

/// 流式原盘会话：盘在已配对 host 上，libmpv 经 HTTP 读它；本机没有这张盘的库行，会话
/// 里的标题不绑定库行、不写进度。
final class RemoteDiscVideoPlaybackBackend extends VideoPlaybackBackend {
  const RemoteDiscVideoPlaybackBackend(this.disc);

  final RemoteDiscMenuSource disc;

  @override
  RemoteDiscMenuSource get remoteDisc => disc;

  @override
  bool get subtitleAppliesInMemory => true;

  @override
  VideoSubtitleStore subtitleStore(VideoSubtitleStoreDeps deps) =>
      const InMemoryVideoSubtitleStore();
}

/// 远端流：互联 host、媒体服务器、书架流媒体书（粘贴 URL / 来源库网络视频）、在线视频
/// 源。字节在来源上，本机没有文件；断点 / 字幕 / 调轴落本机偏好并经 [client] 上报。
final class RemoteVideoPlaybackBackend extends VideoPlaybackBackend {
  /// [launchInfo] 是本页打开的那一条（合集连播是起播成员）；[members] 是客户端合集连播
  /// 的有序成员（含自己，>1 才成合集）；[launchStartIndex] 是解析阶段已经定位好的起播
  /// 成员（在线源入库集重开时按来源链接定位），null = 由页面按入口参数定。
  ///
  /// [memberClients]：跨来源合集里**不归 [launchClient]** 的成员各自的取流来源（成员
  /// id → client；拍板台 pr4581-remote-sources）。互联与云盘、媒体服务器并存后，一部
  /// 合集的成员可能分属不同来源；此前播放器只有一个 client，连播只能带同源成员。缺省
  /// （或表里没有的成员）= [launchClient]。表里的 client 归调用方，本页不关。
  ///
  /// [ownsClient]：客户端是不是本页现建的（流媒体书 / 媒体服务器 / 在线源解析，或调用方
  /// 现建后交给本页的，BUG-5402）。真 = 退页时经 [release] 等收尾用完再关；假 = 归调用方。
  /// [handedOver]：客户端是不是由调用方随路由交进来的（互联 host、媒体服务器浏览器、
  /// 收藏跳转），而不是本页按库行解析出来的。
  RemoteVideoPlaybackBackend({
    required RemoteVideoInfo launchInfo,
    required RemoteVideoClient client,
    required this.ownsClient,
    required this.handedOver,
    List<RemoteVideoInfo>? members,
    Map<String, RemoteVideoClient>? memberClients,
    this.launchStartIndex,
    this.localMembers = const <String, VideoBookRow>{},
  }) : _launchInfo = launchInfo,
       launchClient = client,
       members = members ?? const <RemoteVideoInfo>[],
       memberClients = memberClients ?? const <String, RemoteVideoClient>{};

  final RemoteVideoInfo _launchInfo;

  /// 打开本页时的来源（合集连播 = 起播成员的来源）；[ownsClient] 说的是它。
  final RemoteVideoClient launchClient;

  /// 跨来源合集成员各自的来源，见构造函数说明。
  final Map<String, RemoteVideoClient> memberClients;

  /// [video] 这一条在哪个来源上取流 / 上报：跨来源合集按成员查 [memberClients]，
  /// 其余都是 [launchClient]。
  RemoteVideoClient clientOf(RemoteVideoInfo video) =>
      memberClients[video.id] ?? launchClient;

  /// [identity] 那一程的来源（与 [infoFor] 成对）。
  RemoteVideoClient clientFor(EpisodeIdentity identity) =>
      clientOf(infoFor(identity));

  /// 此刻这一页对应的远端条目（[info]）的来源：能力查询（[capability]）、字幕来源、
  /// 收藏来源身份都跟着当前成员走。
  RemoteVideoClient get client => clientOf(info);
  final bool ownsClient;
  final bool handedOver;
  final List<RemoteVideoInfo> members;
  final int? launchStartIndex;

  /// 从库内重开的远端成员对应的本机行。不能凭远端 id 猜测本机书身份。
  final Map<String, VideoBookRow> localMembers;

  /// 合集连播模式下的当前成员；非合集或还没起播时为 null（回落到 [_launchInfo]）。
  RemoteVideoInfo? _activeMember;

  @override
  RemoteVideoPlaybackBackend get remote => this;

  @override
  bool get subtitleAppliesInMemory => true;

  @override
  VideoSubtitleStore subtitleStore(VideoSubtitleStoreDeps deps) =>
      RemoteVideoSubtitleStore(deps, capability<RemoteVideoPlaybackSync>());

  /// 远端流的字幕来源端点（内嵌轨抽取、外挂下载、图形轨计时、整集音频，H7 第三步
  /// 2/2）：播放页的远端字幕路线只经它要字幕档，不再自己伸手拿 [client] / [info]。
  late final VideoSubtitleSourceProvider subtitleSources =
      VideoSubtitleSourceProvider(
        this,
        sessionDirectory: AppPaths.sessionTempDirectory,
      );

  @override
  T? capability<T extends Object>() {
    final Object c = client;
    return c is T ? c : null;
  }

  @override
  String? get favoriteOriginSourceId =>
      handedOver ? client.remoteLibrarySourceId : null;

  @override
  String? favoriteOriginLocatorFor(String bookKey) {
    final Object c = client;
    return handedOver && c is RemoteVideoReopenSpec
        ? c.reopenSpecFor(bookKey)
        : null;
  }

  @override
  bool get streamsLibraryEntry => !handedOver;

  /// 客户端合集连播模式（成员各是独立视频 id，换集换成员）。
  bool get isCollection => members.length > 1;

  /// 此刻这一页对应的远端条目：合集连播是当前成员（换成员即跟随，断点键 / 字幕键 /
  /// host 上报都跟着走），否则是打开的那一条。
  RemoteVideoInfo get info => _activeMember ?? _launchInfo;

  /// 本页打开的那一条（合集连播是起播成员），不随换集变。
  RemoteVideoInfo get launchInfo => _launchInfo;

  /// 调用方随路由交进来的条目 / 客户端（[handedOver]）；本页按库行解析出来的为 null。
  RemoteVideoInfo? get handedOverInfo => handedOver ? _launchInfo : null;
  RemoteVideoClient? get handedOverClient => handedOver ? launchClient : null;

  /// 重新起播（首开 / 重试）前回到打开时的条目。
  void resetActiveMember() => _activeMember = null;

  /// 合集连播把当前成员切到第 [index] 个（越界钳到两端）；非合集什么都不做。
  void activateMember(int index) {
    if (!isCollection) return;
    _activeMember = members[index.clamp(0, members.length - 1)];
  }

  /// [identity] 那一集在来源上的条目：合集连播是那个成员，其余是本页的远端条目。
  RemoteVideoInfo infoFor(EpisodeIdentity identity) => isCollection
      ? members[identity.listIndex.clamp(0, members.length - 1)]
      : info;

  /// 选集列表第 [index] 集这一程的身份。三种「第几集」只在这里互相换算：
  /// - 每集一本流媒体书的列表（[streamBookEpisodes]）：本页只播它自己那本书（换集是
  ///   换页），键恒为 `(bookUid, 0)`，与这本书单独打开时逐字相同；
  /// - 合集连播：键 = `(成员 id, 0)`，成员天然隔离，host 集序号恒 single；
  /// - host 播放列表 / 单视频：`(bookUid, index)`，host 集序号 = 列表位置（index==0 时兼容
  ///   旧单视频偏好）。
  EpisodeIdentity episodeIdentity(
    int index, {
    required String bookUid,
    required bool streamBookEpisodes,
  }) {
    if (streamBookEpisodes) {
      return EpisodeIdentity(
        listIndex: index,
        progressKey: EpisodeProgressKey(bookUid, 0),
        hostEpisodeIndex: HostEpisodeIndex.single,
      );
    }
    if (isCollection) {
      final int i = index.clamp(0, members.length - 1);
      return EpisodeIdentity(
        listIndex: i,
        progressKey: EpisodeProgressKey(members[i].id, 0),
        hostEpisodeIndex: HostEpisodeIndex.single,
      );
    }
    return EpisodeIdentity(
      listIndex: index,
      progressKey: EpisodeProgressKey(bookUid, index),
      hostEpisodeIndex: HostEpisodeIndex(index),
    );
  }

  @override
  EpisodeProgressKey progressKeyOf(
    EpisodeIdentity identity, {
    required EpisodeProgressKey bookKey,
  }) => identity.progressKey;

  @override
  void release(RemoteClientTeardown teardown) {
    if (!ownsClient) return;
    unawaited(
      teardown
          .closeAfterInFlight(() => closeOwnedRemoteVideoClient(launchClient))
          .catchError((Object error, StackTrace stack) {
            ErrorLogService.instance.log(
              'VideoFushi.closeStreamClient',
              error,
              stack,
            );
          }),
    );
  }
}
