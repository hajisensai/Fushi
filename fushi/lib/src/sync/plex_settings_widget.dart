// Plex 媒体服务器登录设置组件（设置 › 在线服务 › 媒体服务器 › Plex）。
//
// 两种添加方式，与 Jellyfin 设置页同一套视觉语言（已登录列表 + 下方添加区）：
// 1. **Plex 账号登录（PIN）**：建 plex.tv PIN → 浏览器打开授权页 → 轮询拿账号
//    token → 列账号下全部服务器（resources），每台按 局域网 → 公网 → relay 逐条
//    探测 `/identity`，第一条可达且 machineIdentifier 对得上的设为当前连接、全部
//    连接存成线路（视频页服务器卡片可切）。一台都连不上就报错，不写配置。
// 2. **手动连接**：地址 + X-Plex-Token，先 `/identity` 探连通与身份，再
//    `/library/sections` 验 token；账号信息 best-effort 从 plex.tv 补。
//
// 配置落 `SyncRepository.upsertMediaServer`（与 Jellyfin 同一个列表键，JSON 带
// `kind: plex`）；出站一律经 app HTTP client 装配（`PlexApi` / `PlexTvApi` 缺省的
// `createAppHttpIoClient`，走全应用代理）。

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/media/video/media_server/media_server_route_failover.dart'
    show MediaServerRouteFailover;
import 'package:fushi/src/settings/settings_cli_tasks.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/sync/jellyfin_settings_widget.dart'
    show findMediaServerById, probeJellyfinRoute;
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinServerConfig;
import 'package:fushi/src/sync/plex_video_client.dart';
import 'package:fushi/src/sync/remote_library_cache.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show AdaptiveSettingsSection, SettingsGroupField;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/media/video/media_server/plex/plex_api.dart';
import 'package:fushi_engine/media/video/media_server/plex/plex_tv_auth.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';

/// 手动连接阶段 `/identity` 不通：页面按 [cause] 给出「无法连接」文案。
class PlexConnectFailure implements Exception {
  const PlexConnectFailure(this.url, this.cause);

  final String url;
  final Object cause;

  @override
  String toString() => '无法连接 $url: $cause';
}

/// 地址 + `X-Plex-Token` 手动连接一台 Plex 服务器并落库（配置页「手动连接」与
/// CLI `config items ... add` 共用）：先 `/identity` 探连通与身份，再
/// `/library/sections` 验 token；账号信息 best-effort 从 plex.tv 补。
///
/// `/identity` 不通抛 [PlexConnectFailure]；token 无效等原样抛 [PlexApi] 的异常；
/// 地址 / token 为空抛 [ArgumentError]。
Future<PlexServerConfig> connectPlexServerManually(
  SyncRepository syncRepo, {
  required String url,
  required String token,
  http.Client Function()? httpClientFactory,
}) async {
  final String serverUrl = PlexApi.normalizeServerUrl(url);
  final String plexToken = token.trim();
  if (serverUrl.isEmpty || plexToken.isEmpty) {
    throw ArgumentError('地址与 token 不能为空');
  }
  final PlexClientInfo info = PlexClientInfo(
    clientIdentifier: await syncRepo.getOrCreateDeviceId(),
  );
  final PlexApi api = PlexApi(
    serverUrl: serverUrl,
    token: plexToken,
    clientInfo: info,
    client: httpClientFactory?.call(),
  );
  final PlexTvApi tv = PlexTvApi(
    clientInfo: info,
    client: httpClientFactory?.call(),
  );
  try {
    final String machineIdentifier;
    try {
      machineIdentifier = await api.identity();
    } catch (e) {
      throw PlexConnectFailure(serverUrl, e);
    }
    if (machineIdentifier.isEmpty) {
      throw const FormatException('Plex /identity has no machineIdentifier');
    }
    // `/identity` 不带 token（PMS 也不要求）；列库才是真正的鉴权请求。手动连接
    // 没有预期的 machineIdentifier 可核对：地址与 token 都是用户亲手填的。
    await api.sections();
    String? serverName;
    try {
      serverName = await api.friendlyName();
    } catch (_) {
      // 服务器名只用于展示。
    }
    PlexTvUser? user;
    try {
      user = await tv.user(plexToken);
    } catch (_) {
      // 服务器本地 token 在 plex.tv 查不到账号：身份只按服务器区分。
    }
    final PlexServerConfig saved = PlexServerConfig(
      machineIdentifier: machineIdentifier,
      token: plexToken,
      clientIdentifier: info.clientIdentifier,
      connections: <String>[serverUrl],
      serverName: serverName,
      accountId: user?.id ?? '',
      accountName: user?.username ?? '',
    );
    await syncRepo.upsertMediaServer(saved);
    return saved;
  } finally {
    api.close();
    tv.close();
  }
}

