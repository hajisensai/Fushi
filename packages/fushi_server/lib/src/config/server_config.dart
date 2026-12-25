/// `fushi_server.yaml` 配置文件：加载 / 默认值 / 写回。
///
/// 一个文件即全部配置，没有环境变量矩阵（`FUSHI_FFMPEG` 这类引擎既有覆盖除外）。
/// 首次 `serve` 找不到文件就按默认值生成一份（含新生成的 admin token），
/// 之后只在用户改 WebUI 设置或 CLI `admin` 子命令时写回。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show
        LibraryHost,
        SourceKindDeferred,
        SourceKindHosted,
        SourceKindNotApplicable,
        SourceLibraryKind;
import 'package:fushi_engine/sync/fushi_sync_server.dart' show FushiListenScope;
import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart'
    show FushiAddressRangeSet;
import 'package:fushi_server/src/config/server_ai_config.dart';
import 'package:fushi_server/src/config/server_backup_config.dart';
import 'package:fushi_server/src/config/server_config_file.dart';
import 'package:fushi_server/src/config/server_srs_config.dart';
import 'package:fushi_server/src/config/server_torrent_session_config.dart';
import 'package:fushi_server/src/config/yaml_scalars.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';
import 'package:fushi_cli/cli_output.dart';

/// 服务端扫描根支持的 kind：取自种类登记（`SourceLibraryKind` 里服务端已接的种类），
/// `fushi_server.yaml` 的 `libraries[].kind`、admin API 新增库根与 WebUI 选择框共用这一份，
/// 扫描分派（引擎 `SourceLibraryScanner`）按同一份登记走。延后的种类（音乐）与不适用的
/// 种类（游戏）的原因也写在登记里。
final List<String> kServerLibraryRootKinds = <String>[
  for (final SourceLibraryKind kind in SourceLibraryKind.hostedOn(
    LibraryHost.server,
  ))
    kind.dbValue,
];

/// [kind] 不是服务端支持的扫描根种类时的说明（含可选值；登记里延后 / 不适用的种类带上
/// 登记写明的原因）。
String unsupportedLibraryKindMessage(String kind) {
  final String supported = kServerLibraryRootKinds.join(' / ');
  return switch (SourceLibraryKind.tryParse(kind)?.on(LibraryHost.server)) {
    SourceKindDeferred(:final String note) =>
      'kind "$kind" is not supported by fushi_server yet ($note); '
          'supported: $supported',
    SourceKindNotApplicable(:final String reason) =>
      'kind "$kind" does not apply to fushi_server ($reason); '
          'supported: $supported',
    SourceKindHosted() ||
    null => 'unsupported kind "$kind"; supported: $supported',
  };
}

/// 配置 / admin API 里的库根种类串 → 登记里的种类：只认服务端已接的种类
/// （[kServerLibraryRootKinds]），其余抛 [FormatException]（说明见
/// [unsupportedLibraryKindMessage]）。`fushi_server.yaml` 加载与 admin 新增库根共用这一处。
SourceLibraryKind parseServerLibraryRootKind(String raw) {
  final SourceLibraryKind? kind = SourceLibraryKind.tryParse(raw);
  if (kind == null || !kind.isHostedOn(LibraryHost.server)) {
    throw FormatException(unsupportedLibraryKindMessage(raw));
  }
  return kind;
}

/// `bind` 配置值 → 互联监听范围（互联 host 与 AnkiConnect 监听的「是否只听本机」判据
/// 都从这里出，只此一份）：
/// - 空、`0.0.0.0`、`::` 及通配地址的其他全零写法（`::0` 等）→ [FushiListenScope.lan]
///   （与升级前逐字相同；`::` 不映射成双栈，免得明文部署在全局 IPv6 上暴露）；
/// - `localhost`、`127.0.0.1` → [FushiListenScope.loopbackV4]（`localhost` 不交给系统
///   解析——部分系统先解析成 `::1`，127.0.0.1 上的反代会断）；
/// - 其他 IP 字面量（`::1`、`127.0.0.2`、具体网卡地址）→ [FushiListenScope.exact]；
/// - 其余（主机名）→ [FushiListenScope.lan] 并带 [warning]，由调用方打日志。
({FushiListenScope scope, String? warning}) parseBindSetting(String bind) {
  final String value = bind.trim();
  final String lower = value.toLowerCase();
  if (value.isEmpty || value == '0.0.0.0' || value == '::') {
    return (scope: const FushiListenScope.lan(), warning: null);
  }
  if (lower == 'localhost' || value == '127.0.0.1') {
    return (scope: const FushiListenScope.loopbackV4(), warning: null);
  }
  final InternetAddress? address = InternetAddress.tryParse(value);
  if (address != null) {
    // 通配地址的其他写法（`::0`、`0:0:0:0:0:0:0:0`、`0000::`…）与 `0.0.0.0` / `::`
    // 同义：按 lan() 处理。交给 exact() 会直接 bind 到 anyIPv6（v6Only=false 即双栈
    // 全网卡），明文暴露在全局 IPv6 上，地址集也匹配不到任何网卡（评审 compat-2）。
    if (address.rawAddress.every((int b) => b == 0)) {
      return (scope: const FushiListenScope.lan(), warning: null);
    }
    return (scope: FushiListenScope.exact(address), warning: null);
  }
  return (
    scope: const FushiListenScope.lan(),
    warning: tr(
      'bind 只接受 IP 字面量或 localhost，`$value` 按 0.0.0.0 处理',
      'bind only accepts an IP literal or localhost; treating `$value` as 0.0.0.0',
    ),
  );
}

