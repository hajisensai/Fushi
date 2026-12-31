/// 用户在画质菜单里锁定的那一档，以及它在一条新流的档位表里对应哪一档（BUG-6968）。
///
/// 锁定是**用户对这一集的选择**，不属于某一条流：断流重连 / 换线路 / 重试之后来源给的是
/// 一条新流，档位地址全换了、顺序和数量也可能变。所以这里只存能跨流辨认的描述（高度 /
/// 码率 / 编码 / 帧率），不存下标和地址；下标由 [indexIn] 对当前流的档位表现算。
/// 纯逻辑，与页面 / 播放器无关。
library;

import 'package:meta/meta.dart';

import 'package:fushi_engine/media/video/m3u8_playlist.dart' show HlsVariant;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show YoutubeVideoVariant;

import 'package:fushi/src/media/video/media_server/media_server_route_failover.dart'
    show playedPastInterruption;

/// 一档画质能跨流辨认的描述。每次用户选档都是一个新对象：异步路径用 `identical` 判断
/// 「等待期间用户有没有改主意」，所以不实现值相等。
@immutable
final class VideoQualityLock {
  const VideoQualityLock({
    this.height,
    this.bandwidth,
    this.codecs,
    this.frameRate,
  });

  VideoQualityLock.ofHls(HlsVariant variant)
    : this(
        height: variant.height,
        bandwidth: variant.bandwidth,
        codecs: variant.codecs,
        frameRate: variant.frameRate,
      );

  VideoQualityLock.ofYoutube(YoutubeVideoVariant variant)
    : this(height: variant.height, codecs: variant.codec);

  final int? height;

  /// 峰值码率（bps）。
  final int? bandwidth;

  /// 编解码器标识（可逗号分隔，如 `avc1.640028,mp4a.40.2`）。
  final String? codecs;
  final double? frameRate;

  /// HLS 档位表 [variants] 的各档描述。
  static List<VideoQualityLock> tableOfHls(List<HlsVariant> variants) =>
      <VideoQualityLock>[
        for (final HlsVariant v in variants) VideoQualityLock.ofHls(v),
      ];

  /// YouTube 档位表 [variants] 的各档描述。
  static List<VideoQualityLock> tableOfYoutube(
    List<YoutubeVideoVariant> variants,
  ) => <VideoQualityLock>[
    for (final YoutubeVideoVariant v in variants) VideoQualityLock.ofYoutube(v),
  ];

  /// 在 [candidates] 里挑「最接近且不高于锁定值」的一档，返回下标；没有返回 -1（按自动
  /// 放）。[skip] 里的下标不参与（这一集里续不上的档，见 [VideoQualityHealth]）。
  ///
  /// 档按高度分（菜单上的 `720p`）：高度不超过锁定高度的里取最高。同一高度有几条时依次
  /// 看编码是不是同一族、帧率、码率（不高于锁定码率的里最高的优先，都高于就取最低的）
  /// ——同一档在另一个 CDN 上码率差一点仍是同一档。锁定的档没标高度时按码率比，两样都
  /// 没标时只认唯一一条同样什么都没标的档。
  int indexIn(
    List<VideoQualityLock> candidates, {
    Set<int> skip = const <int>{},
  }) {
    final int? lockedHeight = height;
    final int? lockedBandwidth = bandwidth;
    if (lockedHeight == null && lockedBandwidth == null) {
      final List<int> unlabeled = <int>[
        for (int i = 0; i < candidates.length; i++)
          if (candidates[i].height == null && candidates[i].bandwidth == null)
            i,
      ];
      return unlabeled.length == 1 && !skip.contains(unlabeled.single)
          ? unlabeled.single
          : -1;
    }
    int best = -1;
    for (int i = 0; i < candidates.length; i++) {
      if (skip.contains(i)) continue;
      final VideoQualityLock candidate = candidates[i];
      final int? h = candidate.height;
      final int? b = candidate.bandwidth;
      final bool usable = lockedHeight != null
          ? h != null && h <= lockedHeight
          : b != null && b <= lockedBandwidth!;
      if (!usable) continue;
      if (best < 0 || _isCloser(candidate, candidates[best])) best = i;
    }
    return best;
  }

