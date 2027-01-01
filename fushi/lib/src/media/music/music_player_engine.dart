/// 音乐播放编排（设计 §7.2）：队列在 Dart，向输出后端只维持「当前 + 下一首」两项；
/// 后端无缝切到下一首时，引擎推进队列并把新的「下一首」补给后端。ReplayGain 按播放
/// 语境选：整张专辑顺序播 = album，随机 / 混排 = track。
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart' show musicPlaySourceHostRef;

import 'package:fushi/src/media/music/music_crossfade.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';
import 'package:fushi/src/media/video/video_episode_start_policy.dart';

/// 队列从哪来：决定 ReplayGain 模式（专辑语境用 album gain 保留曲间响度差）。
/// 循环模式：关（队尾停）/ 列表循环（队尾接回队首）/ 单曲循环（当前曲反复）。
enum MusicRepeatMode { off, all, one }

enum MusicQueueContext {
  /// 一张专辑按碟号 / 轨号顺序播。
  album,

  /// 跨专辑的曲目列表（歌曲分区、艺人、歌单）。
  mixed,
}

/// 播放来源的种类（落进播放流 `music_play_events.source_kind`，wire 值冻结）。
enum MusicPlaySourceKind {
  /// 本地曲库专辑（id = `albumUid`）。
  album('album'),

  /// 本地歌单（id = `playlistUid`）。
  playlist('playlist'),

  /// 在线插件专辑（id 见 [MusicPlaySource.pluginAlbum]）。
  pluginAlbum('plugin_album'),

  /// 在线插件歌单（id 见 [MusicPlaySource.pluginPlaylist]）。
  pluginPlaylist('plugin_playlist'),

  /// 媒体服务器专辑（id 见 [MusicPlaySource.serverAlbum]）。
  serverAlbum('server_album'),

  /// 媒体服务器歌单（id 见 [MusicPlaySource.serverPlaylist]）。
  serverPlaylist('server_playlist'),

  /// 艺人页（id = `artistUid`）。
  artist('artist'),

  /// 其它（歌曲分区、搜索结果、推荐 …；id 由调用方自定）。
  other('other');

  const MusicPlaySourceKind(this.wire);

  final String wire;

  /// wire 值 → 种类；不认识的（将来版本写的）归 [other]。
  static MusicPlaySourceKind fromWire(String wire) {
    for (final MusicPlaySourceKind k in values) {
      if (k.wire == wire) return k;
    }
    return other;
  }
}

/// 一个播放队列是从哪儿点开的（专辑 / 歌单 …）：随播放事件落库，驱动「最近播放的
/// 歌单 / 专辑」。[id] 是该种类下的不透明身份；插件 / 服务器来源用 `<宿主 id>/<条目 id>`
/// 编码，用 [hostRef] 拆回（插件 id 不含 `/`、条目 id 可以含；服务器身份可以含 `/`——
/// Jellyfin 的身份带服务器地址——服务器侧条目 id 不含，见 [musicPlaySourceHostRef]）。字段全 final（插件 /
/// 服务器的命名构造要拼 id，做不成 const，所以不挂 `@immutable`）。
class MusicPlaySource {
  const MusicPlaySource({
    required this.kind,
    required this.id,
    this.title,
    this.cover,
  });

  const MusicPlaySource.album(String albumUid, {String? title, String? cover})
    : this(
        kind: MusicPlaySourceKind.album,
        id: albumUid,
        title: title,
        cover: cover,
      );

  const MusicPlaySource.playlist(
    String playlistUid, {
    String? title,
    String? cover,
  }) : this(
         kind: MusicPlaySourceKind.playlist,
         id: playlistUid,
         title: title,
         cover: cover,
       );

  MusicPlaySource.pluginAlbum(
    String pluginId,
    String albumId, {
    String? title,
    String? cover,
  }) : this(
         kind: MusicPlaySourceKind.pluginAlbum,
         id: '$pluginId/$albumId',
         title: title,
         cover: cover,
       );

  MusicPlaySource.pluginPlaylist(
    String pluginId,
    String playlistId, {
    String? title,
    String? cover,
  }) : this(
         kind: MusicPlaySourceKind.pluginPlaylist,
         id: '$pluginId/$playlistId',
         title: title,
         cover: cover,
       );

  MusicPlaySource.serverAlbum(
    String serverId,
    String albumId, {
    String? title,
    String? cover,
  }) : this(
         kind: MusicPlaySourceKind.serverAlbum,
         id: '$serverId/$albumId',
         title: title,
         cover: cover,
       );

  MusicPlaySource.serverPlaylist(
    String serverId,
    String playlistId, {
    String? title,
    String? cover,
  }) : this(
         kind: MusicPlaySourceKind.serverPlaylist,
         id: '$serverId/$playlistId',
         title: title,
         cover: cover,
       );

  final MusicPlaySourceKind kind;
  final String id;

  /// 显示名（专辑名 / 歌单名）。
  final String? title;

  /// 封面（http(s) 地址或本地文件路径）。
  final String? cover;

  /// 插件 / 服务器来源的 (宿主 id, 条目 id)；其它种类或编码不对返回 null。拆法按种类
  /// （插件按第一个 `/`、服务器按最后一个 `/`：服务器身份可以含 `/`），见
  /// [musicPlaySourceHostRef]。
  ({String hostId, String itemId})? get hostRef =>
      musicPlaySourceHostRef(kind.wire, id);

  @override
  bool operator ==(Object other) =>
      other is MusicPlaySource && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);
}

/// 纯函数：语境 + 是否随机 → ReplayGain 模式（设计 §7.2）。[enabled] 为 false = 关。
MusicReplayGainMode musicReplayGainModeFor({
  required bool enabled,
  required MusicQueueContext context,
  required bool shuffled,
}) {
  if (!enabled) return MusicReplayGainMode.off;
  if (context == MusicQueueContext.album && !shuffled) {
    return MusicReplayGainMode.album;
  }
  return MusicReplayGainMode.track;
}

/// 「上一首」的判据：当前曲目已播超过 [threshold] 时回到本曲开头，否则退到上一首
/// （与主流播放器一致）。返回 true = 退到上一首。
bool musicPreviousGoesBack(
  Duration position, {
  Duration threshold = const Duration(seconds: 3),
}) => position <= threshold;

/// AB 循环区间（相对当前曲目起点，`b > a`）。
@immutable
class MusicAbLoop {
  const MusicAbLoop(this.a, this.b);

  final Duration a;
  final Duration b;

  @override
  bool operator ==(Object other) =>
      other is MusicAbLoop && other.a == a && other.b == b;

  @override
  int get hashCode => Object.hash(a, b);
}

/// 连续多少首拿不到流（[MusicPlaybackFailure.trackUnavailable]）才停下并提示；不到这个数时
/// 自动跳到下一首。
const int kMusicMaxConsecutiveUnavailable = 3;

/// 断点续播的起点「落地」容差：位置追上目标前这么多就算恢复成功（同视频 BUG-179 的
/// 1.5 s）。
const Duration kMusicResumeLandingSlack = Duration(milliseconds: 1500);

/// 断点续播的恢复守护宽限：实际已经从别处（多半是开头）播了这么久还没追上目标 = 起点没落
/// 地（不可 seek 的流上 mpv 的 `start` 静默失效），放弃守护、照实记新位置。按播放位置算，
/// 不按事件条数 / 墙钟：卡在缓冲里不出声时什么都不丢。
const Duration kMusicResumeGuardGrace = Duration(seconds: 10);

/// 一首已开播的曲目被换下（换曲 / 无缝推进 / 停止 / 重开）那一刻的状态：断点结算用。
@immutable
class MusicTrackLeave {
  const MusicTrackLeave({
    required this.item,
    required this.position,
    required this.duration,
    required this.restoring,
    this.completed = false,
  });

  final MusicPlayItem item;

  /// 换下前播到哪（相对曲目起点）。
  final Duration position;

  /// 换下前已知的曲长（后端报的优先）。
  final Duration? duration;

  /// 换下时断点恢复还没落地（[position] 是过渡值，不能当断点写）。
  final bool restoring;

  /// 这首是播到头被后端自然推进换下的（无缝 / 交叉淡入，[MusicBackendAdvanced]）：按听完
  /// 结算。交叉淡入在淡入**开始**时就推进，[position] 停在曲尾前一个淡入长度（最长
  /// 12 s），不能拿它判听没听完。
  final bool completed;

  /// 这一首听到哪（播放记录 / 服务器上报的结算口径）：自然推进换下的 = 整首（交叉淡入的
  /// 那一段还在淡出着放完），否则就是换下前的位置。
  Duration get heard => completed ? duration ?? position : position;
}

/// 构造输出后端的工厂（真 app 给 libmpv，测试给替身）。
typedef MusicOutputBackendFactory = MusicOutputBackend Function();

class MusicPlayerEngine extends ChangeNotifier {
  MusicPlayerEngine({
    required MusicOutputBackendFactory backendFactory,
    bool Function()? gaplessEnabled,
    bool Function()? replayGainEnabled,
    MusicOutputSettings Function()? baseSettings,
    MusicBackendCapabilities Function(MusicPlayItem item)? capabilitiesOf,
    MusicPlayItem Function(MusicPlayItem item)? refreshOnEnqueue,
    Random? random,
  }) : _backendFactory = backendFactory,
       _capabilitiesOf = capabilitiesOf,
       _refreshOnEnqueue = refreshOnEnqueue,
       _gaplessEnabled = gaplessEnabled ?? (() => true),
       _replayGainEnabled = replayGainEnabled ?? (() => true),
       _baseSettings = baseSettings ?? (() => _kDefaultBaseSettings),
       _random = random ?? Random();

