import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart'
    show InterconnectCandidateSelection, interconnectRankedCandidates;
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:http/http.dart' as http;

/// The lookup POST reached its paired peer, but the short-lived audio asset
/// failed at the transport layer. This is deliberately distinct from a
/// reachable HTTP response with no usable asset.
class InterconnectAssetUnreachableError implements Exception {
  const InterconnectAssetUnreachableError({
    required this.uri,
    required this.cause,
  });

  final Uri uri;
  final Object cause;

  @override
  String toString() =>
      'InterconnectAssetUnreachableError: $uri is unreachable ($cause)';
}

/// 资产**字节传输**阶段的独立预算。
///
/// 与 RPC 往返超时（`FushiRemoteLookupClient` 默认 3s）不是一个量纲：那个量的是
/// 「对端还活着吗」的握手 + 首字节延迟，这个量的是最多 16 MiB 的整包下载。用同一
/// 个 3s 去卡整包下载，会把「活着但网慢的 peer」判成「设备死了」。
const Duration kInterconnectAssetTransferTimeout = Duration(seconds: 30);

Never _throwAssetUnreachable(Uri uri, Object error, StackTrace stack) {
  debugPrint('[Fushi] interconnect audio asset unreachable: $uri ($error)');
  Error.throwWithStackTrace(
    InterconnectAssetUnreachableError(uri: uri, cause: error),
    stack,
  );
}

/// 互联客户端**跨 host** 的 JSON POST fallback：已启用候选（经共享的
/// [interconnectRankedCandidates] 选路）逐台尝试 + `Basic base64(hibiki:token)`
/// 鉴权 + https 带指纹强制走钉扎 client + 每候选独立回收。查词、制卡这类「哪台
/// 已配对设备能答就用哪台」的请求走这里。
///
/// 「到**某一台** host」的请求（视频遥控、远程复习、代下载、订阅、AI 助手、任务、
/// 漫画 OCR…）一律走 `InterconnectHostChannel`（`interconnect_host_channel.dart`），
/// 不在这里加 `onlyCandidate` 的新用法，也不再复制传输代码：钉扎、401 语义、
/// socket 回收这些安全相关的细节一旦有一份抄漏就是真事故（TODO-961 gap①：注入的
/// keep-alive client 不得旁路证书钉扎）。
///
/// 互联请求的**建连**超时。不设时，建连阶段也吃整次请求的超时（制卡 60 s）：对端
/// 关机 / 走 Tailscale 或公网地址时 SYN 石沉大海，要等满整次超时，而且以
/// `TimeoutException` 收尾——与「请求已发出、等应答超时」混在一起，被当成「可能已
/// 送达」，卡就进不了待发队列。设了之后建连失败以 SocketException 快速返回。
const Duration kInterconnectConnectTimeout = Duration(seconds: 10);

class InterconnectPostTransport {
  InterconnectPostTransport({
    required SyncRepository repo,
    http.Client? httpClient,
    http.Client Function(String expectedFingerprint)? pinnedClientFactory,
    InterconnectAddressProbe? probe,
  }) : _repo = repo,
       _httpClient = httpClient ?? http.Client(),
       _pinnedClientFactory = pinnedClientFactory ?? _defaultPinnedClient,
       _probe = probe ?? defaultInterconnectAddressProbe;

  final SyncRepository _repo;

  /// 选路时核对地址身份的探测（默认真 `/api/ping`）。
  final InterconnectAddressProbe _probe;

  /// 明文 http 候选共用的 client（生产由 AppModel 注入 keep-alive client 复用连接，
  /// TODO-744）。**绝不**用于带指纹的 https 候选——那必须走钉扎 client
  /// （TODO-961 gap①：注入生产 client 不得旁路证书钉扎）。
  final http.Client _httpClient;

  /// https 候选的钉扎 client 工厂（每候选一个、用完即关）。默认真钉扎
  /// [createPinnedHttpPackageClient]；测试注入 MockClient 工厂即可拦截。
  final http.Client Function(String expectedFingerprint) _pinnedClientFactory;