  /// [a] 是否比 [b] 更接近这一档（两者都已确认不高于它）。完全并列时不算更近，保留先
  /// 出现的那条。
  bool _isCloser(VideoQualityLock a, VideoQualityLock b) {
    if (height != null && a.height != b.height) return a.height! > b.height!;
    final bool codecA = _sameCodecFamily(a);
    if (codecA != _sameCodecFamily(b)) return codecA;
    final double fpsA = _frameRateGap(a);
    final double fpsB = _frameRateGap(b);
    if (fpsA != fpsB) return fpsA < fpsB;
    final int? locked = bandwidth;
    final int? bandwidthA = a.bandwidth;
    final int? bandwidthB = b.bandwidth;
    if (locked == null || bandwidthA == bandwidthB) return false;
    if (bandwidthA == null) return false;
    if (bandwidthB == null) return true;
    final bool withinA = bandwidthA <= locked;
    if (withinA != (bandwidthB <= locked)) return withinA;
    return withinA ? bandwidthA > bandwidthB : bandwidthA < bandwidthB;
  }

  /// 这一档**自己**在另一张档位表 [candidates] 里的下标；那张表里没有它返回 -1。
  ///
  /// 与 [indexIn] 不同，不找替代：高度、编码族、帧率都得相同，码率取最近的，且差距在
  /// [_kSameRungBandwidthTolerance] 之内（同一档换个 CDN 码率常差一点；一张表里同高度的
  /// 相邻两档通常差一半以上）。描述完全相同的几条（HLS 的备用地址）靠 [occurrence]（第几条，
  /// 从 0 起）分开。
  int sameRungIn(List<VideoQualityLock> candidates, {int occurrence = 0}) {
    double bestGap = double.infinity;
    List<int> nearest = const <int>[];
    for (int i = 0; i < candidates.length; i++) {
      final VideoQualityLock candidate = candidates[i];
      if (candidate.height != height ||
          !_sameCodecFamily(candidate) ||
          _frameRateGap(candidate) != 0) {
        continue;
      }
      final double gap = _bandwidthGapRatio(candidate);
      if (gap > _kSameRungBandwidthTolerance || gap > bestGap) continue;
      nearest = <int>[if (gap == bestGap) ...nearest, i];
      bestGap = gap;
    }
    return occurrence < nearest.length ? nearest[occurrence] : -1;
  }

  /// 两档码率差占较大者的比例；两边都没标为 0，只有一边标了为无穷大。
  double _bandwidthGapRatio(VideoQualityLock other) {
    final int? mine = bandwidth;
    final int? theirs = other.bandwidth;
    if (mine == theirs) return 0;
    if (mine == null || theirs == null) return double.infinity;
    final int larger = mine > theirs ? mine : theirs;
    final int smaller = mine > theirs ? theirs : mine;
    return larger <= 0 ? 0 : 1 - smaller / larger;
  }

  bool _sameCodecFamily(VideoQualityLock other) {
    final Set<String> mine = _codecFamilies(codecs);
    final Set<String> theirs = _codecFamilies(other.codecs);
    return mine.length == theirs.length && mine.containsAll(theirs);
  }

  double _frameRateGap(VideoQualityLock other) {
    final double? mine = frameRate;
    final double? theirs = other.frameRate;
    if (mine == null && theirs == null) return 0;
    if (mine == null || theirs == null) return double.maxFinite;
    return (mine - theirs).abs();
  }

  static Set<String> _codecFamilies(String? codecs) => <String>{
    for (final String codec in (codecs ?? '').split(','))
      if (codec.trim().isNotEmpty) codec.trim().toLowerCase().split('.').first,
  };

  @override
  String toString() =>
      'VideoQualityLock(${height}p, $bandwidth bps, $codecs, $frameRate fps)';
}

/// 见 [VideoQualityLock.sameRungIn]。
const double _kSameRungBandwidthTolerance = 0.25;

/// 某条流档位表里的一档：整张表 [table] 加下标 [index]。换流后表会变，认「还是不是同一档」
/// 要对着整张表看（同高度可能有几条码率），所以两样一起带。
@immutable
final class VideoQualityRung {
  const VideoQualityRung(this.table, this.index);

  final List<VideoQualityLock> table;
  final int index;

  VideoQualityLock get quality => table[index];

  /// 表里排在它前面、描述与它完全相同的有几条（HLS master 的备用地址）。
  int get occurrence {
    int count = 0;
    while (true) {
      final int at = quality.sameRungIn(table, occurrence: count);
      if (at < 0 || at >= index) return count;
      count += 1;
    }
  }
}

/// 本集里各画质档续不续得上（BUG-6968）：锁定的意图不变，重新取流时跳过续不上的档。
///
/// 只记确实打开过地址的那一档（[load] 出来的 [LoadedVideoQuality]，本集里存在
/// `VideoEpisodeState.loadedQuality`），自动档不记。把两类
/// 失败分开：
/// - **放着放着断了**：这一档没坏，续播仍用它；没越过断的地方
///   （[playedPastInterruption]）就在同一处又断，才算续不上。
/// - **根本打不开**：本集从未打开过它，一次就算；打开过的（多半是网络此刻不通）连着两次
///   打不开才算。
///
/// 用户再次手动选它（[allow]）就重新允许；换集是新的一份。
final class VideoQualityHealth {
  final List<_RungRecord> _records = <_RungRecord>[];