  static const MusicOutputSettings _kDefaultBaseSettings = MusicOutputSettings(
    gapless: true,
    replayGain: MusicReplayGainMode.off,
  );

  final MusicOutputBackendFactory _backendFactory;

  /// 曲目所属后端的能力（`MusicRoutingBackend` 的路由表）；null = 只有默认链路。
  final MusicBackendCapabilities Function(MusicPlayItem item)? _capabilitiesOf;

  /// 入队时补上曲库里比播放项新的数据（页面建好之后才测出来的响度；页面不为它重建）。
  final MusicPlayItem Function(MusicPlayItem item)? _refreshOnEnqueue;

  List<MusicPlayItem> _refreshed(List<MusicPlayItem> items) {
    final MusicPlayItem Function(MusicPlayItem item)? refresh =
        _refreshOnEnqueue;
    return refresh == null ? items : items.map(refresh).toList();
  }

  final bool Function() _gaplessEnabled;
  final bool Function() _replayGainEnabled;

  /// 其余输出偏好（独占 / 设备 / 音量 / 变速 / 预放大 / DSD / 交叉淡入），来自设置。
  final MusicOutputSettings Function() _baseSettings;
  final Random _random;

  MusicOutputBackend? _backend;
  StreamSubscription<MusicBackendEvent>? _eventSub;

  /// 播放顺序（随机时是打乱后的顺序）。
  List<MusicPlayItem> _queue = const <MusicPlayItem>[];

  /// 原始顺序（关随机时还原）。
  List<MusicPlayItem> _original = const <MusicPlayItem>[];
  int _index = -1;
  MusicQueueContext _context = MusicQueueContext.mixed;
  MusicPlaySource? _source;
  bool _shuffled = false;

  /// 此刻真在出声（[isPlaying]）：只由后端的播放态事件和出声 / 暂停续体写（续体按
  /// [_intentGen] 判这次结果还算不算数）；[_openCurrent] 开头置假（取流期间旧曲已停）。不是播放意图，要不要暂停 / 切换 / 按住读
  /// [playIntent]。
  bool _playing = false;

  /// 播放意图：按键那一刻同步落地——[play] / [pause] / [_openCurrent] / [_dropPlayIntent]
  /// 一进来就写，不等后端回来。打开在途时它就是「落定后要不要出声」，不另记一份。后端
  /// 自己变了播放态（系统控制中心暂停、设备断开）且没有我们发的起播 / 暂停在途时，跟着
  /// 后端走（[_onBackendEvent]）。
  @playIntentState
  bool _wantPlay = false;

  /// 我们发给后端、还没落定的起播 / 暂停命令数。在途期间后端报的播放态是这些命令的
  /// 回声（或被更晚按键顶掉的那次的回声），只写 [_playing]，不改写 [_wantPlay]。
  int _transportInFlight = 0;

  /// 打开在途时按的跳转（最新一次说了算）：后端里还没有可跳的文件。发 openPair 之前
  /// 按的直接当起播点（[_openCurrent]），openPair 在途时才按的落定后补跳；下一次打开
  /// 开头作废。
  Duration? _seekOnSettle;

  /// 打开落定后补跳（[_seekOnSettle]）的目标还没落地：期间后端报的位置是起播点的过渡值，
  /// 不收（不写 [_position]、不通知，免得区间试听等监听方把旧起点当成当前位置）。用户在
  /// 这期间再跳（[seek]）就以那次为准，这里作废。
  Duration? _seekLanding;
  Duration _position = Duration.zero;

  /// 已通知「开始播」（[onTrackStarted]）的那一首在位置清零前播到了哪；[_announced] 表示
  /// 当前 [_position] 属于一首已通知开播的曲目。结算读 [MusicTrackLeave]。
  bool _announced = false;
  Duration? _listenedBeforeStart;

  /// [_announced] 那一首（通知开播时记下；自管队列就地换项后队列里那格可能已不是它）。
  MusicPlayItem? _announcedItem;

  /// 打开时的起播点（[_openCurrent] 按 [resolveStartPosition] 定的断点，或发 openPair 前
  /// 用户按的跳转目标）还没落地：后端报的位置
  /// 追上它（差 [kMusicResumeLandingSlack] 以内）、实际已播 [kMusicResumeGuardGrace]、或
  /// 用户自己 [seek] 时清掉。期间的位置是过渡值（打开时的 0），不能当断点写。
  Duration? _resumeTarget;

  /// 位置清零（换曲 / 停止 / 重开）：清零前先存下已开播那首播到哪，并报 [onTrackLeft]。
  /// [completed] = 后端自然推进到下一首（见 [MusicTrackLeave.completed]）。
  void _zeroPosition({bool completed = false}) {
    if (_announced) {
      _listenedBeforeStart = _position;
      _announced = false;
      final MusicPlayItem? left = _announcedItem;
      if (left != null) {
        onTrackLeft?.call(
          MusicTrackLeave(
            item: left,
            position: _position,
            duration: _duration,
            restoring: _resumeTarget != null,
            completed: completed,
          ),
        );
      }
    }
    _announcedItem = null;
    _resumeTarget = null;
    _position = Duration.zero;
  }

  /// 通知开始播 [item]：之后的位置都记在它名下。
  void _announceStarted(MusicPlayItem item) {
    _announced = true;
    _announcedItem = item;
    onTrackStarted?.call(item);
    // 只在这一次回调里有效：下一次开播前必有一次清零重新存。
    _listenedBeforeStart = null;
  }

  /// 上一首已开播曲目在被换掉（位置清零）前播到的位置；[onTrackStarted] 回调里同步读，
  /// 结算上一首的播放事件（此时 [position] 已经是新曲的 0）。没有上一首时为 null。
  Duration? get listenedBeforeStart => _listenedBeforeStart;
  Duration? _duration;
  String? _lastError;
  bool _stopAfterCurrent = false;

  /// 队列（或睡眠定时）播完、后端已卸载文件。
  bool _ended = false;

  /// 整个队列放完了（没开循环）；当前曲还留在队列里，点播放从头来。
  bool get ended => _ended;

  /// 打开代次：每次 [_openCurrent] / [stop] 加一。连切时晚回来的那次打开（后端在取流）
  /// 发现代次变了就丢弃结果，不改播放状态、不记播放事件。
  int _openGen = 0;

  /// 正在打开当前曲目（在线曲目取流中）。不是播放意图：不出声的打开（seek 重开、
  /// 原位重开时本来就停着）与打开期间被按了暂停的打开同样在取流，意图看 [playIntent]。
  bool _resolving = false;

  /// 当前曲目打开失败：后端里没有它（或停在失败处），[play] / [seek] 必须重开而不是续播。
  bool _needsReopen = false;

  /// 当前的播放意图（[_wantPlay]）：在播，或在途的打开 / 起播落定后要出声。按键那一刻
  /// 就是新值，不等后端。原位重开 / 失败后要不要接着播都按它，不把「正在取流」当成
  /// 「要播」。
  ///
  /// 对外的「要不要暂停 / 切换 / 按住」一律读它，不读 [isPlaying]：从停着的状态打开
  /// 新曲（取流中）或起播命令还没回来时 [isPlaying] 为假、意图为真，按 [isPlaying] 判的
  /// 暂停 / 按住会漏掉这次起播，落定后照样出声。[isPlaying] 只给界面显示「真在出声」。
  @playIntentState
  bool get playIntent => _wantPlay;

  /// 按键代次：每次表达新的播放意图（[play] / [pause] / 打开 / 意图回落 / 后端自己变了
  /// 播放态）加一。等后端的出声 / 暂停续体落定时核对它：期间有更晚的意图（按了暂停 /
  /// 播放、换曲、停止）就不再按这次的结果写 [_playing]，以最新那次为准。
  int _intentGen = 0;

  /// 播放意图回落（停止 / 播完 / 失败）：意图清掉，后端也已不出声。
  void _dropPlayIntent() {
    _intentGen++;
    _wantPlay = false;
    _playing = false;
  }

  /// 把起播（[play] 为真）/ 暂停命令发给 [backend]，期间计入 [_transportInFlight]
  /// （后端回声不改写意图）。
  Future<void> _transport(
    MusicOutputBackend backend, {
    @playbackGate required bool play,
  }) async {
    _transportInFlight++;
    try {
      if (play) {
        await backend.play();
      } else {
        await backend.pause();
      }
    } finally {
      _transportInFlight--;
    }
  }

  /// 连续拿不到流而自动跳过的曲目数（成功出声即清零）。
  int _consecutiveUnavailable = 0;
  Timer? _sleepTimer;
  DateTime? _sleepDeadline;
  MusicBackendOutputFallback? _lastOutputFallback;
  MusicAbLoop? _abLoop;

  /// 后端自管队列的那一项（[MusicBackendCapabilities.externalQueue]，如 Apple Music 电台）
  /// 原样留在这里：队列里的那一格已被 [MusicBackendNowPlayingChanged] 换成正在放的那首，
  /// 能力判定与重开都按原项（电台）来。[_externalRootIndex] 是它在 [_queue] 里的位置。
  /// 换到别的项 / 重开 / 停止时把原项放回队列再清掉（[_restoreExternalRoot]）。
  MusicPlayItem? _externalRoot;
  int _externalRootIndex = -1;

  /// 自管队列的项刚打开、后端还没报在放哪首：第一条 [MusicBackendNowPlayingChanged] 时才
  /// 调 [onTrackStarted]（不给电台本身记一条空播放）。
  bool _externalStartPending = false;