/// [path] 自己就说得清是哪个目录，不看服务端此刻的工作目录：绝对路径，以及 Windows 上省略盘符的
/// `\media`（按服务端所在盘解析）。新增库根只收这种；yaml 里已登记的相对路径照旧按工作目录用。
bool isRootedServerPath(String path) =>
    p.isAbsolute(path) || p.isRootRelative(path);

/// 一条扫描根：服务端库的来源目录。
class LibraryRootConfig {
  const LibraryRootConfig({
    required this.id,
    required this.path,
    this.kind = SourceLibraryKind.video,
    this.enabled = true,
  });

  factory LibraryRootConfig.fromYaml(Object? raw, int index) {
    if (raw is! Map) {
      throw FormatException(
        tr(
          'libraries[$index] 必须是映射（id/path/kind）',
          'libraries[$index] must be a mapping (id/path/kind)',
        ),
      );
    }
    final String? path = raw['path']?.toString();
    if (path == null || path.trim().isEmpty) {
      throw FormatException(
        tr(
          'libraries[$index].path 不能为空',
          'libraries[$index].path must not be empty',
        ),
      );
    }
    final SourceLibraryKind kind;
    try {
      kind = parseServerLibraryRootKind(
        raw['kind']?.toString() ?? SourceLibraryKind.video.dbValue,
      );
    } on FormatException catch (e) {
      throw FormatException('libraries[$index].kind: ${e.message}');
    }
    return LibraryRootConfig(
      id: raw['id']?.toString() ?? 'lib$index',
      path: path,
      kind: kind,
      enabled: yamlBool(raw['enabled'], 'libraries[$index].enabled') ?? true,
    );
  }

  final String id;
  final String path;

  /// 库根种类（登记里服务端已接的种类之一，见 [kServerLibraryRootKinds]）：`video` |
  /// `book`（epub）| `manga`（mokuro 卷 / 单文件卷 / 页图目录）| `audiobook`（含音频的
  /// 目录，可带 EPUB / 字幕）。带类型——判断种类走登记，不拿落库串比较；yaml / admin JSON
  /// 里仍写 [SourceLibraryKind.dbValue]。
  final SourceLibraryKind kind;
  final bool enabled;

  Map<String, Object?> toYamlMap() => <String, Object?>{
    'id': id,
    'path': path,
    'kind': kind.dbValue,
    'enabled': enabled,
  };
}

class ServerConfig {
  const ServerConfig({
    required this.dataDir,
    required this.port,
    required this.bind,
    required this.tls,
    required this.deviceName,
    required this.lanRequiresPin,
    required this.libraries,
    required this.ffmpegPath,
    required this.ffprobePath,
    required this.adminToken,
    required this.uploadQuotaBytes,
    required this.subtitleLanguage,
    required this.metadataLocale,
    this.language = defaultLanguage,
    required this.qbittorrentUrl,
    required this.qbittorrentUsername,
    required this.qbittorrentPassword,
    required this.ortLibraryPath,
    required this.adminPort,
    required this.adminBind,
    required this.torrentEngine,
    required this.torrentLibraryPath,
    required this.torrentListen,
    this.torrentPeerRoots = const <String>[],
    this.torrentSession = const ServerTorrentSessionConfig(),
    this.publicUrls = const <String>[],
    this.trustedProxies = const <String>[],
    this.p2p = false,
    this.p2pRelays = const <String>[],
    this.scanPrune = true,
    this.scanScrape = true,
    this.profileTransfer = false,
    this.remoteUpdate = false,
    this.leaderboardLink = true,
    this.lookupChineseScriptVariants = false,
    this.tmdbApiKey,
    this.ai,
    this.srs = const ServerSrsConfig(),
    this.ankiConnect = const ServerAnkiConnectConfig(),
    this.backup = const ServerBackupConfig(),
  });