  /// 档位表 [table] 里续不上、重新取流时该跳过的下标。
  Set<int> brokenIn(List<VideoQualityLock> table) => <int>{
    for (final _RungRecord record in _records)
      if (record.broken) record.indexIn(table),
  }..remove(-1);

  /// 把 [rung] 的地址交给播放器：之后它播得怎样都经返回值记进这本账。
  LoadedVideoQuality load(VideoQualityRung rung) =>
      LoadedVideoQuality._(rung, _recordOf(rung));

  /// 用户自己选了 [rung]：先前的失败不再算数。
  void allow(VideoQualityRung rung) => _recordOf(rung)
    ..openFailures = 0
    ..interruptedAtMs = null
    ..stuck = false;

  _RungRecord _recordOf(VideoQualityRung rung) {
    for (final _RungRecord record in _records) {
      if (record.indexIn(rung.table) == rung.index) return record;
    }
    final _RungRecord created = _RungRecord(rung.quality, rung.occurrence);
    _records.add(created);
    return created;
  }
}

/// 交给播放器的那一档，连着载入那一刻的账。续不续得上只能经它记：换了流 / 换了账本之后，
/// 旧流迟到的记录写不到新的头上。
final class LoadedVideoQuality {
  LoadedVideoQuality._(this.rung, this._record);

  final VideoQualityRung rung;
  final _RungRecord _record;

  /// 正在播，走到了 [positionMs]。
  void notePlaying(int positionMs) {
    _record
      ..opened = true
      ..openFailures = 0;
    final int? interruptedAt = _record.interruptedAtMs;
    if (interruptedAt != null &&
        playedPastInterruption(fromMs: interruptedAt, toMs: positionMs)) {
      _record.interruptedAtMs = null; // 越过上次断的地方了。
    }
  }

  /// 地址交给播放器后一直没打开。
  void noteNeverOpened() => _record.openFailures += 1;

  /// 播到 [positionMs] 断了。
  void noteInterrupted(int positionMs) {
    final int? interruptedAt = _record.interruptedAtMs;
    _record
      ..opened = true
      ..openFailures = 0
      ..interruptedAtMs = positionMs;
    if (interruptedAt != null &&
        !playedPastInterruption(fromMs: interruptedAt, toMs: positionMs) &&
        // 往回拖到老远之前再断的，是另一处。
        !playedPastInterruption(fromMs: positionMs, toMs: interruptedAt)) {
      _record.stuck = true;
    }
  }

  /// 重连之后没能稳定播出就又断了（直播没有位置可比，由调用方判定）。
  void noteStuck() => _record.stuck = true;
}

class _RungRecord {
  _RungRecord(this.quality, this.occurrence);

  final VideoQualityLock quality;
  final int occurrence;

  int indexIn(List<VideoQualityLock> table) =>
      quality.sameRungIn(table, occurrence: occurrence);

  /// 本集里打开过它。
  bool opened = false;

  /// 连着几次交给播放器都没打开（打开一次即归零）。
  int openFailures = 0;

  /// 上一次断在哪；播过那里就清掉。
  int? interruptedAtMs;

  /// 在同一处反复断。
  bool stuck = false;

  bool get broken => stuck || openFailures > (opened ? 1 : 0);
}

/// 打开一条新流时按哪一档放：在**打开之前**定好，绑定（`VideoEpisodeState.bindStream`）
/// 时一次写进本集状态，菜单高亮与实际打开的地址因此恒一致。
@immutable
final class StreamQualityBinding {
  const StreamQualityBinding({
    this.mediaUri,
    this.audioTrackUrl,
    this.hlsProbed = false,
    this.hlsMasterUri,
    this.hlsVariants = const <HlsVariant>[],
    this.hlsIndex = -1,
    this.youtubeIndex = -1,
  });

  /// 按来源给的默认地址放（自动）；HLS 档位表等打开后再探测。
  static const StreamQualityBinding auto = StreamQualityBinding();

  /// 锁定那一档的地址；null = 打开来源给的默认地址。
  final String? mediaUri;

  /// 与 [mediaUri] 配套的分离音轨；null = 用来源给的那条。
  final String? audioTrackUrl;

  /// 打开前已经探测过这条流是不是 HLS master（打开后不必再探一次）。
  final bool hlsProbed;
  final String? hlsMasterUri;
  final List<HlsVariant> hlsVariants;
  final int hlsIndex;
  final int youtubeIndex;
}