  /// 打开自管队列的项期间（[_resolving]）后端已报的在放曲目：打开成功后再套用。
  MusicPlayItem? _pendingExternalNowPlaying;

  /// 输出自动退回（独占 → 共享 / 指定设备 → 默认）时调用：界面弹明确提示。
  void Function(MusicBackendOutputFallback fallback)? onOutputFallback;

  /// 播放失败（打不开 / 音频 CD 没盘或换了盘）时调用：界面弹明确提示。拿不到流的在线曲目
  /// 先自动跳过（[onTrackSkipped]），连续 [kMusicMaxConsecutiveUnavailable] 首都这样（或
  /// 队列到底）才停下并调这里。
  void Function(MusicBackendFailed failure)? onPlaybackFailed;

  /// 一首拿不到流、已自动跳到下一首时调用（[skipped] 是被跳过的那首）：界面可轻提示。
  void Function(MusicPlayItem skipped, MusicBackendFailed failure)?
  onTrackSkipped;

  /// 每次真正开始播一首新曲（含无缝推进）时调用：播放流落库、媒体会话刷新。
  void Function(MusicPlayItem item)? onTrackStarted;

  /// 已开播的曲目被换下时（同步）调用：断点结算（`MusicSession`）。
  void Function(MusicTrackLeave leave)? onTrackLeft;

  /// 断点续播：打开 [item] 时从哪开始放（[intent] 见 [EpisodeStartIntent]；判定在
  /// `music_resume.dart`，读库在 `MusicSession`，引擎不碰数据库）。null = 一律从头。
  /// 只在要出声的打开、后端能从曲内起播（[MusicBackendCapabilities.startAt]）且不是自管
  /// 队列时调；无缝 / 交叉淡入推进到的下一首不经打开，不查断点。
  Future<Duration> Function(MusicPlayItem item, EpisodeStartIntent intent)?
  resolveStartPosition;

  /// 正在开播的那一首（已通知 [onTrackStarted]、位置记在它名下）；打开中 / 停止后为 null。
  MusicPlayItem? get startedItem => _announced ? _announcedItem : null;

  /// 断点续播的起点还没落地（见 [_resumeTarget]）：此刻的 [position] 不能当断点写。
  bool get restoringResume => _resumeTarget != null;

  /// [item] 所属后端的能力（断点结算按换下那首判，不按此刻的当前曲）。
  MusicBackendCapabilities capabilitiesFor(MusicPlayItem item) =>
      _capabilitiesOf?.call(item) ?? MusicBackendCapabilities.full;

  /// 播放状态变成「在播」时调用：媒体会话仲裁（暂停有声书、认领通知）。
  VoidCallback? onWillPlay;

  List<MusicPlayItem> get queue => List<MusicPlayItem>.unmodifiable(_queue);
  int get index => _index;

  /// 经 [playNext] 插进来、还没轮到播的曲目（按 trackUid）。轮到它成为当前曲（打开 / 无缝
  /// 推进）、被移出队列或整队替换时去掉。界面据 [isPlayNextAt] 给这些行打「下一首播放」标签。
  final Set<String> _playNextUids = <String>{};

  /// 队列第 [i] 格是 [playNext] 插进来、还没播到的曲目（只看当前曲之后的格）。
  bool isPlayNextAt(int i) =>
      i > _index &&
      i < _queue.length &&
      _playNextUids.contains(_queue[i].trackUid);

  /// 当前曲已经轮到了：不再算「下一首播放」插进来的。
  void _unmarkCurrent() {
    final MusicPlayItem? item = current;
    if (item != null) _playNextUids.remove(item.trackUid);
  }

  MusicPlayItem? get current =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;

  /// 预排给后端的下一首：单曲循环是当前曲；列表循环到队尾时接回队首。当前项由后端自管
  /// 队列时没有（后端自己换歌，Fushi 不预排）。
  MusicPlayItem? get next {
    if (_index < 0 || _index >= _queue.length) return null;
    if (externalQueue) return null;
    if (_repeat == MusicRepeatMode.one) return _queue[_index];
    if (_index + 1 < _queue.length) return _queue[_index + 1];
    return _repeat == MusicRepeatMode.all ? _queue.first : null;
  }

  MusicRepeatMode _repeat = MusicRepeatMode.off;
  MusicRepeatMode get repeatMode => _repeat;

  /// 切循环模式：不打断当前曲，只更新预排给后端的下一首。
  ///
  /// 当前项由后端自管队列时只记下模式（[next] 恒为空，换回普通队列后才生效）。
  Future<void> setRepeatMode(MusicRepeatMode mode) async {
    if (mode == _repeat) return;
    _repeat = mode;
    notifyListeners();
    final MusicOutputBackend? backend = _backend;
    if (backend != null && !_ended && current != null) {
      await _sendNext(backend);
    }
  }

  /// 此刻真在出声（界面的播放 / 暂停图标、歌词时钟、学习计时用）。要不要暂停 / 切换 /
  /// 按住读 [playIntent]：取流中的打开、还没回来的起播命令此值为假，但落定后会出声。
  bool get isPlaying => _playing;

  /// 正在打开当前曲目（在线曲目向插件取流中）：界面显示加载中。取流期间旧曲已停，
  /// [position] 停在 0。
  bool get resolving => _resolving;
  bool get isActive => current != null;
  bool get shuffled => _shuffled;

  /// 当前队列的来源（[playQueue] 传入；没传 = 不知道）。播放流按它记「最近播放的来源」。
  MusicPlaySource? get source => _source;
  Duration get position => _position;
  Duration? get duration => _duration;
  String? get lastError => _lastError;

  /// 睡眠定时：播完本曲停。
  bool get stopAfterCurrent => _stopAfterCurrent;

  /// 区间试听是否正按住当前曲（[setHoldAtTrackEnd]）。
  bool get holdAtTrackEnd => _holdAtTrackEnd;

  /// 按住 / 放开当前曲：按住期间后端不预排下一首，当前曲播到头即停（[ended]），队列不推进；
  /// 放开时把下一首补回去。与 [stopAfterCurrent] 不同，不改睡眠定时、也不在播完时挪队列位置。
  Future<void> setHoldAtTrackEnd(bool hold) async {
    if (_holdAtTrackEnd == hold) return;
    _holdAtTrackEnd = hold;
    await _syncNext();
  }

  /// 睡眠定时器的到点时刻（到点后播完正在放的那首停）；null = 没开。
  DateTime? get sleepDeadline => _sleepDeadline;

  /// 最近一次输出退回（面板显示原因）；用户改输出设置后清掉。
  MusicBackendOutputFallback? get lastOutputFallback => _lastOutputFallback;

  /// 当前 AB 循环（相对当前曲目起点）；null = 没开。换曲目自动关。
  MusicAbLoop? get abLoop => _abLoop;

  /// 当前曲目所属后端能做什么（界面按它隐藏信号路径 / A-B 循环入口）；没有当前曲目时
  /// 按默认链路算。
  MusicBackendCapabilities get capabilities {
    final MusicPlayItem? item = _capabilityItem;
    final MusicBackendCapabilities Function(MusicPlayItem)? of =
        _capabilitiesOf;
    if (item == null || of == null) return MusicBackendCapabilities.full;
    return of(item);
  }

  /// 判能力用的项：自管队列时是原项（电台），否则是当前曲。
  MusicPlayItem? get _capabilityItem {
    final MusicPlayItem? root = _externalRoot;
    if (root != null && _externalRootIndex == _index) return root;
    return current;
  }

  /// 当前项由后端自管队列（[MusicBackendCapabilities.externalQueue]）：「下一首」交给后端，
  /// 「上一首」/ 随机 / 循环不适用。界面按它隐藏对应按钮。
  bool get externalQueue => capabilities.externalQueue;

  /// 自管队列的原项（如电台本身）；不是自管队列时为 null。界面要显示「正在收听的电台」用。
  MusicPlayItem? get externalQueueSource =>
      externalQueue ? _capabilityItem : null;

  /// 「上一首」可用（自管队列时不可用）。
  bool get canSkipPrevious => current != null && !externalQueue;

  /// 随机 / 循环对当前项有意义（自管队列时没有）。
  bool get canShuffleOrRepeat => !externalQueue;

  /// 能在当前曲内拖动：自管队列且不知道时长（直播电台）时不能。
  bool get canSeek => current != null && !(externalQueue && _duration == null);

  /// 开 / 改 AB 循环；[loop] 为 null（或区间为空）= 关。没在播时只记状态不下发。
  /// 当前曲目的后端做不了循环（[MusicBackendCapabilities.abLoop]）时开不起来。
  Future<void> setAbLoop(MusicAbLoop? loop) async {
    if (loop != null && !capabilities.abLoop) return;
    final MusicAbLoop? next = loop == null || loop.b <= loop.a ? null : loop;
    if (next == _abLoop) return;
    _abLoop = next;
    notifyListeners();
    // 开：先撤掉预排的下一首再循环；关：先放开循环，再把下一首补回去。
    if (next != null) {
      await _syncNext();
      if (_abLoop != next) return;
    }
    await _backend?.setAbLoop(next?.a, next?.b);
    if (next == null && _abLoop == null) await _syncNext();
  }

  /// 换曲目时关掉循环（后端的循环点跨文件保留，必须显式清）。
  void _dropAbLoopForTrackChange() {
    if (_abLoop == null) return;
    _abLoop = null;
    unawaited(_backend?.setAbLoop(null, null));
  }

  MusicOutputSettings get currentSettings => _baseSettings().copyWith(
    gapless: _gaplessEnabled(),
    replayGain: musicReplayGainModeFor(
      enabled: _replayGainEnabled(),
      context: _context,
      shuffled: _shuffled,
    ),
  );

