import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_host_bindings.dart'
    show ffmpegRemoteInputRouteResolver;
import 'package:fushi_engine/media/cover_file_writer.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/ffmpeg_hdr_tone_map.dart';
import 'package:fushi_engine/media/video/ffmpeg_watched_run.dart';
import 'package:fushi_engine/media/video/media_path_probe.dart'
    show awaitMediaPathExists;
import 'package:fushi_engine/media/video/video_member_file.dart'
    show awaitVideoMemberExists;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show kYoutubeStreamReplayUserAgent;
import 'package:fushi_engine/media/video/video_clip_exporter.dart'
    show resolveAudioMapIndex;
// 动图格式枚举与 VideoMiningImageMode 同住 mining 侧（两者都是「制卡封面怎么取」的
// 取值域）。本文件只消费它选编码器参数，不反向依赖 mining 逻辑，无环。
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show MiningAnimatedFormat;
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart'
    show resolveAppProxyUrlForExternalClient;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart'
    show canonicalSha256Fingerprint;

// resolveFfmpegExecutable 已移到 ffmpeg_backend.dart（执行配置的自然归宿）；
// 从这里 re-export 让既有 importer 与测试仍从本文件解析它。
export 'package:fushi_engine/media/video/ffmpeg_backend.dart'
    show resolveFfmpegExecutable;

export 'package:fushi_engine/foundation/engine_host_bindings.dart'
    show ffmpegRemoteInputRouteResolver;

typedef FfmpegFailureReporter = void Function(String summary);

/// TODO-1000：ffmpeg 抽取器的 inputPath 可以是本地绝对路径，也可以是可 seek 的 http(s)
/// 流 URL（YouTube 分离流、其它远端直链）。本地路径要用 `File.existsSync()` 早退避免喂
/// ffmpeg 一个不存在的文件；但对 http(s) URL 该守卫会误杀——文件系统里当然没有它。此谓词
/// 让各抽取器只对本地路径做存在性检查，URL 直接放行给 ffmpeg（ffmpeg 自己吃 http 输入）。
bool _isRemoteFfmpegInput(String inputPath) {
  return inputPath.startsWith('http://') || inputPath.startsWith('https://');
}

/// 仅供测试：暴露 [_isRemoteFfmpegInput] 的判定（本地路径 vs http(s) 流 URL）。
@visibleForTesting
bool debugIsRemoteFfmpegInput(String inputPath) =>
    _isRemoteFfmpegInput(inputPath);

/// BUG-2574：B 站媒体 CDN 的防盗链 Referer（ffmpeg `-referer` 的值）。
///
/// 实测（番剧 ep815751 的音轨 `https://cn-hbyc-ct-01-02.bilivideo.com/...30280.m4s`）：
/// 不带时 CDN 直接回 `Server returned 403 Forbidden (access denied)`，ffmpeg 连输入都
/// 打不开 —— 句子音频整条链就断在这一步，且报错只说「制卡失败」；带上本值即 206，
/// 3 秒片段正常裁出（25369 字节 / 3.0176s，ffprobe 验过）。yt-dlp、you-get 对 B 站
/// 直链同样无条件带它。
///
/// 别被宽松节点骗了：`*.mcdn.bilivideo.cn` 实测**不**校验 Referer（裸 GET 也 206），
/// 但那是「部分节点宽松」，不是「B 站不需要」——同一个 playurl 重新解析一次就可能
/// 落到严格节点上（实测正是这样：同一接口两次解析，一次 mcdn 一次 cn-hbyc）。
const String kBilibiliCdnReferer = 'https://www.bilibili.com/';

/// 抽取器入口的本地输入判存在（BUG-5605）：远端 URL 直接放行；本地路径走必达的无时限
/// 异步检查（[awaitMediaPathExists]），不在调用方 isolate 上同步 stat。这些抽取器都在
/// 导入 / 扫描 / 回填 / 用户主动操作上：网络盘冷挂载首个 stat 慢就等它答复，不静默返回
/// null（有界探测只给缩略图这类推测性路径，见 `media_path_probe.dart`）。
Future<bool> _ffmpegInputExists(String inputPath) async {
  if (_isRemoteFfmpegInput(inputPath)) return true;
  return awaitMediaPathExists(inputPath);
}

/// [host] 是否是 B 站的媒体 CDN 节点（决定要不要给 ffmpeg 加防盗链 Referer）。纯函数。
bool isBilibiliCdnHost(String host) {
  final String h = host.toLowerCase();
  if (h.isEmpty) return false;
  for (final String domain in const <String>[
    'bilivideo.com', // upos-sz-estgoss / cn-hbyc-ct-01-02 …（实测 403 的那批）
    'bilivideo.cn', // *.mcdn.bilivideo.cn
    'acgvideo.com', // 老 upos-hz-mirrorcos.acgvideo.com
    'hdslb.com',
    // B 站 PCDN（`b-<id>.edge.mountaintoys.cn:4483`），实测不带 Referer 403。PCDN 域名会
    // 轮换，这张表永远追不全；B 站制卡链路已改由流解析层显式声明 Referer
    // （`kBilibiliMediaHttpHeaders`），这里只是其他入口的兜底。
    'mountaintoys.cn',
  ]) {
    if (h == domain || h.endsWith('.$domain')) return true;
  }
  // Akamai 是共享域名：只认 B 站那条 `upos-*.akamaized.net`，免得给别人的 Akamai
  // 地址也挂上 B 站 Referer。
  return h.startsWith('upos-') && h.endsWith('.akamaized.net');
}

/// ffmpeg 打开 [inputPath] 时要带的防盗链 Referer；不需要则为 null（本地路径、非 B 站
/// host、URL 畸形都落在 null）。
///
/// 判据落在 **URL 的宿主**上而不是调用方上：防盗链是「谁家 CDN」的属性，按 host 判定
/// 后任何入口（制卡句子音频、抽帧、导出）拿到 B 站直链都自动带上，不必每个调用点
/// 各自记得传一次、也不必给 [ImmersionMiningRequest] 加一个只有一处会填的字段。
String? ffmpegRefererForRemoteInput(String inputPath) {
  if (!_isRemoteFfmpegInput(inputPath)) return null;
  try {
    return isBilibiliCdnHost(Uri.parse(inputPath).host)
        ? kBilibiliCdnReferer
        : null;
  } catch (_) {
    // 畸形 URL：宁可不带，也不让参数组装把整条命令带崩。
    return null;
  }
}

/// ffmpeg 不认的 / 由 ffmpeg 自己管的请求头：让调用方的头覆盖这些会直接打坏传输
/// （`Range` 与 `-ss` 的分段读冲突、`Accept-Encoding: gzip` 让 ffmpeg 拿到压缩流解不开、
/// `Host`/`Connection`/`Content-Length` 由协议层自己算）。播放器侧 libmpv 同样忽略它们，
/// 所以剔掉不会让 ffmpeg 与播放器的请求出现语义差异。
const Set<String> _kFfmpegIgnoredHttpHeaders = <String>{
  'host',
  'range',
  'accept-encoding',
  'connection',
  'content-length',
  'transfer-encoding',
  'user-agent', // 走 `-user_agent`
  'referer', // 走 `-referer`
};

/// 把调用方给的请求头拆成 ffmpeg 的三种下发形态（专用 UA 选项 / 专用 Referer 选项 /
/// 其余头的 `-headers` 块）。header 名大小写不敏感（HTTP 规范如此，扩展写 `referer`
/// 还是 `Referer` 都得认）。
/// RFC 7230 token：header 名只许这些字符（不含 `:`、空白、CR/LF）。
final RegExp _kHttpHeaderName = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");

class _FfmpegHttpHeaderArgs {
  const _FfmpegHttpHeaderArgs({
    required this.userAgent,
    required this.referer,
    required this.extraHeaderBlock,
  });

  factory _FfmpegHttpHeaderArgs.from(
    Map<String, String> headers,
    String inputPath,
  ) {
    String? userAgent;
    String? referer;
    final List<String> extra = <String>[];
    for (final MapEntry<String, String> e in headers.entries) {
      final String name = e.key.trim();
      final String value = e.value.trim();
      if (name.isEmpty || value.isEmpty) continue;
      final String lower = name.toLowerCase();
      if (lower == 'user-agent') {
        userAgent = value;
        continue;
      }
      if (lower == 'referer') {
        referer = value;
        continue;
      }
      if (_kFfmpegIgnoredHttpHeaders.contains(lower)) continue;
      // 值里的 CR/LF 会把 `-headers` 块拆出额外的一行头（HTTP 头注入）；名字同理，
      // 且名字里的 `:` / 空白会让 `X-A\r\nHost: evil` 这种整条伪装成合法行。
      // 两者任一不干净就整条剔掉，不做「清洗后照发」——发出去的头必须是调用方
      // 给的原样。
      if (value.contains('\r') || value.contains('\n')) continue;
      if (!_kHttpHeaderName.hasMatch(name)) continue;
      extra.add('$name: $value');
    }
    return _FfmpegHttpHeaderArgs(
      userAgent: userAgent,
      // 调用方没给 Referer 时回落按 host 推出的那条（B 站，BUG-2574）。
      referer: referer ?? ffmpegRefererForRemoteInput(inputPath),
      // ffmpeg 的 `-headers` 要求整块以 CRLF 分隔且末尾也带一个 CRLF。
      extraHeaderBlock: extra.isEmpty ? null : '${extra.join('\r\n')}\r\n',
    );
  }

  final String? userAgent;
  final String? referer;
  final String? extraHeaderBlock;
}

/// 远端输入该怎么连：经不经宿主的本机中继、要不要放开 HLS 分片扩展名检查。
///
/// 在线视频源（Aniyomi 扩展）的 hoster 常把 HLS 分片伪装成图片——`.jpg` / `.image` /
/// `.html` 这类名字，甚至正文前先垫一张真 PNG。播放器那边两件事都有人管：mpv 自己
/// 关了 hls 的扩展名检查，app 的本机中继把 PNG 前缀剥掉。ffmpeg 命令行直连原始地址
/// 时两件都没人管（BUG-2642 残留）：
/// - FFmpeg 6.1.3+ / 7.1.1+ 的 hls demuxer 默认按扩展名白名单拒掉这类分片
///   （`Invalid data found when processing input`）；
/// - 编进了 PNG 探测器的构建（Android 的 ffmpeg-kit）把带前缀的分片认成一张图。
///
/// [httpProxy]：宿主本机中继的端点（带凭据）；输入地址此时必须已是中继认识的
/// 明文形式（`nativePlaybackUri`），否则 https 会走 CONNECT 隧道、中继看不到字节。
/// [relaxHlsSegmentExtensions]：输入是 HLS **且**当前 ffmpeg 认得这几个选项
/// （[ffmpegSupportsHlsSegmentExtensionOptions]）——它们是 hls demuxer 的私有选项，
/// 喂给 mp4 输入或老版本 ffmpeg 都是致命的 `Option not found`，所以由知道这两件事的
/// 宿主算好再交进来，这里不猜。
/// [disableHlsSegmentPrefetch]：输入是 HLS（以播放器的 `file-format` 为准）**且**当前
/// ffmpeg 认得 `http_multiple`（[ffmpegSupportsHlsHttpMultipleOption]）。制卡只裁几秒，
/// hls demuxer 默认另开一条连接预取**下一个**分片（为连续播放设计）；片段落在单个分片
/// 里时那条预取整片白下，还和真正要的分片抢带宽。关掉它：实测限速 HLS 上音频 + 动图
/// 两路从 4.5 秒降到 3.8 秒，片段跨分片时也不更慢。它同样是 hls demuxer 的私有选项——
/// 喂给 mp4 输入或不认得它的 ffmpeg 是致命的 `Option not found`（实测），所以与
/// [relaxHlsSegmentExtensions] 同一口径：宿主按实际后端探测后才置真。
/// [input]：ffmpeg 实际该读的地址；null = 原样读登记时的地址。master 播放列表会被宿主
/// 预先解析成播放器默认选中的那一档变体（见 [ffmpegRemoteInputFor]）。
class FfmpegRemoteInputRoute {
  const FfmpegRemoteInputRoute({
    this.httpProxy,
    this.disableHlsSegmentPrefetch = false,
    this.relaxHlsSegmentExtensions = false,
    this.input,
  });

  final String? httpProxy;
  final bool disableHlsSegmentPrefetch;
  final bool relaxHlsSegmentExtensions;
  final String? input;
}

/// 制卡 ffmpeg 对 [inputPath] 实际该读的地址：宿主登记过替代地址就用它，否则原样。
///
/// 在线视频源常直接给 HLS **master** 播放列表。ffmpeg 打开 master 时 hls demuxer 会把
/// **每一档**变体的播放列表和开头两个分片都拉下来做格式探测，再只用其中一档——三档的
/// master 上，音频与动图两路 ffmpeg 各白下一遍，实测比直接读变体慢 60%（限速 HLS：
/// 7.3 秒 → 4.5 秒）。宿主在点击制卡时就开始把 master 解析成播放器默认选的那一档
/// （最高码率，mpv 与 ffmpeg 默认选择一致），这里按输入地址取回。
String ffmpegRemoteInputFor(String inputPath) =>
    ffmpegRemoteInputRouteResolver?.call(inputPath)?.input ?? inputPath;

/// 宿主装配点：给定 ffmpeg 输入地址，返回该怎么连；null = 直连（既有行为）。
///
/// 中继只存在于 app（引擎不能依赖它），而经中继的决定是在播放页做的，所以按输入
/// 地址查宿主的登记表——与中继自己按原点登记（钉扎原点 / TLS 终结原点）同构。
/// 不经参数一路传：抽取函数与它们的注入式 typedef 是整条制卡链共用的，多一个参数
/// 就要改动所有调用点与测试假件，而它们对这件事一无所知。
// `ffmpegRemoteInputRouteResolver` 的定义在 foundation/engine_host_bindings.dart（本库在文件头 export）。

Future<String>? _hlsDemuxerHelpText;

/// 当前后端 ffprobe 的 `-h demuxer=hls` 帮助文本（进程内只问一次，失败按空文本）。
/// hls demuxer 私有选项的能力判断都查它，不按平台或版本号写死。
Future<String> _hlsDemuxerHelp() => _hlsDemuxerHelpText ??= () async {
  try {
    final FfmpegRunResult result = await resolveFfmpegBackend().runProbe(
      const <String>['-hide_banner', '-h', 'demuxer=hls'],
      const Duration(seconds: 15),
    );
    return result.output;
  } on Object {
    return '';
  }
}();