  static const int defaultPort = 38765;

  /// WebUI / admin API 单独一个端口：互联协议端口只跑冻结面上的 `/api/*`，
  /// admin 鉴权（admin token）与 per-peer token 完全分开。
  static const int defaultAdminPort = 38780;

  /// `torrent.engine` 三态：auto = 有随包/系统 libfushi_torrent_ffi 就内置，否则
  /// 配了 qBittorrent 就外接；embedded / qbittorrent = 显式指定（不满足即 unsupported）。
  static const String torrentEngineAuto = 'auto';
  static const String torrentEngineEmbedded = 'embedded';
  static const String torrentEngineQbittorrent = 'qbittorrent';
  static const String defaultTorrentListen = '0.0.0.0:6881,[::]:6881';

  /// `metadata_locale` 默认值。app 侧资料语言跟随界面语言，无头服务端没有界面
  /// 语言，只能给一个**可见、可改**的配置默认；取 zh-CN 是延续本服务端此前的
  /// 实际行为（WebUI 本身只有中文），不是把中文当隐含常量——那种写死在引擎里、
  /// 用户无处可改的才是 BUG-2454 修掉的东西。
  static const String defaultMetadataLocale = 'zh-CN';

  /// WebUI 资料语言下拉的常用项（BCP-47）；不在表里的照样可手填。
  static const List<String> metadataLocaleSuggestions = <String>[
    'zh-CN',
    'zh-TW',
    'zh-HK',
    'ja',
    'en',
    'ko',
  ];

  /// `language`：WebUI（以及服务端面向人的输出）用的界面语言。
  /// 取值与人读输出语言同一份（`package:fushi_cli/cli_output.dart`）。
  static const String languageEnglish = kOutputLanguageEnglish;
  static const String languageChinese = kOutputLanguageChinese;
  static const List<String> supportedLanguages = kOutputLanguages;
  static const String defaultLanguage = kDefaultOutputLanguage;

  /// 已有配置文件里没写 `language` 时用的语言：这些是加这个键之前装的服务端，
  /// 界面一直是中文，升级后保持中文；新装（`init` 写出的配置）才是 [defaultLanguage]。
  static const String legacyLanguage = languageChinese;

  factory ServerConfig.defaults({required String dataDir}) => ServerConfig(
    dataDir: dataDir,
    port: defaultPort,
    bind: '0.0.0.0',
    tls: true,
    deviceName: Platform.localHostname,
    lanRequiresPin: true,
    libraries: const <LibraryRootConfig>[],
    ffmpegPath: null,
    ffprobePath: null,
    adminToken: null,
    uploadQuotaBytes: 50 * 1024 * 1024 * 1024,
    subtitleLanguage: '',
    metadataLocale: defaultMetadataLocale,
    qbittorrentUrl: null,
    qbittorrentUsername: null,
    qbittorrentPassword: null,
    ortLibraryPath: null,
    adminPort: defaultAdminPort,
    adminBind: '0.0.0.0',
    torrentEngine: torrentEngineAuto,
    torrentLibraryPath: null,
    torrentListen: defaultTorrentListen,
  );

  final String dataDir;
  final int port;
  final String bind;
  final bool tls;
  final String deviceName;

  /// 无头服务端没有审批 UI，PIN 是唯一的人因；默认恒需 PIN。
  final bool lanRequiresPin;
  final List<LibraryRootConfig> libraries;

  /// ffmpeg / ffprobe 可执行路径：装进引擎 `ffmpegPathOverride` / `ffprobePathOverride`
  /// （显式覆盖，优先于 `FUSHI_FFMPEG` 环境变量与 PATH）。null = 不装。
  final String? ffmpegPath;
  final String? ffprobePath;

  /// WebUI / admin API 的凭据；null = 首次启动生成并写回。
  final String? adminToken;
  final int uploadQuotaBytes;

  /// 显式字幕语言代码（下载 / 补字幕的搜索语言、打开视频时自动挑字幕的目标语言）。
  ///
  /// 空串 = 自动：跟随每个视频自己的语言（系列字幕语言 > 视频语言 > 刮削原语言 >
  /// 偏好 `default_content_language`），与 app 字幕工作台默认语言留空时同一条链
  /// （BUG-5465）。新装默认空串；已有配置文件里写着的值是用户的显式选择，照旧生效。
  final String subtitleLanguage;

