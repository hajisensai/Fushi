/// 「一集的一程起播」是一个对象（架构重构 H2）。
///
/// 原先视频页用一个整数序号（换集加载代际计数）表示「现在是第几程起播」：每个异步任务（取流、
/// 下字幕、管线回调、缩略图……）各自记下当时的序号，每个 await 之后手写
/// 「序号还是不是当时那个」的比较；换集时再逐个字段清零本集状态。漏一行
/// 比较、漏清一个字段，作废的一程就写到新一集上（BUG-4998 / 4999 / 5105）。
///
/// 现在：
/// - 一程起播 = 一个 [VideoEpisodeSession]。它是不是仍然当前，问它自己（[isCurrent]）；
///   await 之后要不要继续，用 [guard]。没有可以拿去比较的整数，也就不会拿错计数器比。
/// - 这一程是哪一集是值 [EpisodeIdentity]（选集列表位置、断点 / 字幕偏好键、host 集
///   序号三种身份各有各的类型），开一程时定下、之后不变。
/// - 本集的可变状态挂在会话的 [VideoEpisodeState] 上。新一集 = 新对象，旧状态随旧会话
///   一起丢掉，不存在「换集忘了清哪个字段」。新增一种本集状态：在 [VideoEpisodeState]
///   里加字段，不要加到页面 State 上再去换集处补一行复位。异步路径只经**手里那一程**的
///   `session.state` 读写（`fushi_episode_session_threading` 会红：await 之后读「当前
///   一程」、包括经 getter 间接读）。
/// - 远端的「一条流」是 [RemotePlaybackInstance]，属于开出它的那一程：停止上报、释放
///   服务端资源各只发一次（[RemotePlaybackInstance.claimStopReport] /
///   [RemotePlaybackInstance.claimRelease]），没有代际整数。
/// - 收尾顺序写在契约里：换集是 [VideoEpisodeSlot.open]——先按**旧一程的身份**收尾
///   （释放流 → 落断点 → 上报停止，[VideoEpisodeSession.close]），再开新一程；同一集
///   重载（换档 / 换线路 / 换版本）是 [VideoEpisodeSlot.reload]——释放、上报停止之后，
///   在同一份本集状态上续一程。
/// - 页面只持有一个 [VideoEpisodeSlot]。
/// - 一集之内「只认最后一次」的异步任务（载弹幕、探测 HLS 档……）同样不各配
///   一个整数计数器：每类任务在 [VideoEpisodeTaskKind] 里登记一项，开工拿一张
///   [VideoEpisodeTask]（[VideoEpisodeSlot.beginTask]），await 之后问它自己还是不是
///   最后一次（[VideoEpisodeTask.isCurrent]）。任务票属于开工时的那一程：换集 / 重新
///   起播（[VideoEpisodeSlot.open] / [VideoEpisodeSlot.renew] / [VideoEpisodeSlot.reload]）
///   即全部作废，上一集晚到的任务不会落到新一集上。新增一类这样的任务：加一个枚举项，
///   不要在页面 State 上再立 `int _xxxSeq`。
/// - 选字幕 / 音轨同时有好几个参与者（用户、起播恢复、后台重绑），「只认最后一次」不够用：
///   用 [VideoTrackTicket]，规则与参与者表见 `subtitle_track_pick.dart`。
///
/// 守卫：`test/media/video/session/video_episode_session_guard_test.dart` 与 lint
/// `fushi_episode_session_threading`。
library;

import 'dart:async';

import 'package:fushi/src/media/video/subtitle_track_pick.dart'
    show SubtitlePickTicket, SubtitleRestoreTicket;
import 'package:fushi_core/fushi_core.dart' show InvariantError;

import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show HlsVariant;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show SubtitleSource;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show YoutubeVideoVariant;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        RemoteVideoEmbeddedSubtitleTrack,
        RemoteVideoExternalAudioTrack,
        RemoteVideoInfo,
        RemoteVideoSidecarSubtitle;

import 'package:fushi/src/media/video/session/video_quality_lock.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart'
    show isNetworkStreamUri;
import 'package:fushi/src/sync/remote_video_client.dart' show RemoteVideoClient;

/// 「这个成员的返回值从当前一程派生」的标记：`fushi_episode_session_threading` 把读它
/// 当作读当前一程（await 之后读、形参里已有一程时读都红）。标记集合由规则按数据流
/// 闭合：返回值来自 [VideoEpisodeSlot] 里可重新赋值的会话存储、返回类型带着一程的
/// 公开同步成员必须带它，带它的必须是这样的成员。
final class CurrentSessionDerived {
  const CurrentSessionDerived._();
}

/// 见 [CurrentSessionDerived]。
const CurrentSessionDerived currentSessionDerived = CurrentSessionDerived._();

