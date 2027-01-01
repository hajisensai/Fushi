/// 音乐播放的输出层抽象（设计 §4.2.1）：v1 只有 libmpv 实现
/// （[MpvMusicOutputBackend]），留给将来的「HiFi 直出后端」（ASIO / WASAPI 独占 /
/// Android USB / DoP）。队列与无缝编排在 [MusicPlayerEngine]，后端只认「当前 + 下一首」。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart' show MusicTrackRow;
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show MusicCoverSource, musicCoverSourceOrNull;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerTrackRef;

import 'package:fushi/src/media/music/music_transition.dart';
import 'package:fushi/src/media/music/music_audio_effects.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';

export 'package:fushi/src/media/music/music_transition.dart';

/// 一首要播的曲目（CUE 虚拟曲目带起止）。
@immutable
class MusicPlayItem {
  const MusicPlayItem({
    required this.trackUid,
    required this.path,
    required this.title,
    this.startMs,
    this.endMs,
    this.artist,
    this.album,
    this.albumUid,
    this.discNo,
    this.trackNo,
    this.durationMs,
    this.coverPath,
    this.embeddedCoverPath,
    this.codec,
    this.sampleRate,
    this.bitDepth,
    this.channels,
    this.rgTrackGain,
    this.rgTrackPeak,
    this.rgAlbumGain,
    this.rgAlbumPeak,
    this.artistRefs = const <MusicPlayArtistRef>[],
    this.sourceAlbumId,
    this.sourceId,
    this.serverTrack,
    this.isPreview = false,
  });

  final String trackUid;
  final String path;
  final String title;

  /// 来源侧的歌手引用（插件曲目带插件里的歌手 id），歌词页点歌手跳详情用；
  /// 本地曲目为空（按曲库的歌手表匹配名字）。
  final List<MusicPlayArtistRef> artistRefs;

  /// 来源侧的专辑 id（插件曲目）；本地曲目用 [albumUid]。
  final String? sourceAlbumId;

  /// 曲库曲目所属的音乐来源（`music_tracks.source_id`）。网络音乐来源的曲目起播时按它的
  /// transport 取流（`music_remote_media.dart`）；服务器曲库 / 插件 / 单文件导入为 null。
  final int? sourceId;

  /// 服务器曲库曲目（Jellyfin / Subsonic / Apple Music / YouTube 经 `musicServerPlayItem` 建的
  /// 项，含离线副本）的服务器身份：[path] / [coverPath] 是带账号凭据的地址（或本机副本路径）、
  /// [trackUid] 是哈希，都推不回是哪台服务器的哪一首。最近播放快照只落这份身份（BUG-5290），
  /// 重播时由当前配置的服务器现算地址；播放上报、服务器歌词、起播期补查响度、生成字幕取流都按它
  /// 找回当前配置的服务器。其余曲目为 null。
  final MusicServerTrackRef? serverTrack;

  /// CUE 虚拟曲目在整轨文件里的起止（毫秒）；普通文件为 null。
  final int? startMs;
  final int? endMs;
  final String? artist;
  final String? album;
  final String? albumUid;

  /// 碟号 / 轨号（判「专辑连续曲目」用，见 `musicTransitionIsBoundary`）。
  final int? discNo;
  final int? trackNo;

  /// 曲目本身的时长（元数据；歌词匹配 / 加入曲库 / 历史按它）。试听片段（[isPreview]）
  /// 不是整首，播放进度用 [playbackDuration]。
  final int? durationMs;
  final String? coverPath;

  /// 内嵌封面从哪个音频文件读（[coverPath] 为空时用；与曲目行同一条来源规则
  /// `musicCoverSourceOf`）：只有内嵌封面、没有目录封面的本地曲目，播放页 / 播放条 / 队列
  /// 照样有图（BUG 反馈 qGNRXaXNEv / EMjx7gJftH）。远程 / 插件 / 服务器曲目为 null。
  final String? embeddedCoverPath;

  /// 这一项的封面来源（目录 / 在线封面与内嵌封面合成一份）；两样都没有为 null。画图的地方都取
  /// 它，不单拿 [coverPath]——那对只有内嵌封面的曲目恒为空（反馈 ZlmDvCTNKQ）。
  MusicCoverSource? get coverSource => musicCoverSourceOrNull(
    coverPath: coverPath,
    embeddedFromPath: embeddedCoverPath,
  );