  /// 刮削资料语言（BCP-47，如 `ja` / `zh-CN`）：TMDB 文字与海报语言、简介语言
  /// 感知都由它派生。偏好表里显式设过 `video_metadata_locale` 时以偏好为准。
  final String metadataLocale;

  /// 界面语言：[supportedLanguages] 之一（`en` / `zh`），缺省 `en`。
  final String language;
  final String? qbittorrentUrl;
  final String? qbittorrentUsername;
  final String? qbittorrentPassword;

  /// onnxruntime 动态库覆盖路径（null = asr_onnx_ffi 默认候选）。
  final String? ortLibraryPath;

  /// WebUI / admin API 监听端口与地址（0 = 关闭 WebUI）。
  final int adminPort;
  final String adminBind;

  /// 内置 torrent 引擎：`torrent.engine` / `torrent.library`（显式 .so 路径）/
  /// `torrent.listen`（libtorrent 监听接口串）。
  final String torrentEngine;
  final String? torrentLibraryPath;
  final String torrentListen;

  /// 配了 qBittorrent WebUI 地址（外接后端可用的前提）。
  bool get qbittorrentConfigured => (qbittorrentUrl ?? '').trim().isNotEmpty;

  /// 按这份配置，本服务端有没有可能把种子交给外接 qBittorrent：没显式选内置引擎
  /// （`qbittorrent`，或 `auto` 在内置库缺失时退到 qB）、且配了 qB 地址。为 false 时
  /// 任何种子都只可能在内置引擎里——布局步骤 `d2/layout_server` 据此判旧记录里的
  /// 「没有内置引擎 resume 的远程租约」只是悬空租约、不是 qB 的种子。
  bool get mayUseExternalQbittorrent =>
      torrentEngine != torrentEngineEmbedded && qbittorrentConfigured;

  /// `torrent.peer_roots`：已配对设备借本机引擎下载（`/api/torrent-engine`）时，
  /// 除本机下载根外还允许落盘的目录（绝对路径；典型是挂载进来的对端媒体库共享）。
  /// 空 = 远程任务只能落在本机下载根下。
  final List<String> torrentPeerRoots;

  /// `torrent:` 段里内置引擎的会话设置（上传开关 / 限速 / 活跃名额 / 做种上限，
  /// BUG-5160）。保存即生效，不进重启集合。
  final ServerTorrentSessionConfig torrentSession;

  /// 公网 / 反代 / DDNS 地址，经 `/api/host/addresses` 公布给已配对设备自动学习
  /// （docs/specs/2026-09-28-interconnect-remote-reach.md §1）。
  final List<String> publicUrls;

  /// 可信反代地址（IP / CIDR，YAML `trusted_proxies`，缺省空）。TCP 对端命中时才读
  /// 转发头里的真实来源，**只**用于配对限速键与展示 IP；不让任何请求变回局域网——
  /// 带转发头的配对请求恒按公网要 PIN（BUG-4390）。
  final List<String> trustedProxies;

  /// 扫描后是否对账回收「文件已消失」的视频条目（默认开）。
  ///
  /// 库行不记源文件路径的书 / 漫画根不受影响；关闭只停清理，导入行为不变。
  final bool scanPrune;

  /// 扫描后是否对「从未识别过」的视频作品自动补刮（默认开；与 app「视频 → 媒体库
  /// → 自动补刮」同一个 `VideoLibraryScrapeSweep`）。关掉只停自动刮削，客户端经互联
  /// 发起的重刮 / 手动指定照常可用。
  final bool scanScrape;

  /// 允许已配对设备经互联「配置文件」端点把配置方案（Profile）推给本机寄存、或从本机
  /// 拉走（`/api/interconnect/profile`，只在 TLS 下可达）。默认关：与 app 的
  /// 「允许已配对设备读写本机配置」同一条安全默认——没开关的入站写就是隐形写入通道
  /// （BUG-988）。运行期现读，WebUI 改完即生效。
  final bool profileTransfer;

  /// 允许已配对设备经互联 `/api/host/update` 让本机下载并安装新版服务端（与 app 的
  /// 「允许已配对设备远程更新本机」同一条默认：关）。只在发布包里可用（见
  /// `self_update/`）；装完进程以退出码 10（`kExitSelfUpdated`）退出，由 systemd / 服务管理器拉起新版。
  /// 运行期现读，WebUI 改完即生效。
  final bool remoteUpdate;