/// 断点 / 字幕 / 调轴偏好的键：`(uid, 集号)`。合集连播 = `(成员 id, 0)`；host 播放列表 /
/// 单视频 = `(bookUid, 集号)`；每集一本书的列表 = `(本书 uid, 0)`。
final class EpisodeProgressKey {
  const EpisodeProgressKey(this.uid, this.episodeIndex);

  final String uid;

  /// 偏好键里的集号（不是 host 集序号，也不是选集列表位置）。
  final int episodeIndex;

  @override
  bool operator ==(Object other) =>
      other is EpisodeProgressKey &&
      other.uid == uid &&
      other.episodeIndex == episodeIndex;

  @override
  int get hashCode => Object.hash(uid, episodeIndex);

  @override
  String toString() => 'EpisodeProgressKey($uid#$episodeIndex)';
}

/// 一程起播播的是哪一集。开一程时定下，之后不变。
final class EpisodeIdentity {
  const EpisodeIdentity({
    required this.listIndex,
    required this.progressKey,
    this.hostEpisodeIndex,
  });

  /// 页面还没开过任何一程（构造到第一次起播之间）。
  static const EpisodeIdentity unopened = EpisodeIdentity(
    listIndex: -1,
    progressKey: EpisodeProgressKey('', 0),
  );

  /// 在本页选集列表里的位置（合集连播 = 第几个成员）；没有列表时 0。
  final int listIndex;

  /// 断点 / 字幕偏好键。
  final EpisodeProgressKey progressKey;

  /// 向 host 按集请求时带的集序号；null = 这一程不向 host 按集取流（本地 / 网页档）。
  final HostEpisodeIndex? hostEpisodeIndex;

  @override
  String toString() =>
      'EpisodeIdentity(#$listIndex $progressKey host=${hostEpisodeIndex?.value})';
}

/// 本集（一程起播）的可变状态。每个字段的初值就是「新一集刚起播」时的值。
class VideoEpisodeState {
  VideoEpisodeState();

  /// 同一集从头再开一程（失败后重试）：带上用户锁定的画质档、本集里哪些档续不上，以及
  /// 上一次探到的 HLS 档位表（重取的流地址没变而探测又失败时按它选档，见
  /// `_bindLockedQuality`；地址变了由 [bindStream] 换掉）。其余从初值起。
  void retryFrom(VideoEpisodeState previous) {
    qualityLock = previous.qualityLock;
    qualityHealth = previous.qualityHealth;
    hlsMasterUri = previous.hlsMasterUri;
    hlsVariants = previous.hlsVariants;
    selectedHlsVariantIndex = previous.selectedHlsVariantIndex;
  }

  /// 后端默认字幕（host 下发）落到本机的路径；null = 这一集没有 / 还没下完。
  String? remoteSubtitlePath;

  /// 这一集在后端的旁挂字幕清单，与已下到本机的那几条（文件名 → 本机路径）。
  List<RemoteVideoSidecarSubtitle> remoteSidecarSubtitles =
      const <RemoteVideoSidecarSubtitle>[];
  final Map<String, String> remoteSidecarSubtitlePaths = <String, String>{};

  /// 用户在这一集手动关了字幕：后置的自动应用（YouTube 字幕晚到等）不再把它打开。
  bool remoteSubtitleUserDismissed = false;

  /// 本集的本机字幕档（导入 / 下载，BUG-1861 / Xt3RCTPKhX）：渲染时经去重并进字幕菜单。
  List<SubtitleSource> importedSubtitleSources = const <SubtitleSource>[];

  /// 远端这一集的内嵌 / 外挂字幕轨（取流时 host 下发）。
  List<RemoteVideoEmbeddedSubtitleTrack> remoteEmbeddedSubtitleTracks =
      const <RemoteVideoEmbeddedSubtitleTrack>[];

  /// BUG-2590：这一集的流是否原样送出源容器（转码 HLS 不带字幕轨）。
  bool remoteStreamIsOriginalContainer = false;

  /// 服务器元数据说这一集的流是 DV P5 类（BUG-2691），开片时交给控制器。
  bool remoteSourceRequiresDolbyVisionReshape = false;

  /// 用户为这一集锁定的画质档；null = 自动（BUG-6968）。
  ///
  /// 这是**意图**，跟着这一集走：断流恢复 / 换线路 / 重试换了流也留着，新流据它重新选档；
  /// 新流里没有这一档、或探不到档位表而退到自动时也不清，下次重新取流仍按它选。只有用户
  /// 自己选「自动」、或主动换到另一条线路（[releaseQualityLock]）才清成 null。此刻
  /// **实际在放**哪一档看 [selectedHlsVariantIndex] / [selectedYoutubeVariantIndex]。
  VideoQualityLock? qualityLock;

