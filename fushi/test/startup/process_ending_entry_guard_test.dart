// tests-for-changes: fushi/lib/**
// 反馈 _WYL9ysVGs 的延伸：不只关窗口，应用内「安装更新」「重启」等会结束本进程的入口，在有
// 不可中断的任务时也先经同一个 user_exit_gate 问一句。
//
// 守卫按语法树找出 lib/ 里每一处会结束进程的调用，所在函数必须在那之前先问过，否则要在
// [_exempt] 里写明为什么不问；过时的豁免也会红。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/startup/uninterruptible_tasks.dart';
import 'package:fushi/src/startup/user_exit_gate.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// 不问的入口：`文件名#函数` → 理由。
const Map<String, String> _exempt = <String, String>{
  'app_main.dart#_flushAndExitForWindowClose':
      '退出链本体；两个入口都在闸门后面（user_exit_gate_test 钉住）',
  'app_main.dart#_onPresentStall': '画面已经卡死、自动自救重启，框弹不出来',
  'app_main.dart#_startCtlServer': '命令行 `quit` 是对着本进程下的明确命令，脚本等着它退出',
  'data_root.part.dart#_restartOrPromptManualImpl':
      '数据迁移自己的收尾：库已关、数据已搬走，不重启 app 没法用',
  'update_checker_release.dart#_applyWithInstallRetry':
      '只由 _runDownloadAndInstall 调用，那里已经问过；授权后重试不再问第二遍',
  'app_model.dart#shutdown': '只由 closeMedia 调用，那里已经问过',
};

/// 问的写法（所在函数里、排在结束进程之前）。
const Set<String> _asks = <String>{
  'confirm',
  'confirmExit',
  'confirmHandoff',
  'refuseUnattended',
};

/// 平台实现与退出协调器：它们是被调用的那一头，不是入口。
bool _isImplementation(String path) =>
    path.contains('lib/src/platform/') ||
    path.contains('lib/src/utils/misc/updaters/') ||
    path.endsWith('flatpak_updater.dart') ||
    path.endsWith('platform_updater.dart');

String _nameOf(Declaration owner) => switch (owner) {
  MethodDeclaration(:final name) => name.lexeme,
  FunctionDeclaration(:final name) => name.lexeme,
  FieldDeclaration(:final fields) => fields.variables.first.name.lexeme,
  _ => '<constructor>',
};

class _Finder extends RecursiveAstVisitor<void> {
  final List<({String owner, bool asked})> hits =
      <({String owner, bool asked})>[];

  static bool _ends(MethodInvocation node) {
    final String name = node.methodName.name;
    final String receiver = '${receiverOf(node) ?? ''}';
    return switch (name) {
      'restartApp' || 'exitApp' || 'restartIntoStagedUpdate' => true,
      'apply' => receiver.endsWith('updater'),
      'pop' => receiver == 'SystemNavigator',
      'terminate' || 'terminateVia' => receiver.contains('AppExitCoordinator'),
      '_flushAndExitForWindowClose' || 'shutdown' => isBareCall(node),
      _ => false,
    };
  }

  void _hit(AstNode node) {
    // 闭包里的调用归外层具名函数：先问再把回调交出去也算问过。
    final Declaration owner = node.thisOrAncestorMatching<Declaration>(
      (AstNode n) =>
          n is MethodDeclaration ||
          (n is FunctionDeclaration && n.parent is CompilationUnit) ||
          n is FieldDeclaration ||
          n is ConstructorDeclaration,
    )!;
    final _AskFinder ask = _AskFinder(before: node.offset);
    owner.accept(ask);
    hits.add((owner: _nameOf(owner), asked: ask.found));
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_ends(node)) _hit(node);
    super.visitMethodInvocation(node);
  }

  /// 文档注释里的 `[符号]` 也是标识符节点，不算调用。
  @override
  void visitComment(Comment node) {}

  /// tear-off：`quitApp: _flushAndExitForWindowClose`。
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.name == '_flushAndExitForWindowClose' &&
        node.parent is! MethodInvocation) {
      _hit(node);
    }
  }
}