/// 当前 ffmpeg 后端（桌面捆绑 / `FUSHI_FFMPEG` / 移动端 ffmpeg-kit）是否认得
/// `-allowed_segment_extensions` 与 `-extension_picky`。
///
/// 这两个选项是 2025 年回移到维护分支的安全补丁（6.1.3+ / 7.1.1+ / 8.0 才有）：桌面
/// 捆绑的 n7.1.5 有，移动端 ffmpeg-kit（FFmpeg 6.0）与发行版自带的老 ffmpeg 没有——
/// 没有这道检查的版本也就不需要放开它。按实际后端问一次 `-h demuxer=hls`，不按平台
/// 或版本号写死；结果进程内缓存，探测失败按不支持处理（不加这几个选项）。
///
/// 问的是同一构建的 **ffprobe**：帮助文本写 stdout，而 [FfmpegBackend.run] 只收 stderr
/// （ffmpeg 的日志 / 进度都在那），[FfmpegBackend.runProbe] 才收 stdout。ffprobe 与 ffmpeg
/// 链同一个 libavformat——桌面捆绑的统一 FFmpeg 目录里两者成对，移动端 ffmpeg_kit_next_flutter 也是。
Future<bool> ffmpegSupportsHlsSegmentExtensionOptions() async {
  final String help = await _hlsDemuxerHelp();
  return help.contains('allowed_segment_extensions') &&
      help.contains('extension_picky');
}

/// 当前 ffmpeg 后端的 hls demuxer 是否认得 `-http_multiple`（关分片预取用）。与
/// [ffmpegSupportsHlsSegmentExtensionOptions] 同一次探测：这个私有选项喂给不认得它的
/// 构建（`FUSHI_FFMPEG` 指到的老版本等）同样致命，不能只凭「是 HLS」就加。
Future<bool> ffmpegSupportsHlsHttpMultipleOption() async =>
    (await _hlsDemuxerHelp()).contains('http_multiple');

@visibleForTesting
void debugResetFfmpegHlsSegmentExtensionSupport() {
  _hlsDemuxerHelpText = null;
}

/// `-tls_pin_sha256` 的实参：把 TOFU 存的指纹规范成原生补丁认的唯一形态（64 位小写
/// hex，见 [canonicalSha256Fingerprint]）。空 / 空白 = 不钉扎（null）。
///
/// 非空却不是合法 SHA-256 指纹时**原样（trim 后）下发、不丢弃**：丢掉 pin 等于让
/// ffmpeg 退回默认的 `tls_verify=0`、接受任意证书——钉扎静默降级成无校验。原样下发则由
/// 补丁的 `ff_tls_check_cert_pin` 以 EINVAL 拒绝握手（fail closed），并记一条诊断。
@visibleForTesting
String? ffmpegTlsPinArg(String? raw) {
  final String trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final String? canonical = canonicalSha256Fingerprint(trimmed);
  if (canonical != null) return canonical;
  engineLog.logDiagnostic(
    'ffmpeg-tls-pin',
    'pinned fingerprint is not a SHA-256 hex digest; passing it through so '
        'ffmpeg rejects the handshake instead of skipping the pin',
  );
  return trimmed;
}

/// TODO-1000（BUG-528/522）：http(s) 流输入（YouTube googlevideo 分离流/直链）的 ffmpeg
/// 网络韧性开关，**必须放在 `-i` 之前**（这些是 http 协议的输入选项）。googlevideo 在打开
/// 输入时会间歇性丢连（实测 `Error number -138` opening input——多帧 GIF/音频段读取更易撞上），
/// 加 `-reconnect` 系列让 ffmpeg 自动重连（实测把间歇失败的 GIF 抽取变成稳定 277KB 产出）；
/// `-user_agent` 与 libmpv 侧一致，规避个别流对 UA 的挑剔。本地路径返回空（不加网络开关）。
/// 纯函数，便于单测。
///
/// TODO-1290：制卡句子音频（[extractAudioSegmentViaFfmpeg]）在 googlevideo 流上仍报
/// `ffmpeg exit -138`。根因：`-138` 是 **打开/连接阶段** 的 TCP/TLS 网络错误
/// （Windows/mingw errno 138 = ETIMEDOUT，即连接超时），而 `-reconnect` /
/// `-reconnect_streamed` 只在「流传输中断 / EOF」时重连，**不覆盖 connect 阶段的网络错误**
/// ——所以短音频段（每次都新开一条 googlevideo 连接、更常在 open 阶段撞上超时）依旧硬失败。
/// 补 `-reconnect_on_network_error 1`：ffmpeg http 协议在 connect 阶段的 TCP/TLS 错误上
/// 自动重连（配合已有的 `-reconnect_delay_max 5` 退避预算），正好命中 `-138` 这一类。
/// 该选项 ffmpeg ≥4.3 即有，捆绑的 n7.1.5 已带；统一 FFmpeg 配方（旧 ffmpeg-min recipe 同）早已编入
/// 网络支持（http/https/tcp/tls），**无需重编二进制**。remote-only、对本地
/// 输入零影响。
/// BUG-2625：[httpHeaders] 是**调用方在运行时拿到的**防盗链请求头（在线视频源扩展
/// 声明的 Referer/User-Agent/Origin/Cookie、粘贴 URL 流用户自填的头）。它与
/// [ffmpegRefererForRemoteInput] 那条按 host 判定的 B 站 Referer 是**两类不同的东西**，
/// 故必须多一个参数而不是并进 host 判据：B 站的防盗链值是常量、可由 URL 宿主推出来；
/// 而扩展的头**不可能从 URL 推出**（Referer 是站点页面地址、UA 常是扩展自定值、还可能
/// 带 Cookie），只有当前播放会话知道，所以得由 [ImmersionMiningRequest] 一路传进来。
/// 传入的 `User-Agent` / `Referer` 分别覆盖默认 UA 与 host 推出的 Referer（调用方比
/// 推断更权威），其余头经 `-headers` 下发。空 map = 既有行为逐字节不变。
List<String> buildFfmpegRemoteInputArgs(
  String inputPath, {
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
}) {
  if (!_isRemoteFfmpegInput(inputPath)) return const <String>[];
  final FfmpegRemoteInputRoute? route = ffmpegRemoteInputRouteResolver?.call(
    inputPath,
  );
  // 宿主中继优先（那时输入地址已是中继认识的明文形式）；否则与 Dart 出站同一份 app
  // 代理裁决（反馈 vhW6OpRy2H：ffmpeg 直连 googlevideo 过去完全绕过用户设的代理）。
  final String? httpProxy =
      route?.httpProxy ?? _appProxyForFfmpegInput(inputPath);
  final String? pin = ffmpegTlsPinArg(tlsPinSha256);
  final _FfmpegHttpHeaderArgs headers = _FfmpegHttpHeaderArgs.from(
    httpHeaders,
    inputPath,
  );
  final String? referer = headers.referer;
  return <String>[
    // BUG-891：远端自签 Fushi 主机（统一 FFmpeg 的 tls pin 补丁，
    // 见 tool/ffmpeg-unified/patches/ffmpeg/）——把 host 的 TOFU 钉扎指纹下发给
    // ffmpeg 的 TLS 层，握手后按证书 SHA-256 钉扎接受自签，非无条件放行。空 = 公网源
    // （YouTube 等有效证书）不钉扎，走 ffmpeg 默认。必须在 `-i` 前（TLS 输入选项）。
    if (pin != null && pin.isNotEmpty) ...<String>['-tls_pin_sha256', pin],
    // TODO-1365（BUG-669）：`-user_agent` 与 libmpv 侧回放 UA 同源（[kYoutubeStreamReplayUserAgent]
    // ＝youtube_explode 铸流 UA），规避 googlevideo svpuc 对残缺 UA 的 tarpit 超时。含常量故非 const。
    // BUG-2625：调用方显式给了 UA（在线源扩展声明的）就用它——播放器用哪个 UA 取到流，
    // ffmpeg 就得用同一个，否则站点按 UA 判定拒发（实测 403）。
    '-user_agent',
    headers.userAgent ?? kYoutubeStreamReplayUserAgent,
    // BUG-2574：防盗链 —— B 站直链不带 Referer 会被 CDN 直接 403（ffmpeg 连输入都打不开），
    // 见 [kBilibiliCdnReferer] 的实测。仅 B 站 host 命中，YouTube 等完全不受影响。
    // BUG-2625：调用方显式给的 Referer 优先于按 host 推出的那条。
    if (referer != null) ...<String>['-referer', referer],
    // BUG-2625：UA/Referer 之外的头（Origin、Cookie、X-* …）一次性经 `-headers` 下发。
    if (headers.extraHeaderBlock != null) ...<String>[
      '-headers',
      headers.extraHeaderBlock!,
    ],
    '-reconnect',
    '1',
    '-reconnect_streamed',
    '1',
    // TODO-1290：connect 阶段 TCP/TLS 错误（含 -138 / ETIMEDOUT）也自动重连——
    // `-reconnect` 系列只管流中断/EOF，短音频段的失败几乎全在 open 阶段。
    '-reconnect_on_network_error',
    '1',
    '-reconnect_delay_max',
    '5',
    // 经宿主本机中继取字节（见 [FfmpegRemoteInputRoute]），或经 app 代理设置出站（见
    // [_appProxyForFfmpegInput]）：hls demuxer 会把 http_proxy 沿用到每个分片请求。
    if (httpProxy != null && httpProxy.isNotEmpty) ...<String>[
      '-http_proxy',
      httpProxy,
    ],
    if (route?.disableHlsSegmentPrefetch ?? false) ...<String>[
      '-http_multiple',
      '0',
    ],
    if (route?.relaxHlsSegmentExtensions ?? false) ...<String>[
      '-allowed_extensions',
      'ALL',
      '-allowed_segment_extensions',
      'ALL',
      '-extension_picky',
      '0',
    ],
  ];
}

/// 制卡抽取层上报的一条失败摘要（[FfmpegFailureReporter] 收到的串，或拼进中止原因的
/// 那段根因）是不是「连不上远端媒体服务器」——网络 / 代理问题，而不是缺 ffmpeg、编码器
/// 不支持、时间窗不对这类本机问题。
///
/// 反馈 vhW6OpRy2H：中止原因原样是
/// `required audio missing (HandshakeException: Connection terminated during handshake)`，
/// 浏览器扩展照样弹出来了，但普通用户读不出「这是网络连不上 YouTube、该去查代理」。
/// 判据只认本文件自己产出的两种摘要形状（是契约，不是猜外部文本）：
/// * Dart 出站异常（[_reportFfmpegUnexpectedException] 以 `$error` 开头）：`HandshakeException`
///   / `TlsException` / `SocketException` / `ClientException`（package:http）/ `HttpException`
///   / `TimeoutException`；
/// * ffmpeg 退出码（[FfmpegRunResult.failureSummary] 的 `ffmpeg exit -N`）里的网络 errno：
///   连接超时 / 被拒 / 被重置 / 中止 / 网络或主机不可达。errno 数值随平台的 C 运行库而变
///   （Windows 捆绑 ffmpeg 的 ETIMEDOUT 是 138，Linux/Android 是 110，macOS/iOS 是 60），
///   所以按本进程平台取表，不混用——混用会把 Linux 的 `ENODATA(61)` 之类误判成网络问题。
bool isRemoteFetchNetworkFailure(String summary) {
  if (RegExp(
    r'\b(HandshakeException|TlsException|SocketException|ClientException|'
    r'HttpException|TimeoutException)\b',
  ).hasMatch(summary)) {
    return true;
  }
  final Set<int> networkErrnos = Platform.isWindows
      ? const <int>{106, 107, 108, 110, 116, 118, 138}
      : (Platform.isMacOS || Platform.isIOS)
      ? const <int>{50, 51, 53, 54, 60, 61, 65}
      : const <int>{100, 101, 103, 104, 110, 111, 113};
  for (final RegExpMatch m in RegExp(
    r'ffmpeg exit -(\d+)\b',
  ).allMatches(summary)) {
    if (networkErrnos.contains(int.parse(m.group(1)!))) return true;
  }
  return false;
}

/// ffmpeg 读远端 [inputPath] 时该用的 app 代理（`-http_proxy` 实参），直连 → null。
///
/// 反馈 vhW6OpRy2H：制卡句子音频的 Dart range 物化走 app 代理，失败后回退的 ffmpeg
/// 直读却不走——用户在 app 里配的代理（手动地址 / 自动模式下的系统代理）只覆盖了一半，
/// 连不上 googlevideo 的网络里两程一起失败（`HandshakeException` → `ffmpeg exit -138`）。
/// 裁决只有一份实现：[resolveAppProxyUrlForExternalClient]（与 Dart `findProxy` 同答案）。
///
/// 直连裁决不传 `-http_proxy`：ffmpeg 此时按自己的老规矩读继承来的 `http_proxy` 环境变量
/// （与改动前一致）。SOCKS 环境变量代理 ffmpeg 不支持，记诊断后直连，不冒充支持。
String? _appProxyForFfmpegInput(String inputPath) {
  final Uri? uri = Uri.tryParse(inputPath);
  if (uri == null || uri.host.isEmpty) return null;
  final ({String? proxyUrl, bool socksUnsupported}) decision =
      resolveAppProxyUrlForExternalClient(uri);
  if (decision.socksUnsupported) {
    engineLog.logDiagnostic(
      'ffmpeg-app-proxy',
      'app proxy for ${uri.host} is a SOCKS proxy from the environment; '
          'ffmpeg -http_proxy only speaks HTTP proxies, connecting directly',
    );
  }
  return decision.proxyUrl;
}

/// TODO-1314（B5，借鉴 yt-dlp 分片 range 下载）：把 googlevideo 流 URL 追加/覆盖
/// `range=<start>-<end>` **查询参数**，构造一个 byte 区间请求 URL。纯函数，便于单测。
///
/// 根因：googlevideo 对 **audio-only DASH** 流施加 SABR/限速——不带 `range=` 的整段 GET
/// 会被限到涓流甚至首个请求即超时（[extractAudioSegmentViaFfmpeg] 的 ffmpeg HTTP `-ss`
/// seek 正撞上它 → 120s 超时 → 无句子音频，即 TODO-1301 用 muxed 绕行的技术债）。yt-dlp 对
/// 这类流走 `range=` 分片顺序下载，每个分片是 full-speed 服务、不触发限速。此处按 yt-dlp
/// 语义追加**查询参数**（而非 HTTP `Range` header——googlevideo 认查询参数那一路才不限速）。
String buildGoogleVideoRangeUrl(String baseUrl, int start, int end) {
  final Uri uri = Uri.parse(baseUrl);
  final Map<String, String> q = Map<String, String>.from(uri.queryParameters);
  q['range'] = '$start-$end';
  return uri.replace(queryParameters: q).toString();
}