  /// 允许被标记为「我的设备」的已配对设备跟随本机（当前激活 Profile）的 Fushi 排行榜账户
  /// 自动登录（`/api/interconnect/leaderboard-link`，只在 TLS 下可达）。默认开：与 app 的
  /// 「允许已配对设备自动登录我的账户」同一默认（所有者 2026-10-16 拍板）——真正的门是逐台
  /// 的「我的设备」标记，无头配对从不自动授予，只能由管理员在 WebUI / `ctl pairing owner` 里手动标。
  /// 运行期现读，WebUI 改完即生效。
  final bool leaderboardLink;

  /// 中文查词时简体 ↔ 繁體双向互查（yaml `lookup_chinese_script_variants`）。与 app 的
  /// 「设置 › 查词 › 简繁互查」（偏好 `lookup_chinese_script_variants`）同一默认：关。
  /// 只管**没声明开关的请求方**（浏览器扩展 / 旧客户端）；新版 app 每次查词自带请求方
  /// 自己的开关（`zhScriptVariants`），以请求方为准，见 `serverLookupUsesChineseScriptVariants`。
  /// 运行期现读，WebUI 改完即生效。
  final bool lookupChineseScriptVariants;

  /// TMDB API key（刮削用）。服务端没有 app 的内置 key，不配就只有 AniDB / NFO
  /// 可用；偏好表里的 `video_scraper_tmdb_api_key` 是次级来源。改了重启生效。
  final String? tmdbApiKey;

  /// 允许经 P2P 隧道远程连接（iroh；默认关：会连 iroh 公共中继与发现服务）。
  final bool p2p;

  /// 自建 iroh-relay 地址；空 = iroh 公共中继。
  final List<String> p2pRelays;

  /// AI 提供商（`ai:` 段，见 server_ai_config.dart）；null = 没指派，「AI 下视频」
  /// 助手能力位报 `no_provider`、不发任何 AI 请求。保存即生效。
  final ServerAiConfig? ai;

  /// 复习库（`srs:` 段，见 server_srs_config.dart）；默认 = 复习关。
  final ServerSrsConfig srs;

  /// AnkiConnect 兼容监听（`ankiconnect:` 段）；默认关。
  final ServerAnkiConnectConfig ankiConnect;

  /// 自动整机备份的计划（`backup:` 段，见 server_backup_config.dart）；默认每日 04:00。
  final ServerBackupConfig backup;

  ServerConfig copyWith({
    String? dataDir,
    int? port,
    String? bind,
    bool? tls,
    String? deviceName,
    bool? lanRequiresPin,
    List<LibraryRootConfig>? libraries,
    String? ffmpegPath,
    String? ffprobePath,
    String? adminToken,
    int? uploadQuotaBytes,
    String? subtitleLanguage,
    String? metadataLocale,
    String? language,
    String? qbittorrentUrl,
    String? qbittorrentUsername,
    String? qbittorrentPassword,
    String? ortLibraryPath,
    int? adminPort,
    String? adminBind,
    String? torrentEngine,
    String? torrentLibraryPath,
    String? torrentListen,
    List<String>? torrentPeerRoots,
    ServerTorrentSessionConfig? torrentSession,
    List<String>? publicUrls,
    List<String>? trustedProxies,
    bool? p2p,
    List<String>? p2pRelays,
    bool? scanPrune,
    bool? scanScrape,
    bool? profileTransfer,
    bool? remoteUpdate,
    bool? leaderboardLink,
    bool? lookupChineseScriptVariants,
    String? tmdbApiKey,
    ServerAiConfig? ai,
    bool clearAi = false,
    ServerSrsConfig? srs,
    ServerAnkiConnectConfig? ankiConnect,
    ServerBackupConfig? backup,
  }) => ServerConfig(
    dataDir: dataDir ?? this.dataDir,
    port: port ?? this.port,
    bind: bind ?? this.bind,
    tls: tls ?? this.tls,
    deviceName: deviceName ?? this.deviceName,
    lanRequiresPin: lanRequiresPin ?? this.lanRequiresPin,
    libraries: libraries ?? this.libraries,
    ffmpegPath: ffmpegPath ?? this.ffmpegPath,
    ffprobePath: ffprobePath ?? this.ffprobePath,
    adminToken: adminToken ?? this.adminToken,
    uploadQuotaBytes: uploadQuotaBytes ?? this.uploadQuotaBytes,
    subtitleLanguage: subtitleLanguage ?? this.subtitleLanguage,
    metadataLocale: metadataLocale ?? this.metadataLocale,
    language: language ?? this.language,
    qbittorrentUrl: qbittorrentUrl ?? this.qbittorrentUrl,
    qbittorrentUsername: qbittorrentUsername ?? this.qbittorrentUsername,
    qbittorrentPassword: qbittorrentPassword ?? this.qbittorrentPassword,
    ortLibraryPath: ortLibraryPath ?? this.ortLibraryPath,
    adminPort: adminPort ?? this.adminPort,
    adminBind: adminBind ?? this.adminBind,
    torrentEngine: torrentEngine ?? this.torrentEngine,
    torrentLibraryPath: torrentLibraryPath ?? this.torrentLibraryPath,
    torrentListen: torrentListen ?? this.torrentListen,
    torrentPeerRoots: torrentPeerRoots ?? this.torrentPeerRoots,
    torrentSession: torrentSession ?? this.torrentSession,
    publicUrls: publicUrls ?? this.publicUrls,
    trustedProxies: trustedProxies ?? this.trustedProxies,
    p2p: p2p ?? this.p2p,
    p2pRelays: p2pRelays ?? this.p2pRelays,
    scanPrune: scanPrune ?? this.scanPrune,
    scanScrape: scanScrape ?? this.scanScrape,
    profileTransfer: profileTransfer ?? this.profileTransfer,
    remoteUpdate: remoteUpdate ?? this.remoteUpdate,
    leaderboardLink: leaderboardLink ?? this.leaderboardLink,
    lookupChineseScriptVariants:
        lookupChineseScriptVariants ?? this.lookupChineseScriptVariants,
    tmdbApiKey: tmdbApiKey ?? this.tmdbApiKey,
    ai: clearAi ? null : ai ?? this.ai,
    srs: srs ?? this.srs,
    ankiConnect: ankiConnect ?? this.ankiConnect,
    backup: backup ?? this.backup,
  );