  static http.Client _defaultPinnedClient(String expectedFingerprint) =>
      createPinnedHttpPackageClient(
        expectedFingerprint: expectedFingerprint,
        connectionTimeout: kInterconnectConnectTimeout,
      );

  /// 向所有已启用候选按序 POST [body] 到 [path]，返回第一个拿到的可用 JSON 响应。
  ///
  /// 候选级语义：
  /// - 401 → 记下该候选的鉴权拒绝并**换下一个候选**（BUG-1550：每台对端有自己的
  ///   per-peer 凭据，一台拒绝不代表其余都拒绝）；全部候选都试完仍无可用结果时才抛
  ///   [SyncAuthError]（消息由 [authErrorMessage] 给，各调用方保留自己的文案）。
  ///   只有一台候选时与升级前逐字同行为。
  /// - 404 / 405 → 该候选是旧版 host（无此端点），换下一个候选。
  /// - 其它非 2xx、响应体不是 JSON 对象 → 换下一个候选。
  /// - 传输层失败（连接拒绝 / 超时 / DNS）→ 换下一个候选。
  ///
  /// 返回的 `allUnreachable` 仅当「至少发起过一次请求，或有候选因明文地址身份核对
  /// 失败被扣下，且所有候选都没拿到**任何** HTTP 响应」时为 true——未配对 / 无
  /// token / 候选 URL 全畸形都**不**算不可达。
  /// 这条区分是音频源失败冷却（BUG-575）的依据：设备可达但没这个词 ≠ 设备死了。
  /// [onlyCandidate] limits a source-edit continuation to the exact URL, pin and
  /// effective credential used for the original read. Revocation/re-pairing
  /// invalidates the session; it never permits fallback to a different library.
  /// [onRejectedResponse] observes reachable but unusable responses without
  /// changing fallback or 401 semantics. Callers may surface the last rejection
  /// if no later candidate succeeds. Response text is never passed through.
  /// [bodyFor] 按候选改写请求体（制卡带每台主机各自的「保存到」，§4.8）；返回 null 用 [body]。
  /// [candidateFilter] 在「已启用」之外再筛一道候选（远端词典查词只发给开着
  /// [FushiClientUrl.lookupEnabled] 的 host）。null = 不筛，与升级前逐字一致。
  /// 每个真正发出请求的候选的传输层结局一律经 [reportInterconnectCandidateReached] /
  /// [reportInterconnectCandidateUnreachable] 上报——这是互联可达性的唯一上报点，
  /// 词典服务器在线状态（BUG-4692）也只从那里听。
  Future<InterconnectPostOutcome> post({
    required String path,
    required Map<String, dynamic> body,
    required Duration timeout,
    required String authErrorMessage,
    FushiClientUrl? onlyCandidate,
    Map<String, dynamic>? Function(FushiClientUrl candidate)? bodyFor,
    bool Function(FushiClientUrl candidate)? candidateFilter,
    void Function(int statusCode, Map<String, dynamic>? json)?
    onRejectedResponse,
  }) async {
    final InterconnectDecodedOutcome<Map<String, dynamic>> outcome =
        await postDecoded<Map<String, dynamic>>(
          path: path,
          body: body,
          timeout: timeout,
          authErrorMessage: authErrorMessage,
          onlyCandidate: onlyCandidate,
          bodyFor: bodyFor,
          candidateFilter: candidateFilter,
          onRejectedResponse: onRejectedResponse,
          decode: (Uint8List bytes) async {
            final Object? decoded = _jsonOf(bytes);
            return decoded is Map<String, dynamic> ? decoded : null;
          },
        );
    return (
      json: outcome.value,
      allUnreachable: outcome.allUnreachable,
      mayHaveDelivered: outcome.mayHaveDelivered,
      candidate: outcome.candidate,
    );
  }