/// [uri] 可达且确实是 [machineIdentifier] 那台服务器：无凭据 `/identity` 比对
/// （[verifyPlexServerIdentity]）。签名里没有 token——探测阶段拿不到凭据，
/// 只有核对通过、被选为当前线路的地址之后才会收到带 token 的请求。
Future<bool> probePlexConnection(
  String uri,
  String machineIdentifier,
  PlexClientInfo info, {
  required Duration timeout,
  http.Client Function()? httpClientFactory,
}) => verifyPlexServerIdentity(
  uri,
  machineIdentifier,
  info,
  timeout: timeout,
  client: httpClientFactory?.call(),
);

/// 媒体服务器请求在当前线路上失败之后自动换线路（gap-remote-7）：[config] 的
/// [error] 是传输失败时，在它已存的线路里探测（Plex 核对 machineIdentifier，Jellyfin
/// 家族带现有令牌读一次媒体库，同时核对是同一台、令牌仍有效，见
/// [JellyfinServerConfig.rerouteAfterFailure]），找到另一条可达线路就写回配置、失效
/// [cache] 里这台的远端清单槽（槽里的封面 / 流 URL 烤着旧线路的 host，与手动「切换
/// 线路」同口径），返回新配置；其余情况返回 null、不写任何东西。
///
/// 只换 `activeServerUrl`，不存账号 token、不改连接清单。写回按**落库时**的那份配置
/// 换线路：探测期间这台已被登出（找不到）、或那条线路已被删掉时不写、返回 null，
/// 不会把旧快照整份盖回去。请求漏斗里的自动换线路经 `MediaServerRouteFailover`
/// 调到这里（单飞、清单缓存由它的通知失效，[cache] 留空）。
/// 接数据库的线路故障转移器（`AppModel.initialise` 装进 [MediaServerRouteFailover.install]）：
/// 用 [repository] 现取的 [SyncRepository] 读写配置（数据库在备份恢复时可能换实例，
/// 所以每次现取），探测与写回走 [rerouteMediaServerAfterFailure]。
/// [httpClientFactory] 只给测试注入探测用的假服务器。
///
/// 放在这里而不是 `MediaServerRouteFailover` 里：那个文件被协议客户端 import，
/// 不能反向依赖设置页 / 仓储（import_cycle_guard）。
MediaServerRouteFailover mediaServerRouteFailoverForRepository(
  SyncRepository Function() repository, {
  http.Client Function()? httpClientFactory,
}) => MediaServerRouteFailover(
  loadConfigs: () => repository().getMediaServers(),
  reroute: (MediaServerConfig config, Object error) =>
      rerouteMediaServerAfterFailure(
        config,
        error,
        repo: repository(),
        httpClientFactory: httpClientFactory,
      ),
);

Future<MediaServerConfig?> rerouteMediaServerAfterFailure(
  MediaServerConfig config,
  Object error, {
  required SyncRepository repo,
  RemoteLibraryCache? cache,
  Duration probeTimeout = const Duration(seconds: 5),
  http.Client Function()? httpClientFactory,
}) async {
  final MediaServerConfig? rerouted = switch (config) {
    final JellyfinServerConfig jellyfin => await jellyfin.rerouteAfterFailure(
      error,
      probe: (String url) => probeJellyfinRoute(
        jellyfin,
        url,
        timeout: probeTimeout,
        httpClientFactory: httpClientFactory,
      ),
    ),
    final PlexServerConfig plex => await plex.rerouteAfterFailure(
      error,
      probe: (String uri) => probePlexConnection(
        uri,
        plex.machineIdentifier,
        PlexClientInfo(clientIdentifier: plex.clientIdentifier),
        timeout: probeTimeout,
        httpClientFactory: httpClientFactory,
      ),
    ),
    _ => null,
  };
  if (rerouted == null) return null;
  final String next = rerouted.effectiveServerUrl;
  MediaServerConfig? latest;
  for (final MediaServerConfig saved in await repo.getMediaServers()) {
    if (saved.sourceId == config.sourceId) {
      latest = saved;
      break;
    }
  }
  if (latest == null || !latest.routeUrls.contains(next)) return null;
  final MediaServerConfig written = latest.withActiveRoute(next);
  await repo.upsertMediaServer(written);
  cache?.invalidateSource(written.sourceId);
  return written;
}

