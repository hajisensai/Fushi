/// F7 拆 AppModel 的守卫：`AppModel` 上不再长出「只转一手给域服务」的成员。
///
/// 偏好（[PreferencesRepository]）、主题（ThemeNotifier）、词典仓库（DictionaryRepository）、
/// 媒体 / 搜索历史（MediaHistoryRepository）、音频控制（AudioController）这五个域服务各自
/// 独立，调用方直接用它们。`AppModel` 上的成员只要方法体就是**一次**对其中一个服务的调用
/// （改个名转发、或只做一层 enum / JSON 编解码），就是同一项能力的第二个入口——两个入口
/// 迟早分叉（复审实例：同一项「漫画分镜导航」偏好，阅读页读仓库、设置页读 AppModel 门面）。
/// 编解码属于偏好本身：类型化的 getter / setter 写在 [PreferencesRepository] 上。
///
/// 判据（纯文本，读 `app_model.dart`）：`AppModel` 的成员体是单个表达式（`=>` 或只有一句
/// `return` / `await` / 表达式语句的块），且这个表达式是
/// - 从某个域服务出发的一条成员链（`prefsRepo.x`、`dictRepo.a(b).c`、`ThemeNotifier.y(...)`），
///   前面可带 `await`；或
/// - 只把这样一条链包一层的调用（`Foo.fromWire(prefsRepo.x)`、`Duration(minutes: prefsRepo.x)`、
///   `unawaited(prefsRepo.setX(v))`），包装函数不是 `AppModel` 自己的成员。
/// 字段初始化式（`late final X x = X(() => prefsRepo.y)`）是装配，不算。
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

/// 五个域服务在 `AppModel` 里的取用名（实例）与类名（静态成员）。
const List<String> _kDomainServices = <String>[
  'prefsRepo',
  'themeNotifier',
  'dictRepo',
  'mediaHistoryRepo',
  'audioCtrl',
  'PreferencesRepository',
  'ThemeNotifier',
  'DictionaryRepository',
  'MediaHistoryRepository',
  'AudioController',
];

/// 放行名单（只减不增）：成员名 → 为什么它不是域服务的第二个入口。
const Map<String, String> _kAllowlist = <String, String>{
  // `@override` 接口实现：查词 / 统计宿主契约要求成员在 `AppModel` 上。
  'defaultContentLanguage': '@override StudyGoalHost / 查词宿主契约',
  'maximumTerms': '@override 查词宿主契约',
  // 接线：把偏好仓库的通知接到 AppModel 自己的全局广播（测试缝，`initialise` 里同一条）。
  'forwardPreferenceChangesForTesting': '接线测试缝，不是偏好的读写入口',
  // 跨域组合：词典开关状态叠上作品会话视图（WorkProfileScope），两条装载路径共用。
  '_engineLoadStates': '叠加 WorkProfileScope 作品会话视图',
};

class _Member {
  _Member(this.name, this.line, this.annotations, this.text);
  final String name;
  final int line;
  final List<String> annotations;
  final String text;
}

/// `AppModel` 类体按「两格缩进起头的声明」切成成员。
List<_Member> _appModelMembers(String source) {
  final List<String> lines = source.split('\n');
  final int start = lines.indexWhere(
    (String l) => l.startsWith('class AppModel'),
  );
  expect(start, isNonNegative, reason: 'app_model.dart 里找不到 class AppModel');
  int end = start + 1;
  while (lines[end] != '}') {
    end++;
  }
  final RegExp declStart = RegExp(r'^  [^ /@})\]]');
  final List<_Member> members = <_Member>[];
  int? cur;
  List<String> annotations = <String>[];
  final StringBuffer buf = StringBuffer();
  void flush() {
    if (cur == null) return;
    final String text = buf.toString();
    members.add(_Member(_nameOf(text), cur, annotations, text));
    buf.clear();
  }

  final List<String> pendingAnnotations = <String>[];
  for (int i = start + 1; i < end; i++) {
    final String l = lines[i];
    if (l.startsWith('  @')) {
      pendingAnnotations.add(l.trim());
      continue;
    }
    if (declStart.hasMatch(l)) {
      flush();
      cur = i + 1;
      annotations = List<String>.of(pendingAnnotations);
      pendingAnnotations.clear();
    }
    if (cur != null) buf.writeln(l);
  }
  flush();
  return members;
}

String _nameOf(String text) {
  // 先剥掉泛型实参（含记录类型 `List<({bool a, Map<K, V> b})>`），名字前只剩简单类型。
  String head = text;
  for (int open = head.indexOf('<'); open >= 0; open = head.indexOf('<')) {
    final int close = _skipGroup(head, open);
    if (close < 0) break;
    head = head.substring(0, open) + head.substring(close);
  }
  final Match? m = RegExp(
    r'^\s*(?:static\s+)?(?:[\w<>?, \[\]]+?\s)?(?:get\s+|set\s+)?(\w+)\s*(?:[({=;]|=>)',
  ).firstMatch(head);
  return m?.group(1) ?? '?';
}

