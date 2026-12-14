import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi/src/utils/net/hls_relay_normalizer.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show kYoutubeStreamReplayUserAgent;
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show
        FfmpegRemoteInputRoute,
        ffmpegSupportsHlsHttpMultipleOption,
        ffmpegSupportsHlsSegmentExtensionOptions;
import 'package:fushi_net_trust/fushi_net_trust.dart';

/// 制卡 ffmpeg 的远端输入改走本机中继的登记表（BUG-2642 残留）。
///
/// 播放器取在线视频源的流时有两道归一化：mpv 关了 hls 的分片扩展名检查，本机中继
/// 把伪装成图片的分片剥掉 PNG 前缀、把播放列表里的 https 分片改写成明文中继形式。
/// 制卡的 ffmpeg 原本直连原始地址，两道都没有——`.jpg` / `.image` 名的分片被
/// FFmpeg 7.1 的扩展名白名单拒掉，带 PNG 前缀的分片在编了 PNG 探测器的构建
/// （Android ffmpeg-kit）上被认成一张图。这里让它走与播放器同一条路：
/// 输入地址改写成 [nativePlaybackUri] 形式、带上中继端点作 `-http_proxy`，
/// 是 HLS 且当前 ffmpeg 认得那几个选项时再放开扩展名检查。
///
/// 引擎经装配点 `ffmpegRemoteInputRouteResolver`（`installEngineHostBindings` 接线）
/// 按输入地址查这里；与中继自己按原点登记同构。只留最近几条：制卡是一次一张卡，
/// 但 master 被解析成变体时一路占两条（master 与变体各一条），视频与外挂音轨
/// （BUG-6008）都经中继时一张卡最多占四条；队列里积压的不同集若把最早那张的登记
/// 挤掉，ffmpeg 就会不带 `-http_proxy` 直连中继形式的明文地址而失败——所以按
/// 「四条一张卡」留足 16 张卡的余量。
const int _kMaxRelayedInputs = 64;

/// 预先取 master 播放列表的时限。登记完成前制卡队列在等，所以必须有界；超时就
/// 不解析，ffmpeg 照旧自己读 master（慢，但结果一样）。
const Duration _kMasterPlaylistTimeout = Duration(seconds: 10);

/// master 播放列表的读取上限：正常的只有几 KB，超了就不是 master。
const int _kMasterPlaylistMaxBytes = 1024 * 1024;

final LinkedHashMap<String, FfmpegRemoteInputRoute> _routes =
    LinkedHashMap<String, FfmpegRemoteInputRoute>();

/// 引擎装配点的实现：[inputPath] 登记过就返回它的连接方式，否则 null（直连）。
FfmpegRemoteInputRoute? ffmpegRelayRouteFor(String inputPath) =>
    _routes[inputPath];

