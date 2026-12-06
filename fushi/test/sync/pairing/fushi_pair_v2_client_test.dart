import 'dart:convert';

import 'package:test/test.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_v2_client.dart';
import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 重配时交给 host 取证的旧凭据。不用单字符：明文检查按子串找，单字符会撞上
/// base64url 随机 nonce（32 字符里含某个字母的概率约 39%），用例随机变红。
const String _kOldCredential = 'old-credential-7f3c';

/// TODO-961 M1: v2 client 驱动测试。用 MockClient 模拟 host，验证 client 正确地
/// 算 pinProof 并在 confirm 拿到 token；错误 PIN / host 拒绝 / 免 PIN 分支。
void main() {
  // host 固定 PIN / nonce 以便断言 client 重算的 proof。
  const String hostPin = '482913';
  const String hostNonce = 'host-nonce-fixed';

  MockClient buildHost({required bool pinRequired, required bool approve}) {
    String? capturedClientNonce;
    return MockClient((http.Request req) async {
      if (req.url.path == '/api/pair/v2') {
        final Map<String, dynamic> body =
            jsonDecode(req.body) as Map<String, dynamic>;
        capturedClientNonce = body['clientNonce'] as String;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'sessionId': 'sid-1',
            'pinRequired': pinRequired,
            'hostNonce': hostNonce,
          }),
          200,
          headers: <String, String>{'Content-Type': 'application/json'},
        );
      }
      if (req.url.path == '/api/pair/v2/confirm') {
        if (pinRequired) {
          final Map<String, dynamic> body =
              jsonDecode(req.body) as Map<String, dynamic>;
          final String? proof = body['pinProof'] as String?;
          final String expected = FushiPairingProtocol.computePinProof(
            pin: hostPin,
            clientNonce: capturedClientNonce!,
            hostNonce: hostNonce,
          );
          if (proof != expected) {
            return http.Response(
              jsonEncode(<String, String>{'reason': 'pin'}),
              401,
              headers: <String, String>{'Content-Type': 'application/json'},
            );
          }
        }
        if (!approve) {
          return http.Response(
            jsonEncode(<String, String>{'reason': 'declined'}),
            403,
            headers: <String, String>{'Content-Type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode(<String, dynamic>{
            'token': 'granted-token',
            'hostFingerprint': 'aa:bb:cc',
          }),
          200,
          headers: <String, String>{'Content-Type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });
  }

  FushiPairV2Client client(http.Client mock) => FushiPairV2Client(
    baseUrl: 'https://host:38765',
    expectedFingerprint: 'aa:bb:cc',
    httpClient: mock,
  );

  test('PIN required correct PIN yields success with token', () async {
    final FushiPairV2Outcome outcome = await client(
      buildHost(pinRequired: true, approve: true),
    ).pair(deviceName: 'My Phone', pinProvider: () async => hostPin);
    expect(outcome, isA<FushiPairV2Success>());
    final FushiPairV2Success success = outcome as FushiPairV2Success;
    expect(success.token, 'granted-token');
    expect(success.hostFingerprint, 'aa:bb:cc');
  });

  test('PIN required wrong PIN yields failure pin', () async {
    final FushiPairV2Outcome outcome = await client(
      buildHost(pinRequired: true, approve: true),
    ).pair(deviceName: 'My Phone', pinProvider: () async => '000000');
    expect(outcome, isA<FushiPairV2Failure>());
    expect((outcome as FushiPairV2Failure).reason, 'pin');
  });

  test('PIN required but no pinProvider yields failure pin', () async {
    // host 要 PIN 但调用方没接 pinProvider → 无从取得 PIN → 'pin'（非 'cancelled'）。
    final FushiPairV2Outcome outcome = await client(
      buildHost(pinRequired: true, approve: true),
    ).pair(deviceName: 'My Phone');
    expect((outcome as FushiPairV2Failure).reason, 'pin');
  });

  test('PIN-free LAN session succeeds without PIN', () async {
    final FushiPairV2Outcome outcome = await client(
      buildHost(pinRequired: false, approve: true),
    ).pair(deviceName: 'My Phone');
    expect(outcome, isA<FushiPairV2Success>());
    expect((outcome as FushiPairV2Success).token, 'granted-token');
  });

  test('host declines yields failure declined', () async {
    final FushiPairV2Outcome outcome = await client(
      buildHost(pinRequired: false, approve: false),
    ).pair(deviceName: 'My Phone');
    expect((outcome as FushiPairV2Failure).reason, 'declined');
  });

  // TODO-1273 回归守卫：用户报「LAN 配对被要求输入对方 PIN，但对方根本没 PIN，且我
  // 没输 PIN 却还是把地址配上了」。根因是 client 在得到 host 的 pinRequired 响应前就
  // 盲目弹 PIN 输入框。修复后：pinRequired:false 的会话**绝不**调用 pinProvider。
  test('LAN pinRequired:false never invokes pinProvider (TODO-1273)', () async {
    bool pinAsked = false;
    final FushiPairV2Outcome outcome =
        await client(buildHost(pinRequired: false, approve: true)).pair(
          deviceName: 'My Phone',
          pinProvider: () async {
            pinAsked = true;
            return '000000';
          },
        );
    expect(outcome, isA<FushiPairV2Success>());
    expect(pinAsked, isFalse, reason: 'LAN 免 PIN 会话绝不能弹 PIN 输入框');
  });

  // pinRequired:true 时才调用 pinProvider（一次），确认回调确实按需触发。
  test('PIN required invokes pinProvider exactly once (TODO-1273)', () async {
    int calls = 0;
    final FushiPairV2Outcome outcome =
        await client(buildHost(pinRequired: true, approve: true)).pair(
          deviceName: 'My Phone',
          pinProvider: () async {
            calls++;
            return hostPin;
          },
        );
    expect(outcome, isA<FushiPairV2Success>());
    expect(calls, 1);
  });

  // 用户在 PIN 输入框点取消（pinProvider 返回 null）→ 'cancelled'，与 'pin' 区分，
  // 调用方据此静默收场不弹「PIN 错误」提示。
  test('pinProvider returning null yields cancelled (TODO-1273)', () async {
    final FushiPairV2Outcome outcome = await client(
      buildHost(pinRequired: true, approve: true),
    ).pair(deviceName: 'My Phone', pinProvider: () async => null);
    expect((outcome as FushiPairV2Failure).reason, 'cancelled');
  });

  // 空串（点了继续但没填）→ 'pin'（视为未输入，非取消）。
  test('pinProvider returning empty yields pin (TODO-1273)', () async {
    final FushiPairV2Outcome outcome = await client(
      buildHost(pinRequired: true, approve: true),
    ).pair(deviceName: 'My Phone', pinProvider: () async => '');
    expect((outcome as FushiPairV2Failure).reason, 'pin');
  });

  // design-b5-host-repair-evidence：重配时回答「旧凭据是不是这台签发的」。
  group('previousCredential 证据', () {
    /// [verifies]：host 宣告能校验挑战应答（新 host）；[known]：host 认得的凭据；
    /// [lie]：新 host 不验也照回一张回执（伪造）。
    ({MockClient mock, List<http.Request> seen}) evidenceHost({
      required bool verifies,
      required String known,
      bool lie = false,
    }) {
      final List<http.Request> seen = <http.Request>[];
      String? clientNonce;
      final MockClient mock = MockClient((http.Request req) async {
        seen.add(req);
        if (req.url.path == '/api/pair/v2') {
          clientNonce =
              (jsonDecode(req.body) as Map<String, dynamic>)['clientNonce']
                  as String;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'sessionId': 'sid-1',
              'pinRequired': false,
              'hostNonce': hostNonce,
              if (verifies)
                FushiPairingProtocol.previousCredentialProofCapability: true,
            }),
            200,
          );
        }
        if (req.url.path == '/api/capabilities') {
          final bool ok =
              req.headers['Authorization'] ==
              'Basic ${base64Encode(utf8.encode('hibiki:$known'))}';
          return http.Response(ok ? '{}' : 'no', ok ? 200 : 401);
        }
        if (req.url.path == '/api/pair/v2/confirm') {
          final Map<String, dynamic> body =
              jsonDecode(req.body) as Map<String, dynamic>;
          final Object? submitted =
              body[FushiPairingProtocol.previousCredentialProofField];
          String? receipt;
          if (verifies && submitted is String) {
            final bool match =
                FushiPairingProtocol.verifyPreviousCredentialProof(
                  credential: known,
                  sessionId: 'sid-1',
                  clientNonce: clientNonce!,
                  hostNonce: hostNonce,
                  fromHost: false,
                  submitted: submitted,
                );
            if (match) {
              receipt = FushiPairingProtocol.computePreviousCredentialProof(
                credential: known,
                sessionId: 'sid-1',
                clientNonce: clientNonce!,
                hostNonce: hostNonce,
                fromHost: true,
              );
            } else if (lie) {
              receipt = submitted;
            }
          }
          return http.Response(
            jsonEncode(<String, dynamic>{
              'token': 'granted-token',
              FushiPairingProtocol.previousCredentialReceiptField: ?receipt,
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });
      return (mock: mock, seen: seen);
    }

    bool proven(FushiPairV2Outcome r) =>
        (r as FushiPairV2Success).previousCredentialProven;

    bool sentPlaintext(List<http.Request> seen, String credential) => seen.any(
      (http.Request r) =>
          r.body.contains(credential) ||
          (r.headers['Authorization'] ?? '').contains(
            base64Encode(utf8.encode('hibiki:$credential')),
          ),
    );

    test('新 host：挑战应答 + 回执 → 证实，旧凭据不出本机', () async {
      final h = evidenceHost(verifies: true, known: _kOldCredential);
      final FushiPairV2Outcome r = await client(
        h.mock,
      ).pair(deviceName: 'p', previousCredential: _kOldCredential);
      expect(proven(r), isTrue);
      expect(sentPlaintext(h.seen, _kOldCredential), isFalse);
      expect(
        h.seen.any((http.Request r) => r.url.path == '/api/capabilities'),
        isFalse,
      );
    });

    test('新 host 不认这份凭据 → 无回执，不证实', () async {
      final h = evidenceHost(verifies: true, known: 'other');
      final FushiPairV2Outcome r = await client(
        h.mock,
      ).pair(deviceName: 'p', previousCredential: _kOldCredential);
      expect(proven(r), isFalse);
    });

    test('回执校验不过（host 原样回放应答）→ 不证实', () async {
      final h = evidenceHost(verifies: true, known: 'other', lie: true);
      final FushiPairV2Outcome r = await client(
        h.mock,
      ).pair(deviceName: 'p', previousCredential: _kOldCredential);
      expect(proven(r), isFalse);
    });

    test('老 host：签发前用旧凭据问一次，被接受 → 证实', () async {
      final h = evidenceHost(verifies: false, known: _kOldCredential);
      final FushiPairV2Outcome r = await client(
        h.mock,
      ).pair(deviceName: 'p', previousCredential: _kOldCredential);
      expect(proven(r), isTrue);
      final int probe = h.seen.indexWhere(
        (http.Request r) => r.url.path == '/api/capabilities',
      );
      final int confirm = h.seen.indexWhere(
        (http.Request r) => r.url.path == '/api/pair/v2/confirm',
      );
      expect(probe, greaterThanOrEqualTo(0));
      expect(probe, lessThan(confirm), reason: '取证必须在签发（作废旧凭据）之前');
    });

    test('老 host 拒绝旧凭据 → 不证实', () async {
      final h = evidenceHost(verifies: false, known: 'other');
      final FushiPairV2Outcome r = await client(
        h.mock,
      ).pair(deviceName: 'p', previousCredential: _kOldCredential);
      expect(proven(r), isFalse);
    });

    test('没有旧凭据：不取证、不带应答', () async {
      final h = evidenceHost(verifies: false, known: _kOldCredential);
      final FushiPairV2Outcome r = await client(h.mock).pair(deviceName: 'p');
      expect(proven(r), isFalse);
      expect(
        h.seen.any((http.Request r) => r.url.path == '/api/capabilities'),
        isFalse,
      );
    });
  });
}
