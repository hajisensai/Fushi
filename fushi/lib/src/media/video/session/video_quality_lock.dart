/// 用户在画质菜单里锁定的那一档，以及它在一条新流的档位表里对应哪一档（BUG-6920）。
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

  /// 锁定的这一档在 HLS 档位表 [variants] 里的下标；-1 = 没有可用的档（按自动放）。
  int indexInHls(List<HlsVariant> variants) => indexIn(<VideoQualityLock>[
    for (final HlsVariant v in variants) VideoQualityLock.ofHls(v),
  ]);

  /// 锁定的这一档在 YouTube 档位表 [variants] 里的下标；-1 同上。
  int indexInYoutube(List<YoutubeVideoVariant> variants) =>
      indexIn(<VideoQualityLock>[
        for (final YoutubeVideoVariant v in variants)
          VideoQualityLock.ofYoutube(v),
      ]);

  /// 在 [candidates] 里挑「最接近且不高于锁定值」的一档，返回下标；没有返回 -1。
  ///
  /// 档按高度分（菜单上的 `720p`）：高度不超过锁定高度的里取最高。同一高度有几条时依次
  /// 看编码是不是同一族、帧率、码率（不高于锁定码率的里最高的优先，都高于就取最低的）
  /// ——同一档在另一个 CDN 上码率差一点仍是同一档。锁定的档没标高度时按码率比，两样都
  /// 没标时只认唯一一条同样什么都没标的档。
  int indexIn(List<VideoQualityLock> candidates) {
    final int? lockedHeight = height;
    final int? lockedBandwidth = bandwidth;
    if (lockedHeight == null && lockedBandwidth == null) {
      final List<int> unlabeled = <int>[
        for (int i = 0; i < candidates.length; i++)
          if (candidates[i].height == null && candidates[i].bandwidth == null)
            i,
      ];
      return unlabeled.length == 1 ? unlabeled.single : -1;
    }
    int best = -1;
    for (int i = 0; i < candidates.length; i++) {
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
