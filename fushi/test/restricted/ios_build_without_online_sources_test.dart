import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi/src/restricted/full/install_restricted_features.dart';
import 'package:fushi/src/restricted/mihon_feature.dart';
import 'package:fushi/src/restricted/mihon_pages_feature.dart';
import 'package:fushi/src/restricted/online_ops_feature.dart';
import 'package:fushi_cli/fushi_cli.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造操作目录时不应访问 ref');
}

/// iOS 根库不装在线源的实现（`docs/agent/ios-store-split.md`）：公共侧在槽空着时照常工作。
void main() {
  setUp(() {
    mihonFeature.debugUninstall();
    mihonPagesFeature.debugUninstall();
    onlineOpsFeature.debugUninstall();
  });
  tearDown(installRestrictedFeatures);

  test('操作目录组得出来：没有在线源操作，播放遥控与导航还在', () {
    final OpContext context = OpContext(ref: _UnusedRef());
    final List<CtlRoute> routes = buildDomainOpRoutes(context);
    // 描述对不上路由时这里直接抛 StateError。
    final OpCatalog catalog = buildAppOpCatalog(context, routes);
    expect(
      catalog.ops.where((FushiOp op) => op.id.startsWith('online.')),
      isEmpty,
    );
    for (final String id in <String>[
      'playback.status',
      'playback.control',
      'playback.seek',
      'playback.rate',
      'nav.list',
      'nav.go',
    ]) {
      expect(catalog[id], isNotNull, reason: id);
    }
  });

  test('漫画 / 视频在线源没有宿主，不因取空槽而抛', () {
    expect(OnlineSourceKind.manga.isAvailable, isFalse);
    expect(OnlineSourceKind.anime.isAvailable, isFalse);
  });
}