  /// [post] 的通用版：2xx 响应的**整段字节**交给 [decode] 解码成形，返回 null =
  /// 这个候选的回包不可用（换下一个候选，与 [post] 里「响应体不是 JSON 对象」同一
  /// 语义）。大回包的调用方在 [decode] 里把字节交给后台 isolate（远端查词，
  /// `decodeRemoteDictionaryLookupReply`），UI isolate 不再对它 `jsonDecode`。
  ///
  /// [decode] 在候选循环的传输层兜底之外调用：它抛出的异常（坏数据以外的编程错误）
  /// 原样交给调用方，不会被当成「这个候选不可达」。
  Future<InterconnectDecodedOutcome<T>> postDecoded<T extends Object>({
    required String path,
    required Map<String, dynamic> body,
    required Duration timeout,
    required String authErrorMessage,
    required Future<T?> Function(Uint8List body) decode,
    FushiClientUrl? onlyCandidate,
    Map<String, dynamic>? Function(FushiClientUrl candidate)? bodyFor,
    bool Function(FushiClientUrl candidate)? candidateFilter,
    void Function(int statusCode, Map<String, dynamic>? json)?
    onRejectedResponse,
  }) async {
    final _InterconnectExchange exchange = await _exchange(
      path: path,
      timeout: timeout,
      authErrorMessage: authErrorMessage,
      onlyCandidate: onlyCandidate,
      candidateFilter: candidateFilter,
      onRejectedResponse: onRejectedResponse,
      decode: decode,
      send:
          (
            http.Client client,
            Uri uri,
            Map<String, String> headers,
            FushiClientUrl candidate,
          ) => client.post(
            uri,
            headers: <String, String>{
              ...headers,
              'Content-Type': 'application/json',
            },
            body: jsonEncode(bodyFor?.call(candidate) ?? body),
          ),
    );
    return (
      value: exchange.json as T?,
      allUnreachable: exchange.allUnreachable,
      mayHaveDelivered: exchange.mayHaveDelivered,
      candidate: exchange.candidate,
    );
  }

  /// 只读 GET 版 [post]：同一套候选筛选 / 选路 / 鉴权 / 钉扎 / 401 / 不可达语义，
  /// 响应体可以是任意 JSON 值（清单端点回数组）。服务器词典目录刷新
  /// （`/api/library/dictionaries`，用 [candidateFilter] 限定到某一台 host）用它，
  /// 不再为一个 GET 另抄一份传输层。
  Future<InterconnectGetOutcome> getJson({
    required String path,
    required Duration timeout,
    required String authErrorMessage,
    bool Function(FushiClientUrl candidate)? candidateFilter,
  }) async {
    final _InterconnectExchange exchange = await _exchange(
      path: path,
      timeout: timeout,
      authErrorMessage: authErrorMessage,
      candidateFilter: candidateFilter,
      decode: (Uint8List bytes) async => _jsonOf(bytes),
      send:
          (
            http.Client client,
            Uri uri,
            Map<String, String> headers,
            FushiClientUrl candidate,
          ) => client.get(uri, headers: headers),
    );
    return (
      json: exchange.json,
      allUnreachable: exchange.allUnreachable,
      candidate: exchange.candidate,
    );
  }

