import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart';
import 'package:fushi_engine/sync/pairing/interconnect_device_key.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:http/http.dart' as http;
import 'package:fushi_engine/foundation/engine_log.dart';

/// TODO-961 M1: v2 配对的 client 侧驱动（与 server 的 `/api/pair/v2`
/// + `/api/pair/v2/confirm` 对接）。纯传输 + 协议编排，无 UI；M2 的手动 IP / 扫码
/// 配对 UI 调它完成「TOFU 已记录指纹 → pair/v2 → 输 PIN → confirm → 落 token」。
///
/// 走 pinned client（指纹钉扎）：TOFU 首连记录 host 证书指纹后，本次及之后都用
/// 该指纹钉扎，client 只接受指纹相等的自签证书。PIN 绝不过线——只过 HMAC proof。

/// v2 配对一次往返的结果。
sealed class FushiPairV2Outcome {
  const FushiPairV2Outcome();
}

/// 配对成功：拿到 host 派发的 token（及可选的 host 指纹回执用于 TOFU 复核）。
class FushiPairV2Success extends FushiPairV2Outcome {
  const FushiPairV2Success({
    required this.token,
    this.hostFingerprint,
    this.previousCredentialProven = false,
  });
  final String token;
  final String? hostFingerprint;

  /// 调用方交来的旧凭据（[FushiPairV2Client.pair] 的 `previousCredential`）已被证明是
  /// **这次签发者**签发的：新 host 回执了旧凭据挑战应答（b），或老 host 在签发前接受了
  /// 它的一次带鉴权请求（a）。没交旧凭据 / 证明不了 → false（调用方按「无证据」处理）。
  final bool previousCredentialProven;
}

/// 配对失败：machine-readable [reason]。
///
/// - `'pin'`：PIN 校验未通过。
/// - `'declined'`：host 上的人点了拒绝。
/// - `'unavailable'`：host 没有审批 UI（旧版本 / headless）。
/// - `'rate_limited'`：PIN 连错太多次，该来源被 host 退避锁定（BUG-1553）。
/// - `'tls'`：TLS 握手失败——证书指纹对不上或链路被拦（BUG-1553）。
/// - `'timeout'`：请求超时（BUG-1553）。
/// - `'cancelled'`：用户在 PIN 输入框点了取消。
/// - `'error'`：其余传输 / 解析失败。
///
/// BUG-1553：前面这些分型此前全被压成 `'error'`——server 精心设计的 429
/// `rate_limited` 机器可读原因在 client 一端整个丢掉，用户被锁 15 分钟却只看到
/// 「配对失败」，于是反复重试（每次还要 host 再审批一遍）；TLS 指纹不符这种安全
/// 事件也被降级成同一句话，且一行日志都不留，报障时无从定位。
class FushiPairV2Failure extends FushiPairV2Outcome {
  const FushiPairV2Failure(this.reason);
  final String reason;
}

