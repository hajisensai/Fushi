// tests-for-changes: packages/fushi_engine/lib/sync/**
// tests-for-changes: fushi/lib/src/sync/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import '../../helpers/dart_decl_ast.dart' show DartSource;
import '../../helpers/source_guard.dart';
import '../fushi_sync_server_source_corpus.dart';

/// TODO-961 M1 §3.6 源码守卫：PIN 绝不明文出现在响应 body / 日志。
///
/// 防降级：配对协议的安全性建立在「PIN 只在 host 屏幕显示、绝不过线」之上。client
/// 只回传 HMAC proof，server 永不把 PIN 写进任何响应 body 或日志。本守卫扫描配对
/// 相关源码，禁止把 session.pin / 生成的 PIN 直接塞进 jsonEncode / _jsonResponse /
/// debugPrint / log 等出网或落盘路径。
///
/// 判据：
/// 1. lib/src/sync/ 下任何 `_jsonResponse(...)` / `jsonEncode(...)` 的实参里不得出现
///    `pin`（会话 PIN 字段）作为 map value。
/// 2. server 的 pair/v2 响应只含 sessionId / pinRequired / hostNonce（白名单）。
/// 3. PIN 不进 debugPrint / ErrorLogService 等日志调用。

String _stripComments(String src) => maskComments(src);

void main() {
  test('pair/v2 响应体只含白名单字段，绝不含 PIN', () {
    final String v2Body = DartSource.files(
      fushiSyncServerFiles(),
    ).bodyCode('_handlePairV2');
    // 响应里不得把 PIN 写进 body：禁止出现 "'pin':" 作为 JSON key。
    expect(
      v2Body.contains("'pin':"),
      isFalse,
      reason: 'pair/v2 响应绝不能含 PIN 明文字段。',
    );
    // 正向白名单：确实返回这三个字段。
    expect(v2Body.contains("'sessionId'"), isTrue);
    expect(v2Body.contains("'pinRequired'"), isTrue);
    expect(v2Body.contains("'hostNonce'"), isTrue);
  });

  test('配对相关源码不把 session.pin 写进 jsonEncode / 日志', () {
    final List<String> offenders = <String>[];
    final RegExp jsonWithPin = RegExp(
      r'(jsonEncode|_jsonResponse)\s*\([^;]*\bsession\.pin\b',
      multiLine: true,
    );
    final RegExp logWithPin = RegExp(
      r'(debugPrint|print|ErrorLogService[^;]*\.log)\s*\([^;]*\bsession\.pin\b',
      multiLine: true,
    );
    final RegExp logWithPendingPin = RegExp(
      r'(debugPrint|print|ErrorLogService[^;]*\.log)\s*\([^;]*\b_pendingPairPin\b',
      multiLine: true,
    );
    for (final File entity in <Directory>[
      Directory('lib/src/sync'),
      Directory('../packages/fushi_engine/lib/sync'),
    ].expand((Directory d) => d.listSync(recursive: true).whereType<File>())) {
      if (!entity.path.endsWith('.dart')) continue;
      final String normalized = entity.path.replaceAll('\\', '/');
      final String source = _stripComments(entity.readAsStringSync());
      if (jsonWithPin.hasMatch(source) ||
          logWithPin.hasMatch(source) ||
          logWithPendingPin.hasMatch(source)) {
        offenders.add(normalized);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'PIN 绝不能进响应 body 或日志（只过 HMAC proof）。违规文件: $offenders',
    );
  });

  test('协议核心不持有/不打印任何明文 PIN 出网调用', () {
    final String src = _stripComments(
      File(
        '../packages/fushi_engine/lib/sync/pairing/fushi_pairing_protocol.dart',
      ).readAsStringSync(),
    );
    // computePinProof 把 PIN 作为 HMAC key（不可逆），断言它确实经 Hmac 处理。
    expect(
      src.contains('Hmac(sha256'),
      isTrue,
      reason: 'pinProof 必须经 HMAC-SHA256 计算，PIN 不可逆地参与。',
    );
    // 不得把 pin 直接 jsonEncode 出去。
    expect(RegExp(r'jsonEncode\s*\([^;]*\bpin\b').hasMatch(src), isFalse);
  });
}