  /// [post] / [postDecoded] / [getJson] 共用的候选循环（语义见 [post] 的文档）。[send]
  /// 只管发出这一次请求；[decode] 把 2xx 响应的字节解码成可用结果，null = 不可用（换
  /// 下一个候选）。
  Future<_InterconnectExchange> _exchange({
    required String path,
    required Duration timeout,
    required String authErrorMessage,
    required Future<Object?> Function(Uint8List body) decode,
    required Future<http.Response> Function(
      http.Client client,
      Uri uri,
      Map<String, String> headers,
      FushiClientUrl candidate,
    )
    send,
    FushiClientUrl? onlyCandidate,
    bool Function(FushiClientUrl candidate)? candidateFilter,
    void Function(int statusCode, Map<String, dynamic>? json)?
    onRejectedResponse,
  }) async {
    // 候选来源与 [InterconnectHostChannel] 共用：启用 → onlyCandidate 过滤 → 组内
    // 并发选路，可达者排到组首（§2）；明文地址没当场核对过 hostId 的被扣下，
    // 不拿凭据（V-B4）。
    final InterconnectCandidateSelection ranked =
        await interconnectRankedCandidates(
          _repo,
          onlyCandidate: onlyCandidate,
          member: candidateFilter == null
              ? null
              : (FushiClientUrl row, String? _) => candidateFilter(row),
          probe: _probe,
        );
    if (ranked.members.isEmpty) {
      // 未配对/未启用：不是「设备不可达」，按「无结果」处理。有已配对地址、但选路
      // 后一条可拨的都没剩（只剩 `p2p://` 而隧道层没装 / 起不来）不走这里：选路把
      // 它计进 withheld，落到下面的不可达分支（BUG-4278 审查）。
      return (
        json: null,
        allUnreachable: false,
        mayHaveDelivered: false,
        candidate: null,
      );
    }
    final String? fallbackToken = ranked.fallbackToken;
    final List<FushiClientUrl> candidates = ranked.ranked;

    bool attempted = false;
    bool anyResponse = false;
    // 请求发出后等应答超时：对端可能已经处理了这次请求。
    bool anyTimedOut = false;
    // 对端回了话、而且这句话不排除它执行过这次请求（404 / 405 = 没有这个端点 / 端点没接线，什么都没做，不算）。
    bool anyMayHaveExecuted = false;
    // BUG-1550：某台对端拒了我的凭据不该株连其余对端；记下来，全部试完还没结果才抛。
    SyncAuthError? authError;
    for (final FushiClientUrl candidate in candidates) {
      final Uri? uri = interconnectEndpointUri(candidate.url, path);
      if (uri == null) continue;
      // BUG-1550：凭据按候选取——地址行自带的 per-peer token 优先，为空回落全局键。
      final String? token = interconnectTokenFor(candidate, fallbackToken);
      if (token == null) continue;
      // TODO-961 M1/gap①: https 带指纹的候选**始终**走钉扎 client，与是否注入了
      // 外部 client 无关（注入的 keep-alive client 只服务明文 http 候选）。
      final String? fp = candidate.fingerprintSha256;
      final bool usePinned =
          uri.isScheme('https') && fp != null && fp.isNotEmpty;
      final http.Client client = usePinned
          ? _pinnedClientFactory(fp)
          : _httpClient;
      attempted = true;
      final http.Response accepted;
      try {
        final http.Response response = await send(client, uri, <String, String>{
          'Authorization':
              'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
        }, candidate).timeout(timeout);
        // 拿到任何 HTTP 响应（含 401/404/405/非 2xx/坏 JSON 体）都算「可达」；
        // 传输层失败（连接拒绝/超时/DNS）根本走不到这一行，落在 catch 里。
        anyResponse = true;
        reportInterconnectCandidateReached(candidate);
        if (response.statusCode == 401) {
          // BUG-2377：这条通道的凭据只可能是配对 token（地址行自带的 per-peer
          // token，或全局回落键）——本文件从头到尾只服务互联。语义写死成
          // [SyncAuthFailureKind.pairingRejected]，别再让上层从消息字面量去猜：
          // 猜的结果是「登录已过期，请重新登录」，而互联没有登录这个操作。
          authError = SyncAuthError(
            authErrorMessage,
            kind: SyncAuthFailureKind.pairingRejected,
          );
          continue;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          // 404 / 405：旧版 host 没有这个端点，或这台主机此刻没接这条路由（例如服务端制卡没有任何可写的落点时
          // `/api/mine/forward` 回 404 `Mining off`，读请求体之前就回了）——请求没被执行，不是「可能已送达」。
          if (response.statusCode != 404 && response.statusCode != 405) {
            anyMayHaveExecuted = true;
          }
          onRejectedResponse?.call(
            response.statusCode,
            _responseObject(response),
          );
          continue;
        }
        accepted = response;
      } on TimeoutException {
        anyTimedOut = true;
        reportInterconnectCandidateUnreachable(candidate);
        continue;
      } catch (_) {
        reportInterconnectCandidateUnreachable(candidate);
        continue;
      } finally {
        // 每候选独立 pinned client 用完即关，所有出口（return/continue/throw）统一
        // 经 finally 回收，不泄漏 socket；共享 _httpClient 绝不在此关闭。
        if (usePinned) client.close();
      }
      // 2xx：解码放在传输层兜底之外（见 [postDecoded]）。
      final Object? decoded = await decode(accepted.bodyBytes);
      if (decoded != null) {
        return (
          json: decoded,
          allUnreachable: false,
          mayHaveDelivered: true,
          candidate: candidate.copyWith(token: token),
        );
      }
      anyMayHaveExecuted = true;
      onRejectedResponse?.call(accepted.statusCode, null);
    }
    // 走到这里没有任何候选给出可用结果。凭据被拒过（且没有别的候选救回来）就把
    // 401 语义还给调用方——它们据此区分「没查成」与「查过了没有」（BUG-1185）。
    if (authError != null) throw authError;
    // 只有「试过且一个响应都没拿到」才算全部不可达（传输层失败），可达但无结果
    // 仍是普通 null。候选因身份核对失败被扣下、或 `p2p://` 换不出转发口（都计入
    // withheld）也是「设备不可达」：查词失败冷却（BUG-575 / BUG-1302）与排行榜的
    // unreachable 分支照常生效。
    return (
      json: null,
      allUnreachable: !anyResponse && (attempted || ranked.withheld > 0),
      mayHaveDelivered: anyMayHaveExecuted || anyTimedOut,
      candidate: null,
    );
  }