/// client 侧 v2 配对驱动。[baseUrl] 应为 https host 根，[expectedFingerprint] 是
/// TOFU 首连记录的 host 证书指纹（用于 pinned client）。
class FushiPairV2Client {
  FushiPairV2Client({
    required this.baseUrl,
    required this.expectedFingerprint,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 65),
  }) : _httpClient = httpClient,
       _ownsClient = httpClient == null;

  final String baseUrl;
  final String expectedFingerprint;
  final Duration timeout;
  final http.Client? _httpClient;
  final bool _ownsClient;

  http.Client _client() =>
      _httpClient ??
      createPinnedHttpPackageClient(expectedFingerprint: expectedFingerprint);

  /// 完整一键配对：pair/v2 创建会话 → **仅当 host 回报 pinRequired 时** 才经
  /// [pinProvider] 向调用方索取 6 位 PIN → 双 nonce 算 pinProof → confirm。
  ///
  /// TODO-1273 修复配对时序：PIN 是否需要由 host 的 pair/v2 响应（pinRequired）决定，
  /// client 不能在收到该响应前就盲目弹 PIN 输入框。LAN 免 PIN（pinRequired:false）时
  /// [pinProvider] **完全不会被调用**，用户不会看到「输入对方 PIN」的对话框；只有公网 /
  /// host 强制 PIN 的会话才会调 [pinProvider] 取 PIN。返回 null 视为用户取消
  /// （→ 'cancelled'），返回空串视为未输入（→ 'pin'）；不传 [pinProvider] 而 host 又
  /// 要求 PIN 时同样判为 'pin'（无从取得 PIN）。
  ///
  /// [clientDeviceId] 是本机稳定 deviceId（TODO-961 M1b）：随 pair/v2 上报，host 用它
  /// 作 `fushi_paired_peers.peerId` 落库并回派本设备专属 per-peer token。可空——host
  /// 侧无此字段时回退共享 token（向后兼容）。
  ///
  /// [deviceKey] 是本机的互联设备钥匙（`interconnect_device_key.dart`）：pair/v2 上报
  /// 公钥、confirm 时用私钥签本会话。只有证明过设备钥匙的 peer 才能被 host 授予「我的
  /// 设备」资格；不传（或没有 [clientDeviceId]）= 普通配对，旧 host 忽略这两个字段。
  ///
  /// [previousCredential] 是本机为 [baseUrl] 这条地址存着的旧凭据（重配一条已配对的
  /// 地址时）：结果里的 [FushiPairV2Success.previousCredentialProven] 回答「此刻在这个
  /// 地址上应答、给本机签发新凭据的，是不是旧凭据的签发者」（拍板台
  /// `design-b5-host-repair-evidence`）。host 在起会话响应里声明认得挑战应答时走 b：
  /// confirm 带 `HMAC(旧凭据, 会话值)`、不发明文，验 host 的回执；老 host 走 a：
  /// confirm（签发会作废旧凭据）之前用旧凭据做一次带鉴权请求
  /// （[probeInterconnectCredential]），被接受即是。
  Future<FushiPairV2Outcome> pair({
    required String deviceName,
    Future<String?> Function()? pinProvider,
    String? clientDeviceId,
    String? ticketId,
    InterconnectDeviceKey? deviceKey,
    String? previousCredential,
  }) async {
    final http.Client client = _client();
    final String? deviceId = clientDeviceId?.trim();
    final InterconnectDeviceKey? key = (deviceId != null && deviceId.isNotEmpty)
        ? deviceKey
        : null;
    try {
      final String clientNonce = FushiPairingProtocol.generateNonce();
      final http.Response startResp = await client
          .post(
            Uri.parse('$baseUrl/api/pair/v2'),
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(<String, String>{
              'name': deviceName,
              'clientNonce': clientNonce,
              if (deviceId != null && deviceId.isNotEmpty)
                'clientDeviceId': deviceId,
              if (key != null) 'devicePubkey': key.pubkey,
              // 扫码 / 复制链接：host 签发的一次性票据 id；[pinProvider] 此时应返回
              // 票据 secret（代替 PIN 进 HMAC）。
              if (ticketId != null && ticketId.isNotEmpty) 'ticket': ticketId,
            }),
          )
          .timeout(timeout);
      if (startResp.statusCode == 403) {
        return FushiPairV2Failure(_reasonOf(startResp.body, 'unavailable'));
      }
      if (startResp.statusCode == 429) {
        return FushiPairV2Failure(_reasonOf(startResp.body, 'rate_limited'));
      }
      if (startResp.statusCode != 200) {
        return const FushiPairV2Failure('error');
      }
      final Map<String, dynamic> startBody =
          jsonDecode(startResp.body) as Map<String, dynamic>;
      final String? sessionId = startBody['sessionId'] as String?;
      final String? hostNonce = startBody['hostNonce'] as String?;
      final bool pinRequired = startBody['pinRequired'] as bool? ?? true;
      if (sessionId == null || hostNonce == null) {
        return const FushiPairV2Failure('error');
      }
      final String? previous =
          (previousCredential != null && previousCredential.isNotEmpty)
          ? previousCredential
          : null;
      final bool hostVerifiesProof =
          startBody[FushiPairingProtocol.previousCredentialProofCapability] ==
          true;
      // a：老 host 认不出挑战应答，只能在它作废旧凭据（confirm 里签发）之前直接用旧
      // 凭据问一次。新 host 不走这条，旧凭据不出本机。
      final bool provenBeforeIssue =
          previous != null &&
          !hostVerifiesProof &&
          await probeInterconnectCredential(
            client: client,
            baseUrl: baseUrl,
            credential: previous,
            timeout: timeout,
          );

      final Map<String, dynamic> confirmBody = <String, dynamic>{
        'sessionId': sessionId,
        if (previous != null && hostVerifiesProof)
          FushiPairingProtocol.previousCredentialProofField:
              FushiPairingProtocol.computePreviousCredentialProof(
                credential: previous,
                sessionId: sessionId,
                clientNonce: clientNonce,
                hostNonce: hostNonce,
                fromHost: false,
              ),
        if (key != null)
          'deviceProof': key.signPairProof(
            sessionId: sessionId,
            hostNonce: hostNonce,
            clientNonce: clientNonce,
            clientDeviceId: deviceId!,
          ),
      };
      if (pinRequired) {
        // 只有 host 明确要求 PIN 时才向调用方索取——LAN 免 PIN 分支到不了这里，
        // 用户不会看到「输入对方 PIN」的对话框（TODO-1273）。
        final String? pin = pinProvider == null ? null : await pinProvider();
        if (pin == null) {
          // pinProvider 返回 null = 用户取消；未接线（pinProvider==null）= 无从取得。
          return FushiPairV2Failure(pinProvider == null ? 'pin' : 'cancelled');
        }
        if (pin.isEmpty) return const FushiPairV2Failure('pin');
        confirmBody['pinProof'] = FushiPairingProtocol.computePinProof(
          pin: pin,
          clientNonce: clientNonce,
          hostNonce: hostNonce,
        );
      }

      final http.Response confirmResp = await client
          .post(
            Uri.parse('$baseUrl/api/pair/v2/confirm'),
            headers: <String, String>{'Content-Type': 'application/json'},
            body: jsonEncode(confirmBody),
          )
          .timeout(timeout);
      if (confirmResp.statusCode == 401) {
        return FushiPairV2Failure(_reasonOf(confirmResp.body, 'pin'));
      }
      if (confirmResp.statusCode == 403) {
        return FushiPairV2Failure(_reasonOf(confirmResp.body, 'declined'));
      }
      // BUG-1553：429 = host 的 PIN 爆破限速把这个来源锁了，与「PIN 打错一次」是
      // 两回事——不分开用户会一直重试，而重试期间每一次都必然失败。
      if (confirmResp.statusCode == 429) {
        return FushiPairV2Failure(_reasonOf(confirmResp.body, 'rate_limited'));
      }
      if (confirmResp.statusCode != 200) {
        return const FushiPairV2Failure('error');
      }
      final Map<String, dynamic> confirmJson =
          jsonDecode(confirmResp.body) as Map<String, dynamic>;
      final String? token = confirmJson['token'] as String?;
      if (token == null || token.isEmpty) {
        return const FushiPairV2Failure('error');
      }
      final Object? receipt =
          confirmJson[FushiPairingProtocol.previousCredentialReceiptField];
      final bool provenByReceipt =
          previous != null &&
          hostVerifiesProof &&
          receipt is String &&
          FushiPairingProtocol.verifyPreviousCredentialProof(
            credential: previous,
            sessionId: sessionId,
            clientNonce: clientNonce,
            hostNonce: hostNonce,
            fromHost: true,
            submitted: receipt,
          );
      return FushiPairV2Success(
        token: token,
        hostFingerprint: confirmJson['hostFingerprint'] as String?,
        previousCredentialProven: provenBeforeIssue || provenByReceipt,
      );
    } catch (e, stack) {
      // BUG-1553：分型并留痕。吞掉全部异常又不记日志，会把「证书指纹对不上」
      // （安全事件）和「对方关机了」呈现成同一句「配对失败」，且事后查不到任何线索。
      engineLog.log('PairV2Client:$baseUrl', e, stack);
      return FushiPairV2Failure(_classifyTransportFailure(e));
    } finally {
      if (_ownsClient) client.close();
    }
  }

  /// BUG-1553：把传输层异常映射成机器可读 reason，供 UI 说人话。
  ///
  /// [TlsException] 是 dart:io 里证书类失败的共同接口（[HandshakeException] /
  /// [CertificateException] 都 implements 它）——钉扎判据不符时
  /// `badCertificateCallback` 返回 false，握手就以它收场。package:http 的 IOClient
  /// 只把 `SocketException`/`HttpException` 转成 `ClientException`，TLS 异常原样穿透。
  static String _classifyTransportFailure(Object e) {
    if (e is TlsException) return 'tls';
    if (e is TimeoutException) return 'timeout';
    return 'error';
  }

  static String _reasonOf(String body, String fallback) {
    try {
      final dynamic decoded = jsonDecode(body);
      if (decoded is Map && decoded['reason'] is String) {
        return decoded['reason'] as String;
      }
    } catch (_) {
      // 老 peer / 非 JSON body → 用 fallback。
    }
    return fallback;
  }
}