  /// 当前 → 下一首这一处怎么接（设计 §7.2）：设置开了、没有「播完本曲停」、而且是真边界
  /// （专辑连续 / CUE 拆轨默认不淡入，见 [musicTransitionCrossfades]）才叠着响；智能衔接有了
  /// 这一处的方案就照方案。独占等输出侧的停用由后端判（[musicCrossfadeAvailability]）。
  MusicTransition get transitionToNext {
    final MusicPlayItem? from = current;
    final MusicPlayItem? to = next;
    if (from == null || to == null || _stopAfterCurrent) {
      return MusicTransition.gapless;
    }
    final MusicOutputSettings s = _baseSettings();
    if (s.crossfade <= Duration.zero ||
        !musicTransitionCrossfades(
          from,
          to,
          albumOrder: _context == MusicQueueContext.album && !_shuffled,
          // 智能衔接不碰本来就连着的曲目。
          includeContinuous: s.crossfadeContinuous && !s.smartTransition,
        )) {
      return MusicTransition.gapless;
    }
    final MusicMixPlan? plan = smartTransition?.plan;
    return plan == null
        ? MusicTransition.crossfade
        : MusicTransition.planned(plan);
  }

  /// 此刻该为哪一处选衔接点（[MusicSmartTransitionController] 读）；智能衔接没开、这一处本来
  /// 就无缝、后端没有预排下一首（播完停 / 试听 / A-B 循环）或单曲循环时为 null。
  ({MusicPlayItem from, MusicPlayItem to})? get smartTransitionPair {
    final MusicPlayItem? from = current;
    final MusicPlayItem? to = _upcomingForBackend;
    if (from == null ||
        to == null ||
        _repeat == MusicRepeatMode.one ||
        !_baseSettings().smartTransition ||
        !transitionToNext.crossfades) {
      return null;
    }
    return (from: from, to: to);
  }

  MusicSmartTransition? _smartTransition;

  /// 智能衔接对当前这一处的结论；没开 / 不适用 / 是别的一处的为 null。
  MusicSmartTransition? get smartTransition {
    final MusicSmartTransition? s = _smartTransition;
    if (s == null ||
        s.fromUid != current?.trackUid ||
        s.toUid != next?.trackUid ||
        _repeat == MusicRepeatMode.one ||
        !_baseSettings().smartTransition) {
      return null;
    }
    return s;
  }

  /// 收下选好的方案（或没有方案的原因）；后端已预排好的下一首按新的方式重排（来得及的话）。
  Future<void> setSmartTransition(MusicSmartTransition? value) async {
    if (value == _smartTransition) return;
    _smartTransition = value;
    notifyListeners();
    await _syncNext();
  }

  /// 最近一次发给后端的 [transitionToNext]（变了才重发「下一首」）。
  MusicTransition _sentTransition = MusicTransition.gapless;

  /// 区间试听（[MusicRangePreview]）期间按住当前曲：后端不预排下一首，播到文件末尾只报
  /// [MusicBackendCompleted]，不会无缝 / 交叉淡入推进到队列下一首（反馈 l8XrV_IfXH）。
  bool _holdAtTrackEnd = false;

  /// 交给后端预排的「下一首」：播完本曲停 / 区间试听按住 / A-B 循环中为 null。循环中当前曲
  /// 不会放完，预排了的话循环区间一跨过淡出起点，交叉淡入就会切走它（BUG-7033）。
  MusicPlayItem? get _upcomingForBackend =>
      _stopAfterCurrent || _holdAtTrackEnd || _abLoop != null ? null : next;

  /// 最近一次发给后端的「下一首」（[openPair] / [replaceNext]）；队列编辑后与 [next] 比对，
  /// 变了才重发（[_syncNext]）。
  MusicPlayItem? _sentNext;

  /// 本曲开播以来交给过后端的所有「下一首」。mpv 无缝切换期（前一首尾巴还在设备缓冲里）
  /// 已经在解码的那一首换不掉：期间队列被编辑（移除 / 插队 / 重排），后端随后报
  /// [MusicBackendAdvanced] 的仍是它。引擎按这里认出「后端已经承诺播的那首」，把它摆到
  /// 当前曲之后再推进（[_advanceIndexFor]），队列与实际出声保持一致。
  List<MusicPlayItem> _handedNexts = const <MusicPlayItem>[];

  /// 记下交给后端的「下一首」，返回它。
  MusicPlayItem? _recordSentNext(MusicPlayItem? item, {required bool reset}) {
    _sentNext = item;
    _handedNexts = <MusicPlayItem>[if (!reset) ..._handedNexts, ?item];
    return item;
  }

  Future<void> _sendNext(MusicOutputBackend backend) {
    final MusicTransition transition = transitionToNext;
    _sentTransition = transition;
    return backend.replaceNext(
      _recordSentNext(_upcomingForBackend, reset: false),
      transition: transition,
    );
  }

  /// 队列编辑后把后端的「下一首」对齐到 [next]（没变就不发）。打开中（[_resolving]）不发：
  /// [_openCurrent] 打开完成后再对齐一次；已播完 / 当前曲失败时后端里没有可接的文件，
  /// 等 [play] 重开时按新队列整对下发。
  Future<void> _syncNext() async {
    final MusicOutputBackend? backend = _backend;
    if (backend == null ||
        _ended ||
        _needsReopen ||
        _resolving ||
        current == null) {
      return;
    }
    final MusicPlayItem? want = _upcomingForBackend;
    if (identical(want, _sentNext) && transitionToNext == _sentTransition) {
      return;
    }
    await _sendNext(backend);
  }

  /// 正在播放时读信号路径（面板）；没在播为 null。
  Future<MusicSignalPathSnapshot?> readSignalPath() async =>
      capabilities.signalPath ? _backend?.readSignalPath() : null;

  /// 可选输出设备。没在播时临时建一个后端读完即释放。
  Future<List<MusicAudioDevice>> listAudioDevices() async {
    final MusicOutputBackend? existing = _backend;
    if (existing != null) return existing.listAudioDevices();
    final MusicOutputBackend temp = _backendFactory();
    try {
      return await temp.listAudioDevices();
    } finally {
      await temp.dispose();
    }
  }

  MusicOutputBackend _ensureBackend() {
    final MusicOutputBackend? existing = _backend;
    if (existing != null) return existing;
    final MusicOutputBackend created = _backendFactory();
    _backend = created;
    _eventSub = created.events.listen(_onBackendEvent);
    return created;
  }

  /// 换一个队列，从 [startIndex] 开始播。[source] 是这个队列从哪张专辑 / 哪个歌单点开
  /// 的（最近播放用；不传 = 来源未知）。[resume] 为 false = 这一次从头放（「从头播放」，
  /// 断点本身保留，放过开头后被新位置覆盖）。
  ///
  /// [startIndex] 为 null = 调用方没指定起点：顺序播放从第一首开始；[shuffle] 时整队
  /// 打乱、第一首也随机（「随机播放全部」）。给了起点再开随机 = 用户点了某一首：那首
  /// 排第一，其余打乱。
  @startsPlayback
  Future<void> playQueue(
    List<MusicPlayItem> requested, {
    int? startIndex,
    MusicQueueContext context = MusicQueueContext.mixed,
    bool shuffle = false,
    MusicPlaySource? source,
    bool resume = true,
    bool play = true,
  }) async {
    if (requested.isEmpty) return;
    final List<MusicPlayItem> items = _refreshed(requested);
    final int? start = startIndex?.clamp(0, items.length - 1);
    // 自管队列的原项记录（电台在旧队列第几格）只对旧队列有意义：整队替换前丢掉，否则
    // [_openCurrent] 里的 [_restoreExternalRoot] 会拿旧下标把旧电台写进新队列。
    _clearExternalRoot();
    _playNextUids.clear();
    _original = List<MusicPlayItem>.of(items);
    _context = context;
    _source = source;
    _shuffled = shuffle;
    if (shuffle) {
      // 点了某一首再随机：那首排第一，其余打乱；没指定起点：整队打乱。
      final List<MusicPlayItem> rest = List<MusicPlayItem>.of(items);
      final MusicPlayItem? first = start == null ? null : rest.removeAt(start);
      rest.shuffle(_random);
      _queue = <MusicPlayItem>[?first, ...rest];
      _index = 0;
    } else {
      _queue = List<MusicPlayItem>.of(items);
      _index = start ?? 0;
    }
    await _openCurrent(
      play: play,
      startIntent: resume ? EpisodeStartIntent.listSelect : null,
    );
  }

  /// 按新的取流参数（在线插件换了音质档）重取 [where] 命中的曲目：当前曲命中就原位重开
  /// （进度、播放 / 暂停态不变，也不再记一次「开始播放」，下一首随 openPair 一并重排）；
  /// 当前曲不命中、但已预排的下一首命中，只重排下一首（[MusicOutputBackend.replaceNext]，
  /// 当前曲不中断）。[where] 由调用方按触发原因给（改插件音质 = 插件曲目），引擎不泛化成
  /// 「凡是起播才取流的都重开」，免得改插件音质把正在放的其他远程来源也重新缓冲。
  /// 自管队列的后端不做；不支持起点的后端（Apple Music）不重开当前曲。
  Future<void> reopenCurrent({
    required bool Function(MusicPlayItem item) where,
  }) async {
    final MusicPlayItem? item = current;
    if (item == null || _ended || capabilities.externalQueue) return;
    if (where(item)) {
      if (!capabilities.startAt) return;
      await _openCurrent(play: playIntent, startAt: _position, announce: false);
      return;
    }
    final MusicOutputBackend? backend = _backend;
    final MusicPlayItem? upcoming = _upcomingForBackend;
    if (backend != null && upcoming != null && where(upcoming)) {
      await _sendNext(backend);
    }
  }

