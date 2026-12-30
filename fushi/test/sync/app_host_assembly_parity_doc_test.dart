import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        Expression,
        MethodInvocation,
        InstanceCreationExpression,
        FieldDeclaration,
        NamedType,
        VariableDeclaration;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/engine_bindings.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart'
    show LibraryHostDependencies;

import '../helpers/dart_decl_ast.dart'
    show DartSource, callsNamed, nodesOf, variableInitializerIn;
import '../helpers/test_platform_services.dart';

/// 架构重构 A4：`docs/agent/server-parity-gaps.md` 里 app 那两张钩子表也是从真实装配**生成**的，
/// 与服务端那两张（`packages/fushi_server/test/host_assembly_parity_doc_test.dart`）同一套做法。
///
/// 表的内容 = `AppModel` 真的拼出来的那份互联装配（[AppHostServices] 的每个槽位 + 控制器自己明说
/// 不适用的那几个）与 [appEngineHostBindings] 里没接的槽位。以前只有服务端有表：app 这一侧哪些钩子
/// 没接只能读两个文件比对，app 加了「不适用」而文档没跟上没有任何东西会红。
///
/// 表按桌面平台生成（CI 与本机跑测试的都是桌面）；安卓上 `platformSystemProxyReader` 是接了的。
///
/// 改了装配要更新文档时（在 `fushi/` 下）：
/// `FUSHI_UPDATE_PARITY_DOC=1 flutter test test/sync/app_host_assembly_parity_doc_test.dart --no-pub`。
const String _kDocPath = '../docs/agent/server-parity-gaps.md';
const String _kInterconnectBlock = 'app-interconnect-host-slots';
const String _kEngineBlock = 'app-engine-host-bindings';

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// [source] 里类 [className] 的 `final HostSlot<…> name;` 字段名。
Set<String> _hostSlotFields(String source, String className) {
  final DartSource ast = DartSource(source);
  expect(ast.typeCode(className), startsWith('final class $className'));
  return <String>{
    for (final FieldDeclaration field in nodesOf<FieldDeclaration>(
      ast.typeDeclaration(className),
    ))
      if (field.fields.type case NamedType type
          when type.name.lexeme == 'HostSlot')
        for (final VariableDeclaration v in field.fields.variables)
          v.name.lexeme,
  };
}

