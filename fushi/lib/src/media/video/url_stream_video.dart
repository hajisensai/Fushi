import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_cli/fushi_cli.dart' show isHttpUrl;

import 'package:fushi/src/media/source_library/stream_auth_scope.dart';
import 'package:fushi/src/media/video/stream_url_resolver.dart';
import 'package:fushi/src/media/video/youtube_range_relay.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show
        isYoutubeUrl,
        resolveYoutubeAudioStream,
        youtubeVideoIdOrNull,
        YoutubeAudioStream,
        YoutubeCaptionTrack,
        YoutubeVariantSet,
        YoutubeVideoVariant,
        resolveYoutubeVideoVariants;
import 'package:http/http.dart' as http;
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/deadline_get.dart';

/// 纯函数：判断 [url] 是否是可直接交给播放器的网络流 URL（TODO-850 阶段①）。
///
/// 仅看 scheme：`http` / `https`（大小写不敏感）且 host 非空才算可播。`file://`、
/// 裸路径、空串、非法 URI 一律 false——播放内核（libmpv）只对 http(s) 流做网络直传，
/// 其它协议不在阶段①范围内。纯字符串判定，不碰文件系统 / 网络。
///
/// 判据只有一份：`fushi_cli` 的 [isHttpUrl]（控制通道的 `httpOnly` 参数、CLI 本地拦截
/// 也是它），这里只是给播放 / 导入侧起的名字。
bool isPlayableStreamUrl(String url) => isHttpUrl(url);

/// 已知「网页视频站」域名白名单（TODO-1000 part-A1）：这些站点的 URL 指向 **HTML 播放页**
/// 而非可直接 demux 的音视频流，libmpv 拿到 HTML 解不出轨 → duration 永不就绪 → 卡 loading /
/// 黑屏，且 `player.open` 对 HTML 不抛 Dart 异常 → 用户拿不到任何错误提示。
///
/// 只用于**软警告**（提示用户「这是网页地址不是直链」），**绝不据此硬拒导入**——大量合法
/// 直链没有扩展名（CDN 直链常无后缀），按后缀/格式拒会误杀。命中后仍给用户「仍要尝试」逃生口。
///
/// 命中规则：host 完全等于白名单条目，或以 `.<条目>` 结尾（覆盖 `www.` / `m.` 等子域）。
/// 大小写不敏感，并剥掉末尾的 `.`（FQDN 写法）。纯字符串判定，不碰网络。
const Set<String> kKnownWebPageVideoHosts = <String>{
  'youtube.com',
  'youtu.be',
  'm.youtube.com',
  'music.youtube.com',
  'bilibili.com',
  'b23.tv',
  'netflix.com',
  'nicovideo.jp',
  'nico.ms',
  'vimeo.com',
  'dailymotion.com',
  'dai.ly',
  'twitch.tv',
  'iqiyi.com',
  'youku.com',
  'v.qq.com',
  'abema.tv',
  'tver.jp',
};

/// 纯函数：判断 [uri] 的 host 是否命中已知网页视频站白名单（[kKnownWebPageVideoHosts]）。
///
/// host 为空直接 false。把 host 转小写并剥掉末尾 `.` 后，命中「完全相等」或「以
/// `.<条目>` 结尾」（如 `www.youtube.com` / `m.youtube.com` 命中 `youtube.com`）。
/// 用于导入路径的软警告判定（见 [kKnownWebPageVideoHosts]）。
bool isKnownWebPageVideoHost(Uri uri) {
  String host = uri.host.toLowerCase();
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty) return false;
  for (final String known in kKnownWebPageVideoHosts) {
    if (host == known || host.endsWith('.$known')) return true;
  }
  return false;
}

/// 纯函数：判断粘贴的 [url] 是否是已知网页视频站地址（解析 URI 后委托给
/// [isKnownWebPageVideoHost]）。非法 URI / 空串 → false。供导入对话框软警告调用。
bool isKnownWebPageVideoUrl(String url) {
  final Uri? uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  return isKnownWebPageVideoHost(uri);
}