  /// 打开 [current]。[userInitiated] = 用户点的（换队列 / 切歌 / 跳转）：连续失败计数清零；
  /// false = 拿不到流后的自动跳过。[startIntent] = 断点续播按什么意图定起点（null = 从头，
  /// 见 [resolveStartPosition]）；[startAt] 给了就直接从那儿开始（原位重开），不再查断点。
  /// [announce] = 是否记一次「开始播放」（原位重开不记）。
  Future<void> _openCurrent({
    @playbackGate required bool play,
    bool userInitiated = true,
    EpisodeStartIntent? startIntent,
    Duration? startAt,
    bool announce = true,
  }) async {
    _restoreExternalRoot();
    final MusicPlayItem? item = current;
    if (item == null) return;
    _unmarkCurrent();
    final int gen = ++_openGen;
    if (userInitiated) _consecutiveUnavailable = 0;
    final bool external = capabilities.externalQueue;
    final MusicOutputBackend backend = _ensureBackend();
    _dropAbLoopForTrackChange();
    _zeroPosition();
    _duration = item.playbackDuration;
    _lastError = null;
    _ended = false;
    _needsReopen = false;
    _intentGen++;
    _wantPlay = play;
    // 取流期间旧曲已停、新曲还没出声：不是在出声。落定续体按意图写回。
    _playing = false;
    _resolving = true;
    _seekOnSettle = null;
    _seekLanding = null;
    _pendingExternalNowPlaying = null;
    notifyListeners();
    if (play) onWillPlay?.call();
    // openPair 在途时按的跳转（在 `finally` 里取出）。
    Duration? seekOnSettle;
    try {
      final Future<Duration> Function(MusicPlayItem, EpisodeStartIntent)?
      resolver = resolveStartPosition;
      Duration startFrom = startAt ?? Duration.zero;
      if (startAt == null &&
          play &&
          startIntent != null &&
          resolver != null &&
          !external &&
          capabilities.startAt) {
        startFrom = await resolver(item, startIntent);
        // 读断点期间用户又切了别的：这次作废（读到的断点不套到别的曲目上）。
        if (gen != _openGen) return;
      }
      // 读断点期间用户已经按了跳转：界面停在跳转目标，下面改从它起播，不再守断点。
      if (startFrom > Duration.zero && _seekOnSettle == null) {
        _position = startFrom;
        _resumeTarget = startFrom;
      }
      await backend.applySettings(currentSettings);
      if (gen != _openGen) return;
      // 读断点 / 应用设置期间已按的跳转：直接从跳转目标起播，不先从断点 / 原位出一段声
      // 再跳。只有 openPair 在途时才按的留到落定后补跳；不支持起点的后端照旧落定后跳。
      final Duration? seekBeforeOpen = _seekOnSettle;
      if (seekBeforeOpen != null && capabilities.startAt) {
        _seekOnSettle = null;
        startFrom = seekBeforeOpen;
        // 起点还没落地：openPair 回来后后端先报的过渡位置不能当断点写（同断点续播）。
        if (startFrom > Duration.zero) _resumeTarget = startFrom;
      }
      final MusicTransition transition = transitionToNext;
      _sentTransition = transition;
      await backend.openPair(
        item,
        _recordSentNext(_upcomingForBackend, reset: true),
        play: play,
        transition: transition,
        startAt: startFrom,
      );
    } on MusicTrackOpenException catch (e) {
      if (gen != _openGen) return;
      // 打开期间被按了暂停：拿不到流也不替用户跳到下一首播起来。
      final bool wanted = playIntent;
      _resolving = false;
      _onTrackFailed(e.failure, autoSkip: wanted);
      return;
    } finally {
      // 被更晚的打开顶掉时取流状态与待跳转已归那一次，这里不动。
      if (gen == _openGen) {
        _resolving = false;
        seekOnSettle = _seekOnSettle;
        _seekOnSettle = null;
      }
    }
    // 打开期间用户又切了别的：那一次说了算，这次的结果作废（不记播放事件）。
    if (gen != _openGen) return;
    if (_needsReopen) {
      // 打开期间后端已经报了这一首失败（[_onBackendEvent] 处理过）。
      notifyListeners();
      return;
    }
    final MusicPlayItem? pendingNowPlaying = _pendingExternalNowPlaying;
    _pendingExternalNowPlaying = null;
    if (seekOnSettle != null) {
      // openPair 在途时按了跳转：后端里现在有文件了，跳过去（最新一次说了算）。补跳落地前
      // 后端报的还是起播点的位置，不收（[_seekLanding]）。
      _seekLanding = seekOnSettle;
      try {
        await backend.seek(seekOnSettle);
      } finally {
        if (gen == _openGen && _seekLanding == seekOnSettle) {
          _seekLanding = null;
          _position = seekOnSettle;
          _resumeTarget = null;
        }
      }
      if (gen != _openGen) return;
      if (_needsReopen) {
        // 补跳期间后端报了这一首失败（[_onBackendEvent] 处理过）。
        notifyListeners();
        return;
      }
    }
    // 落定那一刻的播放意图：打开期间的按键（[play] / [pause]）已同步写进它。
    final bool soundOnSettle = playIntent;
    final int intent = _intentGen;
    if (play) {
      if (external) {
        // 后端还没报（或在打开期间才报了）在放哪首：第一条 NowPlayingChanged 时再记「开始播」。
        _externalStartPending = true;
      } else if (announce) {
        _announceStarted(item);
      }
      if (soundOnSettle) {
        _playing = true;
      } else {
        // 打开期间用户按了暂停：后端按打开时的「播放」起播了，停回暂停。
        await _transport(backend, play: false);
        if (gen != _openGen) return;
        // 等后端暂停期间又按了播放：以那次为准，不把「在出声」清掉。
        if (intent == _intentGen) _playing = false;
      }
    } else if (soundOnSettle) {
      // 不出声的打开（seek 重开 / 停着时原位重开）期间用户按了播放：落定后出声，与
      // [play] 续播同一条路径。
      onWillPlay?.call();
      await _transport(backend, play: true);
      if (gen != _openGen) return;
      // 等后端起播期间又按了暂停（或别的意图）：以那次为准，不写回「在出声」。
      if (intent == _intentGen) _playing = true;
    }
    if (external && pendingNowPlaying != null) {
      _onExternalNowPlaying(pendingNowPlaying, announce: play);
      return;
    }
    notifyListeners();
    // 打开期间队列被编辑过：发出去的那个「下一首」可能已过时。
    await _syncNext();
  }

  /// 当前曲目打开 / 播放失败。拿不到流（[MusicPlaybackFailure.trackUnavailable]）且是要播的：
  /// 自动跳下一首，连续 [kMusicMaxConsecutiveUnavailable] 首（或已到队尾）才停并提示。
  /// 停下后当前曲目标记为需重开，再按播放从头打开它。[autoSkip] 是出声开关：调用方传
  /// 失败那一刻的播放意图（[playIntent]），为假时不替用户跳到下一首播起来。
  void _onTrackFailed(
    MusicBackendFailed failure, {
    @playbackGate required bool autoSkip,
  }) {
    final MusicPlayItem? failed = current;
    _lastError = failure.message;
    _dropPlayIntent();
    _needsReopen = true;
    final bool skippable =
        autoSkip &&
        failed != null &&
        failure.reason == MusicPlaybackFailure.trackUnavailable &&
        !_stopAfterCurrent &&
        !_holdAtTrackEnd;
    if (skippable) {
      _consecutiveUnavailable++;
      if (_consecutiveUnavailable < kMusicMaxConsecutiveUnavailable &&
          _index + 1 < _queue.length) {
        onTrackSkipped?.call(failed, failure);
        _index++;
        unawaited(
          _openCurrent(
            play: true,
            userInitiated: false,
            startIntent: EpisodeStartIntent.autoAdvance,
          ),
        );
        return;
      }
    }
    _consecutiveUnavailable = 0;
    onPlaybackFailed?.call(failure);
    notifyListeners();
  }

  @startsPlayback
  Future<void> togglePlayPause() => playIntent ? pause() : play();

  @startsPlayback
  Future<void> play() async {
    final MusicOutputBackend? backend = _backend;
    if (backend == null || current == null) return;
    // 意图在按键这一刻落地：后端起播回来之前再按切换 / 按住，读到的已是「要播」。
    final int intent = ++_intentGen;
    final bool changed = !_wantPlay;
    _wantPlay = true;
    if (_resolving) {
      // 打开在途、后端里还没有可播的：意图已改写，由 [_openCurrent] 落定时按它出声
      // （之后再按暂停照样改回来）。
      notifyListeners();
      return;
    }
    if (_ended || _needsReopen) {
      // 队列播完后后端已卸载文件、交还设备；或这一首打开 / 播放失败、后端里没有它：
      // 重开当前曲目（在线曲目随之重新取流）；有没听完的断点就从断点接着放。
      await _openCurrent(
        play: true,
        startIntent: EpisodeStartIntent.initialOpen,
      );
      return;
    }
    if (changed) notifyListeners();
    onWillPlay?.call();
    await _transport(backend, play: true);
    // 等后端起播期间按了暂停（或换曲 / 停止）：最新那次说了算，不写回「在出声」。
    if (intent != _intentGen) return;
    _playing = true;
    notifyListeners();
  }

