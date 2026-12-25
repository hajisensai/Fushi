import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/startup/root_app_view.dart';
import 'package:fushi/src/storage/app_paths.dart'
    show DataRootUnavailableException;
import 'package:fushi_core/fushi_core.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/test_platform_services.dart';

/// 根组件的壳层副作用（排队的链接落地、托盘 / 长按菜单、小组件快照）只在根组件画着正常
/// 界面时跑：[rootShellInputsOf] 在其余状态下是 null，回到正常界面时变回非 null，订阅方
/// （`main.dart` 的 `ref.listenManual`）据此补跑。[rootShowsAppShell] 必须与根 build 里那串
/// 提前返回逐条对应——少一条，副作用就会在专屏（首页没挂载）上跑，排队的链接被丢掉。
class _StateModel extends AppModel {
  _StateModel() : super(testPlatformServices());

  bool initialised = true;
  String? initErrorValue;
  bool migrating = false;
  bool recovering = false;
  bool importOwnsRoot = false;
  FushiDatabaseDowngradeException? downgrade;
  UnsupportedLegacySchemaException? legacy;
  FushiDatabaseUnrecoverableException? unrecoverable;
  DataRootUnavailableException? rootUnavailable;

  @override
  bool get isInitialised => initialised;
  @override
  String? get initError => initErrorValue;
  @override
  bool get dataRootMigrationActive => migrating;
  @override
  bool get dataRootRecoveryActive => recovering;
  @override
  bool get backupImportOwnsAppRoot => importOwnsRoot;
  @override
  FushiDatabaseDowngradeException? get downgradeError => downgrade;
  @override
  UnsupportedLegacySchemaException? get legacySchemaError => legacy;
  @override
  FushiDatabaseUnrecoverableException? get unrecoverableDbError =>
      unrecoverable;
  @override
  DataRootUnavailableException? get dataRootUnavailable => rootUnavailable;
}

class _Downgrade implements FushiDatabaseDowngradeException {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Legacy implements UnsupportedLegacySchemaException {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Unrecoverable implements FushiDatabaseUnrecoverableException {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RootUnavailable implements DataRootUnavailableException {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_path_provider',
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pathProviderDir.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (pathProviderDir.existsSync()) {
      pathProviderDir.deleteSync(recursive: true);
    }
  });

  test('正常界面：全部专屏条件都不成立且已初始化', () {
    final _StateModel model = _StateModel();
    expect(rootShowsAppShell(model), isTrue);
  });

  final Map<String, void Function(_StateModel)> specialScreens =
      <String, void Function(_StateModel)>{
        '还没初始化完': (_StateModel m) => m.initialised = false,
        '初始化出错': (_StateModel m) => m.initErrorValue = 'boom',
        '数据根迁移中': (_StateModel m) => m.migrating = true,
        '数据根恢复中': (_StateModel m) => m.recovering = true,
        '备份导入接管了数据根': (_StateModel m) => m.importOwnsRoot = true,
        '库是更新版本建的（降级）': (_StateModel m) => m.downgrade = _Downgrade(),
        '库太老': (_StateModel m) => m.legacy = _Legacy(),
        '库打不开': (_StateModel m) => m.unrecoverable = _Unrecoverable(),
        '数据根不可用': (_StateModel m) => m.rootUnavailable = _RootUnavailable(),
      };

  for (final MapEntry<String, void Function(_StateModel)> screen
      in specialScreens.entries) {
    test('专屏（${screen.key}）：不算正常界面，壳层副作用的输入是 null、根视图每次都不相等', () {
      final _StateModel model = _StateModel();
      screen.value(model);
      expect(rootShowsAppShell(model), isFalse);
      expect(rootShellInputsOf(model), isNull);
      expect(rootAppViewOf(model), isNot(rootAppViewOf(model)));
    });
  }

  test('根 build 的提前返回与 rootShowsAppShell 逐条对应', () {
    // Tests run with CWD = `fushi/`.
    final DartSource mainAst = DartSource.library('lib/app_main.dart');
    final FunctionBody buildBody = mainAst.body('build');
    expect(buildBody, isA<BlockFunctionBody>());
    final List<Statement> stmts =
        (buildBody as BlockFunctionBody).block.statements;
    final int startIdx = stmts.indexWhere(
      (Statement s) =>
          sameCode(s.toSource(), 'ref.watch(rootAppViewProvider);'),
    );
    final int endIdx = stmts.indexWhere(
      (Statement s) =>
          s is IfStatement &&
          sameCode(s.expression.toSource(), '!_startupFeedbackChecked'),
    );
    expect(startIdx, greaterThanOrEqualTo(0));
    expect(endIdx, greaterThan(startIdx));
    // 根 build 走到正常界面之前的每一个提前返回分支的判据。
    final List<String> branches = <String>[
      for (final Statement stmt in stmts.sublist(startIdx + 1, endIdx))
        if (stmt is IfStatement &&
            nodesOf<ReturnStatement>(stmt.thenStatement).isNotEmpty)
          stmt.expression.toSource(),
    ];
    expect(branches, <String>[
      'downgrade != null || legacySchema != null',
      'unrecoverable != null',
      'dataRootUnavailable != null',
      'appModel.initError != null',
      'appModel.dataRootMigrationActive',
      'appModel.dataRootRecoveryActive',
      'appModel.backupImportOwnsAppRoot',
      '!appModel.isInitialised',
    ], reason: '根 build 多了 / 少了一块专屏：同步改 rootShowsAppShell 与本测试');
  });
}
