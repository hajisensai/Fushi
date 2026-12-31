import 'dart:async';

import 'package:fushi/src/feedback/feedback_log_redaction.dart';
import 'package:fushi/src/ops/ctl_remote_debug_routes.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart'
    show RemoteDebugUnavailable;
import 'package:fushi/src/sync/remote_debug_host_reader.dart';
import 'package:fushi/src/sync/remote_debug_service.dart';
import 'package:fushi/src/sync/sync_backend.dart'
    show SyncAuthError, SyncAuthFailureKind;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_inbox.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_window.dart';
import 'package:flutter_test/flutter_test.dart';

/// 限时远程调试的 app 侧（拍板台 Q-VhIhw-1v）：推送循环、脱敏出口、错误日志的游标、
/// 控制通道的「只由用户本人开关」。
final class _Channel implements RemoteDebugPushChannel {
  final List<RemoteDebugPushBatch> batches = <RemoteDebugPushBatch>[];
  final List<bool> reloads = <bool>[];
  Object? failWith;

  @override
  Future<void> push(RemoteDebugPushBatch batch, {required bool reload}) async {
    final Object? f = failWith;
    if (f is Exception) throw f;
    if (f is Error) throw f;
    batches.add(batch);
    reloads.add(reload);
  }
}

final class _Log {
  final List<RemoteDebugLogRecord> records = <RemoteDebugLogRecord>[];
  int latest = 0;

  void add(String message) => records.add(
    RemoteDebugLogRecord(
      seq: ++latest,
      at: DateTime.utc(2026, 12, 6),
      kind: RemoteDebugLogKind.error,
      source: 'test',
      message: message,
      stack: 'at C:\\Users\\alice\\fushi\\main.dart',
    ),
  );