/// plex.tv 账号授权拿到账号 token 之后：列出账号下的服务器，各台按连接优先级探测
/// 排名最靠前的可达地址，把可达的存成媒体服务器（设置页 PIN 登录与控制通道共用
/// 这一处落库）。返回存下的配置；一台都不可达返回空表。
///
/// 账号名与服务器清单同时取，各台服务器的探测也同时进行（每台内部各条连接同样
/// 并发，见 [firstReachablePlexConnection]），总等待约一个探测超时；落库仍按
/// plex.tv 给出的顺序逐台写。
Future<List<PlexServerConfig>> savePlexAccountServers(
  SyncRepository repo, {
  required PlexTvApi tv,
  required String accountToken,
  required PlexClientInfo info,
  required Future<bool> Function(String uri, String machineIdentifier) probe,
}) async {
  // 账号名只用于卡片副标题，查不到不妨碍登录。
  final Future<PlexTvUser?> userFuture = Future<PlexTvUser?>.sync(
    () => tv.user(accountToken),
  ).then<PlexTvUser?>((PlexTvUser? u) => u, onError: (Object _) => null);
  final List<PlexResource> resources = await tv.resources(accountToken);
  final List<Future<String?>> reachables = <Future<String?>>[
    for (final PlexResource r in resources)
      firstReachablePlexConnection(
        orderPlexConnections(r.connections),
        (String uri) => probe(uri, r.clientIdentifier),
      ),
  ];
  final PlexTvUser? user = await userFuture;
  final List<PlexServerConfig> saved = <PlexServerConfig>[];
  for (int i = 0; i < resources.length; i++) {
    final PlexResource r = resources[i];
    final String token = r.accessToken ?? accountToken;
    final List<String> ordered = <String>[
      for (final PlexConnection c in orderPlexConnections(r.connections))
        if (c.uri.isNotEmpty) c.uri,
    ];
    final String? reachable = await reachables[i];
    if (reachable == null || ordered.isEmpty) continue;
    final PlexServerConfig config = PlexServerConfig(
      machineIdentifier: r.clientIdentifier,
      token: token,
      clientIdentifier: info.clientIdentifier,
      connections: ordered,
      serverName: r.name,
      accountId: user?.id ?? '',
      accountName: user?.username ?? '',
    ).withActiveRoute(reachable);
    await repo.upsertMediaServer(config);
    saved.add(config);
  }
  return saved;
}

/// 控制通道（`fushi_cli mediaserver plex-login`）的 plex.tv 账号授权任务种类名。
const String kPlexSignInTaskKind = 'plex-sign-in';