  /// 这一项只是曲目的试听片段（Apple Music 未登录 / 无订阅时约 30 秒的预览）：界面打
  /// 「试听」标记，播放时长以媒体实际长度为准（反馈 okvRZINcQU）。
  final bool isPreview;

  /// 播放进度条该用的时长：普通曲目 = [durationMs]；试听片段 = null（等媒体报实际长度，
  /// 不拿整首的时长去画一条约 30 秒就跳回开头的进度条）。
  Duration? get playbackDuration => isPreview || durationMs == null
      ? null
      : Duration(milliseconds: durationMs!);

  /// 曲库扫描从文件头读到的源属性（`dsd` / `flac` …；位深 mpv 不报，信号路径用这里的）。
  final String? codec;
  final int? sampleRate;
  final int? bitDepth;
  final int? channels;

  /// ReplayGain（dB / 线性峰值）：标签（REPLAYGAIN_* / R128_* / iTunNORM）或 EBU R128 扫描。
  final double? rgTrackGain;
  final double? rgTrackPeak;
  final double? rgAlbumGain;
  final double? rgAlbumPeak;

  /// 自己没带的响度用曲库行此刻的补上（行 → 播放项之后才测出来的）；没有可补的原样返回。
  MusicPlayItem withLibraryLoudness(MusicTrackRow row) {
    final bool track = rgTrackGain == null && row.rgTrackGain != null;
    final bool album = rgAlbumGain == null && row.rgAlbumGain != null;
    if (!track && !album) return this;
    return MusicPlayItem(
      trackUid: trackUid,
      path: path,
      title: title,
      startMs: startMs,
      endMs: endMs,
      artist: artist,
      album: this.album,
      albumUid: albumUid,
      discNo: discNo,
      trackNo: trackNo,
      durationMs: durationMs,
      coverPath: coverPath,
      embeddedCoverPath: embeddedCoverPath,
      codec: codec,
      sampleRate: sampleRate,
      bitDepth: bitDepth,
      channels: channels,
      rgTrackGain: track ? row.rgTrackGain : rgTrackGain,
      rgTrackPeak: track ? row.rgTrackPeak : rgTrackPeak,
      rgAlbumGain: album ? row.rgAlbumGain : rgAlbumGain,
      rgAlbumPeak: album ? row.rgAlbumPeak : rgAlbumPeak,
      artistRefs: artistRefs,
      sourceAlbumId: sourceAlbumId,
      sourceId: sourceId,
      serverTrack: serverTrack,
      isPreview: isPreview,
    );
  }

  bool get isDsd => codec == 'dsd';

  @override
  bool operator ==(Object other) =>
      other is MusicPlayItem && other.trackUid == trackUid;

  @override
  int get hashCode => trackUid.hashCode;
}

/// ReplayGain 模式（设计 §7.2：专辑模式 album、随机播放 track）。
enum MusicReplayGainMode {
  off('no'),
  track('track'),
  album('album');

  const MusicReplayGainMode(this.mpvValue);

  /// mpv `replaygain` 属性值。
  final String mpvValue;
}

/// DSD → PCM 的目标采样率（设计 §7.1）：mpv 不支持 DoP / 原生 DSD 输出，只能先转 PCM。
enum MusicDsdPcmRate {
  khz176(176400),
  khz352(352800);

  const MusicDsdPcmRate(this.hz);

  final int hz;
}

/// 输出层设置。
@immutable
class MusicOutputSettings {
  const MusicOutputSettings({
    required this.gapless,
    required this.replayGain,
    this.replayGainPreampDb = 0,
    this.exclusive = false,
    this.audioDevice = 'auto',
    this.speed = 1,
    this.volume = 100,
    this.dsdPcmRate = MusicDsdPcmRate.khz176,
    this.crossfade = Duration.zero,
    this.crossfadeContinuous = false,
    this.smartTransition = false,
    this.effects = const MusicAudioEffects(),
  });

  /// mpv `gapless-audio=weak`（同格式真无缝，格式变化时重开设备）。
  final bool gapless;
  final MusicReplayGainMode replayGain;
  final double replayGainPreampDb;

  /// 独占 / bit-perfect 输出（设计 §7.4）：Windows WASAPI 独占、macOS hog mode、
  /// Android 14+ USB bit-perfect 混音属性。独占时不设 `audio-samplerate`、不强制
  /// `audio-format`，设备跟随源格式。
  final bool exclusive;

  /// mpv `audio-device`（`auto` = 系统默认）。
  final String audioDevice;

  /// 播放速度（≠1 时 mpv 自动插 scaletempo2，变速不变调）。
  final double speed;