  /// 从 YAML 文本解析；缺项取默认。[dataDir] 相对路径按配置文件所在目录解析。
  static ServerConfig parse(String text, {required String configDir}) {
    final Object? doc = loadYaml(text);
    final Map<dynamic, dynamic> map = doc is Map
        ? doc
        : const <dynamic, dynamic>{};
    String dataDir = map['data_dir']?.toString() ?? 'data';
    if (!p.isAbsolute(dataDir)) {
      dataDir = p.normalize(p.join(configDir, dataDir));
    }
    final ServerConfig base = ServerConfig.defaults(dataDir: dataDir);
    final Object? libsRaw = map['libraries'];
    final List<LibraryRootConfig> libraries = <LibraryRootConfig>[
      if (libsRaw is List)
        for (int i = 0; i < libsRaw.length; i++)
          LibraryRootConfig.fromYaml(libsRaw[i], i),
    ];
    final Object? qb = map['qbittorrent'];
    final Map<dynamic, dynamic> qbMap = qb is Map
        ? qb
        : const <dynamic, dynamic>{};
    final Object? torrent = map['torrent'];
    final Map<dynamic, dynamic> torrentMap = torrent is Map
        ? torrent
        : const <dynamic, dynamic>{};
    final String engine =
        torrentMap['engine']?.toString() ?? base.torrentEngine;
    if (engine != torrentEngineAuto &&
        engine != torrentEngineEmbedded &&
        engine != torrentEngineQbittorrent) {
      throw FormatException(
        tr(
          'torrent.engine 只能是 auto / embedded / qbittorrent，实际 "$engine"',
          'torrent.engine must be auto / embedded / qbittorrent, got "$engine"',
        ),
      );
    }
    return base.copyWith(
      port: _int(map['port']) ?? base.port,
      bind: map['bind']?.toString() ?? base.bind,
      tls: yamlBool(map['tls'], 'tls') ?? base.tls,
      deviceName: map['device_name']?.toString() ?? base.deviceName,
      lanRequiresPin:
          yamlBool(map['lan_requires_pin'], 'lan_requires_pin') ??
          base.lanRequiresPin,
      libraries: libraries,
      ffmpegPath: map['ffmpeg']?.toString(),
      ffprobePath: map['ffprobe']?.toString(),
      adminToken: map['admin_token']?.toString(),
      uploadQuotaBytes:
          _int(map['upload_quota_bytes']) ?? base.uploadQuotaBytes,
      subtitleLanguage:
          map['subtitle_language']?.toString() ?? base.subtitleLanguage,
      metadataLocale: map['metadata_locale']?.toString() ?? base.metadataLocale,
      language: parseLanguage(map['language']) ?? legacyLanguage,
      qbittorrentUrl: qbMap['url']?.toString(),
      qbittorrentUsername: qbMap['username']?.toString(),
      qbittorrentPassword: qbMap['password']?.toString(),
      ortLibraryPath: map['onnxruntime_library']?.toString(),
      adminPort: _int(map['admin_port']) ?? base.adminPort,
      adminBind: map['admin_bind']?.toString() ?? base.adminBind,
      torrentEngine: engine,
      torrentLibraryPath: torrentMap['library']?.toString(),
      torrentListen: torrentMap['listen']?.toString() ?? base.torrentListen,
      torrentPeerRoots: _absolutePaths(
        _strings(torrentMap['peer_roots']),
        'torrent.peer_roots',
      ),
      torrentSession: ServerTorrentSessionConfig.fromYaml(torrentMap),
      publicUrls: _strings(map['public_urls']),
      trustedProxies: _trustedProxies(map['trusted_proxies']),
      p2p: yamlBool(map['p2p'], 'p2p') ?? base.p2p,
      p2pRelays: _strings(map['p2p_relays']),
      scanPrune: yamlBool(map['scan_prune'], 'scan_prune') ?? base.scanPrune,
      scanScrape:
          yamlBool(map['scan_scrape'], 'scan_scrape') ?? base.scanScrape,
      profileTransfer:
          yamlBool(map['profile_transfer'], 'profile_transfer') ??
          base.profileTransfer,
      remoteUpdate:
          yamlBool(map['remote_update'], 'remote_update') ?? base.remoteUpdate,
      leaderboardLink:
          yamlBool(map['leaderboard_link'], 'leaderboard_link') ??
          base.leaderboardLink,
      lookupChineseScriptVariants:
          yamlBool(
            map['lookup_chinese_script_variants'],
            'lookup_chinese_script_variants',
          ) ??
          base.lookupChineseScriptVariants,
      tmdbApiKey: map['tmdb_api_key']?.toString(),
      ai: ServerAiConfig.fromYaml(map['ai']),
      srs: ServerSrsConfig.fromYaml(map['srs']),
      ankiConnect: ServerAnkiConnectConfig.fromYaml(map['ankiconnect']),
      backup: ServerBackupConfig.fromYaml(map['backup']),
    );
  }