/// 把制卡输入 [url] 改走本机中继。
///
/// 立即返回改写后的地址（同步，调用方据此当场组请求、当场入队）；登记本身是异步的
/// （[isHls] 要读播放器、中继端点要验活、ffmpeg 能力要探测、master 要解析），完成
/// 信号是返回值的 `ready`——交给 `ImmersionMiningRequest.mediaSourceRouteReady`，
/// 引擎在构造参数前等它。`ready` 从不失败：中继起不来时记日志、不登记，ffmpeg 按
/// 改写后的地址直连并以看得见的抽取失败收场（中继起不来时播放本身也不可用）。
///
/// [isHls]：调用方确知容器时给（播放器正在放的那条流：以 mpv 的 `file-format` 为准）；
/// 给 null = 调用方不知道（在线源扩展的外挂音轨、整集音频现取的纯音频地址等，播放器
/// 没有为它单独报容器），由这里经中继读开头按正文判（`#EXTM3U`，与中继自己判播放列表
/// 同一判据 [looksLikeHlsPlaylist]）。反馈 8OMfE31tl3 / MvAdeotHAK / PzJ3y1FuNT：外挂
/// 音轨过去被一律当成「不是 HLS」（甚至干脆不经中继），而扩展给的音轨常是 HLS、分片
/// 伪装成图片——ffmpeg 打开就报 `Invalid data found when processing input`。
///
/// 是 HLS 时顺带把 master 播放列表解析成播放器默认选的那一档（见
/// [selectHlsMasterVariant]），经中继、带 [headers]（与 ffmpeg 同一组防盗链头）取，
/// 引擎经 `ffmpegRemoteInputFor` 让 ffmpeg 直接读那一档。这一步失败只是少一个优化，
/// 不影响登记。
({String url, Future<void> ready}) relayFfmpegRemoteInput(
  String url, {
  required Future<bool>? isHls,
  Map<String, String> headers = const <String, String>{},
}) {
  final String relayed = nativePlaybackUri(url);
  final Future<void> ready = () async {
    try {
      final Uri endpoint = await ensureAppNativeProxyEndpoint();
      final bool? declaredHls = isHls == null ? null : await isHls;
      // 确知不是 HLS 就不读；确知是或不知道都读一次开头：是播放列表才往下读完。
      final _RelayedPlaylist? playlist = declaredHls == false
          ? null
          : await _readRelayedPlaylist(relayed, endpoint, headers);
      final bool hls = declaredHls ?? playlist != null;
      final bool relax =
          hls && await ffmpegSupportsHlsSegmentExtensionOptions();
      // `-http_multiple` 与扩展名那几个一样是 hls demuxer 私有选项：只给 HLS 输入、
      // 且只在当前 ffmpeg 认得时给，否则 `Option not found` 让整张卡抽取失败。
      final bool noPrefetch =
          hls && await ffmpegSupportsHlsHttpMultipleOption();
      final String? variant = playlist == null
          ? null
          : _masterVariantUrl(relayed, playlist);
      _register(
        relayed,
        FfmpegRemoteInputRoute(
          httpProxy: endpoint.toString(),
          disableHlsSegmentPrefetch: noPrefetch,
          relaxHlsSegmentExtensions: relax,
          input: variant,
        ),
      );
      if (variant != null) {
        _register(
          variant,
          FfmpegRemoteInputRoute(
            httpProxy: endpoint.toString(),
            disableHlsSegmentPrefetch: noPrefetch,
            relaxHlsSegmentExtensions: relax,
          ),
        );
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('relayFfmpegRemoteInput', error, stack);
    }
  }();
  return (url: relayed, ready: ready);
}

void _register(String input, FfmpegRemoteInputRoute route) {
  _routes.remove(input);
  _routes[input] = route;
  while (_routes.length > _kMaxRelayedInputs) {
    _routes.remove(_routes.keys.first);
  }
}

/// 经中继读到的 HLS 播放列表正文，与它重定向后的最终地址（相对地址的基址）。
typedef _RelayedPlaylist = ({String body, Uri base});

/// 经中继取 [relayed]；正文是 HLS 播放列表（`#EXTM3U` 开头）就整份读回，否则 null。
///
/// 开头几个字节一到就判：不是播放列表（mp4 / webm / 纯音频文件）立刻断开，不把整个
/// 媒体文件拉下来。取不到 / 超时 / 超长也是 null（调用方按「不是 HLS / 不解析」处理）。
///
/// 经中继而不是直连：中继会把播放列表里的 https 地址改写成它认识的明文形式，
/// 相对地址按重定向后的最终地址解析（与 ffmpeg 自己解析 master 的基址一致），
/// 得到的变体地址 ffmpeg 经 `-http_proxy` 原样可读。
Future<_RelayedPlaylist?> _readRelayedPlaylist(
  String relayed,
  Uri endpoint,
  Map<String, String> headers,
) async {
  final HttpClient client = createTrustedHttpClient()
    ..findProxy = (Uri _) =>
        'PROXY ${endpoint.userInfo}@${endpoint.host}:${endpoint.port}';
  try {
    return await () async {
      final HttpClientRequest request = await client.getUrl(Uri.parse(relayed));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        kYoutubeStreamReplayUserAgent,
      );
      headers.forEach(request.headers.set);
      final HttpClientResponse response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return null;
      }
      final BytesBuilder body = BytesBuilder(copy: false);
      bool signatureChecked = false;
      // `await for` 中途 return 会取消订阅，连接随 finally 的 close(force) 断开。
      await for (final List<int> chunk in response) {
        body.add(chunk);
        if (!signatureChecked && body.length >= _kHlsSignatureBytes) {
          if (!looksLikeHlsPlaylist(body.toBytes())) return null;
          signatureChecked = true;
        }
        if (body.length > _kMasterPlaylistMaxBytes) return null;
      }
      final Uint8List bytes = body.takeBytes();
      if (!looksLikeHlsPlaylist(bytes)) return null;
      final Uri base = response.redirects.isEmpty
          ? Uri.parse(relayed)
          : response.redirects.last.location;
      return (body: utf8.decode(bytes, allowMalformed: true), base: base);
    }().timeout(_kMasterPlaylistTimeout);
  } on Object catch (error) {
    // 取不到 / 超时只是不优化：ffmpeg 照旧读原地址。
    debugPrint(
      redactAppNativeProxySecrets(
        'relayFfmpegRemoteInput: playlist not read: $error',
      ),
    );
    return null;
  } finally {
    client.close(force: true);
  }
}

/// `#EXTM3U` 的字节数：读到这么多就能判是不是播放列表。
const int _kHlsSignatureBytes = 7;

/// [playlist] 是 master 时返回选中那一档的**中继形式**绝对地址，否则 null。
String? _masterVariantUrl(String relayed, _RelayedPlaylist playlist) {
  final String? variant = selectHlsMasterVariant(playlist.body);
  if (variant == null) return null;
  return Uri.parse(
    relayed,
  ).resolveUri(playlist.base).resolve(variant).toString();
}

@visibleForTesting
void debugClearFfmpegRelayRoutes() => _routes.clear();