/// 这个分离音轨**是否需要**先整段物化才能裁——判据是「谁在限速」，不是「有没有分离音轨」。
///
/// 上面那套 `range=` 查询参数分片是 **googlevideo 专属**的绕行：注释里三条都只对它成立
/// （SABR 限速、认查询参数 range 那一路才不限速、UA 要与 YouTube 铸流一致）。可它的触发
/// 判据一直写成形状——「[ImmersionMiningRequest.audioSource] 非空且是远端 http」。任何
/// **别的**站点的分离音轨一旦走进来就会踩空：`range=` 是它不认识的查询参数，被忽略后每
/// 一片都返回整个文件，于是把同一个流反复下满 `maxBytes` 才罢休，比直接 seek 慢几十倍。
///
/// 实测（bilibili DASH audio-only m4s，`mp4a.40.2`）：ffmpeg 直接 `-ss/-t` 对 URL 裁 3 秒
/// 片段稳定成功、耗时约 1 秒，根本不需要物化——它没有 googlevideo 那种限速。所以这里把
/// 判据收回到原因上：只有 googlevideo 的流才走物化，其余分离音轨直接对 URL 裁。
///
/// 纯函数。非 http(s)、URL 畸形、host 不是 googlevideo 一律 false。
bool audioSourceNeedsRangeMaterialization(String? audioUrl) {
  if (audioUrl == null || audioUrl.isEmpty) return false;
  final Uri? uri = Uri.tryParse(audioUrl);
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  final String host = uri.host.toLowerCase();
  // `*.googlevideo.com`（rrN---sn-xxxx.googlevideo.com 等一大票子域）。
  return host == 'googlevideo.com' || host.endsWith('.googlevideo.com');
}

/// TODO-1314（B5）：把远端 **audio-only DASH** 流（googlevideo 分离音频轨）用 yt-dlp 式
/// `range=` 分片顺序下载**整段物化到本地临时文件** [outputPath]，返回本地路径（成功）或
/// null（失败 / 空流 / 非 http 输入）。**best-effort**，绝不抛。
///
/// 为什么必须整段物化而非只下 `[startMs,endMs)` 对应字节窗：audio-only DASH 流（webm/opus、
/// m4a/aac）是带容器头/索引的**封装流**，中段裸字节切片不是合法容器（无 moov/Cues），ffmpeg
/// 解不出 → 只能物化完整流再本地 seek。制卡音频流通常几 MB（几分钟片段），一次性下载可接受；
/// [maxBytes] 兜底避免超长视频跑飞。物化后 ffmpeg 对**本地文件** `-ss` 是即时的（无网络 seek
/// stall），故这条路径根治 audio-only 不可 seek、去掉对 muxed 的硬依赖。
///
/// 分片语义：从 byte 0 起每次请求 `range=start-(start+chunkBytes-1)`，googlevideo 对查询参数
/// range 返回该窗口（HTTP 200，非 206）。返回体短于窗口 = 到流末尾（break）；HTTP 416 = 上一
/// 片恰好是流末尾（EOF，break）；首片非 2xx / 网络异常 → 删半成品返回 null，让调用方回退
/// （不建无音频卡，绝不喂 ffmpeg 半截流）。[httpClient] 仅供测试注入。
Future<String?> materializeRemoteAudioViaRangeDownload({
  required String audioUrl,
  required String outputPath,
  http.Client? httpClient,
  int chunkBytes = 4 * 1024 * 1024,
  int maxBytes = 128 * 1024 * 1024,
  FfmpegFailureReporter? onFailure,
}) async {
  if (!_isRemoteFfmpegInput(audioUrl)) return null;
  final http.Client client = httpClient ?? createAppHttpIoClient();
  final File output = File(outputPath);
  try {
    await output.parent.create(recursive: true);
  } catch (_) {}
  final IOSink sink = output.openWrite();
  bool closed = false;
  Future<void> closeSink() async {
    if (closed) return;
    closed = true;
    try {
      await sink.flush();
    } catch (_) {}
    try {
      await sink.close();
    } catch (_) {}
  }

  void deletePartial() {
    if (output.existsSync()) {
      try {
        output.deleteSync();
      } catch (_) {}
    }
  }

  try {
    int start = 0;
    int total = 0;
    while (start < maxBytes) {
      final int end = start + chunkBytes - 1;
      final http.Response res = await client.get(
        Uri.parse(buildGoogleVideoRangeUrl(audioUrl, start, end)),
        // TODO-1365（BUG-669）：range 下载 UA 与铸流 UA 一致，见 [kYoutubeStreamReplayUserAgent]。
        headers: <String, String>{'User-Agent': kYoutubeStreamReplayUserAgent},
      );
      // 416（range 越界）= 上一片恰好取到流末尾：正常 EOF，用已下载数据收尾。
      if (res.statusCode == 416) break;
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await closeSink();
        deletePartial();
        _reportFfmpegEarlyReturn(
          'materializeRemoteAudioViaRangeDownload',
          'range chunk HTTP ${res.statusCode} at byte $start; url=$audioUrl',
          onFailure,
        );
        return null;
      }
      final int n = res.bodyBytes.length;
      if (n == 0) break; // EOF
      sink.add(res.bodyBytes);
      total += n;
      start += n;
      if (n < chunkBytes) break; // 短读 = 流末尾
    }
    await closeSink();
    if (total <= 0 || !output.existsSync() || output.lengthSync() <= 0) {
      deletePartial();
      return null;
    }
    return outputPath;
  } catch (e, stack) {
    await closeSink();
    deletePartial();
    _reportFfmpegUnexpectedException(
      'materializeRemoteAudioViaRangeDownload',
      e,
      stack,
      onFailure,
    );
    return null;
  } finally {
    if (httpClient == null) client.close();
  }
}

/// TODO-1650 制卡媒体清晰度档位（音频 / GIF 封面 / 截图封面的编码参数集）。
///
/// 由两个用户可调的清晰度滑块组装（各是独立有序档位，替代旧的单一「压缩」开关）：
/// - **图片/GIF 清晰度**（`AppModel.miningImageQuality`，4 档 0..3）：只管截图分辨率/
///   JPEG 质量 + GIF 帧率/宽度。见 [imageTiers]。满档 [imageTierMax]=**最高**（截图不缩、
///   原图直通；GIF 走封顶档，非源分辨率/源帧率——BUG-1039），最省档 0 更小更省流。
///   默认档 [defaultImageTier]=1 与旧「压缩档」逐字节一致——零行为破坏。
/// - **音频质量**（`AppModel.miningAudioQuality`，3 档 0..2）：只管句子/cue 音频声道 +
///   比特率。见 [audioTiers]。默认档 [defaultAudioTier]=0 = 旧压缩档（单声道 64k）。
///
/// 不可变值对象（纯数据，可单测、可在隔离中构造）。各底层纯函数（[buildFfmpegClipArgs]
/// / [buildFfmpegClipGifArgs] / [downsampleCardScreenshot]）仍接收原始可选参数，本类只是
/// 调用点选档时的参数捆绑，不让纯函数读全局偏好。最高档用 [screenshotMaxLongEdge] == 0
/// 表示「不缩放」（截图原图直通），由底层纯函数解读；**动图侧任何格式、任何档位都是
/// 有限值**（顶格档上限由格式自己声明，见 [MiningAnimatedFormat] 与 [resolve]）。
class MiningMediaCompression {
  const MiningMediaCompression({
    required this.audioChannels,
    required this.audioBitrate,
    required this.gifFps,
    required this.gifWidth,
    required this.screenshotMaxLongEdge,
    required this.screenshotQuality,
    this.audioFormat = SentenceAudioFormat.aac,
  });

  /// 句子音频编码格式（拍板 KVaud-OVEf）。调用点经 [resolve] 传入**本进程实际生效**的
  /// 格式（`SentenceAudioEncoderSupport.effective`），文件名扩展名一律取
  /// `audioFormat.extension`，编码器由扩展名决定（[sentenceAudioCodecArgs]）。
  final SentenceAudioFormat audioFormat;

  /// 音频下混声道数（`-ac`）。
  final int audioChannels;

  /// 音频比特率（`-b:a`，如 `'64k'`）。
  final String audioBitrate;

  /// cue 封面动图帧率（`fps=`）。**0 = 源帧率**（不加 fps 滤镜），但 [resolve] 三种格式
  /// 全档都不再产出 0（顶格档取格式声明的上限）；纯函数仍支持 0 供直接调用方使用。
  final int gifFps;

  /// cue 封面动图宽度（`scale=W:-2`）。**0 = 源分辨率**（不加 scale 滤镜）。同 [gifFps]：
  /// [resolve] 不产出 0。
  final int gifWidth;

  /// 帧截图封面降采样长边（px）。**0 = 不缩放**（最高档，原图字节直通）。
  final int screenshotMaxLongEdge;

  /// 帧截图封面重编码 JPEG 质量（0–100）。最高档不重编码，此值不生效。
  final int screenshotQuality;

  /// 图片/GIF 清晰度有序档位（索引 0..[imageTierMax]）：低→高。
  /// 档 1 = 旧「压缩档」（1000px/q90/GIF 480px·8fps），逐字节保持现状。
  /// 档 2 = 旧「高保真档」（2000px/q95/GIF 720px·12fps）。
  /// 档 3 = **最高**（UI 文案 `mining_image_quality_max`）：**截图**不缩、原图直通
  /// （`maxLongEdge` 用 0 哨兵）；**GIF** 走 [gifMaxTierFps]/[gifMaxTierWidth] 的封顶档。
  /// BUG-1039 前这一档叫「原片」，但它对 GIF 已不再是源分辨率/源帧率——只有截图仍是
  /// 原图，故改名为「最高」：只承诺是滑块顶格，不承诺具体保真度。
  ///
  /// ⚠️ 顶格档这两个 gif 字段是 `0` 占位，**永远被 [resolve] 用格式自己声明的
  /// [MiningAnimatedFormat.maxTierFps]/[MiningAnimatedFormat.maxTierWidth] 覆写**，
  /// 三种格式的覆写结果都是有限值。下面那段爆炸分析对 GIF 和实测同样慢的 WebP 直接
  /// 成立；AVIF 快得多（源分辨率下比 GIF 快 3.4 倍）故拿到更宽松的上限，但按 10 秒
  /// cue 上限重测后**同样不开放源直通**（4K30 直通 = 34.5 MB），实测表见
  /// [MiningAnimatedFormat]。
  ///
  /// BUG-1039：这一档过去对 GIF 也用 0 哨兵（源分辨率 + 源帧率），这是把「截图」的
  /// 语义错套到「动图」上——截图原图直通只是几 MB 的一张 JPEG，而 GIF 是 8-bit 调色板
  /// 逐帧 LZW、**无帧间压缩**，「源分辨率+源帧率」必然线性爆炸。1080p 源、**4 秒**字幕
  /// 区间实测：标准档(480/8) 1.5 秒 / 1.5 MB，原片档(0/0) **48.9 秒 / 54 MB**；cue 上限
  /// 10 秒时约 135 MB、还会撞 [extractClipGifViaFfmpeg] 的 120 秒超时。这条链路后面是
  /// base64 + jsonEncode + POST 给 AnkiConnect，Anki 在自己主线程解析这坨 JSON → 直接
  /// 无响应；落到卡片里每次复习都要解 54 MB GIF、AnkiWeb 也同步不上去。也就是说「GIF
  /// 原片」不是一个更高的质量档，而是一个**在任何口径下都不可用**的配置。故档 3 对 GIF
  /// 给出真实可用的封顶值（仍显著高于高清档：960px·12fps ≈ 高清档 1.8 倍像素，实测同一
  /// 4 秒区间 6 秒 / 7.7 MB），截图侧的原图直通语义完全不动。
  static const List<({int gifFps, int gifWidth, int maxLongEdge, int quality})>
  imageTiers = [
    (gifFps: 6, gifWidth: 360, maxLongEdge: 720, quality: 80), // 0 省流
    (gifFps: 8, gifWidth: 480, maxLongEdge: 1000, quality: 90), // 1 标准（默认=旧压缩档）
    (gifFps: 12, gifWidth: 720, maxLongEdge: 2000, quality: 95), // 2 高清（=旧高保真档）
    (
      gifFps: 0,
      gifWidth: 0,
      maxLongEdge: 0,
      quality: 100,
    ), // 3 最高（截图原图直通；动图参数由格式声明，见下）
  ];

  /// 顶格档的动图参数**不在本表里**——它由 [MiningAnimatedFormat.maxTierFps] /
  /// [MiningAnimatedFormat.maxTierWidth] 每格式各自声明，[resolve] 直接查。本表档 3 的
  /// 两个 gif 字段写 `0` 只是占位，永远被覆写。
  ///
  /// 这么分是因为顶格档的含义本就随格式变（AVIF 源直通 / WebP·GIF 封顶，实测依据见
  /// [MiningAnimatedFormat] 文档），把它塞进一张与格式无关的表只会逼 [resolve] 长出
  /// 「谁是特例」的分支。
  static int get gifMaxTierFps => MiningAnimatedFormat.gif.maxTierFps;
  static int get gifMaxTierWidth => MiningAnimatedFormat.gif.maxTierWidth;

  /// 音频质量有序档位（索引 0..2）：低→高。
  /// 档 0 = 旧压缩档（单声道 64k），档 1 = 旧高保真档（立体声 128k），档 2 = 最高（立体声
  /// 192k）。BUG-1039 前档 2 叫「原片」，但 192k AAC 是有损重编码、并非原片，故一并改名。
  static const List<({int channels, String bitrate})> audioTiers = [
    (channels: 1, bitrate: '64k'), // 0 标准（默认=旧压缩档）
    (channels: 2, bitrate: '128k'), // 1 高音质（=旧高保真档）
    (channels: 2, bitrate: '192k'), // 2 最高
  ];

  static const int imageTierCount = 4;
  static const int audioTierCount = 3;

  /// 默认图片档（= 旧压缩档，保持现状）。
  static const int defaultImageTier = 1;

  /// 默认音频档（= 旧压缩档，单声道 64k）。
  static const int defaultAudioTier = 0;

  /// 满档索引（最高档，供 UI / 调用点判定「滑块顶格」语义）。
  static const int imageTierMax = imageTierCount - 1;

  static int _clampImageTier(int tier) =>
      tier < 0 ? 0 : (tier >= imageTierCount ? imageTierCount - 1 : tier);

  static int _clampAudioTier(int tier) =>
      tier < 0 ? 0 : (tier >= audioTierCount ? audioTierCount - 1 : tier);

  /// 具名预设：默认档组合（图片标准档 1 + 音频标准档 0），逐字节 = TODO-646 现状。
  /// 供不读用户偏好的调用点/测试当默认媒体档用（与 `resolve(imageTier:1, audioTier:0)` 等价）。
  static const MiningMediaCompression compressed = MiningMediaCompression(
    audioChannels: 1,
    audioBitrate: '64k',
    gifFps: 8,
    gifWidth: 480,
    screenshotMaxLongEdge: 1000,
    screenshotQuality: 90,
  );

  /// 具名预设：高保真档组合（图片高清档 2 + 音频高音质档 1），= 旧「关闭压缩」。
  static const MiningMediaCompression highFidelity = MiningMediaCompression(
    audioChannels: 2,
    audioBitrate: '128k',
    gifFps: 12,
    gifWidth: 720,
    screenshotMaxLongEdge: 2000,
    screenshotQuality: 95,
  );