  /// Fetches the short-lived lookup-audio asset issued by [candidate] while
  /// preserving the exact trust decision used by [post].
  ///
  /// The JSON lookup hop can succeed through a fingerprint-pinned client, but
  /// handing its self-signed HTTPS URL to a WebView/platform player loses that
  /// pin. iOS then correctly rejects the second TLS handshake. Keep the second
  /// hop here, bind it to the winning peer origin, and use the same fingerprint.
  /// The opaque token endpoint needs no Basic header; its short-lived `id` is
  /// the credential (the server intentionally exempts this one path so browser
  /// audio elements can consume it too).
  ///
  /// [timeout] 只覆盖**连接阶段**（到拿到响应头为止）——它量的是「对端还活着吗」。
  /// 整包字节下载走独立的 [transferTimeout]（默认
  /// [kInterconnectAssetTransferTimeout]），且**传输超时不算不可达**：那是「可达
  /// 但慢」，返回 null 走「这次没音频」，绝不能让上层把一个活着的 peer 关进 45s
  /// 失败冷却（`word_audio_resolver.dart` 的 `kRemoteAudioFailureCooldown`）。
  Future<InterconnectBytesOutcome?> getLookupAudioBytes({
    required FushiClientUrl candidate,
    required Uri uri,
    required Duration timeout,
    Duration transferTimeout = kInterconnectAssetTransferTimeout,
    int maxBytes = 16 * 1024 * 1024,
  }) async {
    final Uri? candidateOrigin = interconnectEndpointUri(candidate.url, '/');
    if (candidateOrigin == null ||
        !_sameOrigin(candidateOrigin, uri) ||
        uri.path != '/api/lookup/audio/file') {
      return null;
    }

    final String? fp = candidate.fingerprintSha256;
    final bool usePinned = uri.isScheme('https') && fp != null && fp.isNotEmpty;
    final http.Client client = usePinned
        ? _pinnedClientFactory(fp)
        : _httpClient;
    try {
      // 连接阶段：只到响应头。这一段超时才是「设备死了」。
      // followRedirects 必须关掉——上面的 origin + path 白名单只校验了初始 URI，
      // 一个 302 就能把这个带凭据语义的 GET 引到任意主机（http 也跟随）。这个端点
      // 本来也不该发 3xx，跟随只会绕过校验。
      final http.StreamedResponse response = await client
          .send(http.Request('GET', uri)..followRedirects = false)
          .timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.stream.drain<void>();
        debugPrint(
          '[Fushi] interconnect audio asset returned HTTP '
          '${response.statusCode}: $uri',
        );
        return null;
      }
      final int? declaredLength = response.contentLength;
      if (declaredLength != null && declaredLength > maxBytes) {
        debugPrint(
          '[Fushi] interconnect audio asset rejected: declared '
          'length $declaredLength exceeds $maxBytes bytes ($uri)',
        );
        return null;
      }
      // 传输阶段：独立预算，超时 = 「可达但慢」= 无音频，不是不可达。
      final Uint8List? body;
      try {
        body = await _collectBody(
          response.stream,
          uri: uri,
          maxBytes: maxBytes,
        ).timeout(transferTimeout);
      } on TimeoutException {
        debugPrint(
          '[Fushi] interconnect audio asset transfer exceeded '
          '${transferTimeout.inSeconds}s (peer reachable, link slow): $uri',
        );
        return null;
      }
      if (body == null) return null;
      if (body.isEmpty) {
        debugPrint('[Fushi] interconnect audio asset was empty: $uri');
        return null;
      }
      return (bytes: body, contentType: response.headers['content-type']);
    } on TimeoutException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } on HandshakeException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } on TlsException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } on SocketException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } on http.ClientException catch (error, stack) {
      _throwAssetUnreachable(uri, error, stack);
    } finally {
      if (usePinned) client.close();
    }
  }

  /// 读完响应体；超过 [maxBytes] 返回 null（拒收，不是不可达）。
  static Future<Uint8List?> _collectBody(
    Stream<List<int>> stream, {
    required Uri uri,
    required int maxBytes,
  }) async {
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in stream) {
      if (bytes.length + chunk.length > maxBytes) {
        debugPrint(
          '[Fushi] interconnect audio asset rejected: streamed '
          'body exceeds $maxBytes bytes ($uri)',
        );
        return null;
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

Map<String, dynamic>? _responseObject(http.Response response) {
  final Object? decoded = _jsonOf(response.bodyBytes);
  return decoded is Map<String, dynamic> ? decoded : null;
}

/// 响应体（UTF-8 字节）按 JSON 解码；不是合法 JSON 返回 null。
Object? _jsonOf(Uint8List body) {
  try {
    return jsonDecode(utf8.decode(body));
  } on FormatException {
    return null;
  }
}

/// [InterconnectPostTransport.post] 的结局：`json` 为拿到并解析成功的响应体；
/// `allUnreachable` 的语义见 [InterconnectPostTransport.post] 的文档。
/// [mayHaveDelivered]：至少一个候选回了不排除执行过的响应（2xx、或 404 / 405 以外的非 2xx），或请求发出后等应答
/// 超时——对端可能已经执行了这次请求。只有它为 false 时，失败才是「确定没送到」，可以放心重发。401 之后会抛
/// [SyncAuthError]，不经这个字段；404 / 405 是「没有这个端点 / 没接线」，对端什么都没做，不算。
typedef InterconnectPostOutcome = ({
  Map<String, dynamic>? json,
  bool allUnreachable,
  bool mayHaveDelivered,
  FushiClientUrl? candidate,
});

/// [InterconnectPostTransport.getJson] 的结局：`json` 为第一个可用响应体（任意 JSON
/// 值），`allUnreachable` / `candidate` 同 [InterconnectPostOutcome]。
typedef InterconnectGetOutcome = ({
  Object? json,
  bool allUnreachable,
  FushiClientUrl? candidate,
});

/// [InterconnectPostTransport.postDecoded] 的结局：`value` 是 [decode] 成形的回包，
/// 其余字段同 [InterconnectPostOutcome]。
typedef InterconnectDecodedOutcome<T> = ({
  T? value,
  bool allUnreachable,
  bool mayHaveDelivered,
  FushiClientUrl? candidate,
});

typedef _InterconnectExchange = ({
  Object? json,
  bool allUnreachable,
  bool mayHaveDelivered,
  FushiClientUrl? candidate,
});

typedef InterconnectBytesOutcome = ({Uint8List bytes, String? contentType});

bool _sameOrigin(Uri a, Uri b) =>
    a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
    a.host.toLowerCase() == b.host.toLowerCase() &&
    a.port == b.port;

/// 把候选基址 [baseUrl] 与端点 [path] 拼成请求 URI；基址畸形返回 null（调用方跳过
/// 该候选）。查询串一律清空——互联端点的入参全部走 JSON 请求体。
Uri? interconnectEndpointUri(String baseUrl, String path) {
  try {
    final Uri base = Uri.parse(WebDavOps.normalizeUrl(baseUrl));
    return base.replace(path: path, queryParameters: const <String, String>{});
  } catch (_) {
    return null;
  }
}
