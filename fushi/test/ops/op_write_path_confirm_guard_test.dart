import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造操作目录时不应访问 ref');
}

/// 往调用方给的本机路径写文件的操作（`操作 id → 参数名`）。参数角色必须是
/// [OpParamRole.writePath]：登记期约束（[validateOpSpec]）于是强制它先确认。
///
/// 这张表只防「把已知的写出位置降级成 readPath / entityRef 来躲确认」；新操作不用来这里
/// 登记——名字 / 说明是路径类的参数不选角色过不了 [validateOpSpec]（默认拒绝），选了
/// `writePath` 的由下面第一条测试整目录地查。
const Map<String, String> _knownWritePathParams = <String, String>{
  'backup.create': 'output',
  'backup.received.export': 'to',
  'storage.migrate': 'path',
  'downloads.job.relocate': 'moveTo',
  'library.favorite.export': 'path',
  'settings.profile.export': 'path',
  'stats.export': 'path',
  'settings.model.download': 'dir',
  'game.hook-codes.export': 'path',
  'tts.manga.export': 'out',
  'video.player.clip': 'output',
};

OpCatalog _catalog() {
  final OpContext context = OpContext(ref: _UnusedRef());
  return buildAppOpCatalog(context, buildDomainOpRoutes(context));
}

void main() {
  test('操作目录里声明了 writePath 参数的操作都要先确认', () {
    final List<String> unconfirmed = <String>[
      for (final FushiOp op in _catalog().ops)
        if (!op.spec.needsConfirmation)
          for (final OpParam p in op.params)
            if (p.role == OpParamRole.writePath) '${op.id}.${p.name}',
    ];
    expect(unconfirmed, isEmpty);
  });

  test('已知往调用方路径写文件的操作：参数是 writePath、操作先确认', () {
    final Map<String, FushiOp> byId = <String, FushiOp>{
      for (final FushiOp op in _catalog().ops) op.id: op,
    };
    for (final MapEntry<String, String> e in _knownWritePathParams.entries) {
      final FushiOp? op = byId[e.key];
      expect(op, isNotNull, reason: '${e.key} 不在操作目录里');
      final OpParam param = op!.params.singleWhere(
        (OpParam p) => p.name == e.value,
        orElse: () => fail('${e.key} 没有参数 ${e.value}'),
      );
      expect(param.role, OpParamRole.writePath, reason: '${e.key}.${e.value}');
      expect(op.spec.needsConfirmation, isTrue, reason: e.key);
    }
  });

  test('目录里没有名字 / 说明是路径类却留在 plain 角色的参数', () {
    final List<String> plain = <String>[
      for (final FushiOp op in _catalog().ops)
        for (final OpParam p in op.params)
          if (p.role == OpParamRole.plain &&
              !p.userGate &&
              p.enumValues == null &&
              (p.type == OpParamType.string ||
                  p.type == OpParamType.stringList ||
                  p.type == OpParamType.object ||
                  p.type == OpParamType.objectList) &&
              (kLocalPathParamName.hasMatch(p.name) ||
                  kLocalPathParamDescription.hasMatch(p.description)))
            '${op.id}.${p.name}',
    ];
    expect(plain, isEmpty);
  });
}