  /// 据图片/动图清晰度档 [imageTier] + 音频质量档 [audioTier] 组装媒体档（越界自动夹取）。
  ///
  /// 顶格档（[imageTierMax]）的动图参数取自 [format] 自己声明的
  /// [MiningAnimatedFormat.maxTierFps]/[MiningAnimatedFormat.maxTierWidth]——AVIF 拿
  /// 更宽松的 24fps/1440px，WebP/GIF 拿 12fps/960px，**都是有限值**。判据不是「有没有
  /// 帧间压缩」而是「这一档在 10 秒 cue 上限下跑不跑得动」，实测依据见
  /// [MiningAnimatedFormat] 文档。
  ///
  /// 低三档与格式无关：它们的有限值对三种编码器同样有意义，不按格式分叉，免得同一个
  /// 滑块位置在不同格式下含义漂开。截图侧的原图直通语义自始至终没变。
  ///
  /// 默认 [MiningAnimatedFormat.gif] 让未传 format 的既有调用点/测试逐字节等价。
  ///
  /// [audioFormat] 必填：每个制卡调用点都要表态用哪种句子音频格式，漏传就编不过——
  /// 不留「忘了传就静默用 AAC」的默认值。
  static MiningMediaCompression resolve({
    required int imageTier,
    required int audioTier,
    required SentenceAudioFormat audioFormat,
    MiningAnimatedFormat format = MiningAnimatedFormat.gif,
  }) {
    final int tier = _clampImageTier(imageTier);
    final ({int gifFps, int gifWidth, int maxLongEdge, int quality}) img =
        imageTiers[tier];
    final ({int channels, String bitrate}) aud =
        audioTiers[_clampAudioTier(audioTier)];
    final bool topTier = tier == imageTierMax;
    return MiningMediaCompression(
      audioFormat: audioFormat,
      audioChannels: aud.channels,
      audioBitrate: aud.bitrate,
      gifFps: topTier ? format.maxTierFps : img.gifFps,
      gifWidth: topTier ? format.maxTierWidth : img.gifWidth,
      screenshotMaxLongEdge: img.maxLongEdge,
      screenshotQuality: img.quality,
    );
  }
}

/// 把一条 ffmpeg 失败摘要落进日志。
///
/// [diagnosticOnly] = 这条失败**是预期内的正常结果，不是 app 出错**。两种调用方都算：
/// * **能力探测**：调用方还会用降级参数再试一次（GIF 编码器/滤镜链回退），中途失败是
///   正常降级路径；
/// * **best-effort 产线**（BUG-1867，书架封面回填）：失败就是**终局**，没有重试，但
///   「这文件给不出封面」（无视频流的 BDMV 音轨 m2ts、seek 落空、torrent 还没下完）
///   本来就是预期内结果——书架显示占位图就是给用户的反馈。
///
/// 两者共用同一条通道：走 [ErrorLogService.logDiagnostic]，**不计入错误计数、不落盘**，
/// 转入日志页的「诊断/取证」分节，随复制/分享/上传一并带走（降严重性，不删证据）。
/// 否则走 [ErrorLogService.log] 进用户可见错误列表。默认 false = 既有行为逐字等价。
void _logFfmpegSummary(
  String source,
  String summary,
  StackTrace stack, {
  required bool diagnosticOnly,
}) {
  if (diagnosticOnly) {
    engineLog.logDiagnostic(source, summary);
  } else {
    engineLog.log(source, summary, stack);
  }
}

void _reportFfmpegFailure(
  String source,
  FfmpegRunResult result,
  FfmpegFailureReporter? onFailure, {
  bool diagnosticOnly = false,
}) {
  final String summary = result.failureSummary;
  onFailure?.call(summary);
  _logFfmpegSummary(
    source,
    summary,
    StackTrace.current,
    diagnosticOnly: diagnosticOnly,
  );
}

void _reportFfmpegProcessException(
  String source,
  ProcessException exception,
  StackTrace stack,
  FfmpegFailureReporter? onFailure, {
  bool diagnosticOnly = false,
}) {
  final String summary = describeFfmpegProcessException(exception);
  onFailure?.call(summary);
  _logFfmpegSummary(source, summary, stack, diagnosticOnly: diagnosticOnly);
}

/// TODO-1005 / BUG-472：「ffmpeg 还没跑」的早返回（零长/错位区间、输入缺失）统一上报：
/// 同时进 ErrorLogService（in-app 日志页）+ 回调 onFailure（供传 reporter 的制卡路径
/// 向用户解释）。不改变返回值，仅补可诊断日志。
void _reportFfmpegEarlyReturn(
  String source,
  String summary,
  FfmpegFailureReporter? onFailure,
) {
  onFailure?.call(summary);
  engineLog.log(source, summary, StackTrace.current);
}

void _reportFfmpegUnexpectedException(
  String source,
  Object error,
  StackTrace stack,
  FfmpegFailureReporter? onFailure, {
  bool diagnosticOnly = false,
}) {
  final String summary = error.toString();
  onFailure?.call(summary);
  _logFfmpegSummary(source, summary, stack, diagnosticOnly: diagnosticOnly);
}

/// Desktop (Windows/Linux/macOS) audio-clip extraction via ffmpeg.
///
/// On Android the sentence-audio clip used for Anki mining is cut by the native
/// `TtsChannelHandler` (MediaExtractor + AacAdtsCueAudioRewriter). There is no
/// native handler off Android, so desktop builds fall back to ffmpeg here.
///
/// ffmpeg is resolved from the `FUSHI_FFMPEG` env var (absolute path), else
/// `ffmpeg` on PATH. If ffmpeg is absent the call returns null — the same
/// no-audio outcome as before, never a crash.

/// Builds the ffmpeg argument list to cut `[startMs, endMs)` out of [inputPath]
/// and re-encode it to AAC at [outputPath]. Pure (no IO) so it is unit-testable.
///
/// `-ss`/`-t` precede `-i` for fast input seeking (a multi-hour audiobook is not
/// decoded from 0); audio seeking is frame-accurate enough for sentence clips.
///
/// [audioStreamIndex] selects which audio stream to cut (ffmpeg `-map
/// 0:a:<idx>`, 0-based ordinal among the input's audio streams). null/negative
/// leaves ffmpeg's default audio-stream selection (the first / default track) —
/// used for audiobook clips (single audio) and when the user has not switched
/// the video's audio track. A multi-audio video (e.g. JP + EN dub) passes the
/// currently-selected track's ordinal so the clip matches what the user hears.
///
/// [tempo] time-stretches the cut clip by that factor (`-af atempo=…`, pitch
/// preserved) so a card mined while the audiobook plays at 1.5× carries audio
/// at 1.5×. null / 1.0 (within [kFfmpegTempoEpsilon]) adds no filter — the
/// historical byte-identical output. The range is still expressed in **source**
/// time (`-ss`/`-t` precede `-i`, so `-t` is the input duration); only the
/// output shrinks/grows by the factor.
///
/// [frontCenterOnly] keeps only the front-centre channel FC of a multichannel
/// track (`-af pan=mono|c0=FC`, chained before any atempo stage), which is where
/// film / anime mixes put the dialogue — the sentence clip loses most of the
/// music and effects (feedback pNF2ZL7Kfc). The output is then mono whatever
/// [audioChannels] says. The caller must have checked the track really has FC
/// (`channelLayoutHasFrontCenter` / [probeAudioStreamChannelLayout]): `pan` on a
/// layout without FC silently produces a silent clip. false (default) leaves the
/// argument list byte-identical to before.
List<String> buildFfmpegClipArgs({
  required String inputPath,
  required int startMs,
  required int endMs,
  required String outputPath,
  int? audioStreamIndex,
  int? audioStreamCount,
  // TODO-757 压缩开关：默认压缩档（单声道 64k，= TODO-646 现状）。关闭压缩时调用
  // 点传立体声 128k（高保真档）。默认值保持现状，纯函数不读全局偏好。
  int audioChannels = 1,
  String audioBitrate = '64k',
  // BUG-891：远端自签主机的 TLS 证书 SHA-256 钉扎指纹（透传给 ffmpeg），非远端/公网源为 null。
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
  // 有声书倍速制卡：句子音频按播放倍速变速不变调（`-af atempo=…`）。null / 1.0 不加滤镜。
  double? tempo,
  // 视频制卡只取多声道的中置声道 FC（人声）。false = 现状（逐字节不变）。
  bool frontCenterOnly = false,
  // 制卡句子音频跟随播放音量（反馈 d7mXlstcv9 / #3405）：片段整体增益（dB，`-af volume=…dB`）。
  // null / ≈0 不加滤镜（逐字节不变）。
  double? gainDb,
}) {
  final double startSeconds = startMs / 1000.0;
  final double durationSeconds = (endMs - startMs) / 1000.0;
  final int? explicitAudio = resolveAudioMapIndex(
    audioStreamIndex: audioStreamIndex,
    audioStreamCount: audioStreamCount,
  );
  final String? tempoFilter = buildFfmpegSentenceAudioFilter(
    tempo: tempo,
    frontCenterOnly: frontCenterOnly,
    gainDb: gainDb,
  );
  return <String>[
    '-y',
    ...buildFfmpegRemoteInputArgs(
      inputPath,
      tlsPinSha256: tlsPinSha256,
      httpHeaders: httpHeaders,
    ),
    '-ss',
    startSeconds.toStringAsFixed(3),
    '-t',
    durationSeconds.toStringAsFixed(3),
    '-i',
    inputPath,
    '-vn',
    // BUG-2011：源整集/整本的章节表绝不能跟进句子音频。ffmpeg 默认等价
    // `-map_chapters 0`，mp4 系容器的 muxer 会为此建一条与最后一个章节等长的
    // chapter text track，把 `mvhd.duration` 拉满 —— 一段 3 秒的句子音频，容器头
    // 会写着整集的 21 分钟，播放器据此画进度条。
    //
    // 桌面/Android 的输出是 `.aac`（裸 ADTS，无容器，本就不受影响），但 **iOS 走
    // `.m4a`**（[SentenceAudioFormat.extensionFor]），那条链路是真中招的。这里无
    // 条件给而不按扩展名分支：实测 `.aac` 加与不加产出的字节数完全一致，多一个
    // 分支只会多一处能写错的地方。
    '-map_chapters',
    '-1',
    if (explicitAudio != null) ...<String>[
      '-map',
      // 尾随 '?'：越界音轨映射降级回退默认轨而非硬失败（BUG-345）。
      '0:a:$explicitAudio?',
    ],
    // 有声书倍速制卡：滤镜放在编码器之前，对裁出的片段整体变速。桌面统一 FFmpeg
    // 与移动端 ffmpeg_kit_next_flutter 都带 atempo（旧 ffmpeg-min 自配方编入 atempo 起即可用）。
    if (tempoFilter != null) ...<String>['-af', tempoFilter],
    // 编码器跟着 [outputPath] 的扩展名走（`.aac` / `.m4a` → AAC，`.mp3` → LAME，
    // 拍板 KVaud-OVEf），见 [sentenceAudioCodecArgs]。
    // TODO-646 近无损压缩 + TODO-757 压缩开关：句子音频是人声短片段，压缩档单声道
    // 64k 听感接近透明、比默认（立体声 ~128k）省一半以上体积。`-ac` 下混声道、
    // `-b:a` 钉比特率，由 [audioChannels]/[audioBitrate] 决定（压缩档 1/64k=现状，
    // 高保真档 2/128k）。桌面句子音频与视频 cue 音频共用本函数，两条链路同时受益。
    ...sentenceAudioCodecArgs(
      outputPath: outputPath,
      // 中置声道已是单声道：`-ac 2` 只会把同一路复制成两路，白占一倍体积。
      channels: frontCenterOnly ? 1 : audioChannels,
      bitrate: audioBitrate,
    ),
    outputPath,
  ];
}

/// `-af` 里取中置声道 FC 的那一段（输出单声道）。
const String kFfmpegFrontCenterFilter = 'pan=mono|c0=FC';

/// 句子音频的整条 `-af` 链：先取中置声道（[frontCenterOnly]），再变速
/// （[buildFfmpegAtempoFilter]），最后整体增益（[buildFfmpegVolumeFilter]）。都不要时
/// 返回 null（不加 `-af`，= 现状）。纯函数。
String? buildFfmpegSentenceAudioFilter({
  double? tempo,
  bool frontCenterOnly = false,
  double? gainDb,
}) {
  final String? atempo = buildFfmpegAtempoFilter(tempo);
  final String? volume = buildFfmpegVolumeFilter(gainDb);
  final List<String> stages = <String>[
    if (frontCenterOnly) kFfmpegFrontCenterFilter,
    if (atempo != null) atempo,
    if (volume != null) volume,
  ];
  return stages.isEmpty ? null : stages.join(',');
}

/// 比这更小的增益（dB）听不出来，不加滤镜（保持参数逐字节不变）。
const double kFfmpegGainEpsilonDb = 0.005;

/// `-af` 里整体增益的那一段：`volume=-7.50dB`。null / 非有限 / ≈0 返回 null。纯函数。
String? buildFfmpegVolumeFilter(double? gainDb) {
  if (gainDb == null || !gainDb.isFinite) return null;
  if (gainDb.abs() < kFfmpegGainEpsilonDb) return null;
  return 'volume=${gainDb.toStringAsFixed(2)}dB';
}

/// ffprobe 参数：只读 [inputPath] 第 [audioStreamIndex] 条音轨（`a:N`）的声道布局与
/// 声道数，JSON 输出。远端输入带上与裁剪同一组连接参数（UA / Referer / TLS 钉扎）。纯函数。
List<String> buildFfprobeAudioChannelLayoutArgs({
  required String inputPath,
  required int audioStreamIndex,
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
}) => <String>[
  ...buildFfmpegRemoteInputArgs(
    inputPath,
    tlsPinSha256: tlsPinSha256,
    httpHeaders: httpHeaders,
  ),
  '-v',
  'error',
  '-select_streams',
  'a:${audioStreamIndex < 0 ? 0 : audioStreamIndex}',
  '-show_entries',
  'stream=channels,channel_layout',
  '-of',
  'json',
  inputPath,
];

/// 解析 [buildFfprobeAudioChannelLayoutArgs] 的输出：首条流的 `(layout, channels)`；
/// 解析不了 / 没有流时两者都是 null。纯函数，绝不抛。
({String? layout, int? channels}) parseFfprobeAudioChannelLayout(
  String stdout,
) {
  try {
    final Object? decoded = jsonDecode(stdout.trim());
    if (decoded is! Map) return (layout: null, channels: null);
    final Object? streams = decoded['streams'];
    if (streams is! List || streams.isEmpty) {
      return (layout: null, channels: null);
    }
    final Object? first = streams.first;
    if (first is! Map) return (layout: null, channels: null);
    final Object? layout = first['channel_layout'];
    final Object? channels = first['channels'];
    return (
      layout: layout is String && layout.trim().isNotEmpty
          ? layout.trim()
          : null,
      channels: channels is num ? channels.toInt() : null,
    );
  } catch (_) {
    return (layout: null, channels: null);
  }
}