  /// 软件音量（100 = 不改样本）。
  final double volume;
  final MusicDsdPcmRate dsdPcmRate;

  /// 交叉淡入时长；[Duration.zero] = 关（默认）。开了即非 bit-perfect。
  final Duration crossfade;

  /// 专辑连续曲目 / CUE 拆轨这类本来就该无缝的衔接也交叉淡入（默认否：真无缝优先）。
  final bool crossfadeContinuous;

  /// 智能衔接：[crossfade] 仍是退回普通淡入时的长度；连续曲目一律保持无缝（不看
  /// [crossfadeContinuous]）。
  final bool smartTransition;

  /// 音效（均衡 / 音色 / 声道 / 限幅，P5，可选）：作用于信号时即非 bit-perfect；关 / 全部
  /// 中性时不挂滤镜。
  final MusicAudioEffects effects;

  MusicOutputSettings copyWith({
    bool? gapless,
    MusicReplayGainMode? replayGain,
    double? replayGainPreampDb,
    bool? exclusive,
    String? audioDevice,
    double? speed,
    double? volume,
    MusicDsdPcmRate? dsdPcmRate,
    Duration? crossfade,
    bool? crossfadeContinuous,
    bool? smartTransition,
    MusicAudioEffects? effects,
  }) => MusicOutputSettings(
    gapless: gapless ?? this.gapless,
    replayGain: replayGain ?? this.replayGain,
    replayGainPreampDb: replayGainPreampDb ?? this.replayGainPreampDb,
    exclusive: exclusive ?? this.exclusive,
    audioDevice: audioDevice ?? this.audioDevice,
    speed: speed ?? this.speed,
    volume: volume ?? this.volume,
    dsdPcmRate: dsdPcmRate ?? this.dsdPcmRate,
    crossfade: crossfade ?? this.crossfade,
    crossfadeContinuous: crossfadeContinuous ?? this.crossfadeContinuous,
    smartTransition: smartTransition ?? this.smartTransition,
    effects: effects ?? this.effects,
  );

  @override
  bool operator ==(Object other) =>
      other is MusicOutputSettings &&
      other.gapless == gapless &&
      other.replayGain == replayGain &&
      other.replayGainPreampDb == replayGainPreampDb &&
      other.exclusive == exclusive &&
      other.audioDevice == audioDevice &&
      other.speed == speed &&
      other.volume == volume &&
      other.dsdPcmRate == dsdPcmRate &&
      other.crossfade == crossfade &&
      other.crossfadeContinuous == crossfadeContinuous &&
      other.smartTransition == smartTransition &&
      other.effects == effects;

  @override
  int get hashCode => Object.hash(
    gapless,
    replayGain,
    replayGainPreampDb,
    exclusive,
    audioDevice,
    speed,
    volume,
    dsdPcmRate,
    crossfade,
    crossfadeContinuous,
    smartTransition,
    effects,
  );
}

/// 一个后端对某首曲目能做什么。mpv 链路全能；系统 / SDK 托管播放的后端（如 MusicKit，
/// 解密与出声在 Apple 授权的播放器里）拿不到音频信号，信号路径、A-B 循环等只能关掉。
/// 由 [MusicPlayerEngine.capabilities] 按**当前曲目所属后端**给出，界面据此隐藏入口。
@immutable
class MusicBackendCapabilities {
  const MusicBackendCapabilities({
    required this.signalPath,
    required this.abLoop,
    this.externalQueue = false,
    this.startAt = true,
  });

  /// libmpv 链路：一切照旧。
  static const MusicBackendCapabilities full = MusicBackendCapabilities(
    signalPath: true,
    abLoop: true,
  );

  /// 能读信号路径（源格式 / 解码 / 滤镜 / 输出设备 / bit-perfect 判定）。
  final bool signalPath;

  /// 能在音频时间轴上做 A-B 循环（[MusicOutputBackend.setAbLoop]）。
  final bool abLoop;

  /// 后端自管队列（Apple Music 电台：曲目列表只有 MusicKit 知道、由它自己换歌）。这一项在
  /// Fushi 队列里只占一格，后端每换一首就发 [MusicBackendNowPlayingChanged]、由引擎就地换掉
  /// 当前项。该能力下引擎的「下一首」委托给后端（[MusicExternalQueueBackend.skipToNext]），
  /// 「上一首」/ 随机 / 预排下一首都不适用；没有时长（直播）时不能 seek。
  final bool externalQueue;