  Future<void> pause() async {
    final MusicOutputBackend? backend = _backend;
    if (backend == null) return;
    // 意图在按键这一刻回落：后端暂停回来之前再按切换，读到的已是「不播」。
    final int intent = ++_intentGen;
    final bool changed = _wantPlay;
    _wantPlay = false;
    if (_resolving) {
      // 取流还没回来、后端里没有可暂停的：意图已回落，打开落定后停在暂停。
      notifyListeners();
      return;
    }
    if (changed) notifyListeners();
    await _transport(backend, play: false);
    // 等后端暂停期间又按了播放（或换曲）：最新那次说了算，不把「在出声」清掉。
    if (intent != _intentGen) return;
    _playing = false;
    notifyListeners();
  }

  Future<void> seek(Duration position) async {
    final MusicOutputBackend? backend = _backend;
    if (backend == null || current == null) return;
    // 直播电台没有时间轴。
    if (!canSeek) return;
    final Duration clamped = position < Duration.zero
        ? Duration.zero
        : (_duration != null && position > _duration! ? _duration! : position);
    if (_resolving) {
      // 打开在途、后端里还没有可跳的文件：记下来，落定后跳（[_openCurrent]）。
      _seekOnSettle = clamped;
      _position = clamped;
      _resumeTarget = null;
      notifyListeners();
      return;
    }
    if (_ended || _needsReopen) {
      await _openCurrent(play: false);
      // 重开又失败了（或被别的打开顶掉）：没有可跳的文件。
      if (_needsReopen || _resolving) return;
    }
    // 打开落定后的补跳还没落地：以这次为准，那次作废（不再挡位置、不回写它的目标）。
    _seekLanding = null;
    await backend.seek(clamped);
    _position = clamped;
    // 用户自己定了位置：断点恢复不用再等（守护挡的是过渡值，这已经是真值）。
    _resumeTarget = null;
    notifyListeners();
  }

  Future<void> seekRelative(Duration delta) => seek(_position + delta);

  /// 播完本曲停（再调一次取消）。
  Future<void> setStopAfterCurrent(bool value) async {
    if (_stopAfterCurrent == value) return;
    _stopAfterCurrent = value;
    if (!value) {
      _sleepTimer?.cancel();
      _sleepTimer = null;
      _sleepDeadline = null;
    }
    notifyListeners();
    // 后端不再预排下一首，当前曲目播完即 Completed；取消时把下一首补回去。
    final MusicOutputBackend? backend = _backend;
    if (backend != null) await _sendNext(backend);
  }