/// 探测 [inputPath] 第 [audioStreamIndex] 条音轨的声道布局（中置声道取音前的确认，
/// 播放器没报布局时才用）。ffprobe 不可用 / 超时 / 解析不了时两者都是 null，绝不抛。
Future<({String? layout, int? channels})> probeAudioStreamChannelLayout({
  required String inputPath,
  required int audioStreamIndex,
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
  Duration timeout = const Duration(seconds: 20),
}) async {
  try {
    final FfmpegRunResult result = await resolveFfmpegBackend().runProbe(
      buildFfprobeAudioChannelLayoutArgs(
        inputPath: inputPath,
        audioStreamIndex: audioStreamIndex,
        tlsPinSha256: tlsPinSha256,
        httpHeaders: httpHeaders,
      ),
      timeout,
    );
    if (result.returnCode != 0) return (layout: null, channels: null);
    return parseFfprobeAudioChannelLayout(result.output);
  } catch (e) {
    // 缺 ffprobe / 远端打不开是正常降级（调用方按「布局未知」回退并提示），不是错误。
    engineLog.logDiagnostic('probeAudioStreamChannelLayout', e);
    return (layout: null, channels: null);
  }
}

/// [buildFfmpegAtempoFilter] treats a tempo this close to 1.0 as "no change".
/// Audiobook speed pickers step in 0.05/0.25 increments, so anything inside the
/// band is float noise from the player, not a user choice.
const double kFfmpegTempoEpsilon = 0.001;

/// Smallest / largest factor a single `atempo` instance accepts (FFmpeg
/// libavfilter/af_atempo.c: `[0.5, 100.0]`). Outside that band the filter must
/// be chained (`atempo=0.5,atempo=0.8` for 0.4×).
const double kFfmpegAtempoMin = 0.5;
const double kFfmpegAtempoMax = 100.0;

/// Builds the `-af` value that time-stretches audio by [tempo] with pitch
/// preserved, or null when [tempo] is null / non-finite / non-positive / within
/// [kFfmpegTempoEpsilon] of 1.0 (no filter — byte-identical to the historical
/// output). Factors outside a single atempo's `[0.5, 100]` range are chained so
/// any positive factor is representable; each stage is printed with 3 decimals
/// (ffmpeg parses `atempo=1.500`), matching `-ss`/`-t` formatting.
String? buildFfmpegAtempoFilter(double? tempo) {
  if (tempo == null || !tempo.isFinite || tempo <= 0) {
    return null;
  }
  if ((tempo - 1.0).abs() <= kFfmpegTempoEpsilon) {
    return null;
  }
  final List<String> stages = <String>[];
  double remaining = tempo;
  while (remaining < kFfmpegAtempoMin) {
    stages.add('atempo=${kFfmpegAtempoMin.toStringAsFixed(3)}');
    remaining /= kFfmpegAtempoMin;
  }
  while (remaining > kFfmpegAtempoMax) {
    stages.add('atempo=${kFfmpegAtempoMax.toStringAsFixed(3)}');
    remaining /= kFfmpegAtempoMax;
  }
  stages.add('atempo=${remaining.toStringAsFixed(3)}');
  return stages.join(',');
}

/// Builds the ffmpeg argument list that time-stretches the whole of
/// [inputPath] by [tempo] (pitch preserved, `-af atempo=…`) and re-encodes it at
/// [outputPath] with the encoder its extension names ([sentenceAudioCodecArgs]). Returns null when [tempo] needs no filter (see
/// [buildFfmpegAtempoFilter]) — callers then keep the original file. Pure (no
/// IO) so it is unit-testable.
///
/// TTS 倍速（查词 / 制卡的 TTS 兜底发音）：合成出的整段短音频按用户设定的倍速
/// 变速不变调。编码参数与句子音频同一压缩档（单声道 64k），格式随输出扩展名。
List<String>? buildFfmpegRetempoArgs({
  required String inputPath,
  required String outputPath,
  required double tempo,
  int audioChannels = 1,
  String audioBitrate = '64k',
}) {
  final String? tempoFilter = buildFfmpegAtempoFilter(tempo);
  if (tempoFilter == null) return null;
  return <String>[
    '-y',
    '-i',
    inputPath,
    '-vn',
    '-map_chapters',
    '-1',
    '-af',
    tempoFilter,
    ...sentenceAudioCodecArgs(
      outputPath: outputPath,
      channels: audioChannels,
      bitrate: audioBitrate,
    ),
    outputPath,
  ];
}

/// Time-stretches [inputPath] by [tempo] into [outputPath] via ffmpeg (see
/// [buildFfmpegRetempoArgs]). Returns [outputPath] on success; returns
/// [inputPath] unchanged when [tempo] needs no filter; returns null when the
/// input is missing, ffmpeg is unavailable or the encode failed (logged, and
/// reported through [onFailure]).
Future<String?> retempoAudioFileViaFfmpeg({
  required String inputPath,
  required String outputPath,
  required double tempo,
  FfmpegFailureReporter? onFailure,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final List<String>? args = buildFfmpegRetempoArgs(
    inputPath: inputPath,
    outputPath: outputPath,
    tempo: tempo,
  );
  if (args == null) return inputPath;
  if (!await File(inputPath).exists()) {
    _reportFfmpegEarlyReturn(
      'retempoAudioFileViaFfmpeg',
      'input audio file does not exist: $inputPath (tempo=$tempo)',
      onFailure,
    );
    return null;
  }
  final File output = File(outputPath);
  try {
    output.parent.createSync(recursive: true);
    final FfmpegRunResult result = await _runFfmpeg(args, timeout);
    if (result.returnCode == 0 &&
        output.existsSync() &&
        output.lengthSync() > 0) {
      return outputPath;
    }
    if (output.existsSync()) {
      try {
        output.deleteSync();
      } catch (_) {}
    }
    _reportFfmpegFailure('retempoAudioFileViaFfmpeg', result, onFailure);
    return null;
  } on ProcessException catch (e, stack) {
    _reportFfmpegProcessException(
      'retempoAudioFileViaFfmpeg',
      e,
      stack,
      onFailure,
    );
    return null;
  } catch (e, stack) {
    _reportFfmpegUnexpectedException(
      'retempoAudioFileViaFfmpeg',
      e,
      stack,
      onFailure,
    );
    return null;
  }
}

/// Builds the ffmpeg argument list to extract the embedded cover art of
/// [inputPath] into [outputPath] (re-encoded to the output extension, e.g. jpg).
List<String> buildFfmpegCoverArgs({
  required String inputPath,
  required String outputPath,
}) {
  return <String>[
    '-y',
    '-i',
    inputPath,
    '-an',
    '-frames:v',
    '1',
    '-update',
    '1',
    outputPath,
  ];
}

/// Extracts the embedded cover art of [audioPath] into [outputPath] via ffmpeg.
/// Returns [outputPath] if a cover was written, else null (no cover / no ffmpeg
/// / error). Does not treat a non-zero ffmpeg exit as fatal — a file with no
/// cover stream simply produces no output.
Future<String?> extractEmbeddedCoverViaFfmpeg({
  required String audioPath,
  required String outputPath,
}) async {
  // 导入 / 扫描路径（BUG-5605 审查后修正）：必达检查，卷慢就等，不静默没封面。
  if (!await awaitMediaPathExists(audioPath)) return null;
  final File output = File(outputPath);
  try {
    output.parent.createSync(recursive: true);
    final FfmpegRunResult result = await _runFfmpeg(
      buildFfmpegCoverArgs(inputPath: audioPath, outputPath: outputPath),
      const Duration(seconds: 30),
    );
    final int? code = result.returnCode;
    if (code == null) {
      // Timed out / killed: drop any partial output.
      if (output.existsSync()) {
        try {
          output.deleteSync();
        } catch (_) {}
      }
      return null;
    }
    // ffmpeg exits non-zero when there is no cover stream; rely on the output.
    if (output.existsSync() && output.lengthSync() > 0) return outputPath;
    return null;
  } on ProcessException catch (e, stack) {
    engineLog.log('extractEmbeddedCoverViaFfmpeg', e, stack);
    return null;
  } catch (e, stack) {
    engineLog.log('extractEmbeddedCoverViaFfmpeg', e, stack);
    return null;
  }
}

/// TODO-1045 M4B 元数据：从音频容器 tag 读到的标题/作者/专辑。不可变值对象（纯数据，
/// 可单测、可在隔离中构造）。任一字段为 null 表示该 tag 缺失/空。
class AudioMetadata {
  const AudioMetadata({this.title, this.author, this.album});

  /// 容器 `title` tag（M4B 的 `©nam` 由 ffprobe 归一为 `title`）。
  final String? title;

  /// 容器 `artist` tag（M4B 的 `©ART` → `artist`）。有声书作者/朗读者。
  final String? author;

  /// 容器 `album` tag（M4B 的 `©alb` → `album`）。系列名，暂不回填但一并解析备用。
  final String? album;

  /// 三个字段全空（无任何可用 tag）。
  bool get isEmpty => title == null && author == null && album == null;
}

/// Builds the ffprobe argument list that prints [inputPath] 的 `format.tags` 为
/// JSON（镜像 [buildFfmpegCoverArgs] 的纯函数风格，无 IO，可单测）。
///
/// `-v quiet` 压掉 banner/进度，`-print_format json -show_format` 让 ffprobe 只把
/// 容器级信息（含 `format.tags`）以合法 JSON 写 stdout。M4B 的 iTunes 原子
/// （`©nam`/`©ART`/`©alb`）由 ffprobe 归一成 `title`/`artist`/`album` 键。
List<String> buildFfprobeFormatTagsArgs({required String inputPath}) {
  return <String>[
    '-v',
    'quiet',
    '-print_format',
    'json',
    '-show_format',
    inputPath,
  ];
}

/// **纯函数**：从 ffprobe `-show_format -print_format json` 的 stdout 解析出
/// [AudioMetadata]。读 `format.tags` 下的 title/artist/album，**键名大小写不敏感**
/// （不同容器写 `TITLE`/`title`/`Title`）。空白值归一成 null。解析失败 / 非预期结构
/// 返回全空 [AudioMetadata]（绝不抛，调用方据此回退文件名兜底）。
AudioMetadata parseAudioMetadataFromFfprobeJson(String probeStdout) {
  final String trimmed = probeStdout.trim();
  if (trimmed.isEmpty) return const AudioMetadata();
  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    return const AudioMetadata();
  }
  if (decoded is! Map) return const AudioMetadata();
  final Object? format = decoded['format'];
  if (format is! Map) return const AudioMetadata();
  final Object? tags = format['tags'];
  if (tags is! Map) return const AudioMetadata();

  // 大小写不敏感取键：把所有 tag 键小写化后查。首个非空值胜出。
  final Map<String, String> lower = <String, String>{};
  tags.forEach((Object? k, Object? v) {
    if (k is String && v != null) {
      final String key = k.toLowerCase();
      final String value = v.toString().trim();
      if (value.isNotEmpty && !lower.containsKey(key)) {
        lower[key] = value;
      }
    }
  });
  return AudioMetadata(
    title: lower['title'],
    author: lower['artist'],
    album: lower['album'],
  );
}

/// Extracts the container-level [AudioMetadata] (title/artist/album tags) of
/// [inputPath] via ffprobe. Returns null when the input is missing, ffprobe is
/// unavailable (mobile CLI absent — the Kit backend handles mobile), the probe
/// times out, or no usable tags were found — the same graceful degradation as
/// [extractEmbeddedCoverViaFfmpeg]，调用方回退文件名兜底，绝不崩。
Future<AudioMetadata?> extractAudioMetadataViaFfprobe({
  required String inputPath,
}) async {
  // 导入 / 扫描路径（BUG-5605 审查后修正）：必达检查，卷慢就等，不静默没元数据。
  if (!await awaitMediaPathExists(inputPath)) return null;
  try {
    final FfmpegRunResult result = await resolveFfmpegBackend().runProbe(
      buildFfprobeFormatTagsArgs(inputPath: inputPath),
      const Duration(seconds: 15),
    );
    if (result.returnCode == null) return null; // timed out / killed
    final AudioMetadata meta = parseAudioMetadataFromFfprobeJson(result.output);
    return meta.isEmpty ? null : meta;
  } on ProcessException catch (e, stack) {
    engineLog.log('extractAudioMetadataViaFfprobe', e, stack);
    return null;
  } catch (e, stack) {
    engineLog.log('extractAudioMetadataViaFfprobe', e, stack);
    return null;
  }
}

/// Builds the ffmpeg argument list to grab a single frame from [inputPath] at
/// [atSeconds] (input seek, fast) and write it to [outputPath] (the output
/// extension, e.g. `.jpg`, picks the encoder). Pure (no IO) so it is
/// unit-testable.
///
/// `-ss <atSeconds>` precedes `-i` for fast input seeking (a multi-GB episode is
/// not decoded from 0). [atSeconds] is clamped to >= 0 so a tiny/short video
/// never seeks negative; seeking past the end yields no frame (the extractor
/// then reports null). A non-zero default (e.g. 10s) avoids a black intro frame.
///
/// BUG-1416：[decodeFromStart] 把 `-ss` 挪到 `-i` **之后**（输出定位：从 0 解码、丢弃到
/// 目标时间点再取第一帧）。输入定位依赖容器的索引，而 `MediaRecorder` 产出的 webm
/// **没有 Cues 索引**（浏览器扩展 Netflix 录制片段就是这种），对它做输入定位会落到
/// 最近的关键帧甚至整段失败 —— 那正是「按制卡时刻取帧」不能接受的糊弄。短片段
/// （≤12s）从头解码是毫秒级代价，换来的是「取到的就是那一刻的帧」。
///
/// **长视频（书架封面、本地剧集）绝不能开**：那会从 0 解码整个文件。
List<String> buildFfmpegFrameArgs({
  required String inputPath,
  required String outputPath,
  double atSeconds = 0.0,
  bool decodeFromStart = false,
  // BUG-891：远端自签主机的 TLS 证书 SHA-256 钉扎指纹（透传给 ffmpeg），非远端/公网源为 null。
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
  // TODO-1082：目标宽度（高按原比例，`-2` 保证偶数以满足 yuv420 约束）。进度条
  // 缩略图只显示几百像素宽，让 ffmpeg 在编码前就缩好，省掉全尺寸 JPEG 的编码、
  // 落盘、读回、解码四段开销。null / <=0 表示不缩放（封面等既有调用方的行为不变）。
  int? scaleWidth,
  // BUG-2192：网飞录屏片段裁掉播放器黑边——crop 段排在 scale 之前（先裁后缩，缩放
  // 目标宽度指的是裁后画面）。null / 空 = 不裁。
  String? cropFilter,
  // HDR10 / HLG 源映射到 SDR（[kFfmpegHdrToSdrScaleFilter]），排在缩放之后（小图上做
  // 色彩管理更省）。只由 IO 层按 [ffmpegShouldToneMapToSdr] 置 true，SDR 源逐字不变。
  bool toneMapToSdr = false,
}) {
  final double seek = atSeconds < 0 ? 0.0 : atSeconds;
  final String vfChain = <String>[
    if (cropFilter != null && cropFilter.isNotEmpty) cropFilter,
    if (scaleWidth != null && scaleWidth > 0) 'scale=$scaleWidth:-2',
    if (toneMapToSdr) kFfmpegHdrToSdrScaleFilter,
  ].join(',');
  return <String>[
    '-y',
    ...buildFfmpegRemoteInputArgs(
      inputPath,
      tlsPinSha256: tlsPinSha256,
      httpHeaders: httpHeaders,
    ),
    if (!decodeFromStart) ...<String>['-ss', seek.toStringAsFixed(3)],
    '-i',
    inputPath,
    if (decodeFromStart) ...<String>['-ss', seek.toStringAsFixed(3)],
    '-an',
    if (vfChain.isNotEmpty) ...<String>['-vf', vfChain],
    '-frames:v',
    '1',
    '-update',
    '1',
    outputPath,
  ];
}