/// plex.tv 账号 PIN 授权（同设置页「用 Plex 账号登录」）：在请求里先向 plex.tv 申请
/// PIN，立即返回带授权链接与 PIN 的后台任务；任务在后台轮询（与页面同一个
/// [pollPlexPin]：2 秒一次，PIN 过期 / [timeout] 到点即结束），用户在浏览器里点
/// 同意后用 [savePlexAccountServers] 落库（与页面同一处）。`task cancel` 停止轮询。
/// [openBrowser] = 在本机默认浏览器里打开授权页（同页面）。
Future<SettingsCliTask> startPlexAccountSignInForCli(
  SettingsContext c, {
  bool openBrowser = false,
  Duration timeout = const Duration(minutes: 10),
  Duration pollInterval = const Duration(seconds: 2),
  Duration probeTimeout = const Duration(seconds: 5),
  http.Client Function()? httpClientFactory,
  SettingsCliTaskRegistry? registry,
}) async {
  final SettingsCliTaskRegistry tasks =
      registry ?? SettingsCliTaskRegistry.instance;
  final SettingsCliTask? active = tasks.activeOf(kPlexSignInTaskKind);
  if (active != null) {
    throw StateError('已有一轮 Plex 账号授权在等待（任务 ${active.id}）');
  }
  final SyncRepository repo = SyncRepository(c.appModel.database);
  final PlexClientInfo info = PlexClientInfo(
    clientIdentifier: await repo.getOrCreateDeviceId(),
  );
  final PlexTvApi tv = PlexTvApi(
    clientInfo: info,
    client: httpClientFactory?.call(),
  );
  final PlexPin pin;
  try {
    pin = await tv.createPin();
  } catch (_) {
    tv.close();
    rethrow;
  }
  final String authUrl = tv.authUrl(pin);
  if (openBrowser) {
    unawaited(
      launchUrl(
        Uri.parse(authUrl),
        mode: LaunchMode.externalApplication,
      ).catchError((Object _) => false),
    );
  }
  return tasks.start(
    kind: kPlexSignInTaskKind,
    run: (SettingsCliTask task) async {
      bool cancelled = false;
      task
        ..onCancel = (() => cancelled = true)
        ..detail['authUrl'] = authUrl
        ..detail['pin'] = pin.code
        ..report(phase: 'waiting_authorization');
      try {
        final ({PlexPinPollOutcome outcome, String? token}) result =
            await pollPlexPin(
              check: () => tv.checkPin(pin),
              isCancelled: () => cancelled,
              interval: pollInterval,
              timeout: timeout,
            );
        switch (result.outcome) {
          case PlexPinPollOutcome.cancelled:
            throw const SettingsCliTaskCancelled();
          case PlexPinPollOutcome.expired:
            throw StateError(t.plex_pin_expired);
          case PlexPinPollOutcome.authorized:
            break;
        }
        task
          ..report(phase: 'saving')
          ..markCommitting();
        final List<PlexServerConfig> saved = await savePlexAccountServers(
          repo,
          tv: tv,
          accountToken: result.token!,
          info: info,
          probe: (String uri, String machineIdentifier) => probePlexConnection(
            uri,
            machineIdentifier,
            info,
            timeout: probeTimeout,
            httpClientFactory: httpClientFactory,
          ),
        );
        if (saved.isEmpty) throw StateError(t.plex_servers_none_reachable);
        return <String, Object?>{
          'added': saved.length,
          'servers': <Map<String, Object?>>[
            for (final PlexServerConfig s in saved) plexServerCliRecord(s),
          ],
        };
      } finally {
        tv.close();
      }
    },
  );
}

/// Plex 服务器列表记录（**不含** token）。
Map<String, Object?> plexServerCliRecord(PlexServerConfig c) =>
    <String, Object?>{
      'id': c.sourceId,
      'kind': c.kind.wireName,
      'serverName': c.serverName,
      'accountName': c.accountName,
      'activeServerUrl': c.effectiveServerUrl,
      'connections': c.connections,
    };

/// Plex 配置页「用 Plex 账号登录」（plex.tv PIN 授权）在控制通道上的入口，挂在
/// `services.media_server.plex` 行之下（`ops/settings_flow_ops.dart`）。CLI 侧：`fushi_cli mediaserver
/// plex-login` → 打印授权链接与 PIN → `fushi_cli task get <id> --wait 60` 等结果。
List<SettingsItem> plexAccountSignInFlowOps() => <SettingsItem>[
  SettingsActionItem(
    id: 'services.media_server.plex.sign_in',
    title: t.plex_account_sign_in,
    subtitle: t.plex_pin_waiting,
    onTap: (SettingsContext _) async {},
    cli: SettingsCliAction(
      params: const <SettingsCliParam>[
        SettingsCliParam(
          'open',
          help: 'true = 在本机默认浏览器里打开授权页（同设置页）；缺省只返回链接',
          required: false,
        ),
        SettingsCliParam(
          'timeout',
          help: '最多等多少秒（60…1800，缺省 600，同设置页）',
          required: false,
        ),
      ],
      run: (SettingsContext c, Map<String, String> args) async {
        final SettingsCliTask task = await startPlexAccountSignInForCli(
          c,
          openBrowser: _parseCliBool(args['open']),
          timeout: Duration(seconds: _parseCliTimeout(args['timeout'])),
        );
        return task.toJson();
      },
    ),
  ),
];

bool _parseCliBool(String? raw) => switch (raw?.trim().toLowerCase()) {
  null || '' || 'false' || '0' || 'no' || 'off' => false,
  'true' || '1' || 'yes' || 'on' => true,
  _ => throw ArgumentError('open 取 true / false'),
};

int _parseCliTimeout(String? raw) {
  if (raw == null || raw.trim().isEmpty) return 600;
  final int? seconds = int.tryParse(raw.trim());
  if (seconds == null || seconds < 60 || seconds > 1800) {
    throw ArgumentError('timeout 取 60…1800 秒');
  }
  return seconds;
}

