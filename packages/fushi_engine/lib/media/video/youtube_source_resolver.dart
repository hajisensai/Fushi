// TODO-1000：字幕必须从 youtube_explode 的内部 VideoController（@internal）取 ANDROID_VR
// player response（见下方注释与 resolveYoutubeSource）。dart format 会把多行 import 的
// `show VideoController` 换行，令行内 `// ignore` 锚点失效，故用 file 级抑制。
// ignore_for_file: invalid_use_of_internal_member
import 'dart:async' show TimeoutException;
import 'dart:convert' show jsonDecode;
import 'dart:io'
    show HandshakeException, HttpClient, HttpException, SocketException;
import 'dart:math' as math;

import 'package:fushi_engine/media/video/subtitle/subtitle_language_target.dart';
import 'package:fushi_engine/media/video/youtube_search.dart';
import 'package:collection/collection.dart' show mergeSort;
import 'package:html_unescape/html_unescape.dart';
import 'package:http/http.dart' as http;
import 'package:fushi_audio/fushi_audio_core.dart' show AudioCue;
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;
// TODO-1000 根因：YouTube 已对 web 端 timedtext（字幕）URL 加 proof-of-origin
// 门槛，公开 API（closedCaptions.getManifest → web 观看页派生的 URL）实测**所有格式
// 都返回空体**，`.get()` 解析空 XML 抛 XmlParserException，进而**炸掉整个
// resolveYoutubeSource → 视频根本打不开（黑屏/报错）**。仍可直取的是**移动端 innertube
// player response**内嵌的字幕 URL（移动端豁免该门槛）——具体走哪个 client 见
// [_fetchCaptionTracks]：BUG-1832 后按 kYoutubeManifestClientFallback 逐个试，不再钉死
// ANDROID_VR（它对部分视频返回 0 轨）。公开 API 不暴露按 client 取 player response 的入口，
// 故此处必须触达内部符号；一旦 youtube_explode 升级改了这些符号，守卫测试
// test/media/video/youtube_resolver_impl_symbols_test.dart 会大声失败。依赖锁定在
// youtube_explode_dart 2.5.x。
// TODO-1307（A2）：getPlayerResponse **无需先取 WatchPage** 即返回全部 closedCaptionTrack
// （含 ja）——实测 dQw4w9WgXcQ 不带 watchPage 396ms 拿到 6 轨、带 watchPage 1674ms 拿到同
// 6 轨，WatchPage 是纯多余往返，故 [_fetchCaptionTracks] 只做 getPlayerResponse，
// 不再 import/使用 WatchPage。
// ignore: implementation_imports
import 'package:youtube_explode_dart/src/videos/video_controller.dart'
    show VideoController;
// ignore: implementation_imports
import 'package:youtube_explode_dart/src/reverse_engineering/player/player_response.dart'
    show PlayerResponse, ClosedCaptionTrack;
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';

/// BUG-1498：youtube_explode 自带的 `YoutubeHttpClient` 内部是裸 `http.Client()`
/// （`findProxy` 为 null，连 `HTTPS_PROXY` 都不读），而 youtube.com / googlevideo.com
/// 在多数用户所在网络需要代理。它的构造函数收一个 `http.Client`，于是这里把应用代理
/// 出口喂进去；除出口外行为（UA / cookie / 重试）一律沿用上游默认。
///
/// 连接建立超时取 [kYoutubeConnectTimeout]（短于单 client 上限），让「连不上」以
/// [SocketException] 的形态落到 [YoutubeProbingHttpClient] 的记账里。
///
/// [configure] 透传给 [createAppHttpIoClient]，拿到的是**已装好代理与连接超时**的底层
/// [HttpClient]。生产不传；测试经它读回 `connectionTimeout`，钉住「生产出站真的用了
/// [kYoutubeConnectTimeout]」——改回应用默认的 20 s 后提前停对黑洞出口整体失效，而
/// 注入 `MockClient` 的用例看不出来。
///
/// 本文件之外的 YouTube 出站（播放列表枚举 `youtube_playlist.dart`）也经它建 client，
/// 代理出口与连接超时一处定。
YoutubeProbingHttpClient createYoutubeHttpClient({
  void Function(HttpClient client)? configure,
}) => YoutubeProbingHttpClient(
  createAppHttpIoClient(
    connectionTimeout: kYoutubeConnectTimeout,
    configure: configure,
  ),
);

/// YouTube 出站的**连接建立**超时（DNS + TCP + 代理隧道 + TLS 握手）。
///
/// 必须**短于** [kYoutubePerClientManifestTimeout]：应用默认的 20 s
/// （`kAppHttpConnectionTimeout`）比单 client 的 13 s 上限还长，黑洞出口下每个 client 都
/// 先被 13 s 的整体超时掐掉，留下的只有一个 [TimeoutException]——与「连上了但被
/// tarpit」无从区分，兜底链只能五个 client 挨个等满（65 s）。取 10 s 后连接阶段的失败在
/// 单 client 窗口内就以 [SocketException] 浮出来，[_getManifestWithClientFallback] 才能据此
/// 提前停。正常取流整程实测 1.6～4.5 s，10 s 只给建连已是 2 倍以上余量。
const Duration kYoutubeConnectTimeout = Duration(seconds: 10);

/// 连续多少个 client 都死在连接层即判「出口不通」、不再试后面的 client。
const int kYoutubeEgressFailureStreakLimit = 2;

/// 带「出口探针」记账的 [yt.YoutubeHttpClient]：每个经它发出的请求，记下是**拿到了
/// 响应头**还是**死在连接层**（[SocketException] / [HandshakeException]：DNS 失败、连接
/// 被拒、连接阶段超时、TLS 握手失败）。
///
/// 为什么要在这一层记：youtube_explode 对每个请求内部重试 5 次，单 client 的整体超时
/// 到点时抛出来的只是 [TimeoutException]，真正的连接层异常被吞在重试循环里，从兜底链
/// 的 `catch` 里看不出来。
class YoutubeProbingHttpClient extends yt.YoutubeHttpClient {
  YoutubeProbingHttpClient(super.httpClient);

  int _windowGeneration = 0;
  int _windowResponses = 0;
  int _windowConnectFailures = 0;

  /// 开一个新的记账窗口（兜底链每试一个 client 调一次）。
  ///
  /// 窗口带代号：单 client 的整体超时**不会取消** youtube_explode 重试循环里的在途请求，
  /// 上一个 client 被掐掉之后它的重试还会经本对象继续发。请求在 [send] 进入时记下所属
  /// 窗口的代号，结束时代号已变就不记账——否则上一个 client 迟到的连接失败会被算到下
  /// 一个 client 头上，把「连上了但被拖住」的 client 误判成出口不通。
  void beginEgressWindow() {
    _windowGeneration++;
    _windowResponses = 0;
    _windowConnectFailures = 0;
  }

  /// 当前窗口内**没有任何请求拿到响应**、且至少一个请求死在连接层——出口不通的信号。
  ///
  /// 连上了但对端不回（tarpit / 限流）不算：那种情况没有连接层失败，本值为 false，
  /// 兜底链照旧往下试。
  bool get egressUnreachableInWindow =>
      _windowResponses == 0 && _windowConnectFailures > 0;

  /// 当前记账窗口的代号。兜底链里换身份的循环据此发现自己已被单 client 上限掐掉
  /// （窗口已属于下一个 client），不再继续发请求。
  int get egressWindow => _windowGeneration;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final int generation = _windowGeneration;
    try {
      final http.StreamedResponse response =
          isYoutubeBoundedRangeOnlyHead(request)
          ? await _headAsBoundedRangeGet(request)
          : await super.send(request);
      if (generation == _windowGeneration) _windowResponses++;
      return response;
    } on SocketException {
      if (generation == _windowGeneration) _windowConnectFailures++;
      rethrow;
    } on HandshakeException {
      if (generation == _windowGeneration) _windowConnectFailures++;
      rethrow;
    }
  }

  /// BUG-6231：youtube_explode 取流后对首条流发**无 Range 的 HEAD** 当可用性探测，403 即判整个
  /// client 失败（`stream_client.dart` `getManifest`）；流体积缺失时也用 HEAD 读 content-length。
  /// 但 googlevideo 对带 `rqh=1` 的直链只接受**有界 Range**：同一 URL HEAD 稳定 403、
  /// `Range: bytes=0-1023` 的 GET 稳定 206（2026-12-16 Mac 实测，`wJQDU62HdlE` 约一半解析
  /// 签出 rqh=1 → 5 个 client 全报「returned 403 (stream: 137)」，网页插件制卡失败）。播放侧早已
  /// 按这条规则走 `YoutubeRangeRelay`，只有这道探测还在发无界请求。
  ///
  /// 这里把这种 HEAD 换成有界 GET，再还原成 HEAD 的语义：状态 206 → 200、content-length 取
  /// Content-Range 里的总长、不带 body。其余状态（403 / 404 …）原样交回。
  ///
  /// 取的是**最后一个字节**（URL 的 `clen` 已知时），不是第 0 字节：同一出口实测部分签发的流
  /// （VISIONOS 也有）只放开头约 60 秒的字节区间，头部 206、中段与尾部 403。探测只看开头会
  /// 放行这种流，制卡裁到 60 秒后的句子照样失败；取尾字节让它在探测阶段就被判不可用、交给
  /// 兜底链的下一个 client。`clen` 缺失时退回 `bytes=0-0`。
  ///
  /// 403 抛 [YoutubeStreamRangeRefusedException] 而不是交回去：youtube_explode 见到 403 会用
  /// **同一身份**再试 5 次、每次隔 500 ms，而放不放开整条流由签流身份决定、重试结果不变
  /// （BUG-6377），只会把单 client 的时间预算烧光。
  Future<http.StreamedResponse> _headAsBoundedRangeGet(
    http.BaseRequest head,
  ) async {
    final http.Request get = http.Request('GET', head.url)
      ..followRedirects = head.followRedirects
      ..maxRedirects = head.maxRedirects
      ..persistentConnection = head.persistentConnection
      ..headers.addAll(head.headers)
      ..headers['Range'] = youtubeProbeRange(head.url);
    final http.StreamedResponse response = await super.send(get);
    // 206 的 body 就是请求的那一个字节，读完让连接回池；其余状态（对端不理 Range 回 200 整条流、
    // 403 等）不读 body、直接断开——探测要的只有状态与头，绝不能被放大成整条视频的下载。
    if (response.statusCode == 206) {
      await response.stream.drain<void>();
    } else {
      await response.stream.listen(null).cancel();
    }
    if (response.statusCode == 403) {
      throw YoutubeStreamRangeRefusedException(head.url);
    }
    final Map<String, String> headers = Map<String, String>.of(
      response.headers,
    );
    int statusCode = response.statusCode;
    if (statusCode == 206) {
      statusCode = 200;
      final int? total = youtubeContentRangeTotal(headers['content-range']);
      headers.remove('content-range');
      if (total != null) {
        headers['content-length'] = '$total';
      } else {
        headers.remove('content-length');
      }
    }
    return http.StreamedResponse(
      const Stream<List<int>>.empty(),
      statusCode,
      contentLength: 0,
      request: head,
      headers: headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }
}

/// googlevideo 拒绝了 `rqh=1` 直链的尾部字节：这次签发的流不放开整条（典型是只放开头约
/// 60 秒），对播放与制卡都不可用。
///
/// 是一种 [yt.VideoUnplayableException]：youtube_explode 的重试循环（`retry.dart`
/// `getExceptionCost`）对它一次即止，不会拿同一身份重复请求。
class YoutubeStreamRangeRefusedException extends yt.VideoUnplayableException {
  YoutubeStreamRangeRefusedException(this.url)
    : super(
        'googlevideo refused the end of the stream with 403 '
        '(itag ${url.queryParameters['itag']}, c=${url.queryParameters['c']})',
      );

  final Uri url;
}

/// [request] 是否是要发往「只接受有界 Range」的 googlevideo 直链（query `rqh=1`）的 HEAD。
/// 见 [YoutubeProbingHttpClient] 的 BUG-6231 说明。
bool isYoutubeBoundedRangeOnlyHead(http.BaseRequest request) =>
    request.method == 'HEAD' &&
    request.url.host.endsWith('.googlevideo.com') &&
    request.url.queryParameters['rqh'] == '1';

/// [YoutubeProbingHttpClient] 把 HEAD 换成有界 GET 时取的区间：`clen` 已知取最后一个字节，
/// 否则取第 0 字节。
String youtubeProbeRange(Uri url) {
  final int? clen = int.tryParse(url.queryParameters['clen'] ?? '');
  if (clen == null || clen <= 0) return 'bytes=0-0';
  return 'bytes=${clen - 1}-${clen - 1}';
}

/// `Content-Range: bytes 0-0/12345` → 12345；缺失、格式不对或总长未知（`*`）→ null。
int? youtubeContentRangeTotal(String? contentRange) {
  if (contentRange == null) return null;
  final int slash = contentRange.lastIndexOf('/');
  if (slash < 0) return null;
  return int.tryParse(contentRange.substring(slash + 1).trim());
}

/// YouTube 解析结果：可播放流 URL + 字幕 cue + header + 标题。
///
/// [streamUrl] 是最高清 **video-only** 流（可达 4K，非 muxed 的 360p 上限）；
/// [audioStreamUrl] 是最高码率 **audio-only** 流，播放时经 `AudioTrack.uri` 外挂、制卡时
/// 音频段从它裁。仅当该视频没有分离流（罕见）才回落 muxed（[audioStreamUrl] 为 null，
/// 画质 ≤360p——这是 YouTube 侧的限制，非本实现选择）。
class YoutubeResolvedSource {
  const YoutubeResolvedSource({
    required this.streamUrl,
    required this.audioStreamUrl,
    required this.miningVideoUrl,
    required this.miningVideoHasAudio,
    required this.title,
    required this.httpHeaders,
    required this.cues,
    this.variants,
  });

  final String streamUrl;
  final String? audioStreamUrl;

  /// 画质菜单的各档（gap-remote-10）：起播那次 getManifest 顺手从同一份 manifest
  /// 算出，挂到本次起播的客户端上，点开画质菜单不再重取一遍 manifest。null = 来源
  /// 没给（测试假件 / 旧调用方），画质菜单照旧懒解析。
  final YoutubeVariantSet? variants;

  /// TODO-1000（BUG-528）：**制卡动图 / 音频专用**（静帧见 [pickYoutubeStillVideoUrl]，
  /// 它只在取不到清晰流时才回落到这里）的低分辨率视频流 URL（muxed 360p 或最低
  /// 码率 video-only）。播放用的 [streamUrl] 可达 4K，让 ffmpeg 从它按时间戳裁 GIF 会
  /// 因下载/解码 4K 帧而超时（实测 120s timeout）；制卡封面只需 ~320px，故另取一条小流。
  /// 音频段抽取源见 [miningVideoHasAudio]。null → 回落 [streamUrl]。
  final String? miningVideoUrl;