String _normalize(String text) => text
    .split('\n')
    .map((String l) => l.replaceFirst(RegExp(r'(^|\s)//.*$'), ''))
    .join(' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// 从 [from] 起找第一个不在括号里的 [targets] 之一，返回其下标（没有 = -1）。
int _topLevelIndexOf(String s, List<String> targets, [int from = 0]) {
  int depth = 0;
  for (int i = from; i < s.length; i++) {
    final String c = s[i];
    if (c == "'" || c == '"') {
      final int close = s.indexOf(c, i + 1);
      if (close < 0) return -1;
      i = close;
      continue;
    }
    if (depth == 0) {
      for (final String t in targets) {
        if (s.startsWith(t, i)) return i;
      }
    }
    if ('([{'.contains(c)) depth++;
    if (')]}'.contains(c)) depth--;
  }
  return -1;
}

/// 成员体的单个表达式；不是单表达式（多句块、字段初始化式、抽象声明）→ null。
String? _singleExpression(String member) {
  final String s = _normalize(member);
  final int arrow = _topLevelIndexOf(s, <String>['=>']);
  final int brace = _topLevelIndexOf(s, <String>['{']);
  final int assign = _topLevelIndexOf(s, <String>[' = ']);
  final int bodyAt = <int>[arrow, brace]
      .where((int i) => i >= 0)
      .fold(-1, (int a, int b) => a < 0 ? b : (a < b ? a : b));
  if (bodyAt < 0) return null;
  if (assign >= 0 && assign < bodyAt) return null; // 字段初始化式
  if (bodyAt == arrow) {
    String body = s.substring(arrow + 2).trim();
    if (!body.endsWith(';')) return null;
    body = body.substring(0, body.length - 1).trim();
    return body;
  }
  if (!s.endsWith('}')) return null;
  String inner = s.substring(brace + 1, s.length - 1).trim();
  // 块体：只有一句。
  if (!inner.endsWith(';')) return null;
  inner = inner.substring(0, inner.length - 1).trim();
  if (_topLevelIndexOf(inner, <String>[';']) >= 0) return null;
  if (inner.startsWith('return ')) inner = inner.substring(7).trim();
  return inner;
}

/// [s] 从 [i] 起的一对括号 / 尖括号，返回闭合后的下标（不配对 = -1）。
int _skipGroup(String s, int i) {
  const Map<String, String> pairs = <String, String>{
    '(': ')',
    '<': '>',
    '[': ']',
  };
  final String open = s[i];
  final String close = pairs[open]!;
  int depth = 0;
  for (int k = i; k < s.length; k++) {
    if (s[k] == "'" || s[k] == '"') {
      final int q = s.indexOf(s[k], k + 1);
      if (q < 0) return -1;
      k = q;
      continue;
    }
    if (s[k] == open) depth++;
    if (s[k] == close) {
      depth--;
      if (depth == 0) return k + 1;
    }
  }
  return -1;
}

/// [s] 整个就是一条从域服务出发的成员链。
bool _isServiceChain(String s) {
  s = s.trim();
  if (s.startsWith('await ')) s = s.substring(6).trim();
  final String? svc = _kDomainServices
      .where((String n) => RegExp('^${RegExp.escape(n)}\\b').hasMatch(s))
      .firstOrNull;
  if (svc == null) return false;
  int i = svc.length;
  bool sawMember = false;
  while (i < s.length) {
    if (s[i] == '!') {
      i++;
      continue;
    }
    if (s[i] == ' ') {
      i++;
      continue;
    }
    if (s[i] != '.') return false;
    final Match? m = RegExp(r'\.\s*(\w+)').matchAsPrefix(s, i);
    if (m == null) return false;
    i = m.end;
    sawMember = true;
    if (i < s.length && s[i] == '<') {
      i = _skipGroup(s, i);
      if (i < 0) return false;
    }
    if (i < s.length && s[i] == '(') {
      i = _skipGroup(s, i);
      if (i < 0) return false;
    }
  }
  return sawMember;
}

/// [expr] 是域服务链，或只把一条域服务链包一层的调用（包装不是 AppModel 自己的成员）。
bool _isDomainDelegate(String expr, Set<String> appModelMembers) {
  if (_isServiceChain(expr)) return true;
  final Match? wrap = RegExp(
    r'^(?:await\s+)?([A-Za-z_]\w*(?:\.\w+)?)\s*\((?:\s*\w+\s*:)?(.*?),?\s*\)$',
  ).firstMatch(expr);
  if (wrap == null) return false;
  final String fn = wrap.group(1)!;
  if (appModelMembers.contains(fn.split('.').first)) return false;
  final String arg = wrap.group(2)!;
  if (_topLevelIndexOf(arg, <String>[',']) >= 0) return false; // 不止一个实参
  return _isServiceChain(arg);
}

List<String> _offenders(String source) {
  final List<_Member> members = _appModelMembers(source);
  final Set<String> names = members.map((_Member m) => m.name).toSet();
  final List<String> out = <String>[];
  for (final _Member m in members) {
    final String? expr = _singleExpression(m.text);
    if (expr == null) continue;
    if (!_isDomainDelegate(expr, names)) continue;
    if (_kAllowlist.containsKey(m.name)) continue;
    out.add('app_model.dart:${m.line} ${m.name}: $expr');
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
    final Set<String> names = _appModelMembers(
      source,
    ).map((_Member m) => m.name).toSet();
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