/// 纯函数：从粘贴的流 URL 派生稳定 bookUid：`video/stream/<sha1前12>`。
///
/// 与 [externalVideoBookUid]（`video/ext/`）/ [singleVideoBookUid]（`video/`）/
/// [playlistBookUid]（`video/playlist/`）命名族同构、前缀不撞，保证同一 URL 每次
/// 命中同一身份（幂等，阶段②入库去重 / 断点续看稳定）。URL 先 `trim` 再哈希，避免
/// 首尾空白派生出不同 uid。
/// 流媒体书重开规格（TODO-1157）：把「粘贴 URL 导入」流媒体像本地视频一样入库后，
/// 重开时据此重建 [UrlStreamVideoClient]。存的是 `video_books.videoPath`（即原始粘贴
/// URL）**装不下**的侧信息——外挂字幕 URL / 文件名 + 防盗链 header（Referer / User-Agent）。
/// 直链流无这些时整条 spec 为空，落库时存 null（书仍是流媒体，判据看 videoPath 是 http）。
///
/// 不含 [streamUrl] 本身（它是 `videoPath`，是书的身份来源），避免两处真值不一致。
/// YouTube 的临时解析流 URL / 分离音轨 / cue **不入 spec**（会过期）——重开时按
/// videoPath（watch URL）重新 [resolveYoutubeSource]。
class StreamVideoSpec {
  const StreamVideoSpec({
    this.subtitleUrl,
    this.subtitleFileName,
    this.referer,
    this.userAgent,
  });

  /// 可选外挂字幕 URL（http/https）。
  final String? subtitleUrl;

  /// 字幕文件名（保留扩展名给字幕格式路由）。
  final String? subtitleFileName;

  /// 防盗链 Referer header。
  final String? referer;

  /// 防盗链 User-Agent header。
  final String? userAgent;

  /// 四项全空 = 无需持久化任何侧信息（直链流），落库存 null。
  bool get isEmpty =>
      (subtitleUrl == null || subtitleUrl!.isEmpty) &&
      (subtitleFileName == null || subtitleFileName!.isEmpty) &&
      (referer == null || referer!.isEmpty) &&
      (userAgent == null || userAgent!.isEmpty);

  /// 组装防盗链 header map（空值不写入）。
  Map<String, String> get httpHeaderFields {
    final Map<String, String> headers = <String, String>{};
    if (referer != null && referer!.isNotEmpty) headers['Referer'] = referer!;
    if (userAgent != null && userAgent!.isNotEmpty) {
      headers['User-Agent'] = userAgent!;
    }
    return headers;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (subtitleUrl != null && subtitleUrl!.isNotEmpty)
      'subtitleUrl': subtitleUrl,
    if (subtitleFileName != null && subtitleFileName!.isNotEmpty)
      'subtitleFileName': subtitleFileName,
    if (referer != null && referer!.isNotEmpty) 'referer': referer,
    if (userAgent != null && userAgent!.isNotEmpty) 'userAgent': userAgent,
  };

  /// 落库字符串：空 spec → null（不占列）；否则 JSON。
  String? toStorageJson() => isEmpty ? null : jsonEncode(toJson());

  factory StreamVideoSpec.fromJson(Map<String, dynamic> json) =>
      StreamVideoSpec(
        subtitleUrl: json['subtitleUrl'] as String?,
        subtitleFileName: json['subtitleFileName'] as String?,
        referer: json['referer'] as String?,
        userAgent: json['userAgent'] as String?,
      );

  /// 从落库字符串解析（null / 空 / 非法 JSON → 空 spec，绝不抛，重开不因脏数据崩）。
  factory StreamVideoSpec.fromStorageJson(String? raw) {
    if (raw == null || raw.isEmpty) return const StreamVideoSpec();
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return StreamVideoSpec.fromJson(decoded);
      }
    } catch (_) {}
    return const StreamVideoSpec();
  }
}