  /// TODO-1000（BUG-528）：[miningVideoUrl] 是否是 **muxed 流（自带音轨）**。muxed 时
  /// 制卡句子音频直接从 [miningVideoUrl] 抽（实测 2s 出 AAC）；YouTube 的 **audio-only
  /// DASH 流** ffmpeg 的 `-ss`(置于 `-i` 前) HTTP seek 会 stall→撞 120s 超时→无句子音频
  /// （实测：audio-only itag258 首个请求即超时，muxed itag18 抽音频 2s 成功）。故 muxed 时
  /// 播放页不把制卡音频指向 [audioStreamUrl]，让引擎回落 muxed 视频源抽音频。
  final bool miningVideoHasAudio;

  final String title;
  final Map<String, String> httpHeaders;
  final List<AudioCue> cues;

  /// 是否走了 muxed 兜底（无分离流，画质受限）。
  bool get isMuxedFallback => audioStreamUrl == null;
}

/// 一条可选 YouTube 画质档（video-only 流），供播放页画质选择器（用户报「YouTube 没法
/// 调画质」）列档 + 切档。[height]=分辨率高度（如 1080）、[label]=显示文案（如 `1080p`）、
/// [videoUrl]=该档 video-only 直链、[codec]=视频编码（挑档时 avc1>vp9>av01 优先）。
@immutable
class YoutubeVideoVariant {
  const YoutubeVideoVariant({
    required this.height,
    required this.label,
    required this.videoUrl,
    required this.codec,
    this.width,
  });

  final int height;

  /// 画面宽度；null = 旧缓存没记（按 16:9 估，见 [longEdge]）。
  final int? width;

  /// 画面长边（px）。竖屏视频（Shorts）的长边是 [height]，不能一律按 16:9 横屏换算。
  int get longEdge => math.max(height, width ?? (height * 16 / 9).round());
  final String label;
  final String videoUrl;
  final String codec;
}

/// YouTube 画质档集合：各档 video-only 流（[variants]，高→低、每高度一条编码最优）+ 共用
/// 的最高码率 audio-only 流（[audioStreamUrl]，切档保持同一音轨）+「自动/默认最佳」档下标
/// （[defaultIndex]，= [pickPlaybackVideoStream] 的选择，供画质菜单的「自动」项与初始高亮
/// 对齐）。视频无分离流（仅 muxed ≤360p）时 [variants] 为空。
///
/// 不带防盗链 header——切档回放的 UA 由播放页复用当前 [UrlStreamVideoClient.httpHeaderFields]
/// （初始解析已铸的同一 youtube replay UA），与这里现取的 video-only URL 一致。
@immutable
class YoutubeVariantSet {
  const YoutubeVariantSet({
    required this.variants,
    required this.audioStreamUrl,
    required this.defaultIndex,
  });

  final List<YoutubeVideoVariant> variants;
  final String? audioStreamUrl;
  final int defaultIndex;

  bool get isEmpty => variants.isEmpty;
}

/// 纯函数：识别 YouTube URL（watch / youtu.be / shorts / nocookie）。
bool isYoutubeUrl(String url) {
  final Uri? u = Uri.tryParse(url.trim());
  if (u == null || !u.hasScheme) return false;
  final String host = u.host.toLowerCase();
  // 按域名边界比：裸 endsWith 会把 notyoutube.com 之类的别家主机认成 YouTube。
  bool isDomainOrSub(String domain) =>
      host == domain || host.endsWith('.$domain');
  return isDomainOrSub('youtube.com') ||
      host == 'youtu.be' ||
      isDomainOrSub('youtube-nocookie.com');
}

/// 纯函数：从任意 YouTube URL 写法解出 canonical 11 位 videoId；无法解析返回 null。
///
/// TODO-1304：复用 youtube_explode 的 [yt.VideoId] 解析器（与 [resolveYoutubeSource]
/// 取流用的是同一份），覆盖 `watch?v=<id>` / `youtu.be/<id>` / `embed/<id>` /
/// `shorts/<id>`，并**天然剥掉 `&t=` / `&list=` / `&si=` / `&feature=` 等追踪参数**
/// （正则捕获停在首个 `&` / `?` / `/`）——令同一视频的任意 URL 写法收敛到同一 id，
/// 供 [streamVideoBookUid] 派生稳定去重身份。解析失败（非 YouTube、带 query 的 shorts、
/// 畸形 URL）抛 [ArgumentError]，此处吞掉返回 null，让调用方回退 sha1（不阻断导入）。
/// 纯字符串解析，不联网。
String? youtubeVideoIdOrNull(String url) {
  try {
    return yt.VideoId(url.trim()).value;
  } catch (_) {
    return null;
  }
}

/// 仅含 YouTube 站点 / 域名本身的占位标题（不含具体视频信息，大小写不敏感）。
const Set<String> _kYoutubePlaceholderSiteNames = <String>{
  'youtube',
  'youtube.com',
  'www.youtube.com',
  'm.youtube.com',
  'music.youtube.com',
  'youtu.be',
  'youtube-nocookie.com',
  'www.youtube-nocookie.com',
};

/// 纯函数：由 YouTube URL 派生离线/失败时的占位标题（canonical 11 位 videoId）。
///
/// 取代 URL 末段切分（`youtube.com/watch?v=<id>` 会落成无意义的字面 `"watch"`）；
/// 非 YouTube 或解不出 videoId 时返回 null，由调用方按通用规则兜底。
String? youtubeFallbackTitle(String url) {
  if (!isYoutubeUrl(url)) return null;
  final String? id = youtubeVideoIdOrNull(url);
  return id == null || id.isEmpty ? null : id;
}

/// 纯函数：判断 YouTube 视频的 [title] 是否仍是「未取到真实标题的占位名」（空串、
/// 视频编号、旧版导入残留的 `"watch"`、`bookUid`、原 URL、网页播放器占位
/// `"<站名> · <videoId>"` 或光站名）。
///
/// 用户手动改过名（或原本就已取到真实标题）返回 false，补取产线绝不覆盖。
/// 非 YouTube 视频 URL 恒返回 false。
bool isYoutubePlaceholderTitle(
  String title,
  String videoUrl, {
  String? bookUid,
}) {
  if (!isYoutubeUrl(videoUrl)) return false;
  final String? videoId = youtubeVideoIdOrNull(videoUrl);
  if (videoId == null || videoId.isEmpty) return false;
  final String trimmed = title.trim();
  if (trimmed.isEmpty) return true;
  if (trimmed == videoId) return true;
  if (trimmed == 'watch') return true;
  if (trimmed == 'video/stream/yt:$videoId') return true;
  if (bookUid != null && bookUid.isNotEmpty && trimmed == bookUid) return true;
  if (trimmed == videoUrl.trim()) return true;
  if (trimmed.endsWith(' · $videoId')) return true;
  return _kYoutubePlaceholderSiteNames.contains(trimmed.toLowerCase());
}

/// 纯函数：由 YouTube [videoId] 拼**恒存在**的缩略图 URL（导入封面 / 音乐封面的兜底）。
///
/// 用 `mqdefault.jpg`（320x180）：它与 `hqdefault` 一样对**所有**视频都存在，但画布是
/// 16:9。`hqdefault`（480x360）/ `sddefault`（640x480）是 4:3 画布，16:9 视频会被
/// YouTube 上下补黑边（letterbox），封面框（方形 / 16:9）按 `BoxFit.cover` 居中裁切后黑边
/// 就进了画面（BUG-5896）。`mqdefault` 上 16:9 视频满画布；4:3 老视频左右留边，但方形
/// 居中裁切恰好裁掉。更清晰的版本见 [youtubeHdThumbnailUrl]（可能 404）。
String youtubeThumbnailUrl(String videoId) =>
    'https://i.ytimg.com/vi/$videoId/mqdefault.jpg';

/// 纯函数：由 [videoId] 拼**高清**缩略图 URL `maxresdefault.jpg`（1280x720，16:9，无黑边）。
///
/// **对未上传高清源的视频会 404**：同步拼 URL 的消费方（音乐封面 `coverUri`）必须配
/// [youtubeThumbnailFallbackUrl] 在 404 时退到 [youtubeThumbnailUrl]，绝不落到无封面。
String youtubeHdThumbnailUrl(String videoId) =>
    'https://i.ytimg.com/vi/$videoId/maxresdefault.jpg';

final RegExp _ytimgThumbnailPath = RegExp(
  r'^/vi(?:_webp)?/([A-Za-z0-9_-]{11})/[A-Za-z0-9_]+\.(?:jpg|webp)$',
);

/// 纯函数：YouTube 缩略图 URL 取不到（404）时该退到的 URL；不是 i.ytimg.com 的视频缩略图、
/// 或已经是恒存在的 [youtubeThumbnailUrl] 时回 null（没有更低一级可退）。
///
/// 让「同步给出高清封面 URL」（[youtubeHdThumbnailUrl]）与「绝不无封面」两全：封面的取字节
/// 层（图片磁盘缓存、下载封面）遇 404 按它换一次地址即可，不必知道 videoId。
String? youtubeThumbnailFallbackUrl(String url) {
  final Uri? uri = Uri.tryParse(url);
  if (uri == null || uri.host != 'i.ytimg.com') return null;
  final RegExpMatch? m = _ytimgThumbnailPath.firstMatch(uri.path);
  if (m == null) return null;
  final String fallback = youtubeThumbnailUrl(m.group(1)!);
  return fallback == url ? null : fallback;
}

/// TODO-1314（C7，借鉴 yt-dlp 多缩略图回退）：由 [videoId] 拼**降序分辨率候选**缩略图 URL，
/// 高清优先、末位恒是 [youtubeThumbnailUrl]（mqdefault，YouTube 对所有视频保证生成）。
///
/// - `maxresdefault.jpg`（1280x720，源级、无黑边）——**对未上传高清源的视频会 404**；
/// - `mqdefault.jpg`（320x180，16:9）——**恒存在**的最终兜底。
///
/// 不列 `sddefault` / `hqdefault`：二者是 4:3 画布，16:9 视频带上下黑边（BUG-5896），
/// 分辨率高一点也换不回进了封面的黑条。配合 [resolveBestThumbnailUrl] 逐个探测存在性、
/// 取首个可用者，绝不因 maxres 404 落到无封面。纯函数，便于单测。
List<String> youtubeThumbnailCandidates(String videoId) => <String>[
  youtubeHdThumbnailUrl(videoId),
  youtubeThumbnailUrl(videoId),
];

/// TODO-1314（C7）：按 [youtubeThumbnailCandidates] 降序探测缩略图存在性，返回**首个可用**的
/// URL；全部探测失败仍返回 [youtubeThumbnailUrl]（mqdefault 恒存在，绝不无封面）。
///
/// [probe] 注入「某 URL 是否存在」的判定（生产走 HTTP HEAD，测试注入假件），把纯回退逻辑与
/// 网络 IO 解耦，便于离线单测。单个 [probe] 抛异常视为「不存在」继续下一候选（best-effort）。
Future<String> resolveBestThumbnailUrl(
  String videoId, {
  required Future<bool> Function(String url) probe,
}) async {
  for (final String candidate in youtubeThumbnailCandidates(videoId)) {
    try {
      if (await probe(candidate)) return candidate;
    } catch (_) {
      // 单个候选探测失败：退下一个更低分辨率候选（不阻断）。
    }
  }
  return youtubeThumbnailUrl(videoId);
}

/// IO：HTTP HEAD 探测 [url] 是否存在（2xx）。任何异常/超时视为不存在（false，best-effort）。
/// i.ytimg.com 对不存在的 `maxresdefault` 返回 404、存在则 200，故 HEAD 状态码即可判定。
Future<bool> _thumbnailExistsViaHead(http.Client client, String url) async {
  try {
    final http.Response res = await client
        .head(Uri.parse(url))
        .timeout(const Duration(seconds: 6));
    return res.statusCode >= 200 && res.statusCode < 300;
  } catch (_) {
    return false;
  }
}

/// IO：按 [youtubeThumbnailCandidates] 降序 HEAD 探测 [videoId] 的最佳可用缩略图 URL
/// （`maxresdefault.jpg` 优先，不存在或探测失败退回恒存在的 `mqdefault.jpg`）。
///
/// [probeClient] 仅供测试注入；生产传 null 时自建并在返回前关闭。
Future<String> resolveBestYoutubeThumbnailUrl(
  String videoId, {
  http.Client? probeClient,
}) async {
  final http.Client client = probeClient ?? createAppHttpIoClient();
  try {
    return await resolveBestThumbnailUrl(
      videoId,
      probe: (String u) => _thumbnailExistsViaHead(client, u),
    );
  } finally {
    if (probeClient == null) client.close();
  }
}

/// YouTube **导入元数据**：视频标题 + 缩略图 URL（TODO-1281）。
///
/// 与 [YoutubeResolvedSource]（含流/字幕，播放/制卡用）区分：导入只需标题 + 封面，
/// 不需要昂贵的 `getManifest`（流）/字幕解析，故单独一个轻量结果对象。
class YoutubeMetadata {
  const YoutubeMetadata({required this.title, required this.thumbnailUrl});

  /// 视频真实标题（`videoDetails.title`，经 youtube_explode）。
  final String title;

  /// 缩略图 URL（[resolveBestThumbnailUrl] 选出的 maxres，或兜底 [youtubeThumbnailUrl]）。
  final String thumbnailUrl;
}

/// IO：**只**取 YouTube 视频标题 + 缩略图 URL（TODO-1281 导入用）。
///
/// 只调 `videos.get`（拿 title + videoId），**跳过** [resolveYoutubeSource] 里的
/// `getManifest`（流解析）与字幕解析（各 ~9~19s）——导入不需要可播流/cue，只要把
/// 真实视频名 + 封面落库，故这条轻量路径快得多。临时流 URL 会过期、不在此缓存，重开仍由
/// [resolveYoutubeSource] 重解析。超时/失败由调用方兜底（保留 URL 派生标题 + 无封面，
/// 导入不因元数据抓取失败中止）。
Future<YoutubeMetadata> resolveYoutubeMetadata(
  String url, {
  Duration timeout = const Duration(seconds: 20),
  // TODO-1314（C7）：仅供测试注入缩略图存在性 HEAD 探测用的 http client。生产传 null → 自建、
  // 用完关闭。把「videos.get 拿标题」（需真网络、外部契约）与「缩略图探测」（可离线注入）解耦。
  http.Client? thumbnailProbeClient,
}) async {
  final yt.YoutubeExplode client = yt.YoutubeExplode(createYoutubeHttpClient());
  try {
    final yt.Video video = await client.videos.get(url).timeout(timeout);
    // TODO-1314（C7）：多分辨率缩略图回退——HEAD 探测 maxres→mq，取首个可用者作导入封面
    // 源（高清缺失自动退 16:9 的 mqdefault，绝不因 maxres 404 落到无封面）。best-effort：探测
    // 失败退 mqdefault（恒存在）。探测在导入路径、一次性、有界（每候选 6s），换更清晰的书架封面。
    final String bestThumbnail = await resolveBestYoutubeThumbnailUrl(
      video.id.value,
      probeClient: thumbnailProbeClient,
    );
    return YoutubeMetadata(title: video.title, thumbnailUrl: bestThumbnail);
  } finally {
    client.close();
  }
}