  /// 本集里哪些画质档续不上：重新取流时跳过它们，意图（[qualityLock]）不变。
  VideoQualityHealth qualityHealth = VideoQualityHealth();

  /// 最近一次真正交给播放器的画质档；null = 自动 / 没有档位表。菜单高亮在用户选档那一刻
  /// 就变，播放器却要等载入才换，所以「这一档打不开 / 断了 / 在播」都经它记，不看高亮。
  /// 它连着载入那一刻的账本（[VideoQualityHealth.load]）：之后 [releaseQualityLock] 换了
  /// 新账本，旧流迟到的记录也只落在旧的那本上。
  LoadedVideoQuality? loadedQuality;

  /// 按菜单高亮的那一档（[selectedQuality]）把一条流交给播放器：换掉 [loadedQuality] 并返回。
  LoadedVideoQuality? markQualityLoaded() {
    final VideoQualityRung? rung = selectedQuality;
    return loadedQuality = rung == null ? null : qualityHealth.load(rung);
  }

  /// 这一集此刻没有绑定的流：刚开的一程还没取到流，或旧流已释放、新流还没绑定
  /// （[VideoEpisodeSlot.reload] 到 [bindStream] 之间）。这段时间档位表里的地址都是旧流的：
  /// 用户选档只记 [qualityLock]，由正在取流的那一程按它打开。
  bool awaitingStream = true;

  /// HLS 画质（TODO-1158）：master URL、解析出的档位（高到低）、此刻在放的档（-1 = 自动）。
  String? hlsMasterUri;
  List<HlsVariant> hlsVariants = const <HlsVariant>[];
  int selectedHlsVariantIndex = -1;

  /// 这条流随载入外挂的可选音轨（EXlaIL2eKQ）：同一集换 URL 重载时原样传下去。
  List<RemoteVideoExternalAudioTrack> streamExternalAudioTracks =
      const <RemoteVideoExternalAudioTrack>[];

  /// 本集分离音轨打不开时的回退流（自带音轨的 muxed 流）；null = 无可回退。
  String? separatedAudioFallbackUrl;

  /// YouTube 画质档（per-video 懒解析）与当前选中 / 默认档、分离音频流地址、解析状态。
  List<YoutubeVideoVariant> youtubeVariants = const <YoutubeVideoVariant>[];
  int selectedYoutubeVariantIndex = -1;
  int youtubeVariantsDefaultIndex = -1;
  String? youtubeVariantsAudioUrl;
  bool youtubeVariantsLoading = false;
  bool youtubeVariantsResolved = false;

  /// 菜单高亮的那一档（[selectedYoutubeVariantIndex] / [selectedHlsVariantIndex]）；
  /// 自动为 null。
  VideoQualityRung? get selectedQuality {
    if (selectedYoutubeVariantIndex >= 0 &&
        selectedYoutubeVariantIndex < youtubeVariants.length) {
      return VideoQualityRung(
        VideoQualityLock.tableOfYoutube(youtubeVariants),
        selectedYoutubeVariantIndex,
      );
    }
    if (selectedHlsVariantIndex >= 0 &&
        selectedHlsVariantIndex < hlsVariants.length) {
      return VideoQualityRung(
        VideoQualityLock.tableOfHls(hlsVariants),
        selectedHlsVariantIndex,
      );
    }
    return null;
  }

  /// [lock] 在档位表 [table] 里该打开哪一档：跳过本集续不上的，都不行返回 -1（自动）。
  int lockedIndexIn(VideoQualityLock lock, List<VideoQualityLock> table) =>
      lock.indexIn(table, skip: qualityHealth.brokenIn(table));

  /// 用户主动换到另一条线路：按那条线路自己的画质放，先前在旧线路里锁的档与哪些档续不上
  /// 都不再算数。自动换线路（断流恢复）不经这里。
  void releaseQualityLock() {
    qualityLock = null;
    qualityHealth = VideoQualityHealth();
  }

  /// 此刻由 libmpv 解码 / 绘制（而不是本端 cue）的主字幕轨的来源编码；同一集换流后要把它
  /// 重新交给 libmpv。null = 主字幕是本端 cue 或关闭。
  String? playerBoundPrimarySource;

  /// 同一集正在换一条流（断流恢复 / 切档 / 换线路）：从决定重载到播放器打开新流为止。
  Completer<bool>? _streamSwap;
  bool get streamSwapping => _streamSwap != null;

  /// 正在换流时：新流打开了 = true，没打开 = false。没在换流为 null。
  ///
  /// 期间在旧流上（或新流还没打开时）没选成的 libmpv 轨不算失败，等它有了结果再在新流上
  /// 选一次；选没选上以那次为准，不提前记成选上了。
  Future<bool>? get streamSwapped => _streamSwap?.future;