/// 纯函数：把 [overrides] 里填了的字段并进已存的流规格 [existingRaw]，返回并后的落库
/// 字符串（同一视频再次「从 URL 导入」、复用已有条目时用）。
///
/// - 填了的覆盖、没填的保留原值；字幕地址与字幕文件名成对换（文件名跟着地址走）。
/// - 原规格里不认识的键原样保留（别的入口写的规格不被这次合并抹掉）。
/// - 没填任何字段、或并后内容与原来相同 → 原样返回 [existingRaw]（调用方据此不写库）。
/// - 并后为空对象 → null（与 [StreamVideoSpec.toStorageJson] 同一口径）。
/// - [existingRaw] 非空但不是合法 JSON 对象 → 抛 [FormatException]，不悄悄丢掉原内容。
String? mergeStreamSpecStorageJson(
  String? existingRaw,
  StreamVideoSpec overrides,
) {
  final Map<String, dynamic> given = overrides.toJson();
  if (given.isEmpty) return existingRaw;
  final Map<String, dynamic> original;
  if (existingRaw == null || existingRaw.isEmpty) {
    original = <String, dynamic>{};
  } else {
    final Object? decoded = jsonDecode(existingRaw);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException(
        'stream spec is not a JSON object, cannot merge',
        existingRaw,
      );
    }
    original = decoded;
  }
  final Map<String, dynamic> merged = Map<String, dynamic>.of(original);
  if (given.containsKey('subtitleUrl')) {
    merged['subtitleUrl'] = given['subtitleUrl'];
    final Object? fileName = given['subtitleFileName'];
    if (fileName == null) {
      merged.remove('subtitleFileName');
    } else {
      merged['subtitleFileName'] = fileName;
    }
  }
  for (final String key in const <String>['referer', 'userAgent']) {
    if (given.containsKey(key)) merged[key] = given[key];
  }
  if (jsonEncode(merged) == jsonEncode(original)) return existingRaw;
  return merged.isEmpty ? null : jsonEncode(merged);
}

/// 纯函数：从粘贴的流 URL 派生稳定 bookUid。
///
/// **YouTube**（[isYoutubeUrl]）：先用 [youtubeVideoIdOrNull] 解出 canonical videoId，
/// 用 `video/stream/yt:<videoId>` 作身份——TODO-1304 修去重：同一视频的
/// `watch?v=<id>` / `youtu.be/<id>` / `shorts/<id>` / `m.youtube.com` 各种写法、以及
/// `&t=` / `&list=` / `&si=` / `&feature=` 追踪参数，旧逻辑（对整条 URL 直接 sha1）会各
/// 得不同 uid → 全部重复导入；规范化后任意写法收敛到同一 book_uid 前缀（入库单一入口
/// 撞了加后缀；同一地址再导入由入口按地址复用已有条目）。videoId 解析失败（带 query 的
/// shorts 等）回退 sha1，不阻断导入。
///
/// **非 YouTube**（直链 / HLS / m3u8）：保持原行为——`sha1(url.trim())` 前 12 位。直链常
/// 带签名 / 过期 token query，这些 query 往往正是身份的一部分，剥掉会误合并不同的流，故
/// 不做 query 归一（Never break userspace：既有入库身份不变）。
///
/// 与 [singleVideoBookUid]（`video/`）/ [playlistBookUid]（`video/playlist/`）命名族
/// 前缀不撞；结果恒是三段 `video/stream/<身份>`（split('/').length == 3）。
String streamVideoBookUid(String url) {
  final String normalized = url.trim();
  if (isYoutubeUrl(normalized)) {
    final String? videoId = youtubeVideoIdOrNull(normalized);
    if (videoId != null && videoId.isNotEmpty) {
      return 'video/stream/yt:$videoId';
    }
  }
  final String digest = sha1
      .convert(utf8.encode(normalized))
      .toString()
      .substring(0, 12);
  return 'video/stream/$digest';
}

