/// F7 拆 AppModel 的守卫：`AppModel` 上不再长出「只转一手给域服务」的成员。
///
/// 偏好（[PreferencesRepository]）、主题（ThemeNotifier）、词典仓库（DictionaryRepository）、
/// 媒体 / 搜索历史（MediaHistoryRepository）、音频控制（AudioController）这五个域服务各自
/// 独立，调用方直接用它们。`AppModel` 上的成员只要方法体就是**一次**对其中一个服务的调用
/// （改个名转发、或只做一层 enum / JSON 编解码），就是同一项能力的第二个入口——两个入口
/// 迟早分叉（复审实例：同一项「漫画分镜导航」偏好，阅读页读仓库、设置页读 AppModel 门面）。
/// 编解码属于偏好本身：类型化的 getter / setter 写在 [PreferencesRepository] 上。
///
/// 判据（按语法树，`package:analyzer` 解析 `app_model.dart`；注释不是 AST 节点，不会被当成
/// 代码）：`AppModel` 的方法 / getter / setter 体是单个表达式（`=>`，或只有一句 `return` /
/// 表达式语句的块），去掉外层 `await` 后这个表达式是
/// - 从某个域服务出发的一条成员链（`prefsRepo.x`、`dictRepo.a(b).c`、`ThemeNotifier.y(...)`，
///   中间可带 `!`）；或
/// - 只把这样一条链包一层的调用（`Foo.fromWire(prefsRepo.x)`、`Duration(minutes: prefsRepo.x)`、
///   `unawaited(prefsRepo.setX(v))`），只有这一个实参，包装函数不是 `AppModel` 自己的成员。
/// 字段初始化式（`late final X x = X(() => prefsRepo.y)`）是装配，不算。
@TestOn('vm')
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';

/// 域服务在 `AppModel` 里的取用名（实例）与类名（静态成员）。第一轮五个（偏好 / 主题 / 词典
/// 仓库 / 媒体历史 / 音频控制）；第二轮每抽出一个域服务就加进来（更新提醒 / 查词 / 词典维护）；第三轮加弹窗入口与互联域。
const Set<String> _kDomainServices = <String>{
  'prefsRepo',
  'themeNotifier',
  'dictRepo',
  'mediaHistoryRepo',
  'audioCtrl',
  'appUpdates',
  'dictionaryLookup',
  'dictionaryMaintenance',
  'downloadCenter',
  'discoveryHost',
  'browserExtensionHost',
  'onlineSourcesHost',
  'musicHost',
  'audiobookHost',
  'localAudioManager',
  'popupDictionary',
  'syncHost',
  'PreferencesRepository',
  'ThemeNotifier',
  'DictionaryRepository',
  'MediaHistoryRepository',
  'AudioController',
  'AppUpdatesHost',
  'DictionaryLookupService',
  'DictionaryMaintenanceService',
  'DownloadCenter',
  'DownloadCenterHost',
  'DiscoveryHost',
  'BrowserExtensionHost',
  'OnlineSourcesHost',
  'MusicHost',
  'AudiobookSessionHost',
  'LocalAudioManager',
  'PopupDictionaryEntry',
  'SyncHostAssembly',
};

/// 放行名单（只减不增）：成员名 → 为什么它不是域服务的第二个入口。
const Map<String, String> _kAllowlist = <String, String>{
  // `@override` 接口实现：查词 / 统计宿主契约要求成员在 `AppModel` 上。
  'defaultContentLanguage': '@override StudyGoalHost / 查词宿主契约',
  'maximumTerms': '@override 词典服务宿主契约（DictionaryServicesHost）',
  // 接线：把偏好仓库的通知接到 AppModel 自己的全局广播（测试缝，`initialise` 里同一条）。
  'forwardPreferenceChangesForTesting': '接线测试缝，不是偏好的读写入口',
};

/// `AppModel` 的一个方法 / getter / setter（字段不在内：字段初始化式是装配）。
class _Member {
  _Member(this.name, this.line, this.body);
  final String name;
  final int line;
  final FunctionBody body;
}

/// [source] 里 `class AppModel` 的成员名（方法 / 访问器 / 字段，判「包装是不是 AppModel 自己的
/// 成员」用）与它的方法 / 访问器。
({Set<String> names, List<_Member> methods}) _appModel(String source) {
  final ParseStringResult parsed = parseString(
    content: source,
    throwIfDiagnostics: false,
  );
  final LineInfo lines = parsed.lineInfo;
  final List<ClassDeclaration> classes = <ClassDeclaration>[
    for (final CompilationUnitMember d in parsed.unit.declarations)
      if (d is ClassDeclaration && d.namePart.typeName.lexeme == 'AppModel') d,
  ];
  expect(classes, hasLength(1), reason: 'app_model.dart 里找不到 class AppModel');
  final Set<String> names = <String>{};
  final List<_Member> methods = <_Member>[];
  final ClassBody body = classes.single.body;
  expect(body, isA<BlockClassBody>(), reason: 'class AppModel 没有类体');
  for (final ClassMember m in (body as BlockClassBody).members) {
    switch (m) {
      case MethodDeclaration():
        names.add(m.name.lexeme);
        methods.add(
          _Member(
            m.name.lexeme,
            lines.getLocation(m.name.offset).lineNumber,
            m.body,
          ),
        );
      case FieldDeclaration():
        for (final VariableDeclaration v in m.fields.variables) {
          names.add(v.name.lexeme);
        }
      default:
        break;
    }
  }
  return (names: names, methods: methods);
}

