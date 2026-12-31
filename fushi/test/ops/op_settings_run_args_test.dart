import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('ref is not used when building the call');
}

void main() {
  test('settings.run delivers args as body.args, the shape its route reads '
      '(T3 H4)', () {
    // 一条路由只接一份声明：路由与目录取 app 真正装配的那一对，不再自己接第二次。
    final OpContext context = OpContext(ref: _UnusedRef());
    final OpCatalog catalog = buildAppOpCatalog(
      context,
      buildDomainOpRoutes(context),
    );
    final FushiOp op = catalog['settings.run']!;
    final CtlCall call = OpInvoker(catalog).buildCall(op, <String, Object?>{
      'key': 'media_tracking.cli.search',
      'args': <String, Object?>{'keyword': 'Frieren', 'site': 'anilist'},
    });
    expect(call.body['args'], <String, Object?>{
      'keyword': 'Frieren',
      'site': 'anilist',
    });
    expect(call.body.containsKey('keyword'), isFalse);
  });
}