/// IO：按关键词搜 YouTube 视频（首页 ≈20 条，取前 [limit] 条）。与 [resolveYoutubeSource]
/// 同一个出站装配（`createAppHttpIoClient`，BUG-1498），用完关闭。
Future<List<YoutubeSearchHit>> searchYoutubeVideos(
  String query, {
  int limit = 10,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final String q = query.trim();
  if (q.isEmpty) return const <YoutubeSearchHit>[];
  final yt.YoutubeHttpClient client = createYoutubeHttpClient();
  try {
    final Map<String, dynamic> response = await client
        .sendPost('search', <String, dynamic>{
          'query': q,
          'params': kYoutubeSearchVideosOnlyParams,
        })
        .timeout(timeout);
    return parseYoutubeSearchResponse(response).take(limit).toList();
  } finally {
    client.close();
  }
}

final HtmlUnescape _unescape = HtmlUnescape();

/// timedtext 一个 cue 的显示文本：剥内嵌标签后**解两层实体**（BUG-4228）。YouTube 的 timedtext XML
/// 是双重转义的——字幕原文先被 HTML 转义成 `We&#39;re`，写进 XML 时 `&` 再被转义一次，文件里
/// 是 `We&amp;#39;re`（2026-11-06 实测 dQw4w9WgXcQ / jNQXAC9IVRw 的 en 轨，ja / de 轨原文里没有
/// 要转义的字符所以看不出来）。第一层是 XML 本身的转义，第二层才是字幕文本的 HTML 转义，与
/// youtube-transcript-api 的 ElementTree 解码 + `html.unescape` 同一口径。只解一层会把
/// `&#39;` 原样显示出来。固定两层而不是解到不动点：第二层之后剩下的 `&...;` 是字幕作者真写的
/// 字面文本。现在 app 与浏览器扩展一样请求 json3（`segs[].utf8` 原文，无实体），本函数只在
/// YouTube 不照办 `fmt=json3`、回 XML 时的回退路径上用到。
String _timedTextCueText(String inner) => _unescape
    .convert(_unescape.convert(inner.replaceAll(RegExp(r'<[^>]+>'), '')))
    .trim();

AudioCue _cue(String bookKey, int index, String text, int startMs, int endMs) =>
    AudioCue()
      ..bookKey = bookKey
      ..chapterHref = 'youtube://$bookKey'
      ..sentenceIndex = index
      ..textFragmentId = 'yt-$index'
      ..text = text
      ..startMs = startMs
      ..endMs = endMs
      ..audioFileIndex = 0;

/// 纯函数：YouTube timedtext 响应体 → List<AudioCue>。三种格式**按内容自适应**：
/// - **json3**（[YoutubeCaptionTrack.cueDownloadUrl] 请求的格式，主路径）：
///   `{"events":[{"tStartMs","dDurationMs","segs":[{"utf8"}]}]}`，`utf8` 是字幕**原文**，
///   不带任何实体转义（与浏览器扩展 `youtube-bridge.js` `parseJson3` 同一格式）。
/// - **srv1/legacy**：`<text start="秒" dur="秒">文本</text>`。
/// - **timedtext format="3"**：`<p t="毫秒" d="毫秒">文本</p>`，ASR 轨文本拆进内嵌
///   `<s>` 词级片段（需拼接）；含 `a="1"` 的空白滚动占位 `<p>` 与 `<w>` 元素跳过。
///
/// XML 两种保留为回退：YouTube 对 timedtext 的 `fmt` 参数并不总照办——BUG-783 实测 androidVr
/// 的字幕 URL 无视 `fmt=srv1` 一律回 format 3，所以不能假设请求 json3 就一定拿到 json3，响应
/// 体以 `{` 开头才按 json3 解析，否则按 XML。XML 分支先跑 srv1，无 `<text>` 命中才按
/// format 3 解析 `<p>`（两格式互斥，不会共存）。json3 体不是合法 JSON 时抛
/// [FormatException]（调用方 [resolveYoutubeCaptionCues] 当下载失败处理）。
List<AudioCue> parseYoutubeTimedTextToCues({
  required String content,
  required String bookKey,
}) {
  if (content.trimLeft().startsWith('{')) {
    return _parseJson3TimedText(content, bookKey);
  }
  final List<AudioCue> srv1 = _parseSrv1TimedText(content, bookKey);
  if (srv1.isNotEmpty) return srv1;
  return _parseFormat3TimedText(content, bookKey);
}

/// json3 一个事件的 `segs[].utf8` 原样拼接后 trim。**不解实体、不剥标签**：json3 的 `utf8`
/// 就是字幕原文，作者真写的 `&amp;` / `<i>` 是字面文本，照原样显示（XML 路径要解两层实体
/// 才能还原，见 [_timedTextCueText]）。
String _json3EventText(List<Object?> segs) => segs
    .map(
      (Object? seg) =>
          seg is Map && seg['utf8'] is String ? seg['utf8'] as String : '',
    )
    .join()
    .trim();

/// json3：`events[]` 里**带 `segs` 的事件**才是字幕行（无 `segs` 的是 `wpWinPosId` /
/// `wsWinStyleId` 窗口定义事件）。
/// - 时间：`tStartMs` / `dDurationMs` 已是毫秒；`dDurationMs` 缺失或 ≤0 时以下一个带
///   `tStartMs` 事件的起点为终点（至少 1ms），末尾事件兜底 1500ms——与扩展 `parseJson3` 一致。
/// - 自动字幕（ASR）：一行拆成多个逐词 seg（第二个起带 `tOffsetMs`），整行拼接成一个 cue；
///   行与行之间的 `aAppend: 1` 事件只有 `{"utf8":"\n"}`（滚动双行的换行标记），trim 后为空
///   天然跳过。滚动双行造成的前后行时间重叠不在这里截，交给轨级收尾。
/// - 无 `tStartMs` 或文本为空的事件跳过。
List<AudioCue> _parseJson3TimedText(String content, String bookKey) {
  final Object? decoded = jsonDecode(content);
  final Object? events = decoded is Map ? decoded['events'] : null;
  if (events is! List) return const <AudioCue>[];
  final List<AudioCue> cues = <AudioCue>[];
  int index = 0;
  for (int i = 0; i < events.length; i++) {
    final Object? event = events[i];
    if (event is! Map) continue;
    final Object? segs = event['segs'];
    final Object? tStart = event['tStartMs'];
    if (segs is! List || tStart is! num) continue;
    final String text = _json3EventText(segs);
    if (text.isEmpty) continue;
    final int start = tStart.round();
    final Object? dur = event['dDurationMs'];
    final int end = dur is num && dur > 0
        ? start + dur.round()
        : _json3FallbackEnd(events, i, start);
    cues.add(_cue(bookKey, index, text, start, end));
    index++;
  }
  return cues;
}

/// `dDurationMs` 缺失时的终点：下一个带数值 `tStartMs` 的事件起点（至少比 [start] 晚 1ms），
/// 没有后继事件时 [start] + 1500ms。
int _json3FallbackEnd(List<Object?> events, int i, int start) {
  for (int j = i + 1; j < events.length; j++) {
    final Object? next = events[j];
    final Object? nextStart = next is Map ? next['tStartMs'] : null;
    if (nextStart is num) {
      final int n = nextStart.round();
      return n > start ? n : start + 1;
    }
  }
  return start + 1500;
}

/// srv1/legacy：`<text start="秒" dur="秒">…</text>`，秒 → 毫秒。
List<AudioCue> _parseSrv1TimedText(String content, String bookKey) {
  final List<AudioCue> cues = <AudioCue>[];
  final RegExp re = RegExp(
    r'<text start="([\d.]+)"(?: dur="([\d.]+)")?[^>]*>(.*?)</text>',
    dotAll: true,
  );
  int index = 0;
  for (final RegExpMatch m in re.allMatches(content)) {
    final double start = double.tryParse(m.group(1) ?? '') ?? 0;
    final double dur = double.tryParse(m.group(2) ?? '') ?? 0;
    final String raw = _timedTextCueText(m.group(3) ?? '');
    if (raw.isEmpty) continue;
    cues.add(
      _cue(
        bookKey,
        index,
        raw,
        (start * 1000).round(),
        ((start + dur) * 1000).round(),
      ),
    );
    index++;
  }
  return cues;
}

/// timedtext format="3"：`<p t="毫秒" (d="毫秒")? …>…</p>`。t/d 已是毫秒直用；内嵌
/// `<s>` 词级片段经 `<[^>]+>` 剥标签后自然拼接；空白/无 t 的 `<p>` 跳过。
List<AudioCue> _parseFormat3TimedText(String content, String bookKey) {
  final List<AudioCue> cues = <AudioCue>[];
  final RegExp pRe = RegExp(r'<p\b([^>]*)>(.*?)</p>', dotAll: true);
  final RegExp tRe = RegExp(r'\bt="(\d+)"');
  final RegExp dRe = RegExp(r'\bd="(\d+)"');
  int index = 0;
  for (final RegExpMatch m in pRe.allMatches(content)) {
    final String attrs = m.group(1) ?? '';
    final RegExpMatch? tm = tRe.firstMatch(attrs);
    if (tm == null) continue; // 无起始时间的 <p> 跳过
    final int start = int.tryParse(tm.group(1) ?? '') ?? 0;
    final int dur = int.tryParse(dRe.firstMatch(attrs)?.group(1) ?? '') ?? 0;
    final String raw = _timedTextCueText(m.group(2) ?? '');
    if (raw.isEmpty) continue; // 空白滚动占位 <p a="1"> </p> 天然跳过
    cues.add(_cue(bookKey, index, raw, start, start + dur));
    index++;
  }
  return cues;
}

/// 纯函数：一条轨解析出的 cue 收尾——按起点排序；**自动字幕（ASR）轨**把每条 cue 的
/// 终点收到下一条的起点。
///
/// YouTube 自动字幕是滚动双行：每行 `<p d=…>` 的时长覆盖到它从屏幕上滚走为止，下一行
/// 早已开始说（实测 `t=18800 d=7160` 的行，下一行 21800 就开始）。不截的话每条 cue 尾部
/// 多带几秒下一句的声音，制卡片段与句子错位（反馈 RvwGCEtAsd）。扩展的 json3 路径早在
/// BUG-2629 用同一语义截过（`youtube-bridge.js` `clampRollingCues`），Dart 解析的
/// srv1 / format 3 路径（原生播放器字幕、扩展的服务端兜底）此前没有。人工字幕轨的重叠
/// 是作者有意的（多人同时说话），原样保留。
List<AudioCue> finishYoutubeCaptionCues(
  List<AudioCue> cues, {
  required bool isAutoGenerated,
}) {
  // 稳定排序：同起点的 cue 保持源文件顺序（List.sort 不稳定）。
  final List<AudioCue> sorted = List<AudioCue>.of(cues);
  mergeSort<AudioCue>(
    sorted,
    compare: (AudioCue a, AudioCue b) => a.startMs.compareTo(b.startMs),
  );
  if (!isAutoGenerated) return sorted;
  for (int i = 0; i < sorted.length - 1; i++) {
    final AudioCue cue = sorted[i];
    final int nextStart = sorted[i + 1].startMs;
    if (nextStart > cue.startMs && cue.endMs > nextStart) cue.endMs = nextStart;
  }
  return sorted;
}

/// 纯函数：把抓到的字幕轨 + 各轨 cue 序列化成扩展可消费的 JSON（A：浏览器扩展→server 桥）。
/// [cuesPerTrack] 与 [tracks] 一一对应。cue 为空的轨剔除（下载失败不占面板一格）。cue 只
/// 露 `text/startMs/endMs`（与扩展面板 cue 形状对齐）；轨露语言/显示名/ASR/翻译标志，
/// 显示标签与 panel key 由扩展侧组装。
Map<String, dynamic> serializeYoutubeCaptionTracks(
  List<YoutubeCaptionTrack> tracks,
  List<List<AudioCue>> cuesPerTrack,
) {
  final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
  for (int i = 0; i < tracks.length; i++) {
    final List<AudioCue> cues = i < cuesPerTrack.length
        ? cuesPerTrack[i]
        : const <AudioCue>[];
    if (cues.isEmpty) continue;
    final YoutubeCaptionTrack t = tracks[i];
    out.add(<String, dynamic>{
      'languageCode': t.languageCode,
      'languageName': t.languageName,
      'isAutoGenerated': t.isAutoGenerated,
      'isTranslated': t.isTranslated,
      'cues': <Map<String, dynamic>>[
        for (final AudioCue c in cues)
          <String, dynamic>{
            'text': c.text,
            'startMs': c.startMs,
            'endMs': c.endMs,
          },
      ],
    });
  }
  return <String, dynamic>{'tracks': out};
}

/// IO：抓某 YouTube 视频的全部字幕轨 + 各轨 cue，序列化成扩展桥 JSON（A）。track-list-first
/// 拿元数据后**并发**下载各轨 cue（timedtext 文件小，`Future.wait` 省往返）。best-effort：
/// 整体失败或无轨返回 `{tracks:[]}`。[maxTracks] 上限防极端多轨视频拖垮请求。
Future<Map<String, dynamic>> resolveYoutubeCaptionsForExtension(
  String url, {
  String preferLang = 'ja',
  int maxTracks = 8,
}) async {
  final List<YoutubeCaptionTrack> all = await resolveYoutubeCaptionTracks(
    url,
    preferLang: preferLang,
  );
  final List<YoutubeCaptionTrack> tracks = all.length > maxTracks
      ? all.sublist(0, maxTracks)
      : all;
  if (tracks.isEmpty) return <String, dynamic>{'tracks': <dynamic>[]};
  final List<List<AudioCue>> cues = await Future.wait(
    tracks.map(
      (YoutubeCaptionTrack t) =>
          resolveYoutubeCaptionCues(t, bookKey: 'yt:ext'),
    ),
  );
  return serializeYoutubeCaptionTracks(tracks, cues);
}

/// A1 多 client 兜底顺序（TODO-1307，借鉴 yt-dlp 多 client 抽流）：**androidVr 首选**——它
/// 签发的直链无需签名解密、libmpv/ffmpeg 用普通浏览器 UA 即可拉取；仅 androidVr 取流失败/
/// 空流时才逐个回落 [android]、[ios]、[tv]（覆盖部分地区限制/年龄门视频）。
/// [ios] 是 `static final` 非 const，故整表用 `final` 而非 `const`。
///
/// BUG-1832：**[android] 必须在链里**。存在一类视频（实测 `D8uACXBAqkE`，播客类长视频）
/// 对 androidVr / tv 返回 `VideoUnplayableException`、对 ios 返回的 4K 直链首流 HEAD 即 403，
/// 三个 client 全挂 → [_getManifestWithClientFallback] 抛 StateError → **视频根本打不开**。
/// 同一视频用 [android] 一次即拿到 muxed 1 + video-only 23 + audio-only 6 条流。
///
/// 旧注释「默认 android/ios 直链实测被 403」在当前 youtube_explode 2.5.3 下**已不成立**：
/// 实测 [android] 签发的 itag137(1080p avc1) / itag251(opus) / itag18(muxed) 三条流，用
/// [kYoutubeStreamReplayUserAgent]（= youtube_explode 铸流所用的同一完整 Chrome UA）发
/// Range 请求全部返回 206 + 真实字节，与 androidVr 基线逐条一致。当年 403 的根因是回放 UA
/// 与铸流 UA 不一致（TODO-1365/BUG-678 已修），不是 client 本身。
///
/// 排在 [ios] 之前：实测 [android] 成功 ~3s，而 [ios] 在取流失败时要等满首流 HEAD 403 探测
/// （实测 16s）——把更可靠且更快的 client 提前，缩短兜底链的实际等待。
///
/// BUG-2526：**[kYoutubeVisionOsClient] 必须在链首**。2026-09 实测 youtube_explode 2.5.3
/// 自带的 client 里只剩 [android] 还能签流（androidVr / tv / webCreator /
/// tvSimplyEmbedded 一律 unplayable，ios 首流探测挂满超时，mweb 解析崩，safari 无流），
/// 而 YouTube 对**无 PO token** 的 ANDROID client 签发的 DASH 分离流（`c=ANDROID&rqh=1`）
/// 只放**前 ~60 秒**：固定窗口、与 Range 顺序 / 回放 UA / `&range=` query 写法无关，窗口外
/// 一律 403（yt-dlp 原话：「android client https formats require a GVS PO Token … may yield
/// HTTP Error 403」，其 2025.12 版 `-f 251` 下载同样 403）。只有 muxed itag 18（360p）不受限。
/// 表现：1:30 的 OP/ED 花絮，opus 音频总长 1.4MB < [YoutubeRangeRelay] 一块 2MiB，首块就越
/// 窗 403 → libmpv `Can not open external file` → **无声**；长视频则播到 ~60s 断流。
/// yt-dlp 2026.08.19 的解法是 `visionos` client（`_DEFAULT_JSLESS_CLIENTS`，
/// `REQUIRE_JS_PLAYER: False`、无 PO token 策略）：同一出口实测其 itag137/251 尾部 Range
/// 206、`bytes=0-` 开放区间整文件 206、越 EOF 的首块被裁成 206，两种回放 UA 皆可，manifest
/// 3~7s、URL 无 `n`/签名需解密。故把它放到链首，其余 client 原样保留作兜底。
final List<yt.YoutubeApiClient> kYoutubeManifestClientFallback =
    <yt.YoutubeApiClient>[
      kYoutubeVisionOsClient,
      yt.YoutubeApiClient.androidVr,
      yt.YoutubeApiClient.android,
      yt.YoutubeApiClient.ios,
      yt.YoutubeApiClient.tv,
    ];

/// visionOS client 的 innertube context `client.userAgent`（BUG-2526）。youtube_explode 用它
/// 发 player 请求（[yt.YoutubeApiClient] 的 `userAgent` 字段由其 `VideoController` 读作
/// 请求 UA）；回放侧**不用它**——googlevideo 对该 client 的流不校验 UA（Chrome UA 与本 UA
/// 实测均 206），回放沿用 [kYoutubeStreamReplayUserAgent] 让五端 libmpv/ffmpeg 零改动。
const String kYoutubeVisionOsUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
    '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';

/// BUG-2526：yt-dlp 2026.08.19 `INNERTUBE_CLIENTS['visionos']` 的逐字搬运
/// （`yt_dlp/extractor/youtube/_base.py`，`INNERTUBE_CONTEXT_CLIENT_NAME` 101）。
/// youtube_explode 2.5.3 没有内置它，故本仓自持一份；字段与上游一致是它不被 YouTube 判
/// 「Sign in to confirm you're not a bot」的前提，守卫见
/// `fushi/test/media/video/youtube_client_fallback_test.dart`。`hl` 是 youtube_explode 其它
/// 内置 client 都带的字段（yt-dlp 亦在 `build_innertube_clients` 里 setdefault 'en'）。
///
/// 它的 player 请求必须带 **visitor 身份**，裸 innertube 请求实测被判 bot。本常量只是模板：
/// 取流时由 [youtubeClientWithVisitorData] 派生出带 `sw.js_data` visitorData 的副本再发
/// （见 [kYoutubeVisitorIdentityClients]）。BUG-2946 前身份来自 watch page，那一步是整条
/// 兜底链的单点。
const yt.YoutubeApiClient kYoutubeVisionOsClient = yt.YoutubeApiClient(
  <String, dynamic>{
    'context': <String, dynamic>{
      'client': <String, dynamic>{
        'clientName': 'VISIONOS',
        'clientVersion': '1.02',
        'deviceMake': 'Apple',
        'deviceModel': 'RealityDevice17,1',
        'userAgent': kYoutubeVisionOsUserAgent,
        'osName': 'visionOS',
        'osVersion': '26.5.23O471',
        'hl': 'en',
      },
    },
  },
  'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
);

/// BUG-2946：player 请求要先带上 visitor 身份才不被判 bot 的 client（按引用相等）。
///
/// 旧实现让**每个** client 都走 youtube_explode 的 `requireWatchPage: true`：先拉一次
/// watch page HTML，页面里缺 `og:url` 就在发任何 player 请求之前抛
/// `VideoUnavailableException`（「Video 'xxx' is unavailable」）。YouTube 会间歇对某个出口
/// 下发降级 watch page（有播放器壳、无 `og:url`），于是 5 个 client 全部死在同一张页面上，
/// 公开视频被报成「不存在 / 私有 / 已删除」（实测 `N2uQWfV6Jr4`，3 分钟后同一出口恢复正常）。
/// 而 watch page 在这条链里唯一的用处就是给 visionOS 提供 visitor 身份：其余 client 不拉
/// 它结果逐个相同（android 出流、androidVr/tv unplayable、ios 首流 403）。所以链上一律不拉
/// watch page，身份改由 [fetchYoutubeVisitorData] 单独取、只注入这里列出的 client。
final Set<yt.YoutubeApiClient> kYoutubeVisitorIdentityClients =
    <yt.YoutubeApiClient>{kYoutubeVisionOsClient};

/// youtube_explode 给 IOS client 取 visitorData 用的同一个端点（`VideoController`
/// `_extractVisitorData`）；它是 JSON，不经 watch page 的 HTML 结构判定。
const String kYoutubeVisitorDataUrl = 'https://www.youtube.com/sw.js_data';

/// 纯函数：从 `sw.js_data` 响应体取 visitorData（`)]}'` XSSI 前缀 + JSON，路径
/// `[0][2][0][0][13]`，与 youtube_explode 同口径）。结构不符抛 [FormatException]，
/// 由调用方当作「这个 client 失败」记下并试下一个。
String parseYoutubeVisitorData(String body) {
  final String json = body.startsWith(")]}'") ? body.substring(4) : body;
  Object? node = jsonDecode(json);
  for (final int index in const <int>[0, 2, 0, 0, 13]) {
    if (node is! List<dynamic> || index >= node.length) {
      throw const FormatException('sw.js_data: unexpected shape');
    }
    node = node[index];
  }
  if (node is! String || node.isEmpty) {
    throw const FormatException('sw.js_data: visitorData missing');
  }
  return node;
}

/// IO：取一次 visitorData（UA 用 [userAgent]，与随后 player 请求的 client UA 一致）。
Future<String> fetchYoutubeVisitorData(
  yt.YoutubeHttpClient http, {
  String userAgent = kYoutubeVisionOsUserAgent,
}) async => parseYoutubeVisitorData(
  await http.getString(
    kYoutubeVisitorDataUrl,
    headers: <String, String>{'User-Agent': userAgent},
  ),
);

/// 纯函数：派生带 visitor 身份的 client 副本——`context.client.visitorData` + 请求头
/// `X-Goog-Visitor-Id`（与 youtube_explode 带 watch page 时发的两处一致）。[base] 不被修改。
yt.YoutubeApiClient youtubeClientWithVisitorData(
  yt.YoutubeApiClient base,
  String visitorData,
) {
  final Map<String, dynamic> context = Map<String, dynamic>.from(
    base.payload['context'] as Map<String, dynamic>,
  );
  context['client'] = Map<String, dynamic>.from(
    context['client'] as Map<String, dynamic>,
  )..['visitorData'] = visitorData;
  return yt.YoutubeApiClient(
    <String, dynamic>{...base.payload, 'context': context},
    base.apiUrl,
    headers: <String, dynamic>{
      ...base.headers,
      'X-Goog-Visitor-Id': visitorData,
    },
  );
}

/// 一次 client 尝试里最多用几个 visitor 身份。实测约 1/4 的新身份受限，4 个全受限约
/// 0.4%；每个约 1 s，全部落在 [kYoutubePerClientManifestTimeout] 之内。
const int kYoutubeMaxVisitorIdentities = 4;

/// 进程内复用的 visitor 身份（BUG-6377）。
///
/// YouTube 签出的流放不放开整条，由请求带的 visitor 身份决定：实测 24 个新身份 × 2 个
/// 视频 × 3 次，同一身份的结果全部一致，其中 6 个身份签出的流一律只放开头约 60 秒。旧实现
/// 每次解析都抽一个新身份、只抽一次，抽中受限身份就整条链失败。所以取到完整流的身份
/// 留下来给后续解析用，失败的身份丢掉。
class YoutubeVisitorIdentities {
  String? _verified;

  /// 已验证能取到完整流的身份；null = 还没有，需要新取。
  String? get verified => _verified;

  void confirm(String visitorData) => _verified = visitorData;

  /// 丢掉 [visitorData]。并发的另一次解析已换上别的身份时不动它。
  void discard(String visitorData) {
    if (_verified == visitorData) _verified = null;
  }
}

final YoutubeVisitorIdentities _sharedVisitorIdentities =
    YoutubeVisitorIdentities();

/// 单个 manifest client 的取流超时上限（[_getManifestWithClientFallback] 默认值）。
///
/// googlevideo/innertube 偶发 tarpit（限流时连接不完成），没有单 client 上限时首选 client
/// 一挂就要等满外层总超时才轮到兜底 client。实测正常取流 1.6~4.5s，13s 留 ~3x 余量。
const Duration kYoutubePerClientManifestTimeout = Duration(seconds: 13);

/// YouTube 解析的**外层总超时**，由兜底链长度派生：每 client 上限 × 链长 + 3s 余量。
///
/// BUG-1832：旧代码把这个关系写在注释里（「取值需保证三 client 累计 13s × 3 = 39s 不超外层
/// 40s 兜底」），靠人肉维护——加第 4 个 client 时必然失配，而
/// [resolveYoutubeVideoVariants] 的 20s 默认值**当时就已经容不下 3 × 13s = 39s**（画质菜单
/// 在首选 client 慢时必然整体超时）。改成从链长派生后，增删 client 时总预算自动跟随，
/// 这个不变式不再可能悄悄破掉。
final Duration kYoutubeResolveTimeout =
    kYoutubePerClientManifestTimeout * kYoutubeManifestClientFallback.length +
    const Duration(seconds: 3);

/// TODO-1365（BUG-678）：YouTube 分离流的**回放 User-Agent 必须与 youtube_explode 铸造 +
/// 校验该流所用的 UA 完全一致**。[yt.YoutubeApiClient.androidVr] 的 innertube context 不带
/// `userAgent`，故 youtube_explode 全程用 [yt.YoutubeHttpClient.defaultHeaders] 的**完整
/// Chrome UA** 发 innertube player 请求铸出 googlevideo 直链、并对首流做 HEAD 403 探测
/// （youtube_explode `stream_client.getManifest`）。旧代码把回放 UA 硬编码成**残缺**的裸
/// `Mozilla/5.0`（不是任何真实浏览器会发的完整 UA）——googlevideo 的 svpuc 服务端校验对残缺/
/// 可疑 UA 往往不是干脆 403，而是**吊住连接（tarpit）**：libmpv/ffmpeg 的 curl 请求一路挂到
/// `network-timeout`(30s) 超时（video 主流 + audio-add 副音轨都超时打不开，即 TODO-1365 报告的
/// 现象）。改为复用 youtube_explode 的同一完整 UA，令回放请求与铸流会话 UA 一致（yt-dlp 同
/// 原则：以铸流 client 的 UA 回放）。youtube_explode 升级改了默认 UA 时本值**自动跟随**
/// （非 const，运行时取）；守卫见 `test/media/video/youtube_stream_replay_ua_test.dart`。
/// null 兜底：极端情况下 youtube_explode 默认头缺 `user-agent` 时退到内联完整 Chrome UA。
final String kYoutubeStreamReplayUserAgent =
    yt.YoutubeHttpClient.defaultHeaders['user-agent'] ??
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/96.0.4664.18 Safari/537.36';

/// 纯函数：YouTube 分离流的回放 header（TODO-1365）。回放 UA 必须与 youtube_explode 铸流 UA
/// 一致，见 [kYoutubeStreamReplayUserAgent]。播放页据此设 libmpv `http-header-fields`
/// （video 主流经 `Media.httpHeaders`、audio-add 副音轨经全局属性继承）；制卡 ffmpeg 经
/// `-user_agent` 复用同一常量（desktop_audio_clipper）。
Map<String, String> youtubeStreamReplayHeaders() => <String, String>{
  'User-Agent': kYoutubeStreamReplayUserAgent,
};

/// A1（TODO-1307）：按 [ytClients] 顺序**逐个**取 manifest，首个拿到非空流的 client 即
/// 返回。**不合并多 client 流**——youtube_explode 的 [StreamClient.getManifest] 传多个
/// client 时会把各 client 的流全并进一个 manifest（androidVr 流与 ios/tv 直链混在一起），
/// 而 [_pickPlaybackVideoUrl] 只按编码/分辨率挑、不看来源，可能选中 ios/tv 的 403 直链 →
/// 回归。故此处对**单一** client 调 getManifest（其内部已做首流 HEAD 403 探测：403 抛异常
/// = 该 client 失败），androidVr 成功即零回归返回，只有它失败才试下一个。全部失败抛最后异常。
///
/// 提速（用户报「YouTube 加载巨慢」）：每个 client 的 getManifest 加 [perClientTimeout]
/// 上限。googlevideo/innertube 偶发 tarpit（限流时连接不完成），没有单 client 上限时首选
/// androidVr 一旦 tarpit，要等满外层总超时才轮到后面的 client，用户干等到近乎放弃。加
/// 每 client 超时后，某 client 挂住 [perClientTimeout] 即判失败、立刻试下一个兜底 client，
/// 常见「androidVr 慢」场景从「等满总超时」降到「等 ~perClientTimeout 就换」。超时按普通
/// client 失败处理（记异常、试下一个），与 403/无流同路径。
///
/// 「每 client 上限累计不超外层总超时」的不变式现在由 [kYoutubeResolveTimeout] 从链长
/// **派生**保证（BUG-1832），不再靠注释人肉维护。
///
/// BUG-2946：一律 `requireWatchPage: false`，watch page 不再是全链共用的前置步骤；
/// [kYoutubeVisitorIdentityClients] 里的 client 改用 [fetchYoutubeVisitorData] 取到的身份
/// （算进该 client 自己的超时）。全部失败时报错逐 client 列出各自原因。
///
/// BUG-6377：身份优先复用 [identities] 里已验证的；签出的流被拒
/// （[YoutubeStreamRangeRefusedException]）就换一个新身份，至多
/// [kYoutubeMaxVisitorIdentities] 个。复用的身份以其它方式失败（如被判 bot）也换一个新的，不让旧身份拖累新的解析。
///
/// **出口不通时提前停**：连续 [kYoutubeEgressFailureStreakLimit] 个 client 都是
/// [YoutubeProbingHttpClient.egressUnreachableInWindow]（一个响应都没拿到、且有请求死在
/// 连接层）就不再试后面的——出口不通时五个 client 的结局必然相同，此前要等满
/// 13 s × 5 才报错。只认连接层失败，**不认** [TimeoutException]：连上后被拖住是某个
/// client 被限流的常见形态（ios 首流探测在正常网络下就会挂满超时），那种情况必须把
/// 兜底链试完。提前停抛的仍是 [YoutubeManifestException]，带已试 client 的失败列表。
Future<yt.StreamManifest> _getManifestWithClientFallback(
  yt.YoutubeExplode client,
  YoutubeProbingHttpClient http,
  yt.VideoId videoId,
  List<yt.YoutubeApiClient> ytClients, {
  Duration perClientTimeout = kYoutubePerClientManifestTimeout,
  YoutubeVisitorIdentities? identities,
}) async {
  final YoutubeVisitorIdentities pool = identities ?? _sharedVisitorIdentities;

  Future<yt.StreamManifest> fetchAs(yt.YoutubeApiClient api) =>
      client.videos.streamsClient.getManifest(
        videoId,
        ytClients: <yt.YoutubeApiClient>[api],
        requireWatchPage: false,
      );

  Future<yt.StreamManifest> fetchWithIdentity(yt.YoutubeApiClient api) async {
    final int window = http.egressWindow;
    for (int attempt = 1; ; attempt++) {
      final String? reused = pool.verified;
      final String visitorData = reused ?? await fetchYoutubeVisitorData(http);
      try {
        final yt.StreamManifest manifest = await fetchAs(
          youtubeClientWithVisitorData(api, visitorData),
        );
        pool.confirm(visitorData);
        return manifest;
      } catch (e) {
        pool.discard(visitorData);
        final bool identityAtFault =
            e is YoutubeStreamRangeRefusedException ||
            (reused != null &&
                !YoutubeClientFailure(youtubeClientName(api), e).isTransport);
        if (!identityAtFault ||
            attempt >= kYoutubeMaxVisitorIdentities ||
            window != http.egressWindow) {
          rethrow;
        }
      }
    }
  }

  Future<yt.StreamManifest> fetch(yt.YoutubeApiClient api) =>
      kYoutubeVisitorIdentityClients.contains(api)
      ? fetchWithIdentity(api)
      : fetchAs(api);

  final List<YoutubeClientFailure> failures = <YoutubeClientFailure>[];
  int egressFailureStreak = 0;
  for (final yt.YoutubeApiClient api in ytClients) {
    http.beginEgressWindow();
    final String? verifiedBefore = pool.verified;
    try {
      final yt.StreamManifest manifest = await fetch(
        api,
      ).timeout(perClientTimeout);
      if (manifest.streams.isNotEmpty) return manifest;
      failures.add(YoutubeClientFailure(youtubeClientName(api), null));
    } catch (e) {
      // 单 client 失败（403 / 无流 / 限流 / 取身份失败 / 本 client 超时）：记下、试下一个
      // 兜底 client（非致命）。超时（[TimeoutException]）与其它失败同路径，快速切下一个。
      failures.add(YoutubeClientFailure(youtubeClientName(api), e));
      // 复用的身份被拖到超时：[fetchWithIdentity] 还挂着、轮不到它自己丢，这里丢掉，
      // 免得后续每次解析都先等满一次超时。
      if (e is TimeoutException &&
          verifiedBefore != null &&
          kYoutubeVisitorIdentityClients.contains(api)) {
        pool.discard(verifiedBefore);
      }
    }
    egressFailureStreak = http.egressUnreachableInWindow
        ? egressFailureStreak + 1
        : 0;
    if (egressFailureStreak >= kYoutubeEgressFailureStreakLimit) break;
  }
  if (failures.isEmpty) {
    throw StateError('youtube manifest: empty client fallback list');
  }
  throw YoutubeManifestException(videoId.value, failures);
}

/// 兜底链上一个 client 的失败（[error] 为 null = 该 client 回了空流表）。
class YoutubeClientFailure {
  const YoutubeClientFailure(this.client, this.error);

  /// innertube clientName（[youtubeClientName]）。
  final String client;

  /// 原始异常（保留类型，供调用方分型）；null = 无流。
  final Object? error;

  /// 传输层失败：连不上 / 握手失败 / 本 client 超时——请求根本没拿到 YouTube 的回答。
  ///
  /// 典型成因是出口问题（没走代理、DNS 被污染），不是视频不可用。Android 上没接系统
  /// Wi-Fi 代理时每个 client 都是 13 s 超时，旧实现把整串包成 StateError
  /// 「youtube manifest failed …」，被播放页的子串判据误标成「视频不可用」。
  bool get isTransport {
    final Object? e = error;
    return e is TimeoutException ||
        e is SocketException ||
        e is HandshakeException ||
        e is HttpException ||
        e is http.ClientException;
  }

  /// YouTube 明确拒绝播放这个视频本身（需购买 / 不可用 / 已删除），与出口、限流无关。
  bool get isPermanentlyUnavailable {
    final Object? e = error;
    return e is yt.VideoRequiresPurchaseException ||
        e is yt.VideoUnavailableException;
  }

  @override
  String toString() {
    final Object? e = error;
    if (e == null) return '$client: no streams';
    final List<String> lines = e.toString().split('\n');
    // youtube_explode 把 YouTube 给的真实原因放在后面的「Reason: …」行，首行只有 unplayable。
    final String reason = lines
        .skip(1)
        .firstWhere((String l) => l.startsWith('Reason: '), orElse: () => '');
    return '$client: ${e.runtimeType}: ${lines.first}'
        '${reason.isEmpty ? '' : ' $reason'}';
  }

  /// YouTube 要求登录验证「不是机器人」：按出口 / 视频判定，匿名请求换 client、换身份都过不去。
  bool get isBotCheck =>
      error is yt.VideoUnplayableException &&
      error.toString().contains('not a bot');
}

/// 兜底链全部 client 失败。逐 client 保留原始异常（[failures]），toString 逐个列出
/// 「client: 异常类型: 首行」，进错误日志即可看出是出口问题（全是
/// [YoutubeClientFailure.isTransport]）还是 YouTube 拒绝（unplayable / 403 / 判 bot）。
class YoutubeManifestException implements Exception {
  const YoutubeManifestException(this.videoId, this.failures);

  final String videoId;
  final List<YoutubeClientFailure> failures;

  /// 每个 client 都死在传输层（连不上 / 超时）。
  bool get isTransportFailure =>
      failures.isNotEmpty &&
      failures.every((YoutubeClientFailure f) => f.isTransport);

  /// 有 client 被要求登录验证（[YoutubeClientFailure.isBotCheck]）。
  bool get isBotCheck => failures.any((YoutubeClientFailure f) => f.isBotCheck);

  /// 每个 client 都明确回答「这个视频放不了」：需购买（付费电影 / 会员专享）或已删除 /
  /// 私享 / 不可用（EMI05fe8RJ）。同一视频再解析多少次结果都一样，调用方应按永久失败处理。
  /// 混入任一传输层 / 判 bot / 空流表的失败都不算——那些可能换个时间就好了。
  bool get isPermanentlyUnavailable =>
      failures.isNotEmpty &&
      failures.every((YoutubeClientFailure f) => f.isPermanentlyUnavailable);

  @override
  String toString() =>
      'youtube manifest failed for all clients ($videoId): '
      '${failures.join('; ')}';
}

/// 测试入口：用注入的 [http]（如 `MockClient`）离线驱动真实兜底链（BUG-2946 回归测试）。
@visibleForTesting
Future<yt.StreamManifest> getYoutubeManifestWithClientFallback(
  yt.YoutubeHttpClient http,
  String videoId,
  List<yt.YoutubeApiClient> ytClients, {
  Duration perClientTimeout = kYoutubePerClientManifestTimeout,
  YoutubeVisitorIdentities? identities,
}) async {
  // 外面给的是普通 client（测试的 `MockClient` 包装）时套一层探针；记账只看经它发出的请求。
  final YoutubeProbingHttpClient probing = http is YoutubeProbingHttpClient
      ? http
      : YoutubeProbingHttpClient(http);
  final yt.YoutubeExplode client = yt.YoutubeExplode(probing);
  try {
    return await _getManifestWithClientFallback(
      client,
      probing,
      yt.VideoId(videoId),
      ytClients,
      perClientTimeout: perClientTimeout,
      // 不传就用全新的一份：用例之间不共享进程级身份。
      identities: identities ?? YoutubeVisitorIdentities(),
    );
  } finally {
    client.close();
  }
}

/// innertube clientName（日志里区分兜底链各成员；5 个 client 有 4 个 apiUrl 相同）。
String youtubeClientName(yt.YoutubeApiClient api) =>
    ((api.payload['context'] as Map<String, dynamic>?)?['client']
            as Map<String, dynamic>?)?['clientName']
        as String? ??
    api.apiUrl;

/// IO：用 youtube_explode 解析可播放流 URL + 日文字幕（无则空）+ 标题。
///
/// 流优先用 **ANDROID_VR** client 取：它签发的直链无需签名解密、且 libmpv/ffmpeg 用普通
/// 浏览器 UA 即可拉取；它对该视频不可用时按 [kYoutubeManifestClientFallback] 逐个回落
/// （android → ios → tv，BUG-1832），取**最高清
/// video-only + 最高码率 audio-only** 分离流（可达 4K），播放时视频流经 libmpv、音频流经
/// `AudioTrack.uri` 外挂；制卡时 GIF/帧从视频流、音频段从音频流各自 ffmpeg 裁。仅当该视频
/// 无分离流才回落 muxed（≤360p，YouTube 侧限制）。字幕见 [_resolveBestCaptionCues]。
Future<YoutubeResolvedSource> resolveYoutubeSource(
  String url, {
  String preferSubtitleLang = 'ja',
  // 慢网下每个 youtube_explode 请求可达 7~9s。TODO-1307 后播放页走「快解析 gate」
  // （withCaptions=false）：只 getManifest 取流即起播、跳过 videos.get（title 用 book.title）
  // 与字幕（后置异步解析灌 1302 字幕轨），解析从 >25s 降到 ~getManifest。这里仅作 tarpit
  // 兜底：null = [kYoutubeResolveTimeout]（由兜底链长度派生，BUG-1832）。
  Duration? timeout,
  // 制卡 / 快解析 gate 只需流 URL，不需字幕 cue → 传 false 跳过 videos.get + 昂贵的字幕解析，
  // 解析降到 ~getManifest。仅遗留「一次性同步取字幕」的调用方用默认 true。
  bool withCaptions = true,
  // A1 多 client 兜底顺序（默认 [kYoutubeManifestClientFallback]=androidVr→ios→tv）。
  List<yt.YoutubeApiClient>? ytClients,
  // 用户显式画质目标（设置「YouTube 画质」；null=自动=默认策略 [pickPlaybackVideoStream]，
  // 非 null 走 [pickVideoStreamForTargetHeight]，可越过默认 1080p 上限到 1440p/4K）。
  int? playbackTargetHeight,
}) async {
  final YoutubeProbingHttpClient http = createYoutubeHttpClient();
  final yt.YoutubeExplode client = yt.YoutubeExplode(http);
  try {
    // 加超时：YouTube 的 innertube/googlevideo 偶发 tarpit（高频请求被限流时连接不完成），
    // youtube_explode 内部无超时 → 会永久挂住，UI 表现为「点了没反应也没报错」。超时后
    // finally 关 client 取消挂起请求、抛 TimeoutException，让调用方给出明确「解析失败」反馈。
    return await _resolveYoutubeSourceInner(
      client,
      http,
      url,
      preferSubtitleLang,
      withCaptions,
      ytClients ?? kYoutubeManifestClientFallback,
      playbackTargetHeight,
    ).timeout(timeout ?? kYoutubeResolveTimeout);
  } finally {
    client.close();
  }
}

/// 一条 YouTube audio-only 播放流（音乐模块的 YouTube 内置音源起播时取，反馈 0tRY-D2JgG）。
class YoutubeAudioStream {
  const YoutubeAudioStream({
    required this.url,
    required this.httpHeaders,
    this.expiresAt,
    this.codec,
    this.bitrateKbps,
  });

  final String url;

  /// 回放请求头（UA 必须与铸流会话一致，见 [youtubeStreamReplayHeaders]）。
  final Map<String, String> httpHeaders;

  /// 直链过期时刻（epoch 毫秒，取自 googlevideo 地址的 `expire` 参数）；解不出为 null。
  final int? expiresAt;
  final String? codec;
  final int? bitrateKbps;
}

/// 纯函数：googlevideo 直链的过期时刻（`expire` 参数是 epoch 秒）→ epoch 毫秒；没有 / 畸形
/// 返回 null（调用方按「不知道何时过期」处理，播放失败时走既有的原位重取）。
int? youtubeStreamExpiresAtMs(String url) {
  final String? raw = Uri.tryParse(url)?.queryParameters['expire'];
  final int? seconds = raw == null ? null : int.tryParse(raw);
  if (seconds == null || seconds <= 0) return null;
  return seconds * 1000;
}

/// IO：取 [videoId] 原声音轨的最高码率 audio-only 流（音乐播放 / 制卡截音频用）。与视频播放同一条
/// 多 client 兜底链（[_getManifestWithClientFallback]）与出站装配；该视频没有分离音频流时
/// 回落最高码率 muxed（mpv 只取其音轨）。不取标题 / 字幕：音乐侧元数据来自搜索结果。
Future<YoutubeAudioStream> resolveYoutubeAudioStream(
  String videoId, {
  Duration? timeout,
  List<yt.YoutubeApiClient>? ytClients,
}) async {
  final YoutubeProbingHttpClient http = createYoutubeHttpClient();
  final yt.YoutubeExplode client = yt.YoutubeExplode(http);
  try {
    final yt.StreamManifest manifest = await _getManifestWithClientFallback(
      client,
      http,
      yt.VideoId(videoId),
      ytClients ?? kYoutubeManifestClientFallback,
    ).timeout(timeout ?? kYoutubeResolveTimeout);
    final String url;
    final String? codec;
    final int? kbps;
    if (manifest.audioOnly.isNotEmpty) {
      final yt.AudioOnlyStreamInfo a = pickYoutubeAudioStream(
        manifest.audioOnly,
      );
      url = a.url.toString();
      codec = a.audioCodec;
      kbps = a.bitrate.kiloBitsPerSecond.round();
    } else if (manifest.muxed.isNotEmpty) {
      final yt.MuxedStreamInfo m = manifest.muxed.withHighestBitrate();
      url = m.url.toString();
      codec = m.audioCodec;
      kbps = null;
    } else {
      throw StateError('youtube $videoId: no audio stream');
    }
    return YoutubeAudioStream(
      url: url,
      httpHeaders: youtubeStreamReplayHeaders(),
      expiresAt: youtubeStreamExpiresAtMs(url),
      codec: codec,
      bitrateKbps: kbps,
    );
  } finally {
    client.close();
  }
}

/// 从 audio-only 流里取要播的一条：**原声**音轨里码率最高的（播放 / 音乐 / 画质菜单
/// 三处共用）。[streams] 不能为空。
///
/// 多语言配音的视频，每种语言各有一组 audio-only 流。youtube_explode 的
/// `withHighestBitrate()` 只收 `audioIsDefault` 的那组，而那是 YouTube 给**这次请求**
/// 挑的默认语言（随访客身份 / 出口地区变），不等于原声：英文原片会时而回日语自动配音。
/// 访客身份取到能用的就一直复用（[YoutubeVisitorIdentities]），于是一旦回了配音就很难
/// 再变回来。没有任何一组标成默认时，它还会在空列表上取 `.first` 抛错。
///
/// 依次取：标明原声的（[isYoutubeOriginalAudio]）→ YouTube 标默认的 / 没有音轨信息的
/// （单音轨视频）→ 全部。
yt.AudioOnlyStreamInfo pickYoutubeAudioStream(
  Iterable<yt.AudioOnlyStreamInfo> streams,
) {
  final List<yt.AudioOnlyStreamInfo> original = streams
      .where(
        (yt.AudioOnlyStreamInfo s) => isYoutubeOriginalAudio(
          url: s.url,
          trackDisplayName: s.audioTrack?.displayName,
        ),
      )
      .toList();
  final List<yt.AudioOnlyStreamInfo> byDefault = streams
      .where((yt.AudioOnlyStreamInfo s) => s.audioTrack?.audioIsDefault ?? true)
      .toList();
  final Iterable<yt.AudioOnlyStreamInfo> candidates = original.isNotEmpty
      ? original
      : byDefault.isNotEmpty
      ? byDefault
      : streams;
  return candidates.reduce(
    (yt.AudioOnlyStreamInfo best, yt.AudioOnlyStreamInfo s) =>
        s.bitrate.compareTo(best.bitrate) > 0 ? s : best,
  );
}

/// 纯函数：这条音频流是不是视频的原声。
///
/// 先看直链 `xtags` 参数里的 `acont`（`original` / `dubbed` / `dubbed-auto` /
/// `descriptive` …，与界面语言无关）；没有这个标记时看音轨显示名里的 "original"——
/// 兜底链上每个 client 的请求都带 `hl: en`，显示名恒为英文（yt-dlp 认原声用的也是它）。
bool isYoutubeOriginalAudio({
  required Uri url,
  required String? trackDisplayName,
}) {
  const String key = 'acont=';
  for (final String tag in (url.queryParameters['xtags'] ?? '').split(':')) {
    if (tag.startsWith(key)) return tag.substring(key.length) == 'original';
  }
  return trackDisplayName?.toLowerCase().contains('original') ?? false;
}

Future<YoutubeResolvedSource> _resolveYoutubeSourceInner(
  yt.YoutubeExplode client,
  YoutubeProbingHttpClient http,
  String url,
  String preferSubtitleLang,
  bool withCaptions,
  List<yt.YoutubeApiClient> ytClients,
  int? playbackTargetHeight,
) async {
  // 制卡路径（withCaptions=false）直接从 URL 取 VideoId，**跳过 videos.get**（慢网下这一步就
  // ~9s）——制卡不需要标题/元数据，只要 getManifest 的流 URL。播放器路径仍取完整 Video（要标题）。
  final yt.VideoId videoId;
  final String title;
  if (withCaptions) {
    final yt.Video video = await client.videos.get(url);
    videoId = video.id;
    title = video.title;
  } else {
    videoId = yt.VideoId(url);
    title = '';
  }
  // A1（TODO-1307）：androidVr 首选、失败才回落 ios/tv（[_getManifestWithClientFallback]）。
  final yt.StreamManifest manifest = await _getManifestWithClientFallback(
    client,
    http,
    videoId,
    ytClients,
  );
  // 优先「video-only（编码优先 avc1>vp9>av01，≤1080p 最高清）+ 原声最高码率 audio-only」分离流；两者齐备才用，
  // 否则回落 muxed（YouTube 把 muxed 限 ≤360p，故仅作最后兜底）。
  String streamUrl;
  String? audioStreamUrl;
  if (manifest.videoOnly.isNotEmpty && manifest.audioOnly.isNotEmpty) {
    streamUrl = _pickPlaybackVideoUrl(manifest, playbackTargetHeight);
    audioStreamUrl = pickYoutubeAudioStream(manifest.audioOnly).url.toString();
  } else {
    streamUrl = manifest.muxed.withHighestBitrate().url.toString();
    audioStreamUrl = null;
  }
  // 制卡 GIF/帧的低分辨率源：muxed（360p，含音视频、抽 GIF 快）优先，否则最低码率
  // video-only（都远小于 4K 播放流，避免网络抽取超时）。见 [YoutubeResolvedSource.miningVideoUrl]。
  final String? miningVideoUrl = _pickMiningVideoUrl(manifest);
  // muxed 挖矿流自带音轨 → 制卡音频从它抽（audio-only DASH 流 ffmpeg seek 会超时）。
  final bool miningVideoHasAudio = manifest.muxed.isNotEmpty;
  // 画质菜单的各档与起播用的是同一份 manifest：顺手算出挂到结果上（纯内存，不联网），
  // 点开画质菜单时不必再 getManifest 一遍（gap-remote-10）。
  final YoutubeVariantSet variants = youtubeVariantSetFromManifest(
    manifest,
    playbackTargetHeight,
  );
  final String bookKey = 'yt:${videoId.value}';
  // 制卡路径 withCaptions=false → 跳过字幕解析（省 ~19s，避免超时）；播放器路径仍取字幕
  // （A3：人工>ASR·精确语言选轨，[_resolveBestCaptionCues]）。
  final List<AudioCue> cues = withCaptions
      ? await _resolveBestCaptionCues(videoId, bookKey, preferSubtitleLang)
      : const <AudioCue>[];

  return YoutubeResolvedSource(
    streamUrl: streamUrl,
    audioStreamUrl: audioStreamUrl,
    miningVideoUrl: miningVideoUrl,
    miningVideoHasAudio: miningVideoHasAudio,
    title: title,
    httpHeaders: youtubeStreamReplayHeaders(),
    cues: cues,
    variants: variants,
  );
}

/// 编码优先级（数字越小越优先）：avc1/H.264=0 > vp9=1 > av01=2 > 其它=3。
///
/// TODO-1159：H.264（avc1）几乎所有移动/桌面 GPU 都有硬件解码；VP9 次之；AV1（av01）
/// 硬解支持最差，老机/无硬解设备走软解 → libmpv 掉帧抖动（用户原报「YouTube 播放卡顿」）。
/// 同 1080p 下 YouTube 常同时给 avc1/vp9/av01，之前按分辨率取 `.first`（`List.sort` 非稳定）
/// 常落到 vp9/av01 → 软解抖。故显式按编码优先挑。前缀匹配（avc1.640028 / vp09 / av01.0.08M）。
int youtubeVideoCodecPriority(String videoCodec) {
  final String c = videoCodec.toLowerCase();
  if (c.startsWith('avc1') || c.startsWith('avc3') || c.startsWith('h264')) {
    return 0;
  }
  if (c.startsWith('vp9') || c.startsWith('vp09')) return 1;
  if (c.startsWith('av01') || c.startsWith('av1')) return 2;
  return 3;
}

/// 纯函数：从 video-only 候选里挑「最适合流畅播放」的一条（TODO-1159 修卡顿）。
///
/// 选流优先级：
/// 1. **编码优先** avc1(H.264) > vp9 > av01（[youtubeVideoCodecPriority]）——修软解抖的核心；
/// 2. 先按 [maxHeight] cap（默认 1080，保画质不顺带降到 720），再在最优编码里取**分辨率最高**
///    的一条（同编码就近上限）；
/// 3. 同编码同分辨率再优先 **非 throttled**（`isThrottled==false`，正常 ANDROID_VR 都不
///    throttled，纯保险 tiebreak）。
/// 全部 >maxHeight（罕见）时退**最低清**（宁流畅勿卡死）。
///
/// 注意：注入泛型 + 访问器，核心只依赖每条流的 height/codec/throttled 三属性，便于纯函数
/// 单测（免构造重量级 youtube_explode 对象）。返回被选中的原始元素；空列表抛 [StateError]。
T pickPlaybackVideoStream<T>(
  List<T> streams, {
  required int Function(T stream) heightOf,
  required String Function(T stream) codecOf,
  required bool Function(T stream) throttledOf,
  int maxHeight = 1080,
}) {
  if (streams.isEmpty) {
    throw StateError('pickPlaybackVideoStream: empty stream list');
  }
  final List<T> capped = streams
      .where((T s) => heightOf(s) <= maxHeight)
      .toList();
  if (capped.isEmpty) {
    // 全部 >maxHeight：退最低清（宁流畅勿卡死）。
    return (streams.toList()
          ..sort((T a, T b) => heightOf(a).compareTo(heightOf(b))))
        .first;
  }
  capped.sort((T a, T b) {
    final int byCodec = youtubeVideoCodecPriority(
      codecOf(a),
    ).compareTo(youtubeVideoCodecPriority(codecOf(b)));
    if (byCodec != 0) return byCodec;
    final int byHeight = heightOf(b).compareTo(heightOf(a)); // 分辨率降序
    if (byHeight != 0) return byHeight;
    // 非 throttled 优先（throttled=true 排后）。
    return (throttledOf(a) ? 1 : 0).compareTo(throttledOf(b) ? 1 : 0);
  });
  return capped.first;
}

/// 选播放用 video-only 流。[targetHeight] null（自动）= 默认策略：编码优先（avc1>vp9>
/// av01）→ ≤1080p 最高清 → 非 throttled（[pickPlaybackVideoStream]）；非 null = 用户显式
/// 画质目标（[pickVideoStreamForTargetHeight]，画质菜单同语义、可达 1440p/4K）。命中
/// throttled（异常，ANDROID_VR 正常不 throttled）时告警。
String _pickPlaybackVideoUrl(yt.StreamManifest manifest, int? targetHeight) {
  final yt.VideoOnlyStreamInfo chosen = _pickPlaybackVideoStreamInfo(
    manifest,
    targetHeight,
  );
  if (chosen.isThrottled) {
    fushiDebugPrint(
      '[fushi][youtube] 选中的播放流 isThrottled=true（异常，缓冲可能慢）：'
      'codec=${chosen.videoCodec} res=${chosen.videoResolution}',
    );
  }
  return chosen.url.toString();
}

/// 播放选流真身：[targetHeight] null=默认策略 / 非 null=显式画质目标（两纯函数二选一）。
yt.VideoOnlyStreamInfo _pickPlaybackVideoStreamInfo(
  yt.StreamManifest manifest,
  int? targetHeight,
) {
  final List<yt.VideoOnlyStreamInfo> candidates = manifest.videoOnly.toList();
  return targetHeight == null
      ? pickPlaybackVideoStream<yt.VideoOnlyStreamInfo>(
          candidates,
          heightOf: (yt.VideoOnlyStreamInfo s) => s.videoResolution.height,
          codecOf: (yt.VideoOnlyStreamInfo s) => s.videoCodec,
          throttledOf: (yt.VideoOnlyStreamInfo s) => s.isThrottled,
        )
      : pickVideoStreamForTargetHeight<yt.VideoOnlyStreamInfo>(
          candidates,
          heightOf: (yt.VideoOnlyStreamInfo s) => s.videoResolution.height,
          codecOf: (yt.VideoOnlyStreamInfo s) => s.videoCodec,
          throttledOf: (yt.VideoOnlyStreamInfo s) => s.isThrottled,
          targetHeight: targetHeight,
        );
}

/// 纯函数：按用户显式**画质目标**选流 = 画质菜单语义（[dedupeVideoStreamsByHeight] 的
/// 档位阶梯里取 ≤[targetHeight] 的最高档；全部高于目标时退最低档，宁流畅勿卡死）。
///
/// 与 [pickPlaybackVideoStream]（默认策略：编码优先高于分辨率，避软解抖）语义**刻意不同**：
/// 用户在设置里显式选了目标画质（如 1440p/4K —— YouTube 高于 1080p 只有 vp9/av01），意图
/// 是「要这个分辨率」，编码优先若仍压在分辨率之上，这个设置就永远到不了 1440p+，成谎言型
/// 设置。编码偏好在**同一高度内**仍生效（dedupe 每档取 avc1>vp9>av01、非 throttled 优先），
/// 行为与用户手动在画质菜单点 ≤目标 的最高档完全一致。
T pickVideoStreamForTargetHeight<T>(
  List<T> streams, {
  required int Function(T stream) heightOf,
  required String Function(T stream) codecOf,
  required bool Function(T stream) throttledOf,
  required int targetHeight,
}) {
  final List<T> deduped = dedupeVideoStreamsByHeight<T>(
    streams,
    heightOf: heightOf,
    codecOf: codecOf,
    throttledOf: throttledOf,
  );
  if (deduped.isEmpty) {
    throw StateError('pickVideoStreamForTargetHeight: empty stream list');
  }
  for (final T s in deduped) {
    if (heightOf(s) <= targetHeight) return s; // 降序阶梯首个 ≤ 目标。
  }
  return deduped.last; // 全部高于目标：退最低档。
}

/// 纯函数（泛型，可单测）：把 video-only 候选**去重成每个高度一条**（编码最优：avc1>vp9>
/// av01，同编码非 throttled 优先），按高度**降序**返回被选中的原始元素。供 YouTube 画质
/// 选择器列档——同一分辨率 YouTube 常同时给 avc1/vp9/av01 多条，画质菜单只需一条/档。
/// 注入 height/codec/throttled 访问器，核心只依赖三属性，免构造重量级 youtube_explode 对象。
List<T> dedupeVideoStreamsByHeight<T>(
  List<T> streams, {
  required int Function(T stream) heightOf,
  required String Function(T stream) codecOf,
  required bool Function(T stream) throttledOf,
}) {
  final Map<int, T> best = <int, T>{};
  for (final T s in streams) {
    final int h = heightOf(s);
    final T? cur = best[h];
    if (cur == null) {
      best[h] = s;
      continue;
    }
    final int byCodec = youtubeVideoCodecPriority(
      codecOf(s),
    ).compareTo(youtubeVideoCodecPriority(codecOf(cur)));
    if (byCodec < 0) {
      best[h] = s; // 更优编码。
    } else if (byCodec == 0 && !throttledOf(s) && throttledOf(cur)) {
      best[h] = s; // 同编码：非 throttled 胜出。
    }
  }
  final List<int> heights = best.keys.toList()
    ..sort((int a, int b) => b.compareTo(a)); // 高→低。
  return <T>[for (final int h in heights) best[h] as T];
}

/// IO：为播放页画质选择器**懒解析** YouTube 各档 video-only 流（用户报「YouTube 没法调
/// 画质」）。用户点开画质菜单时才调（一次 getManifest），返回 [YoutubeVariantSet]：各档
/// video-only 流（去重按高度降序）+ 共用 audio-only 流（切档保持同一音轨）+ 防盗链 header
/// + 「自动/默认最佳」档下标（与 [resolveYoutubeSource] 初始选择同逻辑）。无分离流（仅
/// muxed）返回空集（播放页据此不显 YouTube 画质档，仍可播）。client 兜底与超时同
/// [resolveYoutubeSource]（androidVr→ios→tv、每 client 有超时）。
Future<YoutubeVariantSet> resolveYoutubeVideoVariants(
  String url, {
  // BUG-1832：旧默认 20s **容不下**兜底链（3 × 13s = 39s 就已超），首选 client 一慢画质
  // 菜单必整体超时。null = [kYoutubeResolveTimeout]（由链长派生，与取流路径同一预算）。
  Duration? timeout,
  List<yt.YoutubeApiClient>? ytClients,
  // 用户显式画质目标（与 [resolveYoutubeSource] 同义）：非 null 时「自动」档下标
  // 对齐 ≤目标 的最高档，与初始播放选择一致。
  int? playbackTargetHeight,
}) async {
  final YoutubeProbingHttpClient http = createYoutubeHttpClient();
  final yt.YoutubeExplode client = yt.YoutubeExplode(http);
  try {
    return await _resolveYoutubeVideoVariantsInner(
      client,
      http,
      url,
      ytClients ?? kYoutubeManifestClientFallback,
      playbackTargetHeight,
    ).timeout(timeout ?? kYoutubeResolveTimeout);
  } finally {
    client.close();
  }
}

Future<YoutubeVariantSet> _resolveYoutubeVideoVariantsInner(
  yt.YoutubeExplode client,
  YoutubeProbingHttpClient http,
  String url,
  List<yt.YoutubeApiClient> ytClients,
  int? playbackTargetHeight,
) async {
  final yt.VideoId videoId = yt.VideoId(url);
  final yt.StreamManifest manifest = await _getManifestWithClientFallback(
    client,
    http,
    videoId,
    ytClients,
  );
  return youtubeVariantSetFromManifest(manifest, playbackTargetHeight);
}

/// 纯函数：从一份 manifest 算画质菜单的各档（[resolveYoutubeVideoVariants] 与起播
/// [resolveYoutubeSource] 共用，后者把结果挂在 [YoutubeResolvedSource.variants] 上）。
YoutubeVariantSet youtubeVariantSetFromManifest(
  yt.StreamManifest manifest,
  int? playbackTargetHeight,
) {
  // 无分离流（仅 muxed ≤360p）：无多档可选，返回空集（播放页回退无 YouTube 画质菜单）。
  if (manifest.videoOnly.isEmpty || manifest.audioOnly.isEmpty) {
    return const YoutubeVariantSet(
      variants: <YoutubeVideoVariant>[],
      audioStreamUrl: null,
      defaultIndex: -1,
    );
  }
  final List<yt.VideoOnlyStreamInfo> deduped =
      dedupeVideoStreamsByHeight<yt.VideoOnlyStreamInfo>(
        manifest.videoOnly.toList(),
        heightOf: (yt.VideoOnlyStreamInfo s) => s.videoResolution.height,
        codecOf: (yt.VideoOnlyStreamInfo s) => s.videoCodec,
        throttledOf: (yt.VideoOnlyStreamInfo s) => s.isThrottled,
      );
  final List<YoutubeVideoVariant> variants = <YoutubeVideoVariant>[
    for (final yt.VideoOnlyStreamInfo s in deduped)
      YoutubeVideoVariant(
        height: s.videoResolution.height,
        width: s.videoResolution.width,
        label: '${s.videoResolution.height}p',
        videoUrl: s.url.toString(),
        codec: s.videoCodec,
      ),
  ];
  // 「自动」档 = 初始播放选择（默认策略 [pickPlaybackVideoStream]：avc1 优先、≤1080p
  // 最高清；有显式画质目标时 [pickVideoStreamForTargetHeight]：≤目标 的最高档），按高度
  // 回找它在去重表里的下标，供画质菜单「自动」项与初始高亮对齐。
  final yt.VideoOnlyStreamInfo chosen = _pickPlaybackVideoStreamInfo(
    manifest,
    playbackTargetHeight,
  );
  int defaultIndex = variants.indexWhere(
    (YoutubeVideoVariant v) => v.height == chosen.videoResolution.height,
  );
  if (defaultIndex < 0) defaultIndex = 0;
  return YoutubeVariantSet(
    variants: variants,
    audioStreamUrl: pickYoutubeAudioStream(manifest.audioOnly).url.toString(),
    defaultIndex: defaultIndex,
  );
}

/// 制卡静帧选流的长边上限：与默认播放策略的 1080p 上限同一档（[pickPlaybackVideoStream]
/// 的 `maxHeight`）。截图档位要求更大（2000px / 原图直通）时也只取到这里——再往上只有
/// vp9 / av01，为一帧去解 4K 不值得。
const int kYoutubeStillMaxLongEdge = 1920;

/// 纯函数：制卡**静帧**该从哪条 video-only 流抽（反馈 V3wN-M6hXm）。
///
/// 制卡低清流（[YoutubeResolvedSource.miningVideoUrl]，最高 360p）是为动图 / 音频的网络
/// 抽取提速选的（BUG-528）；静帧只解一帧，没有那个代价，却一直从同一条流里抽，于是
/// 「图片清晰度」在 YouTube 上不起作用。这里按截图长边上限 [maxLongEdge]
/// （`MiningMediaCompression.screenshotMaxLongEdge`，0 = 原图直通）挑**够用的最低档**；
/// 没有一档够用时取最高档。
///
/// 没有分离流（[variants] 为空 / null）返回 null，调用方照旧用制卡低清流。
String? pickYoutubeStillVideoUrl(
  YoutubeVariantSet? variants, {
  required int maxLongEdge,
}) {
  if (variants == null || variants.isEmpty) return null;
  final int target = maxLongEdge <= 0
      ? kYoutubeStillMaxLongEdge
      : math.min(maxLongEdge, kYoutubeStillMaxLongEdge);
  YoutubeVideoVariant? enough;
  YoutubeVideoVariant largest = variants.variants.first;
  for (final YoutubeVideoVariant v in variants.variants) {
    if (v.longEdge > largest.longEdge) largest = v;
    if (v.longEdge < target) continue;
    if (enough == null || v.longEdge < enough.longEdge) enough = v;
  }
  return (enough ?? largest).videoUrl;
}

/// 选制卡 GIF/帧的低分辨率视频源：优先 muxed（360p，抽 GIF 实测 ~1.4s），否则最低码率
/// video-only（144p 级，实测 ~1.3s）。都远小于 4K 播放流，避免 ffmpeg 网络抽取超时。
/// 无任何流时返回 null（引擎回落到播放流→当前解码帧截图）。
String? _pickMiningVideoUrl(yt.StreamManifest manifest) {
  if (manifest.muxed.isNotEmpty) {
    return manifest.muxed.withHighestBitrate().url.toString();
  }
  if (manifest.videoOnly.isNotEmpty) {
    final List<yt.VideoOnlyStreamInfo> sorted = manifest.videoOnly.toList()
      ..sort(
        (yt.VideoOnlyStreamInfo a, yt.VideoOnlyStreamInfo b) =>
            a.bitrate.compareTo(b.bitrate),
      );
    return sorted.first.url.toString();
  }
  return null;
}

/// 一条 YouTube 字幕轨的**元数据**（不含 cue 正文），TODO-1302 track-list-first 模型的核心
/// 数据结构：起播后一次 [resolveYoutubeCaptionTracks]（单次 getPlayerResponse）即拿到全部轨
/// 的语言/名称/是否 ASR + timedtext [baseUrl]，立刻填字幕轨选择器；用户选中某轨才
/// [resolveYoutubeCaptionCues] 懒下载那一轨的 cue → overlay。**列表出现不再取决于一次 cue
/// 解析成败**（修「快加载 withCaptions:false 后字幕整个消失」的回归）。
///
/// [translateToCode] 非空 = autoTranslate 变体（TODO-1314 A3）：以本轨 [baseUrl] 为源、经
/// YouTube timedtext `&tlang=` 机翻成 [translateToCode]（母语对照）。原始轨该字段为 null。
@immutable
class YoutubeCaptionTrack {
  const YoutubeCaptionTrack({
    required this.baseUrl,
    required this.languageCode,
    required this.languageName,
    required this.isAutoGenerated,
    this.translateToCode,
  });

  /// timedtext baseUrl（不含 fmt/tlang 查询参数——下载时才补 `fmt=json3` [+ `tlang=`]）。
  final String baseUrl;

  /// 轨语言码（YouTube 原样：`ja` / `en` / `en-US` / `zh-Hans` 等）。
  final String languageCode;

  /// 轨显示名（YouTube 侧本地化的 `name.simpleText`，ASR 轨常已含「(auto-generated)」等标注）。
  final String languageName;

  /// 是否自动生成（ASR）。A3：默认选轨与排序时人工轨优先于 ASR。
  final bool isAutoGenerated;

  /// 非 null = 机翻目标语言码（autoTranslate 变体，母语对照）。
  final String? translateToCode;

  bool get isTranslated => translateToCode != null;

  /// 稳定 key：字幕轨选择器高亮判定 + `_currentSubtitleSource` 编码 + per-track cue 缓存键。
  /// 形如 `youtube:captions:ja:human` / `youtube:captions:ja:asr` /
  /// `youtube:captions:ja:human:tl=zh`。同一视频内唯一（源语言+人工/ASR+翻译目标共同区分）。
  String get trackKey =>
      'youtube:captions:$languageCode:'
      '${isAutoGenerated ? 'asr' : 'human'}'
      '${translateToCode != null ? ':tl=$translateToCode' : ''}';

  /// timedtext 下载 URL：补 `fmt=json3`（字幕原文、无实体转义，与浏览器扩展同一格式；
  /// YouTube 不照办时回的 XML 由 [parseYoutubeTimedTextToCues] 按内容回退解析）+
  /// 翻译变体再补 `tlang=`（YouTube 机翻）。
  String get cueDownloadUrl {
    final Uri raw = Uri.parse(baseUrl);
    return raw
        .replace(
          queryParameters: <String, String>{
            ...raw.queryParameters,
            'fmt': 'json3',
            if (translateToCode != null) 'tlang': translateToCode!,
          },
        )
        .toString();
  }

  /// 派生一条以本轨为源、翻成 [code] 的 autoTranslate 变体。
  YoutubeCaptionTrack translatedTo(String code) => YoutubeCaptionTrack(
    baseUrl: baseUrl,
    languageCode: languageCode,
    languageName: languageName,
    isAutoGenerated: isAutoGenerated,
    translateToCode: code,
  );
}

/// 语言主码 → 母语写法显示名（BUG-1289）。表外回退原码大写，见 [youtubeCaptionLanguageLabel]。
///
/// 各语言用其母语写法（`日本語` / `English` / `Español`），与 app 界面语言无关，故不走
/// i18n——与 jimaku_client.dart 的 `jimakuLanguageLabel` 同款取舍，但覆盖面按 YouTube 字幕轨的真实语言分布铺开
/// （jimaku 只需 ja/zh/en/ko 四种，那张表不够用，且分属不同域，不跨域复用）。
const Map<String, String> _kYoutubeCaptionLanguageNames = <String, String>{
  'ja': '日本語',
  'en': 'English',
  'zh': '中文',
  'ko': '한국어',
  'es': 'Español',
  'pt': 'Português',
  'fr': 'Français',
  'de': 'Deutsch',
  'it': 'Italiano',
  'ru': 'Русский',
  'ar': 'العربية',
  'hi': 'हिन्दी',
  'th': 'ไทย',
  'vi': 'Tiếng Việt',
  'id': 'Bahasa Indonesia',
  'ms': 'Bahasa Melayu',
  'tr': 'Türkçe',
  'nl': 'Nederlands',
  'pl': 'Polski',
  'uk': 'Українська',
  'sv': 'Svenska',
  'fil': 'Filipino',
};

/// 纯函数：一条字幕轨的**语言显示名**（BUG-1289）。
///
/// 根因背景：app 的字幕轨表走 ANDROID_VR innertube player response（见 [_fetchCaptionTracks]，
/// web 端 timedtext 已被 proof-of-origin 拦死，只剩这条路）。**该 client 的 player response
/// 不带 `name.simpleText`**——实测 `dQw4w9WgXcQ` 6 条轨的 `languageName` 全是 null，于是
/// [YoutubeCaptionTrack.languageName] 一律退化成裸语言码，字幕轨选择器列出的是
/// `en` / `ja` / `es-419` 这种机器码而非人话。故显示名不能直接读 [YoutubeCaptionTrack.languageName]。
///
/// 策略（保留未来自愈）：YouTube **真给了**本地化名（非空且不等于语言码）就优先用它——哪天
/// androidVr 开始回 `name.simpleText`，或换了带名字的 client，本函数自动受益、无需再改；
/// 否则按语言主码查 [_kYoutubeCaptionLanguageNames]，地区子码原样括注（`pt-BR` →
/// `Português (BR)`，`es-419` → `Español (419)`），表外回退原码大写（`gsw-CH` → `GSW (CH)`）。
String youtubeCaptionLanguageLabel(YoutubeCaptionTrack track) {
  final String name = track.languageName.trim();
  final String code = track.languageCode.trim();
  if (name.isNotEmpty && name.toLowerCase() != code.toLowerCase()) return name;
  if (code.isEmpty) return '';
  final int dash = code.indexOf('-');
  final String primary = (dash < 0 ? code : code.substring(0, dash));
  final String region = dash < 0 ? '' : code.substring(dash + 1);
  final String base =
      _kYoutubeCaptionLanguageNames[primary.toLowerCase()] ??
      primary.toUpperCase();
  return region.isEmpty ? base : '$base (${region.toUpperCase()})';
}

/// 纯函数：一条字幕轨在**字幕轨选择器里的最终显示标签**（BUG-1289）。
///
/// 不变式：**同一视频内 trackKey 不同的两条轨，标签必须不同**——否则用户在列表里看到两行
/// 一模一样的文字，无从选择（原 bug 正是同语言的人工轨与 ASR 轨都显示成裸 `en`）。轨的身份
/// 由「语言 + 人工/ASR + 翻译目标」三者共同决定（见 [YoutubeCaptionTrack.trackKey]），故标签
/// 也必须把这三者都体现出来。
///
/// i18n 文案由调用方注入（[translated] / [autoGenerated] 各接收已算好的语言名），使本函数
/// 保持纯函数、可离线单测，同时数据层不反向依赖 UI 的 i18n。
String youtubeCaptionTrackLabel(
  YoutubeCaptionTrack track, {
  required String Function(String lang) translated,
  required String Function(String lang) autoGenerated,
}) {
  final String lang = youtubeCaptionLanguageLabel(track);
  if (track.isTranslated) return translated(lang);
  if (track.isAutoGenerated) return autoGenerated(lang);
  return lang;
}

/// 纯函数：语言码是否匹配 [prefer]（精确或带地区后缀，`ja` 匹配 `ja` / `ja-JP`）。A3 精确语言。
bool captionLanguageMatches(String code, String prefer) {
  final String c = code.toLowerCase();
  final String p = prefer.toLowerCase();
  return c == p || c.startsWith('$p-');
}

/// 纯函数（可单测）：字幕轨排序——A3 精确目标语言优先、同权重人工优先于 ASR、翻译变体排末。
/// 稳定排序（同权重保持输入相对顺序，靠下标 tiebreak——`List.sort` 本身非稳定）。
/// 权重（越小越前）：精确语言人工=0 / 精确语言 ASR=1 / 其它语言人工=2 / 其它语言 ASR=3 /
/// 任何翻译变体=4。
List<YoutubeCaptionTrack> orderYoutubeCaptionTracks(
  List<YoutubeCaptionTrack> tracks, {
  required String preferLang,
}) {
  // 目标语言按字幕域同一判据比（`subtitle_language_target.dart`）：`zh-Hant` 的视频
  // 认 `zh-TW` / `zh-Hant` 轨、不认 `zh-Hans`；只写了基础码时与旧行为一致。
  final SubtitleLanguageTarget? target = SubtitleLanguageTarget.parse(
    preferLang,
  );
  int rankOf(YoutubeCaptionTrack t) {
    if (t.isTranslated) return 4;
    final bool exact = target == null
        ? captionLanguageMatches(t.languageCode, preferLang)
        : matchSubtitleTarget(target, languageTag: t.languageCode) ==
              SubtitleTargetMatch.exact;
    if (exact) return t.isAutoGenerated ? 1 : 0;
    return t.isAutoGenerated ? 3 : 2;
  }

  final List<({YoutubeCaptionTrack track, int rank, int index})> decorated =
      <({YoutubeCaptionTrack track, int rank, int index})>[
        for (int i = 0; i < tracks.length; i++)
          (track: tracks[i], rank: rankOf(tracks[i]), index: i),
      ];
  decorated.sort((a, b) {
    final int byRank = a.rank.compareTo(b.rank);
    return byRank != 0 ? byRank : a.index.compareTo(b.index);
  });
  return <YoutubeCaptionTrack>[for (final d in decorated) d.track];
}

/// 纯函数（可单测）：默认选轨（A3 人工>ASR·精确语言）。= [orderYoutubeCaptionTracks] 后
/// **首个非翻译轨**（翻译变体仅作可选母语对照，不做默认自动应用）。空表返回 null。
YoutubeCaptionTrack? pickBestYoutubeCaptionTrack(
  List<YoutubeCaptionTrack> tracks, {
  required String preferLang,
}) {
  if (tracks.isEmpty) return null;
  final List<YoutubeCaptionTrack> ordered = orderYoutubeCaptionTracks(
    tracks,
    preferLang: preferLang,
  );
  for (final YoutubeCaptionTrack t in ordered) {
    if (!t.isTranslated) return t;
  }
  return ordered.first;
}

/// 纯函数：给已排序轨表按需追加**一条** autoTranslate（母语对照）变体（TODO-1314 A3）。
/// 源 = 首个非翻译轨（通常目标学习语言人工轨）。以下情形不追加（无意义）：无 [translateTo]、
/// 空表、源轨语言即母语、或已存在母语原始轨。
List<YoutubeCaptionTrack> withAutoTranslateVariant(
  List<YoutubeCaptionTrack> ordered, {
  required String? translateTo,
}) {
  if (translateTo == null || translateTo.isEmpty || ordered.isEmpty) {
    return ordered;
  }
  YoutubeCaptionTrack? source;
  for (final YoutubeCaptionTrack t in ordered) {
    if (!t.isTranslated) {
      source = t;
      break;
    }
  }
  if (source == null) return ordered;
  if (captionLanguageMatches(source.languageCode, translateTo)) return ordered;
  final bool hasNativeOriginal = ordered.any(
    (YoutubeCaptionTrack t) =>
        !t.isTranslated && captionLanguageMatches(t.languageCode, translateTo),
  );
  if (hasNativeOriginal) return ordered;
  return <YoutubeCaptionTrack>[...ordered, source.translatedTo(translateTo)];
}

/// IO：一次 getPlayerResponse(androidVr) 取全部字幕轨元数据（track-list-first，TODO-1302）。
/// 不下载 cue 正文——[YoutubeCaptionTrack.baseUrl] 已在 player response 里，选中轨才
/// [resolveYoutubeCaptionCues] 懒下载。best-effort：任何失败（含 URL 解析不出 videoId）返回空
/// 表（字幕轨选择器无 YouTube 行，视频照播）。
///
/// [preferLang]：目标学习语言（排序 + 默认选轨用）。[autoTranslateTo] 非空且与已有轨语言不同
/// → 追加一条 autoTranslate（母语对照）变体（[withAutoTranslateVariant]）。
Future<List<YoutubeCaptionTrack>> resolveYoutubeCaptionTracks(
  String url, {
  String preferLang = 'ja',
  String? autoTranslateTo,
}) async {
  final yt.VideoId videoId;
  try {
    videoId = yt.VideoId(url);
  } catch (_) {
    return const <YoutubeCaptionTrack>[];
  }
  final List<YoutubeCaptionTrack> raw = await _fetchCaptionTracks(videoId);
  final List<YoutubeCaptionTrack> ordered = orderYoutubeCaptionTracks(
    raw,
    preferLang: preferLang,
  );
  return withAutoTranslateVariant(ordered, translateTo: autoTranslateTo);
}

/// IO：懒下载**单条**字幕轨的 cue（track-list-first 的 on-select，TODO-1302）。选中轨才调，
/// 下载 [YoutubeCaptionTrack.cueDownloadUrl]（fmt=json3 [+ tlang]）→ [parseYoutubeTimedTextToCues]。
/// best-effort：失败返回空 cue（视频照播、字幕轨行仍在可重试）。
///
/// [timeout]：整次下载的上限。此前没有——连上后被 tarpit 时这个 Future 永不完成，选中
/// 的字幕轨一直停在「加载中」。超时与其它失败同路径（空 cue，可重选重试），`finally` 关
/// client 取消挂起的请求。[httpClient] 仅供测试注入。
Future<List<AudioCue>> resolveYoutubeCaptionCues(
  YoutubeCaptionTrack track, {
  required String bookKey,
  Duration timeout = kYoutubePerClientManifestTimeout,
  @visibleForTesting yt.YoutubeHttpClient? httpClient,
}) async {
  final yt.YoutubeHttpClient http = httpClient ?? createYoutubeHttpClient();
  try {
    final String body = await http
        .getString(track.cueDownloadUrl)
        .timeout(timeout);
    return finishYoutubeCaptionCues(
      parseYoutubeTimedTextToCues(content: body, bookKey: bookKey),
      isAutoGenerated: track.isAutoGenerated,
    );
  } catch (_) {
    return const <AudioCue>[];
  } finally {
    http.close();
  }
}

/// IO：从 innertube player response 取字幕轨元数据表（公开 API 的 web 字幕 URL 已失效，见
/// 文件头注释）。best-effort：整体失败返回空表；**单轨字段缺失（vssId/name null）跳过该轨、
/// 不连坐整表**（防一条坏轨令字幕轨选择器全空 = 回归）。
///
/// TODO-1307（A2）：只做 getPlayerResponse，不再先取 WatchPage——实测不带 watchPage 即返回
/// 全部字幕轨（含 ja）且省一次往返（见文件头）。
///
/// BUG-1832：**按 [kYoutubeManifestClientFallback] 逐个 client 试，首个拿到非空轨表的即用**，
/// 不再硬编码 androidVr。根因与取流侧同一个：单一 client 对某些视频不返回数据。实测
/// `D8uACXBAqkE` 的 androidVr player response `closedCaptionTrack` **恒为 0 条**（该视频对
/// androidVr 本就 unplayable），而 [yt.YoutubeApiClient.android] / [yt.YoutubeApiClient.ios]
/// 都返回完整 7 条（含 2 条 ja）——旧代码把它当成「这个视频没字幕」，日语学习的核心功能静默
/// 消失。tv client 实测对任何视频都返回 0 轨（它排在链尾，恒空不影响判据）。
///
/// 判据是「非空即返回」：真没字幕的视频会走完全链（4 次往返、实测各 ~0.5s），但字幕是
/// TODO-1302 的**后置异步**解析，不在起播关键路径上，这点代价换回「有字幕的视频不再被误判
/// 成没有」。
///
/// BUG-2526：字幕链用 [kYoutubeCaptionClientFallback]（= 取流链去掉 visionos），不是同一份
/// 列表。visionos 的 player 请求**必须带 watch page 的 visitor cookie**，而本函数按 A2 刻意
/// 不取 WatchPage——裸请求必被判「Sign in to confirm you're not a bot」，轨表恒空，放在链首
/// 只是每次字幕解析白付一次往返再退到 androidVr/android。取流侧的正确性不该把字幕侧的延迟
/// 绑进来。
Future<List<YoutubeCaptionTrack>> _fetchCaptionTracks(yt.VideoId id) =>
    fetchFirstNonEmptyByClient<YoutubeCaptionTrack>(
      kYoutubeCaptionClientFallback,
      (yt.YoutubeApiClient api) => _fetchCaptionTracksWithClient(id, api),
    );

/// 字幕轨表的 client 兜底链（BUG-2526）：[kYoutubeManifestClientFallback] 去掉
/// [kYoutubeVisionOsClient]——见 [_fetchCaptionTracks]。派生而非另抄一份，取流链增删
/// client 时自动跟随。
final List<yt.YoutubeApiClient> kYoutubeCaptionClientFallback =
    kYoutubeManifestClientFallback
        .where((yt.YoutubeApiClient c) => !identical(c, kYoutubeVisionOsClient))
        .toList(growable: false);

/// 纯编排（IO 全部由 [fetch] 注入）：按 [clients] 顺序逐个调 [fetch]，**首个返回非空列表**
/// 的结果即用并**立刻停止**（不再调用后续 client）；全部为空返回空表。
///
/// BUG-1832 的通用形状：YouTube 的每个 innertube client 对**同一个视频**给出的数据并不一致
/// （实测 `D8uACXBAqkE` 的字幕轨表 androidVr=0 条、android=7 条），钉死单一 client 就会把
/// 「这个 client 没数据」误读成「这个视频没数据」。抽成注入式纯编排是为了能真单测「空→试下
/// 一个、非空→短路」这两条行为，而不是靠扫源码字符串。
Future<List<T>> fetchFirstNonEmptyByClient<T>(
  List<yt.YoutubeApiClient> clients,
  Future<List<T>> Function(yt.YoutubeApiClient client) fetch,
) async {
  for (final yt.YoutubeApiClient api in clients) {
    final List<T> got = await fetch(api);
    if (got.isNotEmpty) return got;
  }
  return <T>[];
}

/// IO：用**单个** [api] client 取一次字幕轨表（[_fetchCaptionTracks] 的每步）。
/// best-effort：该 client 失败/无轨返回空表，由调用方决定是否试下一个。
///
/// [timeout]：与取流同一个单 client 上限。此前没有——某个 client 连上后被 tarpit 时
/// 整条字幕链挂死在它身上，后面本来能出轨表的 client 永远轮不到，字幕轨列表永远不出现。
/// 超时**返回空表**（不抛），[fetchFirstNonEmptyByClient] 照常试下一个。
Future<List<YoutubeCaptionTrack>> _fetchCaptionTracksWithClient(
  yt.VideoId id,
  yt.YoutubeApiClient api, {
  Duration timeout = kYoutubePerClientManifestTimeout,
  yt.YoutubeHttpClient? httpClient,
}) async {
  final yt.YoutubeHttpClient http = httpClient ?? createYoutubeHttpClient();
  try {
    final PlayerResponse response = await VideoController(
      http,
    ).getPlayerResponse(id, api).timeout(timeout);
    final List<YoutubeCaptionTrack> out = <YoutubeCaptionTrack>[];
    for (final ClosedCaptionTrack t in response.closedCaptionTrack) {
      try {
        out.add(
          YoutubeCaptionTrack(
            baseUrl: t.url,
            languageCode: t.languageCode,
            languageName: t.languageName ?? t.languageCode,
            isAutoGenerated: t.autoGenerated,
          ),
        );
      } catch (_) {
        // 单轨字段缺失：跳过（不让一条坏轨令整个字幕轨选择器落空）。
      }
    }
    return out;
  } catch (_) {
    // 字幕是可选增强：其失败绝不能冒泡到 resolveYoutubeSource 阻断播放。
    return const <YoutubeCaptionTrack>[];
  } finally {
    http.close();
  }
}

/// 测试入口：用注入的 [httpClient] 离线驱动单 client 取字幕轨表（超时 → 空表）。
@visibleForTesting
Future<List<YoutubeCaptionTrack>> fetchYoutubeCaptionTracksWithClient(
  String videoId,
  yt.YoutubeApiClient api, {
  required yt.YoutubeHttpClient httpClient,
  Duration timeout = kYoutubePerClientManifestTimeout,
}) => _fetchCaptionTracksWithClient(
  yt.VideoId(videoId),
  api,
  timeout: timeout,
  httpClient: httpClient,
);

/// IO：一次性同步取「最佳单轨」cue（A3 人工>ASR·精确语言选轨；遗留 `withCaptions:true` 同步
/// 路径用）。track-list-first 的应用内播放器改走 [resolveYoutubeCaptionTracks] +
/// [resolveYoutubeCaptionCues] 懒加载，不再走此入口。best-effort：任何失败返回空 cue。
Future<List<AudioCue>> resolveYoutubeCaptions(
  String url, {
  String preferSubtitleLang = 'ja',
}) async {
  final yt.VideoId videoId;
  try {
    videoId = yt.VideoId(url);
  } catch (_) {
    return const <AudioCue>[];
  }
  return _resolveBestCaptionCues(
    videoId,
    'yt:${videoId.value}',
    preferSubtitleLang,
  );
}

/// IO：取「最佳单轨」cue（A3 人工>ASR·精确语言，[pickBestYoutubeCaptionTrack]）：
/// [_fetchCaptionTracks] → 选最佳 → [resolveYoutubeCaptionCues] 懒下载那一轨。无字幕轨返回
/// 空 cue。供 `withCaptions:true` 同步路径与 [resolveYoutubeCaptions] 复用。
Future<List<AudioCue>> _resolveBestCaptionCues(
  yt.VideoId id,
  String bookKey,
  String preferLang,
) async {
  final List<YoutubeCaptionTrack> tracks = await _fetchCaptionTracks(id);
  final YoutubeCaptionTrack? best = pickBestYoutubeCaptionTrack(
    tracks,
    preferLang: preferLang,
  );
  if (best == null) return const <AudioCue>[];
  return resolveYoutubeCaptionCues(best, bookKey: bookKey);
}