/// 成员体的单个表达式（外层 `await` 去掉）；不是单表达式（多句块、抽象声明）→ null。
Expression? _singleExpression(FunctionBody body) {
  final Expression? expr = switch (body) {
    ExpressionFunctionBody(:final Expression expression) => expression,
    BlockFunctionBody(:final Block block) when block.statements.length == 1 =>
      switch (block.statements.single) {
        ReturnStatement(:final Expression? expression) => expression,
        ExpressionStatement(:final Expression expression) => expression,
        _ => null,
      },
    _ => null,
  };
  return expr is AwaitExpression ? expr.expression : expr;
}

/// [e] 整个就是一条从域服务出发、至少走了一步成员的链。
bool _isServiceChain(Expression e) {
  Expression cur = e;
  bool sawMember = false;
  while (true) {
    switch (cur) {
      case PostfixExpression(:final Expression operand)
          when cur.operator.lexeme == '!':
        cur = operand;
      case PrefixedIdentifier(:final SimpleIdentifier prefix):
        return _kDomainServices.contains(prefix.name);
      case PropertyAccess() || MethodInvocation():
        final Expression? receiver = receiverOf(cur);
        if (receiver == null) return false;
        sawMember = true;
        cur = receiver;
      case SimpleIdentifier(:final String name):
        return sawMember && _kDomainServices.contains(name);
      default:
        return false;
    }
  }
}

/// [e] 是域服务链，或只把一条域服务链包一层的调用（包装不是 AppModel 自己的成员）。
bool _isDomainDelegate(Expression e, Set<String> appModelMembers) {
  if (_isServiceChain(e)) return true;
  if (e is! MethodInvocation) return false;
  final Expression? receiver = receiverOf(e);
  final String wrapper = switch (receiver) {
    null => e.methodName.name,
    SimpleIdentifier(:final String name) => name,
    _ => '',
  };
  if (wrapper.isEmpty || appModelMembers.contains(wrapper)) return false;
  final List<Argument> args = e.argumentList.arguments;
  if (args.length != 1) return false;
  return switch (args.single) {
    NamedArgument(:final Expression argumentExpression) => _isServiceChain(
      argumentExpression,
    ),
    final Expression positional => _isServiceChain(positional),
    _ => false,
  };
}

List<String> _offenders(String source) {
  final ({Set<String> names, List<_Member> methods}) model = _appModel(source);
  final List<String> out = <String>[];
  for (final _Member m in model.methods) {
    final Expression? expr = _singleExpression(m.body);
    if (expr == null) continue;
    if (!_isDomainDelegate(expr, model.names)) continue;
    if (_kAllowlist.containsKey(m.name)) continue;
    out.add('app_model.dart:${m.line} ${m.name}: ${expr.toSource()}');
  }
  return out;
}

void main() {
  final String source = File(
    'lib/src/models/app_model.dart',
  ).readAsStringSync();

  test('AppModel 上没有只转一手给五个域服务的成员（改名 / 编解码转发都算）', () {
    expect(
      _offenders(source),
      isEmpty,
      reason:
          '这些成员只是域服务的第二个入口：调用方直接用 prefsRepo / themeNotifier / '
          'dictRepo / mediaHistoryRepo / audioCtrl；要类型化就把 getter / setter 写在'
          '域服务上（例 PreferencesRepository.srsMiningTarget）。',
    );
  });

  test('放行名单里的成员都还在（名单只减不增，删了就从名单里去掉）', () {
    final Set<String> names = _appModel(source).names;
    expect(_kAllowlist.keys.toSet().difference(names), isEmpty);
  });

  group('判据自检（变异）', () {
    String wrap(String member) =>
        'class AppModel {\n  int keep = 1;\n\n$member\n}\n';

    test('改名转发、编码 setter、解码 getter、async 块、静态转发都抓得到', () {
      for (final String member in <String>[
        '  bool get mineToServerEnabled => prefsRepo.mineToServer;',
        '  Future<void> setX(SrsMiningTarget t) =>\n      prefsRepo.setSrsMiningTarget(t.wire);',
        '  SrsMiningTarget get srsMiningTarget =>\n      SrsMiningTarget.fromWire(prefsRepo.srsMiningTarget);',
        '  Future<void> setNetworkProxyUsername(String value) async {\n    await prefsRepo.setNetworkProxyUsername(value);\n  }',
        '  static String themeLabel(String key) => ThemeNotifier.themeLabel(key);',
        '  Duration get readingIdleTimeout =>\n      Duration(minutes: prefsRepo.readingIdleTimeoutMinutes);',
        '  void setStep(int ms) =>\n      unawaited(prefsRepo.setStep(ms));',
        '  Future<void> get settled => prefsRepo.core.settled;',
        '  List<({bool hidden, Map<String, String> metadata})> _states(\n    List<int> live,\n  ) => DictionaryRepository.statesOf(live);',
      ]) {
        expect(_offenders(wrap(member)), hasLength(1), reason: member);
      }
    });

    test('跨域组合、字段装配、AppModel 自己的包装、接口实现白名单都放行', () {
      for (final String member in <String>[
        '  double get popupUiScale => resolvePopupUiScale(\n    appUiScale: themeNotifier.appUiScale,\n    popupScaleFactor: prefsRepo.popupUiScale,\n  );',
        '  late final GamepadService g = GamepadService(\n    enabled: () => prefsRepo.x,\n  );',
        '  bool get migrating => prefsRepo.getPref(k) == true && packageInfo.packageName == n;',
        '  @override\n  int get maximumTerms => prefsRepo.maximumTerms;',
        '  List<int> get configs => keep2(prefsRepo.audioSourceConfigs);\n\n  List<int> keep2(String s) => <int>[];',
      ]) {
        expect(_offenders(wrap(member)), isEmpty, reason: member);
      }
    });
  });
}