  /// 打开时能从曲内某处开始放（[MusicOutputBackend.openPair] 的 `startAt`）：断点续播靠它。
  /// MusicKit 不支持（Apple Music 曲目不续播）。
  final bool startAt;

  @override
  bool operator ==(Object other) =>
      other is MusicBackendCapabilities &&
      other.signalPath == signalPath &&
      other.abLoop == abLoop &&
      other.externalQueue == externalQueue &&
      other.startAt == startAt;

  @override
  int get hashCode => Object.hash(signalPath, abLoop, externalQueue, startAt);
}

/// 后端上报的事件。
sealed class MusicBackendEvent {
  const MusicBackendEvent();
}

/// 播放位置（相对**当前曲目**起点，CUE 虚拟曲目已减去起点）。
final class MusicBackendPosition extends MusicBackendEvent {
  const MusicBackendPosition(this.position, this.duration);

  final Duration position;
  final Duration? duration;
}

final class MusicBackendPlaying extends MusicBackendEvent {
  const MusicBackendPlaying(this.playing);

  final bool playing;
}

/// 后端已无缝切到预先排好的「下一首」——以**实际出声**为准（设备缓冲里前一首的尾巴
/// 放完那一刻），不是解码器开始读下一首的时刻。
final class MusicBackendAdvanced extends MusicBackendEvent {
  const MusicBackendAdvanced([this.trackUid, this.position = Duration.zero]);

  /// 现在出声的曲目；null = 后端不知道（引擎按队列顺序推进一首）。
  final String? trackUid;

  /// 它从曲内哪里开始出声（智能衔接跳过了开头的静音 / 前奏时不是 0）。
  final Duration position;
}

/// 自管队列的后端（[MusicBackendCapabilities.externalQueue]）换到了下一首（自然换歌或
/// [MusicExternalQueueBackend.skipToNext]）：[item] 是现在出声的这首（自己的 `trackUid`、
/// 显示元数据与时长）。引擎用它就地替换队列里的当前项（不动 index）、刷新位置 / 时长，并在
/// 身份变了时按「开始播一首新曲」通知（播放历史 / 媒体会话 / 歌词）。同一身份只是元数据变了
/// （直播电台换节目）时只刷新显示。
final class MusicBackendNowPlayingChanged extends MusicBackendEvent {
  const MusicBackendNowPlayingChanged(this.item);

  final MusicPlayItem item;
}

/// 当前曲目播完且后面没有排好的下一首。
final class MusicBackendCompleted extends MusicBackendEvent {
  const MusicBackendCompleted();
}

/// 输出降级的原因。
enum MusicOutputFallbackReason {
  /// 独占打不开（设备被别的程序独占、驱动不支持独占等），已退回共享模式。
  exclusiveUnavailable,

  /// 选的输出设备打不开（拔掉了 / 不存在），已退回系统默认设备。
  deviceUnavailable,
}

/// 输出层没能按设置打开、已经自动退回（独占 → 共享 / 指定设备 → 默认）。界面必须明确
/// 提示，不能静默。
final class MusicBackendOutputFallback extends MusicBackendEvent {
  const MusicBackendOutputFallback(this.reason, this.detail);

  final MusicOutputFallbackReason reason;

  /// mpv 的原始报错。
  final String detail;
}

/// 播放失败里界面要单独说清楚的几种（其余只有 mpv 原文）。
enum MusicPlaybackFailure {
  /// 音频 CD 曲目：光驱里没有能读的盘（没盘 / 托盘开着 / 中途拔出）。
  cdNoDisc,

  /// 音频 CD 曲目：光驱里换成了另一张盘（Disc ID 对不上）。
  cdOtherDisc,

  /// 这一首拿不到可播放的流（在线插件曲目：会员 / 无版权 / 只给试听 / 插件已停用或卸载 /
  /// 取流超时 / 流地址打不开）。只影响这一首：引擎自动跳到下一首（连续多首都这样才停）。
  trackUnavailable,

  /// Apple Music 整曲：桥那一代播放器没了（网页桥 renderer 崩溃 / 登录后重建）。不自动跳：
  /// 停在这首、提示，按播放时重新打开。
  appleMusicSessionLost,

  /// Apple Music 整曲：账号已断开 / 授权失效。不自动跳（后面的 Apple Music 曲目一样放不了）。
  appleMusicSignedOut,
}

final class MusicBackendFailed extends MusicBackendEvent {
  const MusicBackendFailed(
    this.message, {
    this.reason,
    this.device,
    this.trackUid,
  });

