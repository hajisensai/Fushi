import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart'
    show srsCtlMapsClosedStore;

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造路由表时不应访问 ref');
}

/// BUG-5724：复习控制路由（`kSrsCtlRoot` 下）执行途中关库一律 409，靠装配处套一层
/// `srsCtlMapClosedStore`。app 装配出的全部路由里，`kSrsCtlRoot` 下任何一条没经这一层就红——新加一张
/// 复习路由表忘了套，关库就又落回 500。
void main() {
  test('kSrsCtlRoot 下的每条路由都经过关库映射', () {
    final List<CtlRoute> routes = buildOpRoutes(OpContext(ref: _UnusedRef()));
    final List<CtlRoute> srs = <CtlRoute>[
      for (final CtlRoute route in routes)
        if (route.pattern == kSrsCtlRoot ||
            route.pattern.startsWith('$kSrsCtlRoot/'))
          route,
    ];
    expect(srs, isNotEmpty);
    expect(<String>[
      for (final CtlRoute route in srs)
        if (!srsCtlMapsClosedStore(route)) '${route.method} ${route.pattern}',
    ], isEmpty);
  });
}