  /// 这一集有没有哪条流在播放器里打开过：没有时播放器里还是上一集的流，对着它选轨没有意义。
  bool get streamOpened => _streamOpened;
  bool _streamOpened = false;

  /// 开始换流。取流、载入两步各调一次，已在换流中就接着同一次。
  void beginStreamSwap() => _streamSwap ??= Completer<bool>();

  /// 换流有了结果。取流 / 载入失败也要调，否则等它的选轨一直等下去；换集 / 重试 / 光盘
  /// 换标题 / 页面销毁时由 [VideoEpisodeSlot] 收尾。
  void endStreamSwap({required bool opened}) {
    if (opened) _streamOpened = true;
    _streamSwap?.complete(opened);
    _streamSwap = null;
  }

  /// 交给 libmpv 按原格式读的外挂字幕轨（流号 → 本机档）。
  final Map<int, String> _playerBoundSubtitleFiles = <int, String>{};

  /// 本集改绑到一条新开的流（[externalAudioTracks] 是它随载入外挂的音轨，[quality] 是
  /// 打开前按 [qualityLock] 选好的档）。
  ///
  /// 同一集重载（换线路 / 断流恢复）续用同一份状态，而旧流的 HLS 档位地址已随它的播放
  /// 会话释放。凡是「属于某一条流」的字段都在这里一起换，不留给各调用方挑着清；属于这一
  /// 集的 [qualityLock]、属于片子的 YouTube 档位表留着。
  void bindStream({
    required List<RemoteVideoExternalAudioTrack> externalAudioTracks,
    StreamQualityBinding quality = StreamQualityBinding.auto,
  }) {
    awaitingStream = false;
    streamExternalAudioTracks = externalAudioTracks;
    hlsMasterUri = quality.hlsMasterUri;
    hlsVariants = quality.hlsVariants;
    selectedHlsVariantIndex = quality.hlsIndex;
    selectedYoutubeVariantIndex = quality.youtubeIndex;
  }

  /// 外挂字幕轨 [track] 刚按它的 url 交给 libmpv 且读成了。是本机档就记住；是服务器
  /// 地址则不记（重新取流会给新的地址，旧地址可能随会话失效）。
  void notePlayerBoundSubtitle(RemoteVideoEmbeddedSubtitleTrack track) {
    final String? url = track.url;
    if (url == null || isNetworkStreamUri(url)) {
      _playerBoundSubtitleFiles.remove(track.streamIndex);
    } else {
      _playerBoundSubtitleFiles[track.streamIndex] = url;
    }
  }

  /// 重新取流后要把 [track]（新流下发的那条）再交给 libmpv 时用的轨：上次读成的是本机档
  /// 就仍指向它——服务器给的 url 可能是失效的 DeliveryUrl（BUG-3260）。
  RemoteVideoEmbeddedSubtitleTrack playerBoundSubtitleTrack(
    RemoteVideoEmbeddedSubtitleTrack track,
  ) {
    final String? file = track.isExternalFile
        ? _playerBoundSubtitleFiles[track.streamIndex]
        : null;
    return file == null ? track : track.copyWith(url: file);
  }
}

/// 远端一条流的收尾动作（页面提供：怎么上报停止、只摘会话停转码、释放服务端资源）。
abstract interface class RemotePlaybackTeardown {
  /// 同步释放 [playback] 在服务端占的资源（不等结果，BUG-4461）。
  void release(RemotePlaybackInstance playback);

  /// 上报 [playback] 已停在 [positionMs]。
  Future<void> reportStopped(RemotePlaybackInstance playback, int positionMs);

  /// 只摘下 [playback] 的服务端会话 / 转码，不上报停止位置（媒体尚未打开或恢复尚未
  /// 落地时调用，避免把 0 报给服务器抹掉断点，BUG-6246）。
  Future<void> detach(RemotePlaybackInstance playback);
}

/// 远端的一条流（一次向来源协商出来的播放）。属于开出它的那一程
/// （[VideoEpisodeSession.beginRemotePlayback]），每一程至多一条。
///
/// 停止上报（Jellyfin 的 Stopped 会触发已播放判定、webhook、统计）与释放服务端资源
/// （互联的流票 / 转码）各只做一次：自然播完、换集、退出、重载各条路都可能先后想做，
/// 由 [claimStopReport] / [claimRelease] 认领，第二次认领返回 false。
final class RemotePlaybackInstance {
  RemotePlaybackInstance._(this.session, this.info, this.client);

  /// 开出这条流的那一程。
  final VideoEpisodeSession session;

  /// 这条流播的远端条目与来源（开流时定下，不跟着页面的「当前成员」变）。
  final RemoteVideoInfo info;
  final RemoteVideoClient client;