  final String message;

  /// 已知原因；null = 只有 [message]。
  final MusicPlaybackFailure? reason;

  /// [reason] 涉及的设备（音频 CD 的光驱，如 `E:`）。
  final String? device;

  /// 失败的是哪一首（后端知道时给）。引擎按它对位：不是当前曲目、也不是预排的下一首的
  /// 失败是过期事件（用户已经切走了），丢弃。
  final String? trackUid;
}

/// [MusicOutputBackend.openPair] 打不开「当前」这一首（取流失败等，打开前就能确定的失败）：
/// 不以事件上报，而是让 `openPair` 直接抛出，调用方（引擎）据此决定跳过还是停下——这样
/// 失败与这一次打开严格对应，不会和用户随后的切歌事件交错。
final class MusicTrackOpenException implements Exception {
  const MusicTrackOpenException(this.failure);

  final MusicBackendFailed failure;

  @override
  String toString() => 'MusicTrackOpenException(${failure.message})';
}

/// 输出后端。实现必须保证：[openPair] 后后端只持有 [current] 与（可选）[next] 两项；
/// 自然播完 [current] 时若有 next 则无缝切过去并发 [MusicBackendAdvanced]，否则发
/// [MusicBackendCompleted]。
///
/// `transition` = 引擎定的 current → next 怎么接（[MusicTransition]；只有支持交叉淡入的
/// 后端理会，不支持的照常 gapless）。
abstract interface class MusicOutputBackend {
  Stream<MusicBackendEvent> get events;

  Future<void> applySettings(MusicOutputSettings settings);

  /// 换掉整个播放列表：从 [current] 开始，预排 [next]。
  ///
  /// 打开前就确定打不开 [current]（取流失败）时抛 [MusicTrackOpenException]。后来的
  /// `openPair` 会作废还没打开完的前一次（前一次静默返回、不再碰播放器，也不抛）：调用方
  /// 自己按代次判断结果是否还作数。需要异步取流的曲目在取流期间先停掉正在放的旧曲，新文件
  /// 真正交给播放器之后才上报它的位置。
  ///
  /// [startAt]：[current] 从曲内哪儿开始放（相对曲目起点；断点续播，见 `music_resume.dart`）。
  /// 只作用于 [current]，预排的 [next] 一律从头。由后端自管队列的实现（Apple Music）不支持，
  /// 忽略它——引擎也不会对这类曲目传非零值。
  @startsPlayback
  Future<void> openPair(
    MusicPlayItem current,
    MusicPlayItem? next, {
    @playbackGate required bool play,
    MusicTransition transition = MusicTransition.gapless,
    Duration startAt = Duration.zero,
  });

  /// 只换「下一首」（当前曲目不中断）。
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  });

  /// 出声。引擎之外经这个接口调它就是一处出声调用点（`fushi_playback_play_sites`）。
  @startsPlayback
  Future<void> play();
  Future<void> pause();

  /// 跳到当前曲目内的 [position]（相对曲目起点）。
  Future<void> seek(Duration position);

  /// AB 循环（设计 §12，歌词一行 / 多行）：播到 [b] 立即回到 [a]，两点都相对当前曲目
  /// 起点。两个都给 null = 关。循环由后端在音频时间轴上做（不靠 Dart 定时器追位置），
  /// 换曲目时由引擎显式关掉。
  Future<void> setAbLoop(Duration? a, Duration? b);
  Future<void> stop();
  Future<void> dispose();

  /// 当前信号路径的原始数据（面板用）；没在播时为 null。
  Future<MusicSignalPathSnapshot?> readSignalPath();

  /// 可选的输出设备。
  Future<List<MusicAudioDevice>> listAudioDevices();
}

/// 自管队列的后端（[MusicBackendCapabilities.externalQueue]）额外提供的控制。可选接口：
/// 不自管队列的后端不必实现；引擎按 `backend is MusicExternalQueueBackend` 判断。
abstract interface class MusicExternalQueueBackend
    implements MusicOutputBackend {
  /// 让后端自己的队列换到下一首。当前曲不是自管队列的（或后端没有在放的）时什么都不做。
  /// 换成后由后端发 [MusicBackendNowPlayingChanged]。
  Future<void> skipToNext();
}

/// 播放项上的一个歌手引用：[id] 是来源侧（插件）的歌手 id，没有就只按名字找。
class MusicPlayArtistRef {
  const MusicPlayArtistRef({required this.name, this.id});

  final String? id;
  final String name;
}
