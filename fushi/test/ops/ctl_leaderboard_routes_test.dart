import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:fushi/src/ops/ctl_leaderboard_routes.dart';

Matcher _status(int status) => throwsA(
  isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
);

class _FakeLeaderboard implements LeaderboardService {
  final List<(String, bool)> imported = <(String, bool)>[];
  bool active = false;

  @override
  Future<void> load() async {}

  @override
  LeaderboardStatus get status =>
      active ? LeaderboardStatus.active : LeaderboardStatus.disabled;

  @override
  bool get hasConsent => imported.isNotEmpty && imported.last.$2;

  @override
  Null get self => null;

  @override
  Future<void> importRecoveryCode(String code, {required bool consent}) async {
    if (code == 'bad') throw const FormatException('bad');
    imported.add((code, consent));
    active = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

Future<Object?> _call(
  List<CtlRoute> routes,
  String method,
  String path, {
  Map<String, Object?> body = const <String, Object?>{},
  bool fromModel = false,
}) {
  for (final CtlRoute route in routes) {
    if (route.method != method) continue;
    final Map<String, String>? params = route.match(path);
    if (params == null) continue;
    return route.handler(
      CtlCall(
        method: method,
        path: path,
        params: params,
        body: body,
        fromModel: fromModel,
      ),
    );
  }
  throw StateError('没有路由 $method $path');
}

void main() {
  group('排行榜恢复码', () {
    late _FakeLeaderboard service;
    late List<CtlRoute> routes;

    setUp(() {
      service = _FakeLeaderboard();
      routes = <CtlRoute>[
        for (final FushiOp op in buildLeaderboardOpsFor(() => service))
          op.route,
      ];
    });

    test('用户导入：带 consent；格式错 400', () async {
      final Map<Object?, Object?> r =
          await _call(
                routes,
                'POST',
                '${LeaderboardOps.root}/recovery-code',
                body: <String, Object?>{'code': 'FUSHI-1', 'consent': true},
              )
              as Map<Object?, Object?>;
      expect(r['status'], 'active');
      expect(service.imported.single, ('FUSHI-1', true));
      expect(
        () => _call(
          routes,
          'POST',
          '${LeaderboardOps.root}/recovery-code',
          body: <String, Object?>{'code': 'bad'},
        ),
        _status(400),
      );
    });

    test('模型（AI 助手）调用一律拒绝，恢复码不经手', () async {
      expect(
        () => _call(
          routes,
          'POST',
          '${LeaderboardOps.root}/recovery-code',
          body: <String, Object?>{'code': 'FUSHI-1'},
          fromModel: true,
        ),
        _status(422),
      );
      expect(service.imported, isEmpty);
      final Map<Object?, Object?> s =
          await _call(routes, 'GET', LeaderboardOps.root)
              as Map<Object?, Object?>;
      expect(s['status'], 'disabled');
    });
  });
}