  RemoteDebugLogPage read({
    required int after,
    String? clientEpoch,
    int? limit,
  }) => pageRemoteDebugLog(
    records,
    epoch: 'run1',
    latestSeq: latest,
    after: after,
    clientEpoch: clientEpoch,
    limit: limit,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late _Log log;
  late _Channel channel;
  late AppRemoteDebugService service;

  setUp(() {
    now = DateTime.utc(2026, 12, 6, 10);
    log = _Log();
    channel = _Channel();
    service = AppRemoteDebugService(
      window: RemoteDebugWindow(
        now: () => now,
        // 定时器由测试手动驱动（pushOnce），不真等。
        timer: (Duration d, void Function() cb) =>
            Timer(const Duration(days: 1), cb),
      ),
      inbox: RemoteDebugInbox(now: () => now),
      readLocalLog: log.read,
      deviceMeta: () async => <String, Object?>{
        'device': 'Pixel 9',
        'platform': 'android',
      },
      now: () => now,
      pushInterval: const Duration(days: 1),
    );
  });

  tearDown(() => service.dispose());

  test('打开即推：带状态与新日志，出本机前脱敏；只推新的', () async {
    log.add('login failed for alice@example.com');
    service.open(const Duration(hours: 1), channel: channel);
    await pumpEventQueue();
    expect(service.pushState, RemoteDebugPushState.pushing);
    final RemoteDebugPushBatch first = channel.batches.single;
    expect(first.device, 'Pixel 9');
    expect(first.status[kRemoteDebugExpiresAtKey], isNotNull);
    expect(first.records.single.message, isNot(contains('alice@example.com')));
    expect(first.records.single.message, contains(kFeedbackRedactedMark));
    expect(first.records.single.stack, isNot(contains('alice')));
    expect(channel.reloads.single, isTrue, reason: '每个窗口第一次推先重载会话');

    // 没有新日志、心跳没到：不推。
    await service.pushOnce();
    expect(channel.batches.length, 1);

    log.add('second');
    await service.pushOnce();
    expect(
      channel.batches.last.records.map((RemoteDebugLogRecord r) => r.message),
      <String>['second'],
    );
    expect(channel.reloads.last, isFalse);

    // 心跳：30 秒没推过就推一次只带状态的批次（host 上能看到「还开着」）。
    now = now.add(const Duration(seconds: 31));
    await service.pushOnce();
    expect(channel.batches.length, 3);
    expect(channel.batches.last.records, isEmpty);
  });

  test('到点强制关：之后一条都不推', () async {
    service.open(const Duration(hours: 1), channel: channel);
    await pumpEventQueue();
    now = now.add(const Duration(hours: 1));
    log.add('after expiry');
    await service.pushOnce();
    expect(
      channel.batches.expand((RemoteDebugPushBatch b) => b.records),
      isEmpty,
    );
    expect(service.window.isOpen, isFalse);
  });

  test('host 不收 → hostUnsupported 并停推；没配对 → noHost；网络错 → failing', () async {
    channel.failWith = const RemoteDebugUnavailable();
    service.open(const Duration(hours: 1), channel: channel);
    await pumpEventQueue();
    expect(service.pushState, RemoteDebugPushState.hostUnsupported);

    service.close();
    expect(service.pushState, RemoteDebugPushState.idle);

    channel.failWith = SyncAuthError(
      'no pairing',
      kind: SyncAuthFailureKind.pairingNotConfigured,
    );
    service.open(const Duration(hours: 1), channel: channel);
    await pumpEventQueue();
    expect(service.pushState, RemoteDebugPushState.noHost);

    channel.failWith = StateError('socket');
    now = now.add(const Duration(minutes: 1));
    await service.pushOnce();
    expect(service.pushState, RemoteDebugPushState.failing);
  });

  test('没有推送通道（本机只当 host）：noHost，照样能被拉', () {
    service.open(const Duration(hours: 1));
    expect(service.pushState, RemoteDebugPushState.noHost);
    expect(service.window.isOpen, isTrue);
  });

  test('ErrorLogService：错误与诊断共用一条序列，游标只给新的', () {
    final ErrorLogService errors = ErrorLogService.instance;
    final int base = errors
        .readRemoteDebugLog(after: 0, limit: kRemoteDebugPageMax)
        .next;
    final String epoch = errors.remoteDebugEpoch;
    errors.log('remote_debug_test', StateError('boom'));
    errors.logDiagnostic('remote_debug_test', 'probe');
    final RemoteDebugLogPage page = errors.readRemoteDebugLog(
      after: base,
      clientEpoch: epoch,
    );
    expect(
      page.records.map((RemoteDebugLogRecord r) => r.kind),
      <RemoteDebugLogKind>[
        RemoteDebugLogKind.error,
        RemoteDebugLogKind.diagnostic,
      ],
    );
    expect(page.records.first.message, contains('boom'));
    expect(page.next, base + 2);
  });

  group('控制通道', () {
    late List<CtlRoute> routes;

    setUp(() {
      routes = <CtlRoute>[
        for (final FushiOp op in buildRemoteDebugOpsFor(
          service: () => service,
          remote: () => _UnavailableHost(),
          repo: () => null,
        ))
          op.route,
      ];
    });

    Future<Object?> run(
      OpSpec spec, {
      Map<String, Object?> body = const <String, Object?>{},
      Map<String, String> pathArgs = const <String, String>{},
      bool fromModel = false,
    }) {
      final String path = spec.fillPath(pathArgs);
      for (final CtlRoute route in routes) {
        if (route.method != spec.method) continue;
        final Map<String, String>? params = route.match(path);
        if (params == null) continue;
        return route.invoke(
          CtlCall(
            method: spec.method,
            path: path,
            params: params,
            body: body,
            fromModel: fromModel,
          ),
        );
      }
      throw StateError('没有路由 ${spec.method} $path');
    }

    test('开 / 关只收用户本人：模型调用 422', () async {
      await expectLater(
        run(
          AppRemoteDebugOps.open,
          body: <String, Object?>{'hours': 2},
          fromModel: true,
        ),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 422),
        ),
      );
      expect(service.window.isOpen, isFalse);
      final Object? opened = await run(
        AppRemoteDebugOps.open,
        body: <String, Object?>{'hours': 2},
      );
      expect((opened! as Map<String, Object?>)['open'], isTrue);
      await expectLater(
        run(AppRemoteDebugOps.close, fromModel: true),
        throwsA(isA<CtlFailure>()),
      );
      await run(AppRemoteDebugOps.close);
      expect(service.window.isOpen, isFalse);
    });

    test('没配对过任何主机 → 409 host_not_paired；别的登录错误原样抛', () async {
      Future<Object?> status(SyncAuthError error) =>
          buildRemoteDebugOpsFor(
                service: () => service,
                remote: () => _AuthFailingHost(error),
                repo: () => null,
              )
              .firstWhere(
                (FushiOp op) => op.id == AppRemoteDebugOps.hostStatus.id,
              )
              .route
              .invoke(
                CtlCall(
                  method: AppRemoteDebugOps.hostStatus.method,
                  path: AppRemoteDebugOps.hostStatus.pattern,
                ),
              );
      await expectLater(
        status(
          SyncAuthError(
            'not configured',
            kind: SyncAuthFailureKind.pairingNotConfigured,
          ),
        ),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 409)
              .having((CtlFailure f) => f.code, 'code', 'host_not_paired'),
        ),
      );
      await expectLater(
        status(SyncAuthError('401', kind: SyncAuthFailureKind.pairingRejected)),
        throwsA(isA<SyncAuthError>()),
      );
    });

    test('所连主机没开 → 409 host_debug_unavailable；没这台设备 → 404', () async {
      await expectLater(
        run(AppRemoteDebugOps.hostLogs),
        throwsA(
          isA<CtlFailure>().having(
            (CtlFailure f) => f.code,
            'code',
            'host_debug_unavailable',
          ),
        ),
      );
      await expectLater(
        run(
          AppRemoteDebugOps.peerLogs,
          pathArgs: <String, String>{'peer': 'nope'},
        ),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 404),
        ),
      );
    });
  });
}

final class _AuthFailingHost implements RemoteDebugHostReader {
  const _AuthFailingHost(this.error);

  final SyncAuthError error;

  @override
  Future<RemoteDebugLogPage> logs({
    required int after,
    String? epoch,
    int? limit,
  }) => Future<RemoteDebugLogPage>.error(error);

  @override
  Future<Map<String, Object?>> status() =>
      Future<Map<String, Object?>>.error(error);
}

final class _UnavailableHost implements RemoteDebugHostReader {
  @override
  Future<RemoteDebugLogPage> logs({
    required int after,
    String? epoch,
    int? limit,
  }) => Future<RemoteDebugLogPage>.error(const RemoteDebugUnavailable());

  @override
  Future<Map<String, Object?>> status() =>
      Future<Map<String, Object?>>.error(const RemoteDebugUnavailable());
}