  /// `public_urls` / `p2p_relays` 单条 URL 的校验：必须 http / https 且带主机名
  /// （iroh `RelayUrl` 就是一条普通 URL，scheme + host 是它能用的最低要求）。
  /// 合法 → null，否则返回原因。只在 WebUI / admin API 写入口用；yaml 解析保持
  /// 宽松，不因手写的一条旧值拒绝启动。
  static String? remoteUrlProblem(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) return tr('不是合法 URL', 'Not a valid URL');
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return tr(
        '只支持 http:// 或 https://',
        'Only http:// or https:// is supported',
      );
    }
    if (uri.host.isEmpty) return tr('缺少主机名', 'Missing host name');
    return null;
  }

  /// `trusted_proxies`：每条必须是 IP 或 CIDR，非法条目拒绝启动并点名那一项——
  /// 写错的可信代理会静默退回「按 TCP 对端」，用户很难察觉。
  static List<String> _trustedProxies(Object? v) {
    final List<String> entries = _strings(v);
    try {
      FushiAddressRangeSet.parse(entries);
    } on FormatException catch (e) {
      throw FormatException(
        tr(
          'trusted_proxies 条目不是合法的 IP / CIDR：${e.source}',
          'trusted_proxies entry is not a valid IP / CIDR: ${e.source}',
        ),
      );
    }
    return entries;
  }

  /// `torrent.peer_roots` 这类目录清单：每条必须是绝对路径（相对路径在服务端没有
  /// 确定含义，放行等于让远程任务落到工作目录下）。
  static List<String> _absolutePaths(List<String> entries, String key) {
    for (final String e in entries) {
      if (!p.isAbsolute(e)) {
        throw FormatException(
          tr(
            '$key 里只能写绝对路径，实际 "$e"',
            '$key entries must be absolute paths, got "$e"',
          ),
        );
      }
    }
    return entries;
  }

  /// 供 admin API 复用 [_absolutePaths] 的校验。
  static List<String> parseTorrentPeerRoots(Object? raw) =>
      _absolutePaths(_strings(raw), 'torrent.peerRoots');

  static List<String> _strings(Object? v) => <String>[
    if (v is List)
      for (final Object? e in v)
        if (e != null && '$e'.trim().isNotEmpty) '$e'.trim(),
  ];

  static Future<ServerConfig> load(File file) async {
    final String text = await file.readAsString();
    return parse(text, configDir: file.parent.path);
  }

  /// 序列化成可读 YAML（手写：yaml 包只解析不生成，且这里键有限、顺序固定）。
  String toYaml() {
    final StringBuffer b = StringBuffer();
    b.writeln('# fushi_server 配置。改完重启 serve 生效（端口/TLS/绑定地址）。');
    b.writeln('data_dir: ${_q(dataDir)}');
    b.writeln('port: $port');
    b.writeln('bind: ${_q(bind)}');
    b.writeln('tls: $tls');
    b.writeln('device_name: ${_q(deviceName)}');
    b.writeln('language: ${_q(language)}');
    b.writeln('lan_requires_pin: $lanRequiresPin');
    b.writeln('admin_port: $adminPort');
    b.writeln('admin_bind: ${_q(adminBind)}');
    b.writeln('subtitle_language: ${_q(subtitleLanguage)}');
    b.writeln('metadata_locale: ${_q(metadataLocale)}');
    b.writeln('scan_prune: $scanPrune');
    b.writeln('scan_scrape: $scanScrape');
    b.writeln('profile_transfer: $profileTransfer');
    b.writeln('remote_update: $remoteUpdate');
    b.writeln('leaderboard_link: $leaderboardLink');
    b.writeln('lookup_chinese_script_variants: $lookupChineseScriptVariants');
    if ((tmdbApiKey ?? '').isNotEmpty) {
      b.writeln('tmdb_api_key: ${_q(tmdbApiKey!)}');
    }
    if (ffmpegPath != null) b.writeln('ffmpeg: ${_q(ffmpegPath!)}');
    if (ffprobePath != null) b.writeln('ffprobe: ${_q(ffprobePath!)}');
    if (ortLibraryPath != null) {
      b.writeln('onnxruntime_library: ${_q(ortLibraryPath!)}');
    }
    b.writeln('upload_quota_bytes: $uploadQuotaBytes');
    b.writeln('public_urls:${publicUrls.isEmpty ? ' []' : ''}');
    for (final String u in publicUrls) {
      b.writeln('  - ${_q(u)}');
    }
    b.writeln('trusted_proxies:${trustedProxies.isEmpty ? ' []' : ''}');
    for (final String u in trustedProxies) {
      b.writeln('  - ${_q(u)}');
    }
    b.writeln('p2p: $p2p');
    b.writeln('p2p_relays:${p2pRelays.isEmpty ? ' []' : ''}');
    for (final String u in p2pRelays) {
      b.writeln('  - ${_q(u)}');
    }
    if (adminToken != null) b.writeln('admin_token: ${_q(adminToken!)}');
    ai?.writeYaml(b, _q);
    srs.writeYaml(b, _q);
    ankiConnect.writeYaml(b, _q);
    backup.writeYaml(b, _q);
    b.writeln('torrent:');
    b.writeln('  engine: ${_q(torrentEngine)}');
    if (torrentLibraryPath != null) {
      b.writeln('  library: ${_q(torrentLibraryPath!)}');
    }
    b.writeln('  listen: ${_q(torrentListen)}');
    torrentSession.writeYaml(b, _q);
    if (torrentPeerRoots.isNotEmpty) {
      b.writeln('  peer_roots:');
      for (final String r in torrentPeerRoots) {
        b.writeln('    - ${_q(r)}');
      }
    }
    if (qbittorrentUrl != null) {
      b.writeln('qbittorrent:');
      b.writeln('  url: ${_q(qbittorrentUrl!)}');
      if (qbittorrentUsername != null) {
        b.writeln('  username: ${_q(qbittorrentUsername!)}');
      }
      if (qbittorrentPassword != null) {
        b.writeln('  password: ${_q(qbittorrentPassword!)}');
      }
    }
    b.writeln('libraries:');
    if (libraries.isEmpty) b.writeln('  []');
    for (final LibraryRootConfig lib in libraries) {
      b.writeln('  - id: ${_q(lib.id)}');
      b.writeln('    path: ${_q(lib.path)}');
      b.writeln('    kind: ${_q(lib.kind.dbValue)}');
      b.writeln('    enabled: ${lib.enabled}');
    }
    return b.toString();
  }

  /// 写回配置文件：原子替换并收紧权限，见 [writeServerConfigFile]。
  Future<void> save(File file) =>
      writeServerConfigFile(file, toYaml(), dataDir: dataDir);

  static int? _int(Object? v) => v is int ? v : int.tryParse('${v ?? ''}');

  /// `language`：缺省 / 空 = null（取默认）；不认识的值报错，不悄悄回落。
  static String? parseLanguage(Object? v) {
    final String s = '${v ?? ''}'.trim().toLowerCase();
    if (s.isEmpty) return null;
    if (!supportedLanguages.contains(s)) {
      throw FormatException(
        'language must be ${supportedLanguages.join(' / ')}, got "$v"',
      );
    }
    return s;
  }

  static String _q(String s) => yamlQuote(s);
}