/// Grabs a single video frame from [inputPath] at [atSeconds] into [outputPath]
/// via ffmpeg (used as the shelf cover thumbnail). Returns [outputPath] on
/// success, or null if the input is missing, ffmpeg is not installed, or no
/// frame was written (e.g. seek past the end).
///
/// Mirrors [extractEmbeddedCoverViaFfmpeg]: bounded timeout, drops partial
/// output on timeout / failure, never throws for the caller (no ffmpeg on
/// mobile simply means no thumbnail, not a crash).
Future<String?> extractVideoFrameViaFfmpeg({
  required String inputPath,
  required String outputPath,
  double atSeconds = 10.0,
  // BUG-1416：无 Cues 索引的短片段（MediaRecorder webm）用输出定位取准帧，见
  // [buildFfmpegFrameArgs]。长视频保持默认 false（输入定位，快）。
  bool decodeFromStart = false,
  FfmpegFailureReporter? onFailure,
  // BUG-891：远端自签主机的 TLS 证书 SHA-256 钉扎指纹（透传给 ffmpeg），非远端/公网源为 null。
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
  // BUG-1867：调用方是 best-effort 后台产线（书架封面回填）——「这文件给不出帧」是
  // 预期内的正常结果（无视频流的 BDMV 音轨 m2ts、seek 落在空洞区…），与上游
  // [extractEmbeddedVideoCoverViaFfmpeg] 把「容器没有内嵌封面」判为正常同层。置 true
  // 时这条失败**不计入错误计数、不落盘**，转入日志页的诊断/取证分节（证据仍随复制
  // /上传带走）。ffmpeg **根本起不来**（ProcessException）仍是真错误，不受本开关影响。
  bool diagnosticOnly = false,
  // TODO-1082：缩略图消费方按目标宽度出图（见 [buildFfmpegFrameArgs]）；null 保持原尺寸。
  int? scaleWidth,
  // BUG-2192：先裁再缩的 crop 滤镜段（`crop=…`），null = 不裁（既有调用方逐字不变）。
  String? cropFilter,
  // BUG-5605：调用方已自己确认输入在（缩略图取帧器用有界探测 `probeVideoMember` 自管
  // 可达性状态），这里不再重复判存在。默认 false：本函数自己做必达检查。
  bool inputPresenceChecked = false,
  // BUG-5605：ffmpeg 跑满时限被杀（无退出码）时回调。缩略图取帧器据此判断「源读不动」
  // 并停止重试，而不是从失败摘要里猜。
  void Function()? onTimedOut,
}) async {
  // 原盘成员（蓝光分集 `00001.p03.mpls` 是虚拟路径）按背后的真实文件判在不在；
  // ffmpeg 后端会把它改写成 concat 输入（BUG-5312）。
  // BUG-5605：异步判存在——同步 stat 在网络盘上曾把 UI 冻住 7～23 s（缩略图预取）。
  // 调用方大多在导入 / 换封面 / 制卡截取这类必达路径上，所以是无时限的必达检查（卷
  // 慢就等）；推测性的缩略图取帧器自己做有界探测，经 [inputPresenceChecked] 跳过这里。
  if (!inputPresenceChecked &&
      !_isRemoteFfmpegInput(inputPath) &&
      !await awaitVideoMemberExists(inputPath)) {
    return null;
  }
  // BUG-2496：ffmpeg 不直写 outputPath。书架/更新中心在它写到一半时重建就会读到
  // 半截 JPEG（头合法、无 EOI）→ 渲染层 `Invalid image data`。先写同扩展名的
  // staged 文件，校验完整后再原子发布（发布入口顺带驱逐该路径解码缓存）。
  final File staged = File(stagedCoverPath(outputPath));
  try {
    staged.parent.createSync(recursive: true);
    final bool toneMapToSdr = await ffmpegShouldToneMapToSdr(
      inputPath,
      inputArgs: buildFfmpegRemoteInputArgs(
        inputPath,
        tlsPinSha256: tlsPinSha256,
        httpHeaders: httpHeaders,
      ),
    );
    final FfmpegRunResult result = await _runFfmpeg(
      buildFfmpegFrameArgs(
        inputPath: inputPath,
        outputPath: staged.path,
        atSeconds: atSeconds,
        decodeFromStart: decodeFromStart,
        tlsPinSha256: tlsPinSha256,
        httpHeaders: httpHeaders,
        scaleWidth: scaleWidth,
        cropFilter: cropFilter,
        toneMapToSdr: toneMapToSdr,
      ),
      const Duration(seconds: 30),
    );
    final int? code = result.returnCode;
    if (code == null) onTimedOut?.call();
    if (code == 0 && staged.existsSync() && staged.lengthSync() > 0) {
      try {
        await publishStagedCoverFile(staged: staged, destPath: outputPath);
        return outputPath;
      } on CoverImageInvalidException catch (e) {
        // ffmpeg 退出 0 却给了个不完整的图（极罕见：磁盘满 / 被杀）——按失败走，
        // 与下面的非零退出同一条报告链，不留坏文件。
        _reportFfmpegFailure(
          'extractVideoFrameViaFfmpeg',
          FfmpegRunResult(
            returnCode: code,
            output: '${result.output}\n$e',
            executable: result.executable,
            attemptedExecutables: result.attemptedExecutables,
            fallbackReason: result.fallbackReason,
          ),
          onFailure,
          diagnosticOnly: diagnosticOnly,
        );
        return null;
      }
    }
    if (staged.existsSync()) {
      try {
        staged.deleteSync();
      } catch (_) {}
    }
    _reportFfmpegFailure(
      'extractVideoFrameViaFfmpeg',
      result,
      onFailure,
      diagnosticOnly: diagnosticOnly,
    );
    return null;
  } on ProcessException catch (e, stack) {
    _reportFfmpegProcessException(
      'extractVideoFrameViaFfmpeg',
      e,
      stack,
      onFailure,
    );
    return null;
  } catch (e, stack) {
    _reportFfmpegUnexpectedException(
      'extractVideoFrameViaFfmpeg',
      e,
      stack,
      onFailure,
    );
    return null;
  }
}

/// 视频制卡用：把 `[startMs, endMs)` 这段 cue 时间窗导出成**循环动图 GIF**
/// （用户要的「cue 时间段的动图」而非单帧截图）。纯函数（无 IO），可单测。
///
/// 单次 ffmpeg 调用内做两遍调色板（`palettegen`/`paletteuse`）以避免低质抖动：
/// `fps=[fps],scale=[width]:-2:lanczos,split → palettegen → paletteuse`。
/// `-2` 让高度按宽度等比且取偶（gif 编码要求偶数维度）。`-ss`/`-t` 置于 `-i` 前做
/// 快速输入定位（多 GB 剧集不从 0 解码）。时长 clamp 到 `(0, maxDurationMs]`：cue 太长
/// 时只取前段，避免 gif 体积/耗时爆炸；endMs<=startMs 时调用方应已拦截。
List<String> buildFfmpegClipGifArgs({
  required String inputPath,
  required int startMs,
  required int endMs,
  required String outputPath,
  // TODO-646 近无损压缩 + TODO-757 压缩开关：压缩档 cue 封面动图 480px/8fps
  // （TODO-1145 从 320 拉高）；高保真档 720px/12fps（与 app 内视频制卡共用档位）。
  // 默认值保持压缩档（现状），由调用点据压缩开关传值，纯函数不读全局偏好。仍走
  // palettegen/paletteuse 双遍避免抖动。
  int fps = 8,
  int width = 320,
  int maxDurationMs = 10000,
  // BUG-891：远端自签主机的 TLS 证书 SHA-256 钉扎指纹（透传给 ffmpeg），非远端/公网源为 null。
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
}) => buildFfmpegClipAnimatedArgs(
  format: MiningAnimatedFormat.gif,
  inputPath: inputPath,
  startMs: startMs,
  endMs: endMs,
  outputPath: outputPath,
  fps: fps,
  width: width,
  maxDurationMs: maxDurationMs,
  tlsPinSha256: tlsPinSha256,
  httpHeaders: httpHeaders,
);

/// 纯函数：构建「cue 时间窗 → 循环动图」的 ffmpeg 参数表，按 [format] 分派编码器。
/// [buildFfmpegClipGifArgs] 是本函数 `format: gif` 的薄委托（旧调用点/测试逐字等价）。
///
/// 三种格式共享同一段输入定位与时长 clamp，只在**滤镜链 + 编码器**上分叉：
/// - [MiningAnimatedFormat.gif]：`split→palettegen→paletteuse` 双遍调色板（8-bit 调色板
///   格式必须靠它避免抖动），无编码器参数（muxer 按 `.gif` 扩展名选 native gif 编码器）。
/// - [MiningAnimatedFormat.webp]：真彩，**不需要调色板**，滤镜退化成 `fps,scale` 单遍
///   （顺带省掉 GIF 那一遍全量重解码）。编码器 `libwebp_anim`。
/// - [MiningAnimatedFormat.avif]：同样单遍滤镜，编码器 `libsvtav1`（选它而非 libaom：
///   本负载是 16–48 帧的短片，延迟比压缩率重要，且静态链接体积约 3–5MB 对 5–9MB）。
///
/// 三条分支的参数形态已在带 libsvtav1/libwebp 的真实 ffmpeg 上跑通（1080p30 源 4 秒窗，
/// 480px·8fps：AVIF 36 KB / WebP 163 KB / GIF 471 KB）。**统一 FFmpeg 已含这两个
/// 编码器**（`tool/ffmpeg-unified/capabilities.json` 的编码器下限含 `libsvtav1`、
/// `libwebp_anim`）——随包 ffmpeg 的桌面端不会产生注定失败的编码调用。
/// 调用点按 [MiningAnimatedFormat.encodeAttempts] 降级回 GIF 的链路保留为兜底（用户
/// 自带的外部 ffmpeg / Linux 系统 ffmpeg 可能缺编码器），不是随包 ffmpeg 的常态路径。
///
/// `-2` 让高度按宽度等比且取偶（三种编码器都要求偶数维度）。`-ss`/`-t` 置于 `-i` 前做
/// 快速输入定位（多 GB 剧集不从 0 解码）。时长 clamp 到 `(0, maxDurationMs]`。
List<String> buildFfmpegClipAnimatedArgs({
  required MiningAnimatedFormat format,
  required String inputPath,
  required int startMs,
  required int endMs,
  required String outputPath,
  int fps = 8,
  int width = 320,
  int maxDurationMs = 10000,
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
  // BUG-2192：crop 段排在 fps/scale 之前（先裁后缩）。null / 空 = 不裁。
  String? cropFilter,
  // 反馈 ZxyIMK-C5V：true = 动图只播放一次（见 [animatedLoopArgs]）。纯函数不读全局
  // 偏好，由 IO 层（[extractClipGifViaFfmpeg]）按 [miningAnimatedPlayOnceReader] 传值。
  bool playOnce = false,
  // HDR10 / HLG 源映射到 SDR，见 [buildFfmpegFrameArgs] 的同名参数。排在缩放之后、
  // GIF 调色板之前（调色板要按映射后的颜色取）。
  bool toneMapToSdr = false,
}) {
  final double startSeconds = (startMs < 0 ? 0 : startMs) / 1000.0;
  final int rawDur = endMs - startMs;
  final int clampedDur = rawDur > maxDurationMs
      ? maxDurationMs
      : (rawDur < 1 ? 1 : rawDur);
  final double durationSeconds = clampedDur / 1000.0;
  // [fps]<=0 / [width]<=0 表示「源帧率 / 源分辨率」。[MiningMediaCompression.resolve]
  // 已不产出 0（三种格式的顶格档都是有限上限，见 MiningAnimatedFormat 与 BUG-1039），
  // 这条分支只服务直接调用方；命中时对应滤镜段整段省略。
  final StringBuffer pre = StringBuffer();
  if (cropFilter != null && cropFilter.isNotEmpty) pre.write('$cropFilter,');
  if (fps > 0) pre.write('fps=$fps,');
  if (width > 0) pre.write('scale=$width:-2:flags=lanczos,');
  if (toneMapToSdr) pre.write('$kFfmpegHdrToSdrScaleFilter,');

  // GIF 走 filter_complex（palettegen 需要分流），webp/avif 单链走 -vf。两者不能混用
  // 同一个开关：filter_complex 里写不出裸 `-vf` 的等价链而不引入多余的 split。
  final List<String> filterArgs;
  if (format == MiningAnimatedFormat.gif) {
    filterArgs = <String>[
      '-filter_complex',
      '${pre}split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse',
    ];
  } else {
    final String chain = pre.isEmpty
        ? 'null' // 原图档：不降帧不缩放，但 -vf 不接受空串，用 null 滤镜占位。
        : pre.toString().substring(0, pre.length - 1); // 去掉尾逗号
    filterArgs = <String>['-vf', chain];
  }

  return <String>[
    '-y',
    ...buildFfmpegRemoteInputArgs(
      inputPath,
      tlsPinSha256: tlsPinSha256,
      httpHeaders: httpHeaders,
    ),
    '-ss',
    startSeconds.toStringAsFixed(3),
    '-t',
    durationSeconds.toStringAsFixed(3),
    '-i',
    inputPath,
    '-an',
    ...filterArgs,
    ...animatedEncoderArgs(format),
    ...animatedLoopArgs(format, playOnce: playOnce),
    outputPath,
  ];
}

/// 进程级「动图只播放一次」读取器（用户偏好 `mining_animated_play_once`，反馈
/// ZxyIMK-C5V：GIF 制进 Anki 后无限循环，希望像视频片段一样只播一遍）。app 在偏好可读
/// 的那一刻接到 `PreferencesRepository` 上；无头服务端与测试不接 = 循环（存量行为）。
/// 只有 IO 层（真正跑 ffmpeg 的函数）读它，参数构建函数保持纯函数。
bool Function() miningAnimatedPlayOnceReader = () => false;

/// 请求级覆盖 [miningAnimatedPlayOnceReader] 的 zone 键（值为 bool）。
///
/// 反馈 biLEesNqWb：浏览器扩展可以按一个**非激活**配置制卡，那次制卡的「动图只播一次」
/// 必须取那个配置的偏好，而进程级读取器接的是 App 当前生效的偏好。调用方把整次制卡跑在
/// `runZoned(zoneValues: {kMiningAnimatedPlayOnceZoneKey: v})` 里，IO 层经
/// [resolveMiningAnimatedPlayOnce] 优先读 zone 值；不在这种 zone 里时行为不变。
const Object kMiningAnimatedPlayOnceZoneKey = #fushiMiningAnimatedPlayOnce;