/// 流媒体导入封面策略（TODO-1304）。数据结构化「怎么取封面」这个决策，消除
/// `_importStreamUrl` 里「只有 isYoutubeUrl 才下封面、直链/HLS 落到无封面分支」的特殊情况。
enum StreamImportCoverStrategy {
  /// YouTube：videoPath 是 HTML watch URL、ffmpeg 抽帧不适用 → 走缩略图 URL 下载
  /// （[youtubeThumbnailUrl] + downloadVideoCoverToPath）。
  youtubeThumbnail,

  /// 已知网页视频站：URL 指向 HTML 播放页而非媒体字节，不能交给 ffmpeg probe。
  /// 保持导入成功并由网页播放器打开，封面暂用书架占位图。
  noAutomaticCover,

  /// 直链 / HLS / m3u8：videoPath 是可 seek 的流 URL → ffmpeg 直接抽帧
  /// （extractVideoCover 经 _isRemoteFfmpegInput 放行远端 URL；移动端走 ffmpeg-kit）。
  ffmpegFrame,
}

/// 纯函数：据 [url] 选流媒体导入封面策略。TODO-1304 修「非 YouTube 流恒无封面」——旧代码
/// 把下封面整块门控在 `if (isYoutubeUrl(url))` 内，直链/HLS 落到无封面分支。现在两类都出
/// 封面：YouTube 缩略图下载、已知 HTML 播放页不自动取封面、其余 ffmpeg 抽帧。
StreamImportCoverStrategy streamImportCoverStrategy(String url) {
  if (isYoutubeUrl(url)) {
    return StreamImportCoverStrategy.youtubeThumbnail;
  }
  if (isKnownWebPageVideoUrl(url)) {
    return StreamImportCoverStrategy.noAutomaticCover;
  }
  return StreamImportCoverStrategy.ffmpegFrame;
}

/// 分离音轨（video-only 主流 + audio-only 外挂）打不开时可回退的**自带音轨**流。
///
/// 反馈 s3sOy3sD1J：googlevideo 对无 PO token 的分离音频流 403（YouTube 侧限窗，不可控）
/// → libmpv 丢掉外挂音轨、画面照放、完全无声。YouTube 的 muxed 流（itag 18，≤360p）不受
/// 这道限窗（见 `kYoutubeManifestClientFallback` 注释），解析器已经把它作为制卡低清流
/// [RemoteVideoStreamUrls.miningVideoUrl] 取好（[RemoteVideoStreamUrls.miningVideoHasAudio]
/// 为真即 muxed），这里直接复用这条现成的流，不再另发 getManifest。
///
/// 只在本集确实挂了分离音轨（[RemoteVideoStreamUrls.audioStreamUrl] 非空）且有 muxed 流时
/// 返回；否则 null（调用方改为明确提示无声）。
String? separatedAudioFallbackStreamUrl(RemoteVideoStreamUrls urls) {
  final String? audio = urls.audioStreamUrl;
  final String? muxed = urls.miningVideoUrl;
  if (audio == null || audio.isEmpty) return null;
  if (!urls.miningVideoHasAudio || muxed == null || muxed.isEmpty) return null;
  if (muxed == urls.streamUrl) return null;
  return muxed;
}

/// 单 URL 流的 [RemoteVideoClient]（TODO-850 阶段①）：把「用户粘贴的一条流 URL +
/// 可选外挂字幕 URL + 可选防盗链 header」喂进既有远端播放链
/// （`VideoFushiPage._initRemote → _loadRemoteEpisode`），**播放内核零改**。
///
/// 单 URL 流不是远端 host/client 模型：
/// - 不走列举（[listRemoteVideos] 返回空），手动粘贴即播；
/// - 不分集（episodeIndex 一律忽略，恒返回同一条流）；
/// - 不支持下载入库（[downloadRemoteVideo] 抛 [UnsupportedError]，阶段②再议）；
/// - 断点权威是本地 prefs（host 无记录：[remoteVideoPosition] 返 (0,0)、
///   [putRemoteVideoPosition] no-op）。
///
/// [httpHeaderFields] 是可选防盗链 header（Referer / User-Agent 等），由播放页在
/// load 时下发到 libmpv `http-header-fields`（阶段①仅 session 内有效，不落 DB）。
/// 现取一条 YouTube audio-only 流（生产 [resolveYoutubeAudioStream]；测试注入假件）。
typedef YoutubeAudioStreamResolver =
    Future<YoutubeAudioStream> Function(String videoId);

