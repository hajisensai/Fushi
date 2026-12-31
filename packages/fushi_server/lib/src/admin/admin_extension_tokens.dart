/// admin API 的「连接浏览器扩展」端点（[AdminEndpoints.extensionTokens] 三条）：
///
/// - `GET    /api/admin/pairing/extensions`       已签发的扩展凭据（**不含 token**）、扩展能用的地址要的事实、
///                                                扩展制的卡此刻落到哪：
///                                                `{"tokens": [{id, name, createdAtMs}…],
///                                                "connection": {running, tls, loopbackOnly, port,
///                                                inContainer, publicUrls, ignoredUrls: [{url, reason}…]},
///                                                "mining": {destination, ready}}`；没起名字的 name 为 null；
/// - `POST   /api/admin/pairing/extensions`       `{"name"?}` 签一枚：`{id, name, createdAtMs, token}`。
///                                                **token 只在这一次回包里出现**，列表 / 状态 / 日志里都没有；
/// - `DELETE /api/admin/pairing/extensions/<id>`  吊销，立即生效；没有这一枚回 404。设备的 peerId 在这里
///                                                删不掉（吊销设备走 `pairing/peers/<id>`）。
///
/// 凭据是什么、能到哪些端点见 engine 的 `interconnect_extension_tokens.dart` /
/// `interconnect_credential_scope.dart`。属于配对这条安全边界，不进远端 AI 助手的操作目录。
library;

import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_extension_tokens.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:fushi_server/src/remote_mining_host.dart';
import 'package:fushi_server/src/self_update/server_release.dart'
    show serverRunsInContainerImage;

/// 一条公网地址为什么给不了浏览器扩展用。[code] 上 wire（`ignoredUrls[].reason`），文案由 WebUI / `ctl` 各自给。
enum ExtensionUrlProblem {
  /// 不是带主机名的 http / https 地址（手写进 yaml 的旧值）。
  invalid('invalid'),

  /// 带路径：扩展只拼根地址。
  path('path'),

  /// 本机开着 TLS，http 地址指不到一个会说明文的端口。
  plainHttp('plain_http'),

  /// 本机开着 TLS，https + IP 字面量拿不到受信任证书、只能直通到本机的自签证书。
  ipCertificate('ip_certificate');

  const ExtensionUrlProblem(this.code);
  final String code;
}

/// [url] 给浏览器扩展用会遇到的问题，没有则 null。[tls] = 互联端口此刻自己在说 TLS（自签证书）。扩展的请求从
/// service worker 发出，浏览器只放行受信任证书。
///
/// 域名地址的证书受不受信任这里判断不了（可能是反代，也可能是端口映射直通自签证书），由页面提示怎么自查。
ExtensionUrlProblem? _extensionUrlProblem(Uri? url, {required bool tls}) {
  if (url == null ||
      url.host.isEmpty ||
      !(url.isScheme('https') || url.isScheme('http'))) {
    return ExtensionUrlProblem.invalid;
  }
  if (url.path.isNotEmpty && url.path != '/') return ExtensionUrlProblem.path;
  if (!tls) return null;
  if (!url.isScheme('https')) return ExtensionUrlProblem.plainHttp;
  return InternetAddress.tryParse(url.host) == null
      ? null
      : ExtensionUrlProblem.ipCertificate;
}

/// 把 [publicUrls] 分成浏览器扩展可能用得上的（[usable]：能直接贴进扩展的地址框的根地址，https 在前）与用不了的
/// （[ignored]：原样 + 原因）——管理员填了的地址不悄悄丢掉。
({
  List<String> usable,
  List<({String url, ExtensionUrlProblem problem})> ignored,
})
browserExtensionPublicUrls(List<String> publicUrls, {required bool tls}) {
  final Set<String> https = <String>{};
  final Set<String> http = <String>{};
  final List<({String url, ExtensionUrlProblem problem})> ignored =
      <({String url, ExtensionUrlProblem problem})>[];
  for (final String raw in publicUrls) {
    final Uri? url = Uri.tryParse(raw.trim());
    if (_extensionUrlProblem(url, tls: tls)
        case final ExtensionUrlProblem problem) {
      ignored.add((url: raw, problem: problem));
      continue;
    }
    (url!.isScheme('https') ? https : http).add(url.origin);
  }
  return (usable: <String>[...https, ...http], ignored: ignored);
}

class AdminExtensionTokens {
  AdminExtensionTokens(this._ctx);

  final AdminContext _ctx;

  /// 把三条端点挂进 admin 路由表。
  void register(AdminRouteTable t) {
    t
      ..json(
        AdminEndpoints.extensionTokens,
        AdminBody.none,
        (CtlCall c) => _list(),
      )
      ..json(
        AdminEndpoints.extensionTokenIssue,
        AdminBody.object,
        (CtlCall c) => _issue(c.body),
      )
      ..json(
        AdminEndpoints.extensionTokenRevoke,
        AdminBody.none,
        (CtlCall c) => _revoke(c.params['id']!),
      );
  }

  static Map<String, Object?> _entryJson(BrowserExtensionToken t) =>
      <String, Object?>{
        'id': t.id,
        'name': t.name,
        'createdAtMs': t.createdAtMs,
      };

  Future<CtlReply> _list() async {
    final ServerMiningDestination? mining = await _ctx.host.miningDestination();
    return CtlReply(200, <String, Object?>{
      'tokens': <Object?>[
        for (final BrowserExtensionToken t in await listBrowserExtensionTokens(
          _ctx.db,
        ))
          _entryJson(t),
      ],
      'connection': _connection(),
      // 互联 host 没在跑时为 null（问不出来）。
      'mining': mining?.toJson(),
    });
  }

  /// 在跑的监听口的事实（不是配置值：TLS / 端口 / 绑定地址改了要重启才生效）。没在跑时按配置报，页面先说
  /// 「没在运行」。
  Map<String, Object?> _connection() {
    final FushiSyncServer? server = _ctx.host.syncServer;
    final bool tls = server?.usesTls ?? _ctx.config.tls;
    final ({
      List<String> usable,
      List<({String url, ExtensionUrlProblem problem})> ignored,
    })
    urls = browserExtensionPublicUrls(_ctx.config.publicUrls, tls: tls);
    return <String, Object?>{
      'running': server != null,
      'tls': tls,
      'loopbackOnly': server != null && !server.listensBeyondLoopback,
      'port': _ctx.host.port,
      // 容器里 port 是容器内端口：宿主机一侧映射成了别的端口时，页面提示换成映射后的。
      'inContainer': serverRunsInContainerImage(environment: _ctx.environment),
      'publicUrls': urls.usable,
      'ignoredUrls': <Object?>[
        for (final ({String url, ExtensionUrlProblem problem}) u
            in urls.ignored)
          <String, Object?>{'url': u.url, 'reason': u.problem.code},
      ],
    };
  }

  Future<CtlReply> _issue(Map<String, Object?> body) async {
    final Object? name = body['name'];
    if (name != null && name is! String) {
      throw const FormatException('name must be a string');
    }
    final ({BrowserExtensionToken entry, String token}) issued = await _ctx.host
        .issueExtensionToken(name: name as String?);
    return CtlReply(200, <String, Object?>{
      ..._entryJson(issued.entry),
      'token': issued.token,
    });
  }

  Future<CtlReply> _revoke(String id) async =>
      await _ctx.host.revokeExtensionToken(id)
      ? const CtlReply(200, <String, Object?>{'ok': true})
      : const CtlReply(404, <String, Object?>{
          'error': 'no such browser extension token',
        });
}