/// 当前这次 IO 该用的「动图只播一次」：zone 覆盖（[kMiningAnimatedPlayOnceZoneKey]）
/// 优先，否则进程级 [miningAnimatedPlayOnceReader]。
bool resolveMiningAnimatedPlayOnce() {
  final Object? scoped = Zone.current[kMiningAnimatedPlayOnceZoneKey];
  return scoped is bool ? scoped : miningAnimatedPlayOnceReader();
}

/// 动图循环次数参数。**视频 cue 动图与 galgame 窗口动图共用这一处**。
///
/// 三个 muxer 的 `-loop` 口径不同（Windows 随包 ffmpeg 实测，按字节核对产物）：
/// - GIF：`0` = 写 NETSCAPE2.0 扩展、循环计数 0（无限）；`-1` = 不写该扩展 = 只播一次。
///   GIF muxer 缺省就是 0，所以「不传 -loop」也是无限循环。
/// - WebP（`libwebp_anim`）：写进 ANIM 块的循环计数，`0` = 无限、`1` = 播一次。
/// - AVIF：`0` 时 `elst` 的 repeat 标志位为 1（无限），`1` 时为 0（播一次）。
List<String> animatedLoopArgs(
  MiningAnimatedFormat format, {
  required bool playOnce,
}) {
  if (!playOnce) return const <String>['-loop', '0'];
  switch (format) {
    case MiningAnimatedFormat.gif:
      return const <String>['-loop', '-1'];
    case MiningAnimatedFormat.webp:
    case MiningAnimatedFormat.avif:
      return const <String>['-loop', '1'];
  }
}

/// 按格式给出编码器参数段。**视频 cue 动图与 galgame 窗口动图共用这一处**，避免两条
/// 链路各持一份会漂开的编码参数。
///
/// GIF 返回空：native gif 编码器由 `.gif` 扩展名自动选中，显式 `-c:v gif` 与现状字节
/// 不等价（会改变既有卡片的产出），故不加。
///
/// 为什么质量是**定值而非跟随清晰度档**：清晰度档（[MiningMediaCompression.imageTiers]）
/// 对动图历来只调分辨率与帧率——GIF 是调色板格式，本就没有有损质量旋钮。把档位的
/// `quality`（80..100，为截图 JPEG 设计）接到这里会让顶格档变成 CRF 0（近无损），叠加
/// 顶格档的源分辨率+源帧率直通就是体积失控，正是 BUG-1039 那类「更高档 = 不可用配置」。
/// 下面两个值是实测折中（1080p30 源 4 秒窗：AVIF 36 KB、WebP 163 KB，同窗 GIF 471 KB）。
List<String> animatedEncoderArgs(MiningAnimatedFormat format) {
  switch (format) {
    case MiningAnimatedFormat.gif:
      return const <String>[];
    case MiningAnimatedFormat.webp:
      return const <String>[
        '-c:v',
        'libwebp_anim',
        '-lossless',
        '0',
        '-q:v',
        '75',
        '-pix_fmt',
        'yuv420p',
      ];
    case MiningAnimatedFormat.avif:
      return const <String>[
        '-c:v',
        'libsvtav1',
        // preset 8：SVT-AV1 的 0(慢/小)–13(快/大) 刻度上偏快的一档。本负载只有几十帧，
        // 更慢的 preset 省不下多少字节却成倍拉长用户按下制卡后的等待。
        '-preset',
        '8',
        '-crf',
        '32',
        '-pix_fmt',
        'yuv420p',
      ];
  }
}

/// 把 [inputPath] 的 `[startMs, endMs)` 段导出成循环动图到 [outputPath]（见
/// [buildFfmpegClipAnimatedArgs]）。成功返回 [outputPath]，否则 null（范围非法 / 输入缺失 /
/// ffmpeg 不存在（移动端无 CLI ffmpeg）/ 编码无输出）——调用方据此降级（换格式重试或
/// 回退单帧截图）。
///
/// [format] 决定编码器与 muxer；**调用方必须让 [outputPath] 的扩展名与之一致**
/// （ffmpeg 按扩展名选 muxer），否则会写出名不副实的容器。
///
/// 镜像 [extractAudioSegmentViaFfmpeg]：有界超时、失败/超时清理半成品、对调用方不抛。
Future<String?> extractClipGifViaFfmpeg({
  required String inputPath,
  required int startMs,
  required int endMs,
  required String outputPath,
  FfmpegFailureReporter? onFailure,
  // TODO-757 压缩开关：默认压缩档（480px/8fps，TODO-1145 拉高）；关闭压缩时调用点
  // 传高保真档（720px/12fps，与 app 内视频制卡共用档位）。
  int fps = 8,
  int width = 320,
  // 动图编码格式。默认 gif = 旧行为逐字等价（未传的既有调用点/测试不受影响）。
  MiningAnimatedFormat format = MiningAnimatedFormat.gif,
  // true = 调用方失败后**还会用降级参数再试一次**（换 GIF 重编）。捆绑 ffmpeg 缺
  // libsvtav1/libwebp 时首选格式是 100% 必然失败的能力探测，这类失败只记诊断日志，
  // 不往用户可见的错误日志里每制一张卡塞一条。默认 false = 既有行为逐字等价。
  bool diagnosticOnly = false,
  // BUG-891：远端自签主机的 TLS 证书 SHA-256 钉扎指纹（透传给 ffmpeg），非远端/公网源为 null。
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
  // BUG-2192：先裁再缩的 crop 滤镜段，null = 不裁。
  String? cropFilter,
  // null = 读用户偏好（[miningAnimatedPlayOnceReader]）。
  bool? playOnce,
}) async {
  if (endMs <= startMs) return null;
  if (!await _ffmpegInputExists(inputPath)) return null;

  final File output = File(outputPath);
  try {
    output.parent.createSync(recursive: true);
    final bool toneMapToSdr = await ffmpegShouldToneMapToSdr(
      inputPath,
      inputArgs: buildFfmpegRemoteInputArgs(
        inputPath,
        tlsPinSha256: tlsPinSha256,
        httpHeaders: httpHeaders,
      ),
    );
    final FfmpegRunResult result = await _runFfmpeg(
      buildFfmpegClipAnimatedArgs(
        format: format,
        inputPath: inputPath,
        startMs: startMs,
        endMs: endMs,
        outputPath: outputPath,
        fps: fps,
        width: width,
        tlsPinSha256: tlsPinSha256,
        httpHeaders: httpHeaders,
        cropFilter: cropFilter,
        playOnce: playOnce ?? resolveMiningAnimatedPlayOnce(),
        toneMapToSdr: toneMapToSdr,
      ),
      const Duration(seconds: 120),
    );
    final int? code = result.returnCode;
    if (code == 0 && output.existsSync() && output.lengthSync() > 0) {
      return outputPath;
    }
    if (output.existsSync()) {
      try {
        output.deleteSync();
      } catch (_) {}
    }
    _reportFfmpegFailure(
      'extractClipGifViaFfmpeg',
      result,
      onFailure,
      diagnosticOnly: diagnosticOnly,
    );
    return null;
  } on ProcessException catch (e, stack) {
    // 移动端无 CLI ffmpeg：优雅回退（调用方改用单帧截图）。
    _reportFfmpegProcessException(
      'extractClipGifViaFfmpeg',
      e,
      stack,
      onFailure,
      diagnosticOnly: diagnosticOnly,
    );
    return null;
  } catch (e, stack) {
    _reportFfmpegUnexpectedException(
      'extractClipGifViaFfmpeg',
      e,
      stack,
      onFailure,
      diagnosticOnly: diagnosticOnly,
    );
    return null;
  }
}

/// Builds the ffmpeg argument list to demux the [streamIndex]-th subtitle track
/// of [inputPath] into [outputPath]. Pure (no IO) so it is unit-testable.
///
/// `0:s:$streamIndex` selects the Nth subtitle stream of the (only) input;
/// ffmpeg infers the output subtitle format from [outputPath]'s extension
/// (e.g. `.ass` → ASS), so an embedded ASS track round-trips losslessly.
List<String> buildFfmpegSubtitleArgs({
  required String inputPath,
  required int streamIndex,
  required String outputPath,
}) {
  return <String>[
    '-y',
    '-i',
    inputPath,
    '-map',
    '0:s:$streamIndex',
    outputPath,
  ];
}

/// Demuxes the [streamIndex]-th embedded subtitle track of [inputPath] into
/// [outputPath] via ffmpeg. Returns [outputPath] on success, or null if the
/// input is missing, the stream index is out of range, ffmpeg is not installed,
/// or no subtitle text was written.
///
/// Mirrors [extractAudioSegmentViaFfmpeg]: bounded timeout, drops partial
/// output on timeout / failure, never throws for the caller (a video with no
/// subtitle track is a no-op fallback, not a crash).
Future<String?> extractEmbeddedSubtitleViaFfmpeg({
  required String inputPath,
  required int streamIndex,
  required String outputPath,
}) async {
  if (!await awaitMediaPathExists(inputPath)) return null;

  final File output = File(outputPath);
  try {
    output.parent.createSync(recursive: true);
    // 30s bounds a hung demux; subtitle demuxing is text-only (no re-encode of
    // the multi-GB video), so even a long episode finishes in well under this.
    final FfmpegRunResult result = await _runFfmpeg(
      buildFfmpegSubtitleArgs(
        inputPath: inputPath,
        streamIndex: streamIndex,
        outputPath: outputPath,
      ),
      const Duration(seconds: 30),
    );
    final int? code = result.returnCode;
    if (code == 0 && output.existsSync() && output.lengthSync() > 0) {
      return outputPath;
    }
    if (output.existsSync()) {
      try {
        output.deleteSync();
      } catch (_) {}
    }
    _reportFfmpegFailure('extractEmbeddedSubtitleViaFfmpeg', result, null);
    return null;
  } on ProcessException catch (e, stack) {
    // ffmpeg not installed / not on PATH — graceful no-subtitle fallback.
    engineLog.log('extractEmbeddedSubtitleViaFfmpeg', e, stack);
    return null;
  } catch (e, stack) {
    engineLog.log('extractEmbeddedSubtitleViaFfmpeg', e, stack);
    return null;
  }
}

/// Builds the ffmpeg argument list to demux MANY embedded subtitle tracks of
/// [inputPath] in a **single pass** — one `-i`, then `-map 0:s:i out_i` repeated.
/// Pure (no IO) so it is unit-testable.
///
/// [outputs] maps each subtitle relative stream index (`-map 0:s:N`) to its
/// output path; the path extension drives ffmpeg's output muxer (`.srt`→SubRip,
/// `.ass`→ASS…). Maps are emitted in ascending stream-index order for
/// deterministic args. The whole point: an interleaved multi-GB container is
/// read **once** for every track at once (the read dominates wall-clock), so
/// extracting 8 tracks costs the same as extracting one — switching among tracks
/// no longer re-reads the file each time (BUG-104).
///
/// 末尾再挂一个不落盘的 `-f null` 伴随输出（`-c copy`）：抽取按进度判活
/// （[FfmpegWatchedRunner]，BUG-4838），只映射稀疏的字幕流时 `-progress` 的已处理时间
/// 只在字幕包处跳一下，长段无对白就几分钟不动，会被误判卡死；拷贝视频包让进度跟着
/// 文件读取位置连续推进。与图形字幕抽轨（`buildGraphicSubtitleExtractArgs`）同一做法，
/// 额外开销只是内存里搬一次包。映射 = 第一条视频（可选，`?`：纯字幕容器 `.mks` 没有
/// 视频流）+ 全部字幕流（`0:s`，只拷贝不解码）：一个输出里所有映射都落空时 ffmpeg 直接
/// 报「没有任何流」整条命令失败，带上字幕流保证伴随输出永远有流。
List<String> buildFfmpegMultiSubtitleArgs({
  required String inputPath,
  required Map<int, String> outputs,
}) {
  final List<String> args = <String>['-y', '-i', inputPath];
  final List<int> indices = outputs.keys.toList()..sort();
  for (final int idx in indices) {
    args.addAll(<String>['-map', '0:s:$idx', outputs[idx]!]);
  }
  if (indices.isNotEmpty) {
    args.addAll(<String>[
      '-map',
      '0:v:0?',
      '-map',
      '0:s',
      '-c',
      'copy',
      '-f',
      'null',
      '-',
    ]);
  }
  return args;
}

/// 文本内封字幕整轨抽取的卡死判据：ffmpeg 报告的已处理媒体时间连续这么久不推进
/// 才算卡死（BUG-4838，沿用 BUG-3102 的观察式运行）。
///
/// 不是总时长：抽取要把整个容器顺序读一遍，耗时 = 文件大小 ÷ 读盘吞吐；慢盘 / NAS /
/// 与 libmpv 播放抢 IO 时合法地跑几分钟，只要一直在推进就不该被杀。旧实现的
/// 「60 s + 8 s/GB」总预算隐含 ≥125 MB/s，在 30 MB/s 的盘上把 1 GB 的 mkv 读到一半杀掉，
/// 已读部分全部作废。
const Duration kEmbeddedSubtitleExtractStallTimeout = Duration(seconds: 90);

/// 只给**不支持观察式运行**的后端（测试替身等）兜底的总时长；桌面 CLI 与移动端
/// ffmpeg-kit 都实现 [FfmpegWatchedRunner]，生产路径不吃这个预算。
const Duration kEmbeddedSubtitleExtractFallbackTimeout = Duration(seconds: 180);

/// 一次内封文本字幕抽取没能拿到全部轨的**原因**（[EmbeddedSubtitleExtractResult.failure]）。
enum EmbeddedSubtitleExtractFailure {
  /// 输入视频不存在 / 读不到。
  inputMissing,

  /// 找不到可用的 ffmpeg（`ProcessException`）。
  ffmpegUnavailable,

  /// ffmpeg 读视频文件卡住：已处理媒体时间在卡死判据内没有推进（或不支持观察式运行的
  /// 后端到了兜底总时长）。已写出的半截输出一律删掉。
  stalled,

  /// 调用方取消（离开播放页 / 换集）。已写出的半截输出一律删掉。
  cancelled,

  /// ffmpeg 跑完但失败（非 0 退出：坏轨、本机 ffmpeg 解不了的编码等）。
  failed,
}

/// [extractEmbeddedSubtitlesViaFfmpeg] 的结果：真正落盘的轨 + 单趟没拿全时的原因。
@immutable
class EmbeddedSubtitleExtractResult {
  const EmbeddedSubtitleExtractResult({required this.written, this.failure});

  /// 真正写出（存在且非空）的轨：相对序号 → 输出路径。
  final Map<int, String> written;

  /// 单趟抽取的失败原因；单趟成功（退出码 0）为 null。逐轨回退救回了部分轨时仍保留
  /// 单趟的原因（调用方按「自己要的那条轨在不在」判断成败）。
  final EmbeddedSubtitleExtractFailure? failure;
}