/// 现取一份 YouTube 画质档（生产 [resolveYoutubeVideoVariants]；测试注入假件）。
typedef YoutubeVariantsResolver =
    Future<YoutubeVariantSet> Function(
      String watchUrl,
      int? playbackTargetHeight,
    );

class UrlStreamVideoClient
    implements
        RemoteVideoClient,
        RemoteVideoStreamHeaders,
        RemoteVideoSubtitleAudioRefresh,
        RemoteVideoClientConnections {
  UrlStreamVideoClient({
    required this.streamUrl,
    this.subtitleUrl,
    this.subtitleFileName,
    this.audioStreamUrl,
    this.miningVideoUrl,
    this.miningVideoHasAudio = false,
    this.preresolvedCues = const <AudioCue>[],
    this.youtubeCaptionsUrl,
    this.httpHeaderFields = const <String, String>{},
    this.urlResolver,
    http.Client? httpClient,
    YoutubeStreamRelay? youtubeStreamRelay,
    YoutubeAudioStreamResolver? youtubeAudioResolver,
    this.subtitleFetchTimeout = kRemoteSubtitleFetchTimeout,
    YoutubeVariantSet? youtubeVariants,
    int? youtubeVariantsTargetHeight,
    YoutubeVariantsResolver? youtubeVariantsResolver,
  }) : _youtubeVariants = youtubeVariants,
       _youtubeVariantsTargetHeight = youtubeVariantsTargetHeight,
       _youtubeVariantsResolver =
           youtubeVariantsResolver ??
           ((String watchUrl, int? target) => resolveYoutubeVideoVariants(
             watchUrl,
             playbackTargetHeight: target,
           )),
       _httpClient = httpClient ?? createAppHttpIoClient(),
       _youtubeStreamRelay = youtubeStreamRelay ?? relayYoutubeStreamUrl,
       _youtubeAudioResolver =
           youtubeAudioResolver ??
           ((String videoId) => resolveYoutubeAudioStream(videoId));

  /// 播放期直链解析器（AList 来源：条目地址 → 临期签名 `raw_url`）。null =
  /// [streamUrl] / [subtitleUrl] 本身就可播。每次起播与字幕下载前都重新解析，
  /// 签名过期不会卡在第一次的结果上。
  final StreamUrlResolver? urlResolver;

  Future<String> _resolveUrl(String url) async {
    final StreamUrlResolver? resolver = urlResolver;
    return resolver == null ? url : resolver.resolve(url);
  }

  /// 远端清单缓存里的来源身份（BUG-1202）。本 client 从不进库页的清单缓存
  /// （[listRemoteVideos] 恒空，它只是把一条粘贴来的 URL 包成播放页能吃的契约），
  /// 但契约要求每个源都能报出身份，给一个独立值即可，绝不与互联/云盘同槽。
  @override
  String get remoteLibrarySourceId => 'url_stream';

  /// 用户粘贴的视频流 URL（http/https 直链 / HLS / m3u8）。
  final String streamUrl;

  /// TODO-1000：分离流（YouTube video-only）的 audio-only 流 URL；null=同轨/muxed。
  /// 经 [remoteVideoStreamUrls] 回给播放页外挂（[AudioTrack.uri]）+ 制卡音频源。
  final String? audioStreamUrl;

  /// TODO-1000（BUG-528）：制卡 GIF/帧专用的低分辨率视频流 URL（见
  /// [YoutubeResolvedSource.miningVideoUrl]）。null=用 [streamUrl] 抽。
  final String? miningVideoUrl;

  /// TODO-1301（BUG-600）：[miningVideoUrl] 是否自带音轨（muxed）。true 时制卡音频从
  /// [miningVideoUrl] 抽（audio-only DASH 流 ffmpeg `-ss` HTTP seek 会 stall→120s 超时→
  /// 无句子音频），播放页据此把制卡音频源置 null 回落 miningSource。见
  /// [YoutubeResolvedSource.miningVideoHasAudio]。经 [remoteVideoStreamUrls] 透传给播放页。
  final bool miningVideoHasAudio;

  /// TODO-1000 / TODO-1307：预解析好的字幕 cue（YouTube timedtext 已转 [AudioCue]）。
  /// **字幕后置**（TODO-1307）：快解析 gate 起播时为空（未阻塞首帧），播放页 load 返回后
  /// 据 [youtubeCaptionsUrl] 异步 [resolveYoutubeCaptions]，cue 就绪由 [setPreresolvedCues]
  /// 回填——供 1302 的 YouTube 字幕轨菜单（`_youtubeCaptionsAvailable` / `_applyYoutubeCaptions`
  /// 读此字段）渲染 / 重选。非空时播放页直接用，跳过 [subtitleUrl] 下载+解析。
  List<AudioCue> preresolvedCues;

  /// 回填字幕后置解析出的 cue（TODO-1307）。快解析 gate 起播后字幕异步就绪时由播放页调用，
  /// 使 [preresolvedCues] 与真实字幕轨对齐（1302 菜单据此渲染「YouTube 字幕」行）。
  void setPreresolvedCues(List<AudioCue> cues) {
    preresolvedCues = cues;
  }

  /// TODO-1302 track-list-first：起播后 [resolveYoutubeCaptionTracks] 拿到的字幕轨列表
  /// （元数据，无 cue 正文）。字幕轨选择器据此渲染每条可选轨——**列表出现不依赖 cue 就绪**
  /// （修「快加载 withCaptions:false 后字幕整个消失」）。空 = 尚未解析 / 无字幕轨。
  List<YoutubeCaptionTrack> youtubeCaptionTracks =
      const <YoutubeCaptionTrack>[];

  /// 回填字幕轨列表（TODO-1302）。快解析 gate 起播后由播放页异步解析就绪时调用。
  void setYoutubeCaptionTracks(List<YoutubeCaptionTrack> tracks) {
    youtubeCaptionTracks = tracks;
  }

  /// per-track cue 缓存（[YoutubeCaptionTrack.trackKey] → 已懒下载的 cue）：重选同一轨不重复
  /// 网络下载 timedtext。仅内存、session 内有效（换书重建 client 即清）。
  final Map<String, List<AudioCue>> _captionCueCache =
      <String, List<AudioCue>>{};

  /// 读缓存的某轨 cue（未缓存 → 空表，由调用方 [resolveYoutubeCaptionCues] 懒下载）。
  List<AudioCue> cachedCaptionCues(String trackKey) =>
      _captionCueCache[trackKey] ?? const <AudioCue>[];

  /// 缓存某轨懒下载好的 cue（TODO-1302）。
  void cacheCaptionCues(String trackKey, List<AudioCue> cues) {
    _captionCueCache[trackKey] = cues;
  }

  /// TODO-1307：YouTube watch URL（字幕后置解析源）。快解析 gate 只取流起播、不解字幕，
  /// 播放页 load 返回后据此异步 [resolveYoutubeCaptions] 灌 1302 字幕轨。null=非 YouTube
  /// （直链/HLS 无 timedtext 字幕后置，字幕仍走 [subtitleUrl] 下载）。
  final String? youtubeCaptionsUrl;

  /// 可选外挂字幕 URL（http/https）；非空时 [getRemoteVideoSubtitle] 下载到 dest。
  final String? subtitleUrl;

  /// 字幕文件名（保留扩展名给字幕格式路由）；为空时由调用方按 URL 兜底。
  final String? subtitleFileName;

  /// 防盗链 header（Referer / User-Agent 等），下发到 libmpv `http-header-fields`。
  @override
  final Map<String, String> httpHeaderFields;

  final http.Client _httpClient;

  /// 外挂字幕下载（[getRemoteVideoSubtitle]）的总预算，测试可调短。
  final Duration subtitleFetchTimeout;

  /// 本次起播的 YouTube 画质档（gap-remote-10）：起播解析那次 getManifest 顺手算出的
  /// 各档（[YoutubeResolvedSource.variants]）、持久缓存命中时和播放流一起存下的那份
  /// （`YoutubeStreamCacheEntry.variants`，过期时间按全部直链里最早的 expire 算），或
  /// 画质菜单第一次现取的结果。跟着本客户端走（换集 / 重开就是新客户端）。
  YoutubeVariantSet? _youtubeVariants;

  /// [_youtubeVariants] 是按哪个画质目标算的（「自动」档下标随它变）。
  int? _youtubeVariantsTargetHeight;

  final YoutubeVariantsResolver _youtubeVariantsResolver;

  /// 画质菜单的各档：起播时已从同一份 manifest 算好（且画质目标没变）就直接用，不再
  /// 重取 manifest；否则现取一次并记在本客户端上，同一次播放再点开菜单也不重取。
  /// 不是 YouTube 流时返回空集。现取失败照常抛出，不记结果（下次点开再试）。
  Future<YoutubeVariantSet> youtubeQualityVariants({
    int? playbackTargetHeight,
  }) async {
    final String? watch = youtubeCaptionsUrl;
    if (watch == null || !isYoutubeUrl(watch)) {
      return const YoutubeVariantSet(
        variants: <YoutubeVideoVariant>[],
        audioStreamUrl: null,
        defaultIndex: -1,
      );
    }
    final YoutubeVariantSet? cached = _youtubeVariants;
    if (cached != null &&
        _youtubeVariantsTargetHeight == playbackTargetHeight) {
      return cached;
    }
    final YoutubeVariantSet fetched = await _youtubeVariantsResolver(
      watch,
      playbackTargetHeight,
    );
    _youtubeVariants = fetched;
    _youtubeVariantsTargetHeight = playbackTargetHeight;
    return fetched;
  }

  /// BUG-2507：googlevideo 直链交给播放内核前换成本地有界分块中继地址（默认
  /// [relayYoutubeStreamUrl]；非 googlevideo 原样）。测试注入假件以离线覆盖。
  final YoutubeStreamRelay _youtubeStreamRelay;

  final YoutubeAudioStreamResolver _youtubeAudioResolver;

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async =>
      const <RemoteVideoInfo>[];

  /// 忽略 [episodeIndex]（单 URL 流不分集），恒返回同一条粘贴的流 URL + 字幕。
  ///
  /// YouTube 分离流（video-only / audio-only / 制卡低分辨率流）在这里换成
  /// [YoutubeRangeRelay] 的本地地址：googlevideo 只接受有界 `Range`，libmpv / ffmpeg
  /// 直接拉会 403（BUG-2507）。[streamUrl] 等字段仍持原始 URL——它们是缓存 / liveness
  /// 探测 / 身份的真值，本地端口随进程变，不能反向污染。
  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    int episodeIndex = 0,
  }) async {
    final String? audio = audioStreamUrl;
    final String? mining = miningVideoUrl;
    return RemoteVideoStreamUrls(
      streamUrl: await _youtubeStreamRelay(
        await _resolveUrl(streamUrl),
        httpHeaderFields,
      ),
      subtitleUrl: subtitleUrl,
      subtitleFileName: subtitleFileName,
      audioStreamUrl: audio == null
          ? null
          : await _youtubeStreamRelay(audio, httpHeaderFields),
      miningVideoUrl: mining == null
          ? null
          : await _youtubeStreamRelay(mining, httpHeaderFields),
      miningVideoHasAudio: miningVideoHasAudio,
    );
  }

  /// 字幕生成拉整集音频前现取地址，不动播放会话：
  ///
  /// - YouTube（[youtubeCaptionsUrl] 是 watch URL）：现取一条 audio-only 流
  ///   （起播时解析出的 googlevideo 直链数小时后过期，且整集音频只需要音轨），经
  ///   [YoutubeRangeRelay] 换成本地地址（googlevideo 只接有界 Range，BUG-2507）；
  /// - 其余（直链 / HLS / AList 等）：与起播同一条解析（[urlResolver] 现签临期直链）。
  @override
  Future<RemoteVideoSubtitleAudio> freshSubtitleAudio(
    String id, {
    String? currentAudioUrl,
  }) async {
    final String? watchUrl = youtubeCaptionsUrl;
    final String? videoId = watchUrl == null
        ? null
        : youtubeVideoIdOrNull(watchUrl);
    if (videoId != null) {
      final YoutubeAudioStream audio = await _youtubeAudioResolver(videoId);
      return RemoteVideoSubtitleAudio(
        url: await _youtubeStreamRelay(audio.url, audio.httpHeaders),
        headers: audio.httpHeaders,
        audioOnly: true,
      );
    }
    return RemoteVideoSubtitleAudio(
      url: await _youtubeStreamRelay(
        await _resolveUrl(streamUrl),
        httpHeaderFields,
      ),
      headers: httpHeaderFields,
    );
  }

  /// 有 [subtitleUrl] 则 `http.get` 下载到 [dest]；无字幕 URL 时 no-op。
  ///
  /// 防盗链流的字幕**同站**时也需要 header，故同站下载请求带 [httpHeaderFields]；
  /// 跨站字幕一律不带——[httpHeaderFields] 里可能是 WebDAV 来源的
  /// `Authorization: Basic`（用户 NAS 明文账号密码）或防盗链凭据，而 spec 里的
  /// 字幕 URL 可以指向任意主机（清单/来源元数据都由外部内容决定）。同站判据与
  /// 认证头解析共用 stream_auth_scope.dart，两处口径恒一致。
  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    int episodeIndex = 0,
    void Function(double progress)? onProgress,
  }) async {
    final String? storedUrl = subtitleUrl;
    if (storedUrl == null || storedUrl.isEmpty) return;
    // 跨站不带凭据（见方法文档）。判据用「字幕 URL 是否与流 URL 同 origin」，
    // 而不是「有没有 header」——后者正是把凭据发出去的那条路。判据按**落库地址**
    // 比，解析后的签名直链可能落在存储后端另一台主机上，那不是跨站。
    final bool sameSite = isSameHttpOrigin(storedUrl, streamUrl);
    final String url = await _resolveUrl(storedUrl);
    final Map<String, String>? headers = (httpHeaderFields.isEmpty || !sameSite)
        ? null
        : httpHeaderFields;
    // 直链流的默认字幕同样挡在开流之前：字幕站不回数据时到点放弃（播放页照常起播）。
    final http.Response res = await getWithDeadline(
      _httpClient,
      Uri.parse(url),
      timeout: subtitleFetchTimeout,
      headers: headers,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw http.ClientException(
        'subtitle download failed: HTTP ${res.statusCode}',
        Uri.parse(url),
      );
    }
    await dest.parent.create(recursive: true);
    await dest.writeAsBytes(res.bodyBytes);
    onProgress?.call(1.0);
  }

  /// 单 URL 在线流不支持下载入库（阶段②再议）。
  @override
  Future<void> downloadRemoteVideo(
    String id,
    File dest, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    throw UnsupportedError('stream not downloadable');
  }

  /// host 无记录：断点走本地 prefs，恒返回 (0, 0)。
  @override
  Future<({int positionMs, int updatedAtMs})> remoteVideoPosition(
    String id, {
    int episodeIndex = 0,
  }) async => (positionMs: 0, updatedAtMs: 0);

  /// 本地 prefs 已是断点权威：no-op（不向任何 host 上报）。
  @override
  Future<void> putRemoteVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  }) async {}

  /// 释放底层 http client 与来源直链解析器（AList 登录态 / SFTP 的 SSH 连接）。播放页
  /// 退出收尾用完后经 `RemoteClientTeardown` 调（BUG-5012）。
  @override
  void close() {
    _httpClient.close();
    urlResolver?.close();
  }
}