  /// 暂停上报的基线：上一次告诉服务器的「正在播放」状态；null = 这条流还没上报
  /// Start（不上报暂停 / 继续）。
  bool? lastReportedPlaying;

  bool _stopClaimed = false;
  bool _releaseClaimed = false;

  /// 这条流仍是页面正在放的那一条（它的那一程仍是当前）。
  bool get isCurrent => session.isCurrent;

  /// 认领这条流的停止上报：第一次返回 true，之后恒 false。
  bool claimStopReport() {
    if (_stopClaimed) return false;
    _stopClaimed = true;
    return true;
  }

  /// 认领这条流的服务端资源释放：第一次返回 true，之后恒 false。
  bool claimRelease() {
    if (_releaseClaimed) return false;
    _releaseClaimed = true;
    return true;
  }
}

/// 一程起播。由 [VideoEpisodeSlot.open] / [VideoEpisodeSlot.renew] /
/// [VideoEpisodeSlot.reload] 建，不能自己构造。
final class VideoEpisodeSession {
  VideoEpisodeSession._(this._slot, this.identity, this.state, this._content);

  final VideoEpisodeSlot _slot;

  /// 这一程放的是哪一份内容（重载续用同一份，见 [_EpisodeContent]）。
  final _EpisodeContent _content;

  /// 这一程播的是哪一集。
  final EpisodeIdentity identity;

  /// 这一程的本集状态。
  final VideoEpisodeState state;

  /// 这一程里各类任务最后一次开工的那张票（[VideoEpisodeSlot.beginTask]）；跨重载的那几类
  /// （[VideoEpisodeTaskKind.survivesReload]）记在 [_content] 上。
  final Map<VideoEpisodeTaskKind, VideoEpisodeTask> _tasks =
      <VideoEpisodeTaskKind, VideoEpisodeTask>{};

  Map<VideoEpisodeTaskKind, VideoEpisodeTask> _tasksOf(
    VideoEpisodeTaskKind kind,
  ) => kind.survivesReload ? _content.tasks : _tasks;

  /// [kind] 这类任务在**这一程**里新开工一次，先前那一次作废。调用方手里已有一程时用它
  /// （[VideoEpisodeSlot.beginTask] 开在页面当前的一程上）。
  VideoEpisodeTask beginTask(VideoEpisodeTaskKind kind) =>
      _tasksOf(kind)[kind] = VideoEpisodeTask._(this, kind);

  /// 用户在这一集的 [line] 上开工一次选择：先前没落定的选择与起播恢复就此作废。
  VideoTrackChoice chooseTrack(VideoTrackLine line) {
    final _TrackLineState state = _content.line(line);
    state.restore = null;
    return state.choice = VideoTrackChoice._(this, state);
  }

  /// 一次带起播恢复的载入开工：三条线各领一张恢复票，上一次载入没做完的恢复作废，用户在途
  /// 的选择不受影响。
  VideoTrackRestores restoreTracks() {
    VideoTrackRestore begin(VideoTrackLine line) {
      final _TrackLineState state = _content.line(line);
      return state.restore = VideoTrackRestore._(this, state);
    }

    return VideoTrackRestores._(
      primary: begin(VideoTrackLine.primarySubtitle),
      secondary: begin(VideoTrackLine.secondarySubtitle),
      audio: begin(VideoTrackLine.audio),
    );
  }

  /// 用户在 [line] 上最后一次开工的记号，只能拿来比「之后有没有再开工」，不是票。
  Object? choiceMark(VideoTrackLine line) => _content.line(line).choice;

  /// 用户选的 / 关的占着 [line] 的槽。
  bool trackHeldByUser(VideoTrackLine line) =>
      _content.line(line).holder is VideoTrackChoice;

  RemotePlaybackInstance? _remote;

  /// 这一程开出的远端流；不是远端 / 还没开流时为 null。
  RemotePlaybackInstance? get remotePlayback => _remote;

  /// 这一程仍是页面当前的一程（没被换集 / 重新起播取代，页面也没销毁）。
  bool get isCurrent => identical(_slot._current, this);

  /// 页面仍在放这一集：这一程还是当前的，或已被**同一集**的重载（[VideoEpisodeSlot.reload]）
  /// 续上。换集 / 重试 / 光盘换标题 / 页面销毁后为 false。
  ///
  /// 用哪个判：结果属于**这一集**的（用户选的字幕、导入的文件、生成出来的字幕）用它——
  /// 恢复取流那几秒里完成也照样算数；结果属于**这一条流**的（取流地址、播放会话、载入
  /// 收尾）用 [isCurrent]。
  bool get isEpisodeCurrent => identical(_slot._current?._content, _content);