/// Suffix of the negative-cache sentinel written next to an embedded-subtitle
/// output when a track is rejected DEFINITIVELY (ffmpeg ran and returned a
/// non-zero exit — a codec the bundled build can't decode). Lets callers skip
/// re-reading the whole container for that track on later passes.
/// Deliberately NOT written when the run stalled or was cancelled
/// (`returnCode == null`): those say nothing about the track and must stay
/// retryable. Lives beside the cache file, whose directory is keyed by the
/// video's size+mtime, so replacing the file in place re-attempts extraction.
/// BUG-863.
const String kUnsupportedEmbeddedSubtitleSentinelSuffix = '.unsupported';

/// Returns the subset of [outputs] that ffmpeg actually wrote (file exists and
/// is non-empty), deleting empty stubs left behind by a failed/aborted run.
Map<int, String> _collectWrittenSubtitles(Map<int, String> outputs) {
  final Map<int, String> written = <int, String>{};
  outputs.forEach((int idx, String out) {
    final File f = File(out);
    if (f.existsSync() && f.lengthSync() > 0) {
      written[idx] = out;
    } else if (f.existsSync()) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  });
  return written;
}

/// 删掉 [outputs] 里的全部输出文件。被强杀（卡死 / 取消）的进程留下的文件可能是
/// **非空的半截**，留着会被缓存当成完整轨读出来、少掉后半段 cue。
void _deleteSubtitleOutputs(Iterable<String> outputs) {
  for (final String out in outputs) {
    final File f = File(out);
    if (!f.existsSync()) continue;
    try {
      f.deleteSync();
    } catch (_) {}
  }
}

/// `returnCode == null`（被强杀）的结果是哪一种：观察式运行写进 output 的取消标记
/// （[kFfmpegCancelledMarker]）→ 取消，其余（卡死标记 / 兜底后端超时）→ 卡死。
EmbeddedSubtitleExtractFailure _abortedRunFailure(FfmpegRunResult result) =>
    result.output.startsWith(kFfmpegCancelledMarker)
    ? EmbeddedSubtitleExtractFailure.cancelled
    : EmbeddedSubtitleExtractFailure.stalled;

/// 跑一趟抽字幕的 ffmpeg：后端支持观察式运行时按进度判活（[stallTimeout]），[cancel]
/// 完成即强杀；否则（测试替身）退回 [FfmpegBackend.run] + [fallbackTimeout]。
Future<FfmpegRunResult> _runSubtitleExtractPass(
  FfmpegBackend backend,
  List<String> args, {
  required Duration stallTimeout,
  required Duration fallbackTimeout,
  Future<void>? cancel,
}) => switch (backend) {
  final FfmpegWatchedRunner watched => watched.runWatched(
    args,
    FfmpegWatch(stallTimeout: stallTimeout, cancel: cancel),
  ),
  final FfmpegBackend plain => plain.run(args, fallbackTimeout),
};

/// Demuxes ALL requested embedded subtitle tracks of [inputPath] in one ffmpeg
/// pass (see [buildFfmpegMultiSubtitleArgs]). The result's
/// [EmbeddedSubtitleExtractResult.written] is the subset of [outputs] actually
/// written (file exists and non-empty); a partially-failed batch (one corrupt
/// track) still yields the tracks that succeeded rather than dropping
/// everything. When the single pass produces fewer tracks than requested — the
/// worst case being an output-open `AVERROR(EINVAL)` (exit -22) that a single
/// un-encodable track triggers, aborting the batch before ANY track is written —
/// each still-missing track is re-demuxed on its own so one poison track only
/// loses itself instead of poisoning every good track in the container.
///
/// 判活按进度而不是总时长（BUG-4838）：后端支持观察式运行（[FfmpegWatchedRunner]）时，
/// 已处理媒体时间连续 [stallTimeout] 不推进才判卡死；[cancel] 完成即强杀。卡死 / 取消时
/// 删掉全部输出（含半截文件），不做逐轨回退（每条回退都要再读一遍整个容器，会把一次
/// 卡死放大成 N 次），也不写负缓存。[backend] 缺省为 [resolveFfmpegBackend]；不支持
/// 观察式运行的后端（测试替身）退回 [FfmpegBackend.run] + [fallbackTimeout]。
///
/// Never throws for the caller: missing input / absent ffmpeg / error all yield
/// an empty `written` with the matching [EmbeddedSubtitleExtractFailure].
Future<EmbeddedSubtitleExtractResult> extractEmbeddedSubtitlesViaFfmpeg({
  required String inputPath,
  required Map<int, String> outputs,
  Future<void>? cancel,
  FfmpegBackend? backend,
  Duration stallTimeout = kEmbeddedSubtitleExtractStallTimeout,
  Duration fallbackTimeout = kEmbeddedSubtitleExtractFallbackTimeout,
}) async {
  if (outputs.isEmpty) {
    return const EmbeddedSubtitleExtractResult(written: <int, String>{});
  }
  // 输入是用户库里的视频（常在网络盘上）：async 判存在，互联 host 的内封字幕端点在
  // app 主 isolate 上走到这里，同步 stat 会冻结全部端点与 UI（BUG-3756）。输出落在
  // 系统临时目录的缓存里（本地盘），沿用同步写法。BUG-5605 审查后修正：字幕抽取是必达
  // 路径——卷慢（rclone / WinFsp 冷挂载）就等它答复（[awaitMediaPathExists]），不因首个
  // stat 慢就判这一集没内封字幕。
  if (!await awaitMediaPathExists(inputPath)) {
    return const EmbeddedSubtitleExtractResult(
      written: <int, String>{},
      failure: EmbeddedSubtitleExtractFailure.inputMissing,
    );
  }
  try {
    for (final String out in outputs.values) {
      File(out).parent.createSync(recursive: true);
    }
    final FfmpegBackend runner = backend ?? resolveFfmpegBackend();
    Future<FfmpegRunResult> runPass(Map<int, String> pass) =>
        _runSubtitleExtractPass(
          runner,
          buildFfmpegMultiSubtitleArgs(inputPath: inputPath, outputs: pass),
          stallTimeout: stallTimeout,
          fallbackTimeout: fallbackTimeout,
          cancel: cancel,
        );

    final FfmpegRunResult result = await runPass(outputs);
    if (result.returnCode == null) {
      // 卡死 / 取消：被强杀的进程可能留下非空的半截文件，全部删掉。
      _deleteSubtitleOutputs(outputs.values);
      final EmbeddedSubtitleExtractFailure failure = _abortedRunFailure(result);
      if (failure != EmbeddedSubtitleExtractFailure.cancelled) {
        _reportFfmpegFailure('extractEmbeddedSubtitlesViaFfmpeg', result, null);
      }
      return EmbeddedSubtitleExtractResult(
        written: const <int, String>{},
        failure: failure,
      );
    }
    // Filter by what actually landed, dropping empty stubs.
    final Map<int, String> written = _collectWrittenSubtitles(outputs);

    // BUG-863: the single-pass batch is all-or-nothing at *output-binding* time.
    // ffmpeg wires up EVERY `-map … out` before decoding a single packet, so one
    // track it can't process — a text codec the bundled `--disable-everything`
    // min-ffmpeg lacks a decoder for (ttml / eia_608·CEA-708 / dvb_teletext /
    // hdmv_text / sami …, all of which `subtitleFormatForCodec` fail-opens to
    // `.srt`) — aborts the whole command with AVERROR(EINVAL) ("Error opening
    // output files: Invalid argument", exit -22) BEFORE any file is written. The
    // good subrip/ass tracks in the same batch are lost too → the user sees NO
    // embedded subtitles at all. When the batch didn't yield every requested
    // track, retry the missing ones ONE AT A TIME: a bad track then fails in
    // isolation (fast, at binding — no full container read) while every good
    // track still lands. The batch stays the fast path for the common all-good
    // case; this only runs on failure. A stalled / cancelled batch already
    // returned above: per-track retries would multiply that one full read into N.
    if (written.length < outputs.length) {
      for (final MapEntry<int, String> entry in outputs.entries) {
        if (written.containsKey(entry.key)) continue;
        final FfmpegRunResult single = await runPass(<int, String>{
          entry.key: entry.value,
        });
        final File f = File(entry.value);
        if (single.returnCode == null) {
          // 逐轨回退本身卡死 / 被取消：这一条作废，剩下的也不再起（同上，不放大）。
          _deleteSubtitleOutputs(<String>[entry.value]);
          break;
        }
        if (single.returnCode == 0 && f.existsSync() && f.lengthSync() > 0) {
          written[entry.key] = entry.value;
          continue;
        }
        if (f.existsSync()) {
          try {
            f.deleteSync();
          } catch (_) {}
        }
        // Definitive rejection (ran, non-zero → the codec is undecodable by
        // this build): negatively cache so future passes skip this track
        // instead of re-reading the container and re-logging.
        if (single.returnCode != 0) {
          try {
            File(
              '${entry.value}$kUnsupportedEmbeddedSubtitleSentinelSuffix',
            ).writeAsStringSync('');
          } catch (_) {}
        }
      }
    }

    // Only a genuinely empty result (every track un-extractable) is worth an
    // error log; a partial batch rescued by the per-track fallback is a success.
    if (written.isEmpty) {
      _reportFfmpegFailure('extractEmbeddedSubtitlesViaFfmpeg', result, null);
    }
    return EmbeddedSubtitleExtractResult(
      written: written,
      failure: result.returnCode == 0
          ? null
          : EmbeddedSubtitleExtractFailure.failed,
    );
  } on ProcessException catch (e, stack) {
    engineLog.log('extractEmbeddedSubtitlesViaFfmpeg', e, stack);
    return const EmbeddedSubtitleExtractResult(
      written: <int, String>{},
      failure: EmbeddedSubtitleExtractFailure.ffmpegUnavailable,
    );
  } catch (e, stack) {
    engineLog.log('extractEmbeddedSubtitlesViaFfmpeg', e, stack);
    return const EmbeddedSubtitleExtractResult(
      written: <int, String>{},
      failure: EmbeddedSubtitleExtractFailure.failed,
    );
  }
}

/// Runs ffmpeg with [args] via the active [FfmpegBackend] and returns the exit
/// code (null on timeout). Behaviour is unchanged from the historical inline
/// `Process.start` path — [CliFfmpegBackend] replicates it; the mobile
/// [KitFfmpegBackend] (self-built ffmpeg-kit) slots in transparently. Throws
/// [ProcessException] when ffmpeg is unavailable — callers handle that.
Future<FfmpegRunResult> _runFfmpeg(List<String> args, Duration timeout) async {
  final FfmpegRunResult result = await resolveFfmpegBackend().run(
    args,
    timeout,
  );
  return result;
}

/// Cuts `[startMs, endMs)` out of [inputPath] into [outputPath] using ffmpeg.
/// Returns [outputPath] on success, or null if the range is invalid, the input
/// is missing, ffmpeg is not installed, or the cut produced no output.
Future<String?> extractAudioSegmentViaFfmpeg({
  required String inputPath,
  required int startMs,
  required int endMs,
  required String outputPath,
  int? audioStreamIndex,
  int? audioStreamCount,
  FfmpegFailureReporter? onFailure,
  // TODO-757 压缩开关：默认压缩档（单声道 64k，= 现状）；关闭压缩时调用点传立体声
  // 128k（高保真档）。
  int audioChannels = 1,
  String audioBitrate = '64k',
  // BUG-891：远端自签主机的 TLS 证书 SHA-256 钉扎指纹（透传给 ffmpeg），非远端/公网源为 null。
  String? tlsPinSha256,
  Map<String, String> httpHeaders = const {},
  // 有声书倍速制卡：句子音频按播放倍速变速不变调；null / 1.0 = 原速（现状）。
  double? tempo,
  // 视频制卡只取多声道的中置声道 FC（见 [buildFfmpegClipArgs]）；false = 现状。
  bool frontCenterOnly = false,
  // 片段整体增益（dB，见 [buildFfmpegClipArgs]）；null = 不调（现状）。
  double? gainDb,
  // 句子级片段默认 120s 足够；整集音轨（远端对轴 / 重定时）由调用方按时长放大。
  Duration timeout = const Duration(seconds: 120),
}) async {
  // TODO-1005 / BUG-472：这两条「ffmpeg 还没跑」的早返回历来静默 return null——
  // 有声书片段导出 / 句子音频 TTS / 视频制卡 只看到「失败但日志空白」，无从诊断。
  // 改为同时打 ErrorLogService（in-app 日志页可查）+ 回调 onFailure（让传 reporter
  // 的制卡路径也能向用户解释），再 return null（返回值/行为不变）。
  if (endMs <= startMs) {
    _reportFfmpegEarlyReturn(
      'extractAudioSegmentViaFfmpeg',
      'non-positive range (endMs=$endMs <= startMs=$startMs); '
          'inputPath=$inputPath',
      onFailure,
    );
    return null;
  }
  // 输入常是网络盘上的视频：async 判存在（BUG-3756，互联 host 的 clipaudio 端点走这里）。
  // BUG-5605 审查后修正：制卡截音是用户主动操作，必达检查——卷慢就等，不报假的「暂不
  // 可用」、也不把慢当成不存在。
  if (!await _ffmpegInputExists(inputPath)) {
    _reportFfmpegEarlyReturn(
      'extractAudioSegmentViaFfmpeg',
      'input audio file does not exist: $inputPath '
          '(startMs=$startMs, endMs=$endMs)',
      onFailure,
    );
    return null;
  }

  final File output = File(outputPath);
  try {
    output.parent.createSync(recursive: true);
    // 120s bounds a hung encode; even a several-minute clip re-encodes to AAC
    // far faster than real time, so this never truncates a legitimate clip.
    final FfmpegRunResult result = await _runFfmpeg(
      buildFfmpegClipArgs(
        inputPath: inputPath,
        startMs: startMs,
        endMs: endMs,
        outputPath: outputPath,
        audioStreamIndex: audioStreamIndex,
        audioStreamCount: audioStreamCount,
        audioChannels: audioChannels,
        audioBitrate: audioBitrate,
        tlsPinSha256: tlsPinSha256,
        httpHeaders: httpHeaders,
        tempo: tempo,
        frontCenterOnly: frontCenterOnly,
        gainDb: gainDb,
      ),
      timeout,
    );
    final int? code = result.returnCode;
    if (code == 0 && output.existsSync() && output.lengthSync() > 0) {
      return outputPath;
    }
    if (output.existsSync()) {
      try {
        output.deleteSync();
      } catch (_) {}
    }
    _reportFfmpegFailure('extractAudioSegmentViaFfmpeg', result, onFailure);
    return null;
  } on ProcessException catch (e, stack) {
    // ffmpeg not installed / not on PATH — graceful no-audio fallback.
    _reportFfmpegProcessException(
      'extractAudioSegmentViaFfmpeg',
      e,
      stack,
      onFailure,
    );
    return null;
  } catch (e, stack) {
    _reportFfmpegUnexpectedException(
      'extractAudioSegmentViaFfmpeg',
      e,
      stack,
      onFailure,
    );
    return null;
  }
}