/// CLI 的 `config items services.media_server.plex ls|add|set|rm`。
///
/// add 只支持手填 token 方式（`url` + `token`，token 走 secret）；plex.tv 账号的
/// PIN 授权另走 [startPlexAccountSignInForCli]（后台任务：打印链接与 PIN，等用户在
/// 浏览器里点同意）。set 只支持
/// `switch_route`（切到已存在的连接地址）；rm = 登出（与页面「登出」同一方法）。
SettingsCliList buildPlexCliList() {
  SyncRepository repoOf(SettingsContext c) =>
      SyncRepository(c.appModel.database);
  void invalidate(SettingsContext c, String sourceId) =>
      c.ref.read(remoteLibraryCacheProvider).invalidateSource(sourceId);
  return SettingsCliList(
    fields: const <SettingsCliParam>[
      SettingsCliParam('url', help: '服务器地址（add 必填）', required: false),
      SettingsCliParam(
        'token',
        help: 'X-Plex-Token（add 必填，只走 stdin / 环境变量）',
        required: false,
        secret: true,
      ),
      SettingsCliParam(
        'switch_route',
        help: 'set：切换当前连接（已存在的连接地址）',
        required: false,
      ),
    ],
    list: (SettingsContext c) async => <Map<String, Object?>>[
      for (final MediaServerConfig s in await repoOf(c).getMediaServers())
        if (s is PlexServerConfig) plexServerCliRecord(s),
    ],
    add: (SettingsContext c, Map<String, String> fields) async {
      final String url = (fields['url'] ?? '').trim();
      final String token = (fields['token'] ?? '').trim();
      if (url.isEmpty || token.isEmpty) {
        throw ArgumentError('add 需要 url 与 token');
      }
      final PlexServerConfig saved;
      try {
        saved = await connectPlexServerManually(
          repoOf(c),
          url: url,
          token: token,
        );
      } on PlexConnectFailure catch (e) {
        throw ArgumentError(e.toString());
      }
      invalidate(c, saved.sourceId);
      return plexServerCliRecord(saved);
    },
    update: (SettingsContext c, String id, Map<String, String> fields) async {
      final SyncRepository repo = repoOf(c);
      PlexServerConfig config = await findMediaServerById<PlexServerConfig>(
        repo,
        id,
      );
      final String switchRoute = (fields['switch_route'] ?? '').trim();
      if (switchRoute.isNotEmpty) {
        final String url = PlexApi.normalizeServerUrl(switchRoute);
        if (!config.connections.contains(url)) {
          throw ArgumentError('不是这台服务器的连接地址: $url');
        }
        config = config.withActiveRoute(url);
        await repo.upsertMediaServer(config);
        invalidate(c, config.sourceId);
      }
      return plexServerCliRecord(config);
    },
    remove: (SettingsContext c, String id) async {
      final SyncRepository repo = repoOf(c);
      final PlexServerConfig config =
          await findMediaServerById<PlexServerConfig>(repo, id);
      await repo.removeMediaServer(config.sourceId);
      invalidate(c, config.sourceId);
    },
  );
}

/// Plex 服务器配置块。
class PlexConfigWidget extends StatefulWidget {
  const PlexConfigWidget({
    required this.settingsContext,
    this.httpClientFactory,
    this.openUrl,
    this.pinPollInterval = const Duration(seconds: 2),
    this.probeTimeout = const Duration(seconds: 5),
    super.key,
  });

  final SettingsContext settingsContext;

  /// 测试注入点：[PlexApi] / [PlexTvApi] 用的 http client 工厂。null = 缺省的
  /// `createAppHttpIoClient`（走全应用代理装配）。生产代码不传。
  final http.Client Function()? httpClientFactory;

  /// 测试注入点：打开 PIN 授权页。null = `url_launcher` 外部浏览器。
  final Future<bool> Function(Uri url)? openUrl;
  final Duration pinPollInterval;

  /// 单条连接地址的探测超时（relay / 公网地址不通时别让用户干等 15 秒一条）。
  final Duration probeTimeout;

  @override
  State<PlexConfigWidget> createState() => _PlexConfigWidgetState();
}

