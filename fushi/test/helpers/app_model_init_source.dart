import 'package:flutter_test/flutter_test.dart';

import 'source_guard.dart';

/// `AppModel` 的三条初始化入口。
///
/// 三条入口都不直接装载：公开入口只委托给唯一的失败边界 `_runInitialisation`，由它按
/// `_InitOutlet` 分派到各自的「步骤体」。源码守卫要断言的是**真正跑的那份步骤**，
/// 而不是入口那一两行委托。
enum AppModelInitEntry {
  /// 主进程：`initialise()` → `_InitOutlet.main` → `_initialiseOnce()`。
  main(
    entrySignature: 'Future<void> initialise()',
    outlet: '_InitOutlet.main',
    stepsName: '_initialiseOnce',
  ),

  /// `:popup` 查词进程 / 副屏面板进程：`initialiseForDictionaryPopup()` →
  /// `_InitOutlet.dictionaryPopup` → `_initialiseDictionaryPopupSteps()`。
  dictionaryPopup(
    entrySignature: 'Future<void> initialiseForDictionaryPopup() async',
    outlet: '_InitOutlet.dictionaryPopup',
    stepsName: '_initialiseDictionaryPopupSteps',
  ),

  /// 无界面的复习写入宿主：`initialiseForSrsWriteHost()` →
  /// `_InitOutlet.srsWriteHost` → `_initialiseSrsWriteHostSteps()`。
  srsWriteHost(
    entrySignature: 'Future<void> initialiseForSrsWriteHost() async',
    outlet: '_InitOutlet.srsWriteHost',
    stepsName: '_initialiseSrsWriteHostSteps',
  );

  const AppModelInitEntry({
    required this.entrySignature,
    required this.outlet,
    required this.stepsName,
  });

  /// 公开入口的签名文本（[methodBody] 的锚）。
  final String entrySignature;

  /// 入口交给 `_runInitialisation` 的分派值。
  final String outlet;

  /// 分派到的步骤方法名。
  final String stepsName;
}

/// 返回 [entry] 这条初始化入口**真正执行的步骤体**（`app_model.dart` 的源码 [source]）。
///
/// 沿委托链逐跳核对，任何一跳断掉都 `fail`，不会出现「步骤体里的断言还绿、入口却早已
/// 不走到它」的假绿：
/// 1. 公开入口体调 `_runInitialisation(<outlet>)`；
/// 2. `_runInitialisation` 的 `case <outlet>:` 分支 `await <steps>();`；
/// 3. 取 `<steps>` 的方法体（注释已掩成空白，见 [methodBody]）。
String appModelInitSteps(String source, AppModelInitEntry entry) {
  final String entryBody = methodBody(source, entry.entrySignature);
  expect(
    entryBody,
    contains('_runInitialisation(${entry.outlet})'),
    reason: '${entry.entrySignature} 必须委托给 _runInitialisation(${entry.outlet})',
  );
  final String dispatcher = methodBody(
    source,
    'Future<void> _runInitialisation(_InitOutlet outlet) async',
  );
  expect(
    dispatcher.replaceAll(RegExp(r'\s+'), ' '),
    contains('case ${entry.outlet}: await ${entry.stepsName}();'),
    reason: '_runInitialisation 的 ${entry.outlet} 分支必须跑 ${entry.stepsName}()',
  );
  return methodBody(source, 'Future<void> ${entry.stepsName}() async');
}