  /// 睡眠定时：[after] 之后播完当时正在放的那首停；null 取消。
  void setSleepTimer(Duration? after) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    if (after == null) {
      unawaited(setStopAfterCurrent(false));
      return;
    }
    _sleepDeadline = DateTime.now().add(after);
    _sleepTimer = Timer(after, () {
      _sleepTimer = null;
      unawaited(setStopAfterCurrent(true));
    });
    notifyListeners();
  }

  /// 下一首。当前项由后端自管队列时交给后端换歌（Fushi 队列不动）；那一项已失败 / 已结束
  /// 时按播放重开它。
  @startsPlayback
  Future<void> skipNext() async {
    if (externalQueue) {
      if (_resolving) return;
      if (_ended || _needsReopen) {
        await _openCurrent(play: true);
        return;
      }
      final MusicOutputBackend? backend = _backend;
      if (backend is MusicExternalQueueBackend) await backend.skipToNext();
      return;
    }
    if (_index + 1 >= _queue.length) {
      // 列表 / 单曲循环下，队尾「下一首」接回队首（单曲循环只管自然播完）。
      if (_repeat == MusicRepeatMode.off || _queue.isEmpty) return;
      _index = 0;
      await _openCurrent(
        play: true,
        startIntent: EpisodeStartIntent.manualNext,
      );
      return;
    }
    _index++;
    await _openCurrent(play: true, startIntent: EpisodeStartIntent.manualNext);
  }

  /// 上一首 / 回到本曲开头。当前项由后端自管队列时无操作（后端不给回退）。
  @startsPlayback
  Future<void> skipPrevious() async {
    if (current == null || externalQueue) return;
    if (!musicPreviousGoesBack(_position) || _index == 0) {
      await seek(Duration.zero);
      return;
    }
    _index--;
    await _openCurrent(
      play: true,
      startIntent: EpisodeStartIntent.manualPrevious,
    );
  }

  /// 跳到队列第 [i] 首。
  @startsPlayback
  Future<void> jumpTo(int i, {bool play = true}) async {
    if (i < 0 || i >= _queue.length) return;
    _index = i;
    await _openCurrent(play: play, startIntent: EpisodeStartIntent.listSelect);
  }

  /// 往队尾追加 [items]（电台式续播，见 `MusicQueueFeedRunner`）。当前是最后一首时更新预排的
  /// 下一首；最后一首已经放完停下（[_ended]）时直接接着放追加的第一首。自管队列 / 空队列
  /// 时无操作。
  @startsPlayback
  Future<void> appendToQueue(List<MusicPlayItem> requested) async {
    if (requested.isEmpty || _queue.isEmpty || externalQueue) return;
    final List<MusicPlayItem> items = _refreshed(requested);
    final bool wasLast = _index == _queue.length - 1;
    _queue = <MusicPlayItem>[..._queue, ...items];
    _original = <MusicPlayItem>[..._original, ...items];
    if (wasLast && _ended && !playIntent) {
      _index++;
      await _openCurrent(
        play: true,
        startIntent: EpisodeStartIntent.autoAdvance,
      );
      return;
    }
    notifyListeners();
    final MusicOutputBackend? backend = _backend;
    if (wasLast && backend != null) await _sendNext(backend);
  }

  /// 队列能不能编辑（移除 / 重排 / 插队 / 清空）：有队列、且当前项不是后端自管队列
  /// （Apple Music 电台的曲目列表只有 MusicKit 知道，与 [canShuffleOrRepeat] 同判据）。
  bool get canEditQueue => _queue.isNotEmpty && !externalQueue;

  /// 从队列里移除第 [i] 首。当前曲不能移除（要换歌用 [skipNext] / [jumpTo]）；越界、
  /// 不能编辑（[canEditQueue]）时无操作。移除的若是预排的下一首，后端随即换成新的下一首。
  Future<void> removeFromQueue(int i) async {
    if (!canEditQueue || i < 0 || i >= _queue.length || i == _index) return;
    _restoreExternalRoot();
    final MusicPlayItem removed = _queue[i];
    _queue = List<MusicPlayItem>.of(_queue)..removeAt(i);
    if (i < _index) _index--;
    if (_shuffled) {
      final List<MusicPlayItem> o = List<MusicPlayItem>.of(_original);
      int at = o.indexWhere((MusicPlayItem x) => identical(x, removed));
      if (at < 0) at = o.indexOf(removed);
      if (at >= 0) o.removeAt(at);
      _original = o;
    } else {
      _original = List<MusicPlayItem>.of(_queue);
    }
    if (!_queue.any((MusicPlayItem x) => x.trackUid == removed.trackUid)) {
      _playNextUids.remove(removed.trackUid);
    }
    await _afterQueueEdit();
  }

  /// 撤销 [removeFromQueue]：把 [item] 放回到锚点 [after]（移除时它前一格的那个对象，按
  /// `identical` 认）之后；[playNext] = 它原来带着「下一首播放」标记。
  ///
  /// 存锚点而不是绝对下标：撤销窗口里当前曲可能已经推进、别处也可能插队 / 追加，下标会
  /// 整体漂移。锚点不在队列里、或已经不在当前曲之后（已播 / 正在播）时，放到当前曲之后，
  /// 保证放回的曲目仍在待播区。判重按对象身份：电台续播的队列里同一首可以有好几格，
  /// 另一格还在不妨碍撤销这一格；同一个对象已经在队列里（重复撤销）时无操作。
  /// 不能编辑时无操作。
  Future<void> restoreToQueue(
    MusicPlayItem item, {
    MusicPlayItem? after,
    bool playNext = false,
  }) async {
    if (!canEditQueue) return;
    if (_queue.any((MusicPlayItem x) => identical(x, item))) return;
    _restoreExternalRoot();
    final int anchorAt = after == null
        ? -1
        : _queue.indexWhere((MusicPlayItem x) => identical(x, after));
    final int at = anchorAt >= _index ? anchorAt + 1 : _index + 1;
    final MusicPlayItem before = _queue[at - 1];
    _queue = List<MusicPlayItem>.of(_queue)..insert(at, item);
    if (!_shuffled) {
      _original = List<MusicPlayItem>.of(_queue);
    } else {
      _insertIntoOriginalAfter(before, <MusicPlayItem>[item]);
    }
    if (playNext) _playNextUids.add(item.trackUid);
    await _afterQueueEdit();
  }

  /// 把第 [from] 首挪到第 [to] 位（[to] 是挪完之后的下标）。当前曲可以挪，[index] 跟着它走。
  /// 随机模式下只改播放顺序：关随机还原成原始顺序（[setShuffle]）。
  Future<void> moveInQueue(int from, int to) async {
    final int n = _queue.length;
    if (!canEditQueue || from < 0 || from >= n || to < 0 || to >= n) return;
    if (from == to) return;
    _restoreExternalRoot();
    final List<MusicPlayItem> q = List<MusicPlayItem>.of(_queue);
    q.insert(to, q.removeAt(from));
    _queue = q;
    if (from == _index) {
      _index = to;
    } else if (from < _index && to >= _index) {
      _index--;
    } else if (from > _index && to <= _index) {
      _index++;
    }
    if (!_shuffled) _original = List<MusicPlayItem>.of(q);
    await _afterQueueEdit();
  }

  /// 「下一首播放」：把 [items] 按顺序插到当前曲之后。已在队列里的同一首挪过来（不重复），
  /// 当前曲本身跳过。没有队列时直接从 [items] 开播；当前项由后端自管队列时无操作。
  @startsPlayback
  Future<void> playNext(List<MusicPlayItem> items) async {
    if (items.isEmpty) return;
    if (_queue.isEmpty) {
      await playQueue(items);
      return;
    }
    if (externalQueue) return;
    await _insertUpcoming(items, atEnd: false);
  }

  /// 「加入播放队列」：把 [items] 追加到队尾。已在队列里的同一首挪到队尾（不重复），当前曲
  /// 本身跳过。没有队列时直接从 [items] 开播；当前项由后端自管队列时无操作。电台续播的
  /// 追加走 [appendToQueue]（不去重、队列播完时接着放）。
  @startsPlayback
  Future<void> addToQueue(List<MusicPlayItem> items) async {
    if (items.isEmpty) return;
    if (_queue.isEmpty) {
      await playQueue(items);
      return;
    }
    if (externalQueue) return;
    await _insertUpcoming(items, atEnd: true);
  }

  Future<void> _insertUpcoming(
    List<MusicPlayItem> items, {
    required bool atEnd,
  }) async {
    _restoreExternalRoot();
    final MusicPlayItem? playing = current;
    if (playing == null) return;
    final Set<String> uids = <String>{playing.trackUid};
    final List<MusicPlayItem> incoming = <MusicPlayItem>[
      for (final MusicPlayItem item in _refreshed(items))
        if (uids.add(item.trackUid)) item,
    ];
    if (incoming.isEmpty) return;
    uids.remove(playing.trackUid);
    final List<MusicPlayItem> q = <MusicPlayItem>[];
    int index = -1;
    for (int i = 0; i < _queue.length; i++) {
      final MusicPlayItem x = _queue[i];
      if (i == _index) {
        index = q.length;
        q.add(x);
      } else if (!uids.contains(x.trackUid)) {
        q.add(x);
      }
    }
    q.insertAll(atEnd ? q.length : index + 1, incoming);
    _queue = q;
    _index = index;
    for (final MusicPlayItem x in incoming) {
      if (atEnd) {
        _playNextUids.remove(x.trackUid);
      } else {
        _playNextUids.add(x.trackUid);
      }
    }
    if (_shuffled) {
      _original = <MusicPlayItem>[
        for (final MusicPlayItem x in _original)
          if (!uids.contains(x.trackUid)) x,
      ];
      if (atEnd) {
        _original = <MusicPlayItem>[..._original, ...incoming];
      } else {
        _insertIntoOriginalAfter(playing, incoming);
      }
    } else {
      _original = List<MusicPlayItem>.of(q);
    }
    await _afterQueueEdit();
  }

  /// 随机模式下把 [items] 插进原始顺序里 [anchor] 之后（关随机还原时仍紧跟着它）；
  /// 找不到 [anchor] 就追加到末尾。
  void _insertIntoOriginalAfter(
    MusicPlayItem anchor,
    List<MusicPlayItem> items,
  ) {
    final List<MusicPlayItem> o = List<MusicPlayItem>.of(_original);
    int at = o.indexWhere((MusicPlayItem x) => identical(x, anchor));
    if (at < 0) at = o.indexOf(anchor);
    o.insertAll(at < 0 ? o.length : at + 1, items);
    _original = o;
  }

  /// 清空队列：只留正在播的这一首（不打断它），其余全部移除；预排的下一首随之取消（列表
  /// 循环下接回它自己）。要连当前曲一起停用 [stop]。电台续播（`MusicQueueFeedRunner`）
  /// 的来源不变，离队尾不足时照常续取下一批。
  Future<void> clearQueue() async {
    if (!canEditQueue) return;
    _restoreExternalRoot();
    final MusicPlayItem? playing = current;
    if (playing == null || _queue.length == 1) return;
    _queue = <MusicPlayItem>[playing];
    _original = <MusicPlayItem>[playing];
    _index = 0;
    _playNextUids.clear();
    await _afterQueueEdit();
  }

  /// 会话重新上锁时，同步撤下隐藏曲目，同时更新随机播放的原顺序和后端预排。
  /// 当前曲或不可编辑的外部队列受保护时，停止并释放整个播放上下文。
  Future<void> hideQueueItems(bool Function(MusicPlayItem) hidden) async {
    final Set<MusicPlayItem> blocked = Set<MusicPlayItem>.identity()
      ..addAll(_queue.where(hidden));
    if (blocked.isEmpty) return;
    if (!canEditQueue || blocked.contains(current)) {
      await stop();
      return;
    }
    _index -= _queue.take(_index).where(blocked.contains).length;
    _queue = _queue.where((MusicPlayItem i) => !blocked.contains(i)).toList();
    _original = _original
        .where((MusicPlayItem i) => !blocked.contains(i))
        .toList();
    _playNextUids.removeAll(blocked.map((MusicPlayItem i) => i.trackUid));
    await _afterQueueEdit();
  }

  /// 队列编辑之后：通知界面，并把后端的「下一首」对齐到新队列。
  Future<void> _afterQueueEdit() async {
    notifyListeners();
    await _syncNext();
  }

  /// 开 / 关随机：保持当前曲目不变、不中断，只重排它之后的队列并更新预排的下一首。
  ///
  /// 当前项由后端自管队列时无操作（Fushi 队列里它只占一格，打乱没有意义，也会把就地换过的
  /// 那一格挪走）。
  Future<void> setShuffle(bool shuffle) async {
    if (shuffle == _shuffled || externalQueue) return;
    final MusicPlayItem? playing = current;
    _shuffled = shuffle;
    if (playing == null) {
      notifyListeners();
      return;
    }
    if (shuffle) {
      final List<MusicPlayItem> rest = List<MusicPlayItem>.of(_original)
        ..remove(playing)
        ..shuffle(_random);
      _queue = <MusicPlayItem>[playing, ...rest];
      _index = 0;
    } else {
      _queue = List<MusicPlayItem>.of(_original);
      _index = _queue.indexOf(playing);
    }
    final MusicOutputBackend? backend = _backend;
    if (backend != null) {
      await backend.applySettings(currentSettings);
      await _sendNext(backend);
    }
    notifyListeners();
  }

  /// 停止并清空队列（释放后端：音乐不在播时不占一个 mpv 实例）。
  Future<void> stop() async {
    final MusicOutputBackend? backend = _backend;
    _backend = null;
    _openGen++;
    _resolving = false;
    _seekLanding = null;
    _needsReopen = false;
    _consecutiveUnavailable = 0;
    await _eventSub?.cancel();
    _eventSub = null;
    _queue = const <MusicPlayItem>[];
    _original = const <MusicPlayItem>[];
    _index = -1;
    _playNextUids.clear();
    _clearExternalRoot();
    _pendingExternalNowPlaying = null;
    _source = null;
    _dropPlayIntent();
    _zeroPosition();
    _duration = null;
    _stopAfterCurrent = false;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    _abLoop = null;
    notifyListeners();
    if (backend != null) {
      await backend.stop();
      await backend.dispose();
    }
  }

  /// 输出设置变了（设置页切无缝 / ReplayGain）：立刻下发给在用的后端。
  Future<void> reapplySettings() async {
    _lastOutputFallback = null;
    final MusicOutputBackend? backend = _backend;
    if (backend != null) {
      await backend.applySettings(currentSettings);
      // 歌曲衔接方式 / 「连续曲目也淡入」变了：这一处衔接的方式跟着变（还来得及的话）。
      if (!_ended && current != null && transitionToNext != _sentTransition) {
        await _sendNext(backend);
      }
    }
    notifyListeners();
  }

  /// 状态修订号：除「只有播放位置往前走了」之外的每次通知都 +1。
  ///
  /// 后端每个位置采样都会通知一次（mpv `time-pos`，播放中持续不断），而多数监听方
  /// （播放条、曲目行的「正在播放」标记）只关心曲目 / 播放态 / 队列这些状态，进度自己按
  /// [position] 定时读。它们按这个号判断「这次通知有没有它们要的变化」，不必为每个位置
  /// 采样整块重建（BUG-5897：播放中音乐页每个采样都整条重建播放条，滚动掉帧）。
  int get stateRevision => _stateRevision;
  int _stateRevision = 0;

  @override
  void notifyListeners() {
    _stateRevision++;
    super.notifyListeners();
  }

  /// 只有 [position] 变了：照常通知（歌词、进度类监听方要它），不升 [stateRevision]。
  void _notifyPositionOnly() => super.notifyListeners();

  void _onBackendEvent(MusicBackendEvent event) {
    // 打开期间（取流中）后端报的位置 / 播放态 / 推进 / 播完都属于被换掉的旧曲。
    if (_resolving && event is! MusicBackendOutputFallback) {
      if (event is MusicBackendFailed) _onFailedEvent(event);
      // 自管队列的后端在打开时就报出了在放哪首（是新开的这一项的：后端按代次滤掉了旧的）：
      // 打开成功后再套用。
      if (event is MusicBackendNowPlayingChanged) {
        _pendingExternalNowPlaying = event.item;
      }
      return;
    }
    switch (event) {
      case MusicBackendPosition(
        :final Duration position,
        :final Duration? duration,
      ):
        // 真出声了：这一首拿到了流。
        if (position > Duration.zero) _consecutiveUnavailable = 0;
        // 时长变了算状态变化（升 [stateRevision]）；位置往前走不算。
        bool stateChanged = false;
        if (duration != null && duration > Duration.zero) {
          stateChanged = duration != _duration;
          _duration = duration;
        }
        // 打开落定后的补跳还没落地：这是起播点的过渡位置，不收；只有时长变了才通知。
        if (_seekLanding != null) {
          if (stateChanged) notifyListeners();
          return;
        }
        _position = position;
        final Duration? target = _resumeTarget;
        if (target != null &&
            (position >= target - kMusicResumeLandingSlack ||
                position >= kMusicResumeGuardGrace)) {
          _resumeTarget = null;
          stateChanged = true;
        }
        // 绝大多数采样只是位置往前走：不升状态修订号（见 [stateRevision]）。
        if (stateChanged) {
          notifyListeners();
        } else {
          _notifyPositionOnly();
        }
      case MusicBackendPlaying(:final bool playing):
        // 我们发的起播 / 暂停还没落定：这是命令的回声（或被更晚按键顶掉那次的回声），
        // 只更新「在出声」，意图以按键为准。没有命令在途时后端自己变了（系统控制中心 /
        // 耳机线控 / 设备断开）：意图跟着后端走，否则按住 / 切换会按过时的意图动作。
        // 边界：后端事件不带命令序号，回声晚于命令落定才到（mpv 属性事件晚于 IPC 返回、
        // 期间连按了两下）时会被当成后端自己变了，按序到达的下一条回声再改回来。
        final bool follow = _transportInFlight == 0 && _wantPlay != playing;
        if (_playing == playing && !follow) return;
        _playing = playing;
        if (follow) {
          _intentGen++;
          _wantPlay = playing;
        }
        notifyListeners();
      case MusicBackendAdvanced(
        :final String? trackUid,
        :final Duration position,
      ):
        // 后端已经无缝切到我们预排的下一首（以实际出声为准）：推进队列、补新的下一首。
        // 后端报了曲目就按曲目对位（切换期内队列可能被重排 / 编辑过）。
        _advanceIndexFor(trackUid);
        _unmarkCurrent();
        final MusicPlayItem? item = current;
        _dropAbLoopForTrackChange();
        _needsReopen = false;
        _lastError = null;
        _zeroPosition(completed: true);
        _position = position;
        _duration = item?.playbackDuration;
        if (item != null) _announceStarted(item);
        notifyListeners();
        final MusicOutputBackend? backend = _backend;
        if (backend != null) unawaited(_sendNext(backend));
      case MusicBackendNowPlayingChanged(:final MusicPlayItem item):
        _onExternalNowPlaying(item);
      case MusicBackendCompleted():
        // 后端播完即卸载文件、交还设备（独占不再占着）；再按播放由 [play] 重开。
        _dropPlayIntent();
        _ended = true;
        if (_stopAfterCurrent) {
          // 睡眠定时到点：指到下一首开头，用户再按播放从下一首接着听。
          _stopAfterCurrent = false;
          _sleepDeadline = null;
          if (_index + 1 < _queue.length) {
            _index++;
            _unmarkCurrent();
            final MusicPlayItem? item = current;
            _zeroPosition();
            _duration = item?.playbackDuration;
          }
        }
        notifyListeners();
      case MusicBackendOutputFallback():
        _lastOutputFallback = event;
        onOutputFallback?.call(event);
        notifyListeners();
      case MusicBackendFailed():
        _onFailedEvent(event);
    }
  }

  /// [MusicBackendAdvanced] 的对位：
  /// * 报的正是 [next]：按顺序推进（单曲循环留在原地、列表循环队尾接回队首）；
  /// * 是本曲开播以来交给过后端的「下一首」（切换期内队列被编辑，后端已在解码它）：把它
  ///   摆到当前曲之后（已被移出队列的放回去）再推进——后面排好的顺序不受影响；
  /// * 其它：队列里离当前曲最近的那一格（往后找、绕回）；
  /// * 后端没说是哪首 / 哪都找不到：按顺序推进一首。
  void _advanceIndexFor(String? uid) {
    final List<MusicPlayItem> handed = _handedNexts;
    _handedNexts = const <MusicPlayItem>[];
    if (uid != null && _index >= 0 && _index < _queue.length) {
      if (next?.trackUid == uid) {
        if (_repeat == MusicRepeatMode.one) return;
        _index = _index + 1 < _queue.length ? _index + 1 : 0;
        return;
      }
      MusicPlayItem? committed;
      for (final MusicPlayItem h in handed.reversed) {
        if (h.trackUid == uid) {
          committed = h;
          break;
        }
      }
      if (committed != null) {
        final int at = _nearestIndexOf(uid);
        // 单曲循环切换期里改了模式：后端重放的就是当前曲本身。
        if (at == _index) return;
        final MusicPlayItem slotItem = at >= 0 ? _queue[at] : committed;
        final List<MusicPlayItem> q = List<MusicPlayItem>.of(_queue);
        int cur = _index;
        if (at >= 0) {
          q.removeAt(at);
          if (at < cur) cur--;
        }
        q.insert(cur + 1, slotItem);
        _queue = q;
        if (!_shuffled) {
          _original = List<MusicPlayItem>.of(q);
        } else if (at < 0) {
          _insertIntoOriginalAfter(_queue[cur], <MusicPlayItem>[slotItem]);
        }
        _index = cur + 1;
        return;
      }
      final int found = _nearestIndexOf(uid);
      if (found >= 0) {
        _index = found;
        return;
      }
    }
    if (_index + 1 < _queue.length) {
      _index++;
    } else if (_repeat == MusicRepeatMode.all && _queue.isNotEmpty) {
      _index = 0;
    }
  }

  /// [uid] 在队列里离当前曲最近的位置：从当前曲之后往后找、绕回队首，最后才是当前曲本身；
  /// 没有为 -1（队列里可以有同一首的多格：电台续播会追加重复曲目）。
  int _nearestIndexOf(String uid) {
    final int n = _queue.length;
    if (n == 0) return -1;
    final int base = _index < 0 ? -1 : _index;
    for (int step = 1; step <= n; step++) {
      final int i = (base + step) % n;
      if (_queue[i].trackUid == uid) return i;
    }
    return -1;
  }

  /// 自管队列的后端换了歌：就地替换当前项（index 不动），刷新位置 / 时长；身份变了（或这是
  /// 打开后的第一首）按开始播新曲通知（[announce] 为假 = 只排好没出声，不通知）。当前项
  /// 不是自管队列的：过期事件，丢弃。
  void _onExternalNowPlaying(MusicPlayItem item, {bool announce = true}) {
    final MusicPlayItem? cur = current;
    if (cur == null || !externalQueue) return;
    if (_externalRoot == null || _externalRootIndex != _index) {
      _externalRoot = cur;
      _externalRootIndex = _index;
    }
    final bool changed = item.trackUid != cur.trackUid;
    _replaceSlot(_index, cur, item);
    final bool start = announce && (changed || _externalStartPending);
    _externalStartPending = false;
    if (changed) {
      _dropAbLoopForTrackChange();
      _zeroPosition();
    }
    _needsReopen = false;
    _lastError = null;
    _duration = item.playbackDuration;
    if (start) _announceStarted(item);
    notifyListeners();
  }

  /// 把 [_queue] 第 [i] 格从 [from] 换成 [to]，[_original] 里同一项一并换（关随机还原时不丢）。
  void _replaceSlot(int i, MusicPlayItem from, MusicPlayItem to) {
    _queue = List<MusicPlayItem>.of(_queue)..[i] = to;
    final int o = _original.indexWhere(
      (MusicPlayItem x) => x.trackUid == from.trackUid,
    );
    if (o >= 0) _original = List<MusicPlayItem>.of(_original)..[o] = to;
  }

  /// 丢掉自管队列的原项记录（不动队列）：队列整个换掉 / 清空时用。
  void _clearExternalRoot() {
    _externalRoot = null;
    _externalRootIndex = -1;
    _externalStartPending = false;
  }

  /// 自管队列的那一格换回原项（电台），清掉记录。
  void _restoreExternalRoot() {
    final MusicPlayItem? root = _externalRoot;
    final int i = _externalRootIndex;
    _clearExternalRoot();
    if (root == null || i < 0 || i >= _queue.length) return;
    final MusicPlayItem slot = _queue[i];
    if (slot.trackUid != root.trackUid) _replaceSlot(i, slot, root);
  }

  /// 后端异步报的失败（打开之后才发现：流地址打不开、预排的下一首取不到流 …），按曲目对位：
  /// * 是当前曲目（或后端没说是哪首）：当前曲目失败；
  /// * 是预排的下一首（当前曲放完时后端才去取它的流）：推进到它（不算开始播放，不记播放
  ///   事件），再按它失败处理；
  /// * 都不是：用户已经切走了，过期事件，丢弃。
  /// 打开期间（[_resolving]）只认后端明说是当前曲目的失败。
  void _onFailedEvent(MusicBackendFailed event) {
    final String? uid = event.trackUid;
    final MusicPlayItem? cur = current;
    // 只在本来要出声时自动跳过：暂停着的曲目失败了就停在那里。
    final bool wanted = playIntent;
    if (uid == null || uid == cur?.trackUid) {
      if (_resolving && uid == null) return;
      _resolving = false;
      _onTrackFailed(event, autoSkip: wanted);
      return;
    }
    if (!_resolving && uid == next?.trackUid) {
      _index++;
      _unmarkCurrent();
      _dropAbLoopForTrackChange();
      _zeroPosition();
      final MusicPlayItem? item = current;
      _duration = item?.playbackDuration;
      _onTrackFailed(event, autoSkip: wanted);
    }
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    final MusicOutputBackend? backend = _backend;
    _backend = null;
    unawaited(_eventSub?.cancel());
    if (backend != null) unawaited(backend.dispose());
    super.dispose();
  }
}