/// 签发前取证（拍板台 `design-b5-host-repair-evidence` a）：用 [credential] 向 [baseUrl]
/// 做一次带鉴权请求（`GET /api/capabilities`：各版本 host 都有、只读、要鉴权），host
/// 接受（200）即证明它是这份凭据的签发者。被拒（401 / 403）、别的状态、连不上 → false，
/// 调用方按「无证据」处理。[client] 由调用方给（v2 配对用钉扎指纹的那一个），本函数不关。
///
/// 只给认不出挑战应答的老 host 用：凭据以明文发到此刻在这个地址上应答的机器，与本机
/// 平时同步发给这条地址的凭据相同，不多泄露；新 host 走挑战应答（b），不发明文。
Future<bool> probeInterconnectCredential({
  required http.Client client,
  required String baseUrl,
  required String credential,
  Duration timeout = const Duration(seconds: 10),
}) async {
  if (credential.isEmpty) return false;
  try {
    final http.Response resp = await client
        .get(
          Uri.parse('$baseUrl/api/capabilities'),
          headers: <String, String>{
            'Authorization':
                'Basic ${base64Encode(utf8.encode('hibiki:$credential'))}',
          },
        )
        .timeout(timeout);
    return resp.statusCode == 200;
  } catch (e, stack) {
    engineLog.log('PairV2Client.probeCredential:$baseUrl', e, stack);
    return false;
  }
}