  /// 等 [future]；等完时这一程已被取代就丢弃结果（返回 null），晚到的失败也一并吞掉，
  /// 不让作废的一程改页面状态或把错误报到新一集上。仍是当前一程时原样返回 / 抛出。
  Future<T?> guard<T>(Future<T> future) async {
    try {
      final T value = await future;
      return isCurrent ? value : null;
    } catch (_) {
      if (!isCurrent) return null;
      rethrow;
    }
  }

  /// 这一程向来源开了一条流（[info] / [client] 定下这条流的身份）。每一程至多一条：
  /// 同一集换档 / 换线路是新的一程（[VideoEpisodeSlot.reload]）。
  RemotePlaybackInstance beginRemotePlayback({
    required RemoteVideoInfo info,
    required RemoteVideoClient client,
  }) {
    if (_remote != null) {
      throw InvariantError(
        'VideoEpisodeSession already opened a remote stream',
      );
    }
    return _remote = RemotePlaybackInstance._(this, info, client);
  }

  /// 释放这一程的流在服务端占的资源（同步、不等结果；每条流只发一次）。
  void releaseRemote() {
    final RemotePlaybackInstance? remote = _remote;
    if (remote == null || !remote.claimRelease()) return;
    _slot._teardown.release(remote);
  }

  /// 上报这一程的流停在 [positionMs]（每条流只发一次）。
  Future<void> reportRemoteStopped(int positionMs) async {
    final RemotePlaybackInstance? remote = _remote;
    if (remote == null || !remote.claimStopReport()) return;
    await _slot._teardown.reportStopped(remote, positionMs);
  }

  /// 只摘下这一程的服务端会话 / 转码、不上报停止位置（每条流与 [reportRemoteStopped]
  /// 共享认领闸，绝不既摘又报或重复发，BUG-6246）。
  Future<void> detachRemote() async {
    final RemotePlaybackInstance? remote = _remote;
    if (remote == null || !remote.claimStopReport()) return;
    await _slot._teardown.detach(remote);
  }

  /// 这一程收尾，顺序固定：同步释放流 → 用**这一程的身份**落断点（[flush]）→ 上报停止
  /// （没有可信位置时改为只摘会话停转码，不报 0）。
  ///
  /// 身份与位置在调用的这一刻同步定下，返回的 future 不必等（退出 / 换集不等落库，
  /// BUG-2119），晚跑完也写不到别的集上。[positionMs] 为 null（没有可信播放器位置）时
  /// 释放流、照样跑 [flush]、只摘会话不上报停止位置。
  Future<void> close({
    required int? positionMs,
    Future<void> Function(EpisodeIdentity identity, int? positionMs)? flush,
  }) {
    releaseRemote();
    final EpisodeIdentity closing = identity;
    return () async {
      try {
        await flush?.call(closing, positionMs);
      } finally {
        if (positionMs != null) {
          await reportRemoteStopped(positionMs);
        } else {
          await detachRemote();
        }
      }
    }();
  }
}

/// 页面上放着的一份内容：开一集（[VideoEpisodeSlot.open]）或光盘换标题
/// （[VideoEpisodeSlot.renew]）时换新，同一集重载（[VideoEpisodeSlot.reload]）续用。
final class _EpisodeContent {
  /// [VideoEpisodeTaskKind.survivesReload] 的各类任务最后一次开工的那张票。
  final Map<VideoEpisodeTaskKind, VideoEpisodeTask> tasks =
      <VideoEpisodeTaskKind, VideoEpisodeTask>{};

  final Map<VideoTrackLine, _TrackLineState> _lines =
      <VideoTrackLine, _TrackLineState>{};

  _TrackLineState line(VideoTrackLine line) =>
      _lines.putIfAbsent(line, _TrackLineState.new);
}

/// 一条选轨线：线与线互不相干。
enum VideoTrackLine { primarySubtitle, secondarySubtitle, audio }

/// 一条线上此刻的三张票。
final class _TrackLineState {
  VideoTrackChoice? choice;
  VideoTrackRestore? restore;
  VideoTrackTicket? holder;
}

/// 一集里一条线上的一次有身份的选轨。规则与参与者见 `subtitle_track_pick.dart` 库注释。
/// 属于开工时的那一集：同一集换流不作废。
sealed class VideoTrackTicket implements SubtitlePickTicket {
  VideoTrackTicket._(this._session, this._line);

  final VideoEpisodeSession _session;
  final _TrackLineState _line;

  /// 开工时的那一程：await 之后读写本集状态 / 身份经它，不经页面的「当前一程」。
  VideoEpisodeSession get session => _session;

  @override
  bool get holds => _session.isEpisodeCurrent && identical(_line.holder, this);

  @override
  void land() => _line.holder = this;

  @override
  void abandon() {
    if (identical(_line.holder, this)) _line.holder = null;
  }
}