class _PlexConfigWidgetState extends State<PlexConfigWidget> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();

  SyncRepository get _syncRepo =>
      SyncRepository(widget.settingsContext.appModel.database);

  Future<List<PlexServerConfig>>? _serversFuture;
  bool _busy = false;

  /// PIN 登录进行中时的授权页 URL（非 null = 显示等待面板）。
  String? _pendingAuthUrl;
  bool _pinCancelled = false;

  @override
  void initState() {
    super.initState();
    _serversFuture = _loadServers();
  }

  @override
  void dispose() {
    _pinCancelled = true;
    _urlController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<List<PlexServerConfig>> _loadServers() async => <PlexServerConfig>[
    for (final MediaServerConfig s in await _syncRepo.getMediaServers())
      if (s is PlexServerConfig) s,
  ];

  void _reload() {
    setState(() {
      _serversFuture = _loadServers();
    });
  }

  Future<PlexClientInfo> _clientInfo() async =>
      PlexClientInfo(clientIdentifier: await _syncRepo.getOrCreateDeviceId());

  PlexTvApi _tvApi(PlexClientInfo info) =>
      PlexTvApi(clientInfo: info, client: widget.httpClientFactory?.call());

  Future<void> _showError(String message) async {
    if (!mounted) return;
    await showAppDialog<void>(
      context: context,
      builder: (BuildContext context) => FushiAlertDialog(
        title: Text(t.plex_sign_in_failed),
        content: FushiSelectableText(message),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(t.dialog_close),
          ),
        ],
      ),
    );
  }

  /// [uri] 可达且确实是 [machineIdentifier] 那台服务器。
  Future<bool> _probe(
    String uri,
    String machineIdentifier,
    PlexClientInfo info,
  ) => probePlexConnection(
    uri,
    machineIdentifier,
    info,
    timeout: widget.probeTimeout,
    httpClientFactory: widget.httpClientFactory,
  );

  Future<void> _signInWithAccount() async {
    setState(() {
      _busy = true;
      _pinCancelled = false;
    });
    final PlexClientInfo info = await _clientInfo();
    final PlexTvApi tv = _tvApi(info);
    try {
      final PlexPin pin = await tv.createPin();
      final String authUrl = tv.authUrl(pin);
      if (!mounted) return;
      setState(() => _pendingAuthUrl = authUrl);
      final Future<bool> Function(Uri url) open =
          widget.openUrl ??
          (Uri url) => launchUrl(url, mode: LaunchMode.externalApplication);
      unawaited(open(Uri.parse(authUrl)).catchError((Object _) => false));
      final ({PlexPinPollOutcome outcome, String? token}) result =
          await pollPlexPin(
            check: () => tv.checkPin(pin),
            isCancelled: () => _pinCancelled || !mounted,
            interval: widget.pinPollInterval,
          );
      if (!mounted) return;
      setState(() => _pendingAuthUrl = null);
      switch (result.outcome) {
        case PlexPinPollOutcome.cancelled:
          return;
        case PlexPinPollOutcome.expired:
          await _showError(t.plex_pin_expired);
          return;
        case PlexPinPollOutcome.authorized:
          break;
      }
      final int added = (await savePlexAccountServers(
        _syncRepo,
        tv: tv,
        accountToken: result.token!,
        info: info,
        probe: (String uri, String machineIdentifier) =>
            _probe(uri, machineIdentifier, info),
      )).length;
      if (!mounted) return;
      if (added == 0) {
        await _showError(t.plex_servers_none_reachable);
        return;
      }
      _reload();
      FushiToast.show(
        msg: t.plex_servers_added(n: added),
        severity: ToastSeverity.success,
      );
    } catch (e) {
      if (mounted) setState(() => _pendingAuthUrl = null);
      await _showError('$e');
    } finally {
      tv.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _cancelPin() {
    setState(() {
      _pinCancelled = true;
      _pendingAuthUrl = null;
    });
  }

  Future<void> _connectManually() async {
    final String serverUrl = PlexApi.normalizeServerUrl(_urlController.text);
    final String token = _tokenController.text.trim();
    if (serverUrl.isEmpty || token.isEmpty) {
      FushiToast.show(
        msg: t.plex_sign_in_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await connectPlexServerManually(
        _syncRepo,
        url: serverUrl,
        token: token,
        httpClientFactory: widget.httpClientFactory,
      );
      if (!mounted) return;
      _urlController.clear();
      _tokenController.clear();
      _reload();
      FushiToast.show(
        msg: t.sync_connection_success,
        severity: ToastSeverity.success,
      );
    } on PlexConnectFailure catch (e) {
      await _showError(
        t.jellyfin_server_unreachable(url: e.url, reason: '${e.cause}'),
      );
    } catch (e) {
      await _showError('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut(PlexServerConfig config) async {
    setState(() => _busy = true);
    try {
      await _syncRepo.removeMediaServer(config.sourceId);
      widget.settingsContext.ref
          .read(remoteLibraryCacheProvider)
          .invalidateSource(config.sourceId);
      if (mounted) _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<PlexServerConfig>>(
      future: _serversFuture,
      builder:
          (
            BuildContext context,
            AsyncSnapshot<List<PlexServerConfig>> snapshot,
          ) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: FushiLoadingView(compact: true)),
              );
            }
            final List<PlexServerConfig> servers =
                snapshot.data ?? const <PlexServerConfig>[];
            final TextTheme textTheme = Theme.of(context).textTheme;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(t.plex_settings_hint, style: textTheme.bodySmall),
                  const SizedBox(height: 8),
                  Text(
                    t.jellyfin_servers_signed_in_title,
                    style: FushiSectionTitle.styleOf(
                      context,
                      FushiSectionTitleLevel.group,
                    ),
                  ),
                  if (servers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        t.jellyfin_servers_empty_hint,
                        style: textTheme.bodySmall,
                      ),
                    ),
                  for (final PlexServerConfig config in servers)
                    _buildServerRow(config),
                  const SizedBox(height: 12),
                  Text(
                    t.jellyfin_servers_add_title,
                    style: FushiSectionTitle.styleOf(
                      context,
                      FushiSectionTitleLevel.group,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildAccountSignIn(textTheme),
                  const SizedBox(height: 16),
                  Text(
                    t.plex_manual_title,
                    style: FushiSectionTitle.styleOf(
                      context,
                      FushiSectionTitleLevel.group,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildManualForm(),
                ],
              ),
            );
          },
    );
  }

  Widget _buildServerRow(PlexServerConfig config) {
    final String activeUrl = config.effectiveServerUrl;
    final String label = (config.serverName?.isNotEmpty ?? false)
        ? '${config.serverName} · $activeUrl'
        : activeUrl;
    return FushiListItem(
      key: ValueKey<String>('plex-server-${config.sourceId}'),
      // Plex 用「播放圆钮」、Jellyfin 系用「服务器机柜」，与浏览页服务器列表同一套类型图标。
      leading: const FushiIcon(Icons.play_circle_outline_rounded),
      title: Text(label),
      subtitle: config.accountName.isEmpty ? null : Text(config.accountName),
      trailing: FushiIconButton(
        icon: Icons.logout,
        tooltip: t.jellyfin_sign_out,
        onTap: _busy ? null : () => _signOut(config),
      ),
    );
  }

  Widget _buildAccountSignIn(TextTheme textTheme) {
    final String? pending = _pendingAuthUrl;
    if (pending == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: FushiFilledButton.tonalIcon(
          onPressed: _busy ? null : _signInWithAccount,
          icon: const FushiIcon(Icons.login),
          label: Text(t.plex_account_sign_in),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            const SizedBox(
              width: 20,
              height: 20,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(t.plex_pin_waiting)),
            FushiTextButton(
              onPressed: _cancelPin,
              child: Text(t.dialog_cancel),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(t.plex_pin_link_hint, style: textTheme.bodySmall),
        FushiSelectableText(pending, style: textTheme.bodySmall),
      ],
    );
  }

  Widget _buildManualForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AdaptiveSettingsSection(
          children: <Widget>[
            SettingsGroupField(
              field: FushiTextField(
                controller: _urlController,
                labelText: t.jellyfin_server_url,
                hintText: 'http://192.168.1.10:32400',
                keyboardType: TextInputType.url,
              ),
            ),
            SettingsGroupField(
              field: FushiTextField(
                controller: _tokenController,
                labelText: t.plex_token_label,
                obscureText: true,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: _busy && _pendingAuthUrl == null
              ? const SizedBox(
                  width: 24,
                  height: 24,
                  child: FushiCircularProgressIndicator(strokeWidth: 2),
                )
              : FushiFilledButton.tonal(
                  onPressed: _busy ? null : _connectManually,
                  child: Text(t.plex_manual_connect),
                ),
        ),
      ],
    );
  }
}