class _AskFinder extends RecursiveAstVisitor<void> {
  _AskFinder({required this.before});

  final int before;
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.offset < before && _asks.contains(node.methodName.name)) {
      found = true;
    }
    super.visitMethodInvocation(node);
  }
}

void main() {
  test('每个会结束进程的入口都先问过，或登记了不问的理由', () {
    final Set<String> unasked = <String>{};
    final Set<String> asked = <String>{};
    for (final SourceFile file in dartSourcesUnder('lib')) {
      if (_isImplementation(file.path)) continue;
      if (!mentionsAny(file.text, const <String>[
        'restartApp',
        'exitApp',
        'restartIntoStagedUpdate',
        'updater.apply',
        'SystemNavigator',
        'AppExitCoordinator',
        '_flushAndExitForWindowClose',
        'shutdown()',
      ])) {
        continue;
      }
      final _Finder finder = _Finder();
      file.unit.accept(finder);
      for (final ({String owner, bool asked}) hit in finder.hits) {
        final String key = '${file.path.split('/').last}#${hit.owner}';
        (hit.asked ? asked : unasked).add(key);
      }
    }
    // 用户点得到的入口都在「问过」那一侧：少一个就是扫描面或接线掉了。
    expect(
      asked,
      containsAll(<String>[
        'app_main.dart#_exitForWindowClose',
        'app_main.dart#_handleExitRequested',
        'app_model.dart#setAppLocale',
        'app_model.dart#closeMedia',
        'home_page.dart#build',
        'backup.part.dart#backupImportRestart',
        'data_root.part.dart#dataRootMigrationRestart',
        'update_checker_release.dart#_runDownloadAndInstall',
        'update_checker_release.dart#_runManagedInstall',
        'update_checker_headless.dart#downloadAndApply',
        'app_update_cli.dart#installAppUpdateForCli',
      ]),
    );
    expect(
      unasked.difference(_exempt.keys.toSet()),
      isEmpty,
      reason:
          '会结束本进程：动手前先 await UserExitGate.confirmExit()（触发的人不在屏幕前'
          '用 refuseUnattended）；确实不该问的登记进 _exempt 并写明理由',
    );
    expect(
      _exempt.keys.toSet().difference(unasked),
      isEmpty,
      reason: '过时的豁免，删掉',
    );
  });

  testWidgets('confirmExit 用装上的那个闸门；撤掉后不拦', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.en);
    final UninterruptibleTaskRegistry tasks = UninterruptibleTaskRegistry();
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
    final UserExitGate gate = UserExitGate(
      promptContext: () => navigator.currentContext,
      revealWindow: () async {},
      tasks: tasks,
    );
    addTearDown(() => UserExitGate.uninstall(gate));
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigator,
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
          ),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      ),
    );
    expect(await UserExitGate.confirmExit(), isTrue, reason: '还没装');

    UserExitGate.install(gate);
    expect(UserExitGate.wouldAsk, isFalse);
    expect(await UserExitGate.confirmExit(), isTrue);

    tasks.begin(UninterruptibleTaskKind.deckImport, name: 'core.apkg');
    expect(UserExitGate.wouldAsk, isTrue);
    final Future<bool> answer = UserExitGate.confirmExit();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('exit-guard-stay')));
    await tester.pumpAndSettle();
    expect(await answer, isFalse);

    UserExitGate.uninstall(gate);
    expect(await UserExitGate.confirmExit(), isTrue);
  });

  test('没人在屏幕前的触发：有任务就拒绝并写明是哪些', () {
    LocaleSettings.setLocale(AppLocale.en);
    final UninterruptibleTaskRegistry tasks = UninterruptibleTaskRegistry();
    UserExitGate.refuseUnattended(tasks: tasks);
    tasks.begin(UninterruptibleTaskKind.deckImport, name: 'core.apkg');
    expect(
      () => UserExitGate.refuseUnattended(tasks: tasks),
      throwsA(
        isA<StateError>().having(
          (StateError e) => e.message,
          'message',
          contains('core.apkg'),
        ),
      ),
    );
  });
}