/// 用户的一次选择（含关掉）。由 [VideoEpisodeSession.chooseTrack] 发。
final class VideoTrackChoice extends VideoTrackTicket {
  VideoTrackChoice._(super._session, super._line) : super._();

  @override
  bool get isCurrent =>
      _session.isEpisodeCurrent && identical(_line.choice, this);

  /// 占槽时一并作废起播恢复：在它之前就开工、恢复途中才下完的选择同样是用户的意思。
  @override
  void land() {
    super.land();
    _line.restore = null;
  }
}

/// 一次载入的起播恢复。由 [VideoEpisodeSession.restoreTracks] 发。
final class VideoTrackRestore extends VideoTrackTicket
    implements SubtitleRestoreTicket {
  VideoTrackRestore._(super._session, super._line) : super._();

  @override
  bool get isCurrent =>
      _session.isEpisodeCurrent && identical(_line.restore, this);

  @override
  bool get yieldsToUser => !isCurrent && _line.holder is VideoTrackChoice;
}

/// 一次载入开工时领的起播恢复票，每条线一张，沿参数传到选轨与落定。
final class VideoTrackRestores {
  const VideoTrackRestores._({
    required this.primary,
    required this.secondary,
    required this.audio,
  });

  final VideoTrackRestore primary;
  final VideoTrackRestore secondary;
  final VideoTrackRestore audio;
}

/// 一集之内「只认最后一次」的异步任务种类。同一种类后开工的一次作废先前的。
enum VideoEpisodeTaskKind {
  /// 把一条流交给播放器（起播 / 重载 / 切档）：同一集里后发起的一次作废先前还没走完的。
  streamLoad,

  /// 载入弹幕（换源 / 换弹幕文件）。
  danmakuLoad(survivesReload: true),

  /// 探测这一源有没有聊天回放。
  liveChatProbe(survivesReload: true),

  /// 光盘标题与播放器的绑定。
  discBinding,

  /// 读主题曲缓存 / 识别主题曲。
  themeSongLoad(survivesReload: true),

  /// 读字幕文本覆盖。
  subtitleTextOverride(survivesReload: true),

  /// 探测 HLS master 的画质档。
  hlsDetect,

  /// 片段导出（区间选定后的导出流程）。
  clipExport,

  /// 检查主字幕是不是对齐产物。
  subtitleAlignmentCheck;

  const VideoEpisodeTaskKind({this.survivesReload = false});

  /// 结果属于这一集而不是某一条流：同一集重载（断流恢复 / 换线路）不作废它。断流恢复
  /// 不会重做这些任务，跟着旧那一程作废就再没有人补——在途的弹幕就此丢掉。
  final bool survivesReload;
}

/// 某一类任务的一次开工。由 [VideoEpisodeSlot.beginTask] 发，不能自己构造；没有可以拿去和
/// 别的计数器比较的整数。属于开工时的那一程。票只从开工那一处沿参数传下去，没有「取此刻
/// 有效的那一张」的入口：借到的可能是别人刚开的（BUG-6968）。
final class VideoEpisodeTask {
  VideoEpisodeTask._(this._session, this.kind);

  final VideoEpisodeSession _session;

  /// 开工时的那一程：任务 await 之后读写本集状态 / 身份经它，不经页面的「当前一程」。
  VideoEpisodeSession get session => _session;

  /// 这张任务票属于哪一类任务。
  final VideoEpisodeTaskKind kind;

  /// 这一次仍是该类任务的最后一次开工：所在那一程（[VideoEpisodeTaskKind.survivesReload]
  /// 的是那一集）仍是当前（没换集 / 重新起播，页面也没销毁），且没被同类的下一次开工 /
  /// [VideoEpisodeSlot.cancelTask] 取代。
  bool get isCurrent =>
      (kind.survivesReload ? _session.isEpisodeCurrent : _session.isCurrent) &&
      identical(_session._tasksOf(kind)[kind], this);
}

/// 换集时旧一程怎么收尾（[VideoEpisodeSlot.open]）。
final class VideoEpisodeExit {
  /// 旧一程停在 [positionMs]：按旧一程的身份 [flush] 落断点后上报停止。
  const VideoEpisodeExit.flush({required this.positionMs, required this.flush});

  /// 旧一程没有要落的断点（首开、旧一程没在播）：只释放它的流。
  const VideoEpisodeExit.discard() : positionMs = null, flush = null;

  final int? positionMs;
  final Future<void> Function(EpisodeIdentity identity, int? positionMs)? flush;
}