void main() {
  test('server-parity-gaps.md 的 app 钩子表 = AppModel 真实装配里没接的槽位', () {
    final AppModel model = AppModel(testPlatformServices());
    final String interconnect = renderHostSlotGapTable(
      model.syncHost.syncServerController.hostSlots,
    ).trim();
    final String engineTable = renderHostSlotGapTable(
      appEngineHostBindings().slots,
    ).trim();

    final File doc = File(_kDocPath);
    final String current = _read(_kDocPath);
    final String updated = replaceHostSlotDocBlock(
      replaceHostSlotDocBlock(current, _kInterconnectBlock, interconnect),
      _kEngineBlock,
      engineTable,
    );
    if (Platform.environment['FUSHI_UPDATE_PARITY_DOC'] == '1') {
      doc.writeAsStringSync(updated);
      return;
    }
    const String hint =
        '装配与文档不一致：FUSHI_UPDATE_PARITY_DOC=1 flutter test '
        'test/sync/app_host_assembly_parity_doc_test.dart --no-pub 重新生成';
    expect(current, updated, reason: hint);
  });

  test('守卫：AppHostServices 的每个 HostSlot 字段都进了槽位表', () {
    final Set<String> fields = _hostSlotFields(
      _read('lib/src/sync/app_host_services.dart'),
      'AppHostServices',
    );
    final AppModel model = AppModel(testPlatformServices());
    final Set<String> listed = <String>{
      for (final HostSlotEntry e
          in model.syncHost.syncServerController.hostSlots)
        if (e.name.startsWith('app.')) e.name.substring('app.'.length),
    };
    expect(fields, isNotEmpty);
    expect(listed, fields, reason: '新增的可选服务没列进 AppHostServices.slots，钩子表会漏掉它');
  });

  test('守卫：库服务这一层（LibraryHostDependencies 的每一行）进了钩子表，且读的就是交给库服务的那份', () {
    // 行名取自类型本身（不手抄名单）：LibraryHostDependencies 新增一样依赖，这里自动多要一行。
    const HostSlot<Never> none = HostNotApplicable<Never>('probe');
    final Set<String> rows = <String>{
      for (final HostSlotEntry e in const LibraryHostDependencies(
        pdfBookImporter: none,
        bookDiskCleanup: none,
        dictionaryDeletedCleanup: none,
        onlineMangaReader: none,
        onlineLibraryParticipant: none,
      ).slots)
        e.name,
    };
    final AppModel model = AppModel(testPlatformServices());
    final Map<String, HostSlot<Object>> listed = <String, HostSlot<Object>>{
      for (final HostSlotEntry e
          in model.syncHost.syncServerController.hostSlots)
        if (rows.contains(e.name)) e.name: e.slot,
    };
    expect(listed.keys.toSet(), rows, reason: '库服务的依赖没进 app 钩子表');
    // app 每一样都接了；哪一样改成「不适用」，上面生成的文档表就多一行（文档测试红），这里也红。
    expect(<String>[
      for (final MapEntry<String, HostSlot<Object>> e in listed.entries)
        if (!e.value.isProvided) e.key,
    ], isEmpty);
    // 钩子表那几行与交给库服务的是同一个对象（不是另抄一份）：AppLibraryHost.start 只用它的
    // dependencies，AppHostServices.slots 读的也是它。
    final String services = _read('lib/src/sync/app_host_services.dart');
    expect(
      services.contains('...?libraryFactory.valueOrNull?.dependencies.slots'),
      isTrue,
    );
    expect(
      services.contains('LibraryHostModules start() => build(dependencies);'),
      isTrue,
    );
  });

  test('守卫：控制器自己明说不适用的引擎槽位都是具名常量，且都进了钩子表', () {
    final DartSource controller = DartSource.file(
      'lib/src/sync/fushi_server_controller.dart',
    );
    final Set<FieldDeclaration> slotFields = <FieldDeclaration>{
      for (final FieldDeclaration field in nodesOf<FieldDeclaration>(
        controller.unit,
      ))
        if (field.isStatic && field.fields.isConst)
          if (field.fields.type case NamedType type
              when type.name.lexeme == 'HostSlot')
            field,
    };
    final Set<String> declared = <String>{
      for (final FieldDeclaration field in slotFields)
        for (final VariableDeclaration v in field.fields.variables)
          v.name.lexeme,
    };
    expect(declared, isNotEmpty);
    final String table = controller.bodyCode('hostSlots');
    for (final String name in declared) {
      expect(table.contains(name), isTrue, reason: '$name 没进 hostSlots');
    }
    // 具名常量之外的「没接」全文件只许有一处：插件中继此刻跑不了（按请求时的状态定，不是装配期
    // 的缺口）。按整份文件收，装配调用的辅助方法里返回的也算。
    final Expression assembly = variableInitializerIn(
      controller.body('_startOrchestration'),
      'assembly',
    );
    expect(controller.code(assembly), startsWith('FushiHostAssembly('));
    final List<String> inline = <String>[
      for (final String kind in ['HostNotApplicable', 'HostNotYetWired'])
        for (final Expression call in callsNamed(controller.unit, kind))
          if (!slotFields.contains(
            call.thisOrAncestorOfType<FieldDeclaration>(),
          ))
            switch (call) {
              InstanceCreationExpression() =>
                call.constructorName.type.typeArguments!.arguments.single
                    .toSource(),
              MethodInvocation() =>
                call.typeArguments!.arguments.single.toSource(),
              _ => fail('未知的槽位声明'),
            },
    ];
    expect(inline, <String>[
      'InterconnectPluginRelayHost',
    ], reason: '装配期就知道不接的槽位写成具名常量并列进 hostSlots，钩子表才看得见');
  });
}
