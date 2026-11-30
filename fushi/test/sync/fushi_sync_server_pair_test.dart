import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:http/http.dart' as http;
import '../support/app_host_test_assembly.dart';

void main() {
  late Directory tempDir;
  late FushiSyncServer server;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('fushi_pair_test');
  });

  // 审批钩子在装配时定死：每条用例按自己要的钩子起 server。
  Future<void> startServer({HostPairApproval? onPairRequest}) async {
    server = partialSyncServer(
      syncDataDir: tempDir.path,
      port: 0, // ephemeral
      token: 'super-secret-token',
      allowLan: true,
      onPairRequest: onPairRequest,
    );
    await server.start();
  }

  tearDown(() async {
    await server.stop();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Uri pairUri() => Uri.parse('http://127.0.0.1:${server.port}/api/pair');

  test(
    'POST /api/pair returns 403/unavailable when no handler is wired',
    () async {
      await startServer();
      final http.Response resp = await http.post(pairUri());
      expect(resp.statusCode, 403);
      expect(
        (jsonDecode(resp.body) as Map<String, dynamic>)['reason'],
        'unavailable',
      );
    },
  );

  test('POST /api/pair returns the token when the host approves', () async {
    await startServer(onPairRequest: (FushiPairRequest _) async => true);
    final http.Response resp = await http.post(pairUri());
    expect(resp.statusCode, 200);
    final Map<String, dynamic> body =
        jsonDecode(resp.body) as Map<String, dynamic>;
    expect(body['token'], 'super-secret-token');
  });

  test('POST /api/pair returns 403/declined when the host declines', () async {
    await startServer(onPairRequest: (FushiPairRequest _) async => false);
    final http.Response resp = await http.post(pairUri());
    expect(resp.statusCode, 403);
    expect(
      (jsonDecode(resp.body) as Map<String, dynamic>)['reason'],
      'declined',
    );
  });

  test(
    'the approval handler receives the client name and remote address',
    () async {
      FushiPairRequest? seen;
      await startServer(
        onPairRequest: (FushiPairRequest req) async {
          seen = req;
          return true;
        },
      );
      await http.post(
        pairUri(),
        headers: <String, String>{'Content-Type': 'application/json'},
        body: jsonEncode(<String, String>{'name': 'Galaxy S21'}),
      );
      expect(seen, isNotNull);
      expect(seen!.deviceName, 'Galaxy S21');
      // shelf_io attaches the connection info, so the loopback IP is resolved.
      expect(seen!.remoteAddress, isNotNull);
    },
  );

  test('GET /api/pair is not exempt from auth (401); with Basic 405', () async {
    await startServer(onPairRequest: (FushiPairRequest _) async => true);
    final http.Response resp = await http.get(pairUri());
    expect(resp.statusCode, 401);
    final http.Response authed = await http.get(
      pairUri(),
      headers: <String, String>{
        'authorization':
            'Basic ${base64Encode(utf8.encode('hibiki:super-secret-token'))}',
      },
    );
    expect(authed.statusCode, 405);
  });

  test('pairing endpoint needs no auth header (bypasses Basic auth)', () async {
    await startServer(onPairRequest: (FushiPairRequest _) async => true);
    // No Authorization header at all, yet a normal WebDAV path returns 401.
    final http.Response davResp = await http.get(
      Uri.parse('http://127.0.0.1:${server.port}/'),
    );
    expect(davResp.statusCode, 401);
    final http.Response pairResp = await http.post(pairUri());
    expect(pairResp.statusCode, 200);
  });
}