/// 页面的「当前一程起播」槽位。
class VideoEpisodeSlot {
  /// [teardown]：远端流的上报停止 / 释放怎么做。[onClosing]：换集时旧一程的收尾
  /// future 交给谁托管（退出前登记、错误记日志；换集不等它）。
  VideoEpisodeSlot({
    required RemotePlaybackTeardown teardown,
    required void Function(Future<void> closing) onClosing,
  }) : _teardown = teardown,
       _onClosing = onClosing {
    _current = VideoEpisodeSession._(
      this,
      EpisodeIdentity.unopened,
      VideoEpisodeState(),
      _EpisodeContent(),
    );
  }

  final RemotePlaybackTeardown _teardown;
  final void Function(Future<void> closing) _onClosing;

  VideoEpisodeSession? _current;

  /// [kind] 这类任务在当前一程里新开工一次：先前那一次（若有）就此作废。页面已销毁时
  /// 发的票 [VideoEpisodeTask.isCurrent] 恒 false。
  @currentSessionDerived
  VideoEpisodeTask beginTask(VideoEpisodeTaskKind kind) =>
      current.beginTask(kind);

  /// 用户在当前这一集的 [line] 上开工一次选择，见 [VideoTrackChoice]。
  @currentSessionDerived
  VideoTrackChoice chooseTrack(VideoTrackLine line) =>
      current.chooseTrack(line);

  /// 作废 [kind] 这类任务在途的那一次，不开新的。
  void cancelTask(VideoEpisodeTaskKind kind) =>
      _current?._tasksOf(kind).remove(kind);

  /// 当前一程。页面销毁（[close]）后返回的会话 [VideoEpisodeSession.isCurrent] 恒 false。
  @currentSessionDerived
  VideoEpisodeSession get current =>
      _current ??
      VideoEpisodeSession._(
        this,
        EpisodeIdentity.unopened,
        VideoEpisodeState(),
        _EpisodeContent(),
      );

  /// 换集 / 起播：先按旧一程的身份收尾（[exit]：释放流 → 落断点 → 上报停止，收尾
  /// future 交给 [VideoEpisodeSlot.new] 的 `onClosing`），再开播 [identity] 的新一程；
  /// 旧一程连同它的各类在途任务作废，本集状态换成全新的。
  ///
  /// [sameEpisode]：新一程播的还是旧一程那一集（失败后重试、页面起播入口转到远端起播），
  /// 本集状态按 [VideoEpisodeState.retryFrom] 续上（锁定的画质档等）；换集全部换新。
  VideoEpisodeSession open(
    EpisodeIdentity identity, {
    required VideoEpisodeExit exit,
    bool sameEpisode = false,
  }) {
    final VideoEpisodeSession? previous = _current;
    if (previous != null) {
      _onClosing(
        previous.close(positionMs: exit.positionMs, flush: exit.flush),
      );
    }
    previous?.state.endStreamSwap(opened: false);
    final VideoEpisodeState state = VideoEpisodeState();
    if (sameEpisode && previous != null) state.retryFrom(previous.state);
    return _current = VideoEpisodeSession._(
      this,
      identity,
      state,
      _EpisodeContent(),
    );
  }

  /// 同一集内换了内容（光盘换标题）：旧一程的在途任务（含各类任务票、选轨票）作废，身份与
  /// 本集状态留着。在途的换流属于旧内容，与 [open] / [close] 一样以「没打开」收尾：发起它的
  /// 那次载入已不是当前，不会再有人收。
  @currentSessionDerived
  VideoEpisodeSession renew() {
    final VideoEpisodeSession previous = current;
    previous.state.endStreamSwap(opened: false);
    return _current = VideoEpisodeSession._(
      this,
      previous.identity,
      previous.state,
      _EpisodeContent(),
    );
  }

  /// 同一集重载（换档 / 换线路 / 换版本 / 断流换线路）：[from] 是发起时捕获的那一程。
  /// 次序固定：[from] 已不是当前就放弃 → 同步释放它的流 → 上报停止（会等网络）→ 期间
  /// 被换集 / 页面销毁接管就放弃 → 在同一份身份与本集状态上续一程（旧一程的在途任务
  /// 作废，[VideoEpisodeTaskKind.survivesReload] 的除外）。返回续上的那一程；放弃时返回
  /// null，调用方什么都不做（HBK-AUDIT-005）。
  Future<VideoEpisodeSession?> reload(
    VideoEpisodeSession from, {
    required int positionMs,
  }) async {
    if (!from.isCurrent) return null;
    from.releaseRemote();
    from.state.awaitingStream = true;
    await from.reportRemoteStopped(positionMs);
    if (!from.isCurrent) return null;
    return _current = VideoEpisodeSession._(
      this,
      from.identity,
      from.state,
      from._content,
    );
  }

  /// 页面销毁：没有哪一程还是当前的，各类在途任务也全部作废。
  void close() {
    _current?.state.endStreamSwap(opened: false);
    _current = null;
  }
}
