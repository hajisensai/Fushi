// 漫画章节导航的错误边界守卫（BUG-5729）。
//
// 选章 / 换章 / 开章这几步（[_kPrimitives]）都要先读写库，失败时抛运行期异常（章已不在章表的
// `OnlineMangaChapterNotListed`、源不可用……）。它们的调用方大多是 fire-and-forget（按钮回调、
// 下载表监听、来源回看结束时的继续阅读），没人接就成了未处理异步错误、用户什么也看不到。所以每一处
// 用到它们的地方都必须落在一个错误边界里，守卫逐处核对，只认下面四种：
//
// 1. 在 `guardMangaChapterNavigation(...)` 的实参里（直接写在闭包里，或把 `...Unguarded` 方法交给它）；
// 2. 所在方法名以 `Unguarded` 结尾——这种方法自己不设边界，于是它的**每一处引用**又都必须落在
//    `guardMangaChapterNavigation(...)` 的实参里（守卫另查这一条），等于把边界挪到了唯一的入口上；
// 3. 在一个 `try` 块里，且这个 `try` 有 `on Exception` / `on Object` / 裸 `catch` 子句接住；
// 4. [_kAllowed] 里逐条写明理由的例外。
//
// 局限（守卫管不到的，评审时要人看）：
// - 按名字认原语：同名的别的方法也会被当成原语（只会多报，不会漏）；原语换了名字或新增一种原语
//   （比如另一个会抛的选章入口），要同步改 [_kPrimitives]。
// - 只看词法位置：落在 `guardMangaChapterNavigation(...)` 实参里就算过，不核对实参是不是真的被
//   await；`try` 只认词法包含，不认「调用方在别的文件里包了 try」这种跨文件的边界。
// - 认的是标识符出现（含 tear-off），存进变量后再间接调用的那一跳不追。
// - 方法边界按「顶格或两格缩进、带返回类型的声明」切分；局部函数算进外层方法。
// - `...Unguarded` 引用的核对只在 `lib/src/media/manga/` 下做（别的模块有同名后缀、各有各的边界）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_mask.dart';

/// 需要错误边界的导航原语。
const Set<String> _kPrimitives = <String>{
  // OnlineMangaLibraryService.selectChapter：章不在章表时抛 OnlineMangaChapterNotListed。
  'selectChapter',
  // MangaFushiPage：开章 / 换章。
  '_openShelfChapter',
  '_switchToChapter',
};

/// `<相对 fushi/ 的路径>#<所在方法>` → 理由。
const Map<String, String> _kAllowed = <String, String>{
  'lib/src/media/manga/reader/manga_fushi_page.dart#goToChapter':
      '远程控制的跳章：调用前只有同步的下标检查，[_switchToChapter] 自己就是边界'
      '（体内 try / on Exception → reportMangaChapterNavigationFailure）。',
};

void main() {
  test('漫画章节导航原语的每一处使用都落在错误边界里', () {
    final Directory lib = Directory('lib');
    final List<String> violations = <String>[];
    for (final FileSystemEntity entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final String source = entity.readAsStringSync();
      if (!_kPrimitives.any(source.contains) && !source.contains('Unguarded')) {
        continue;
      }
      final String rel = entity.path.replaceAll(r'\', '/');
      violations.addAll(navigationBoundaryViolations(rel, source));
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('例外清单里每一条都还用得上', () {
    for (final String key in _kAllowed.keys) {
      final String file = key.split('#').first;
      final String member = key.split('#').last;
      final String source = File(file).readAsStringSync();
      final List<String> withoutAllowance = navigationBoundaryViolations(
        file,
        source,
        allowed: const <String, String>{},
      );
      expect(
        withoutAllowance.any((String v) => v.contains('#$member:')),
        isTrue,
        reason: '$key 已经不需要例外了，从 _kAllowed 删掉',
      );
    }
  });

  group('守卫自身：逃逸形状都判红、合规形状都判绿', () {
    List<String> scan(String src) =>
        navigationBoundaryViolations('lib/src/media/manga/x.dart', src);

    test('fire-and-forget 直接选章：红', () {
      expect(
        scan('''
class A {
  void _continue() {
    unawaited(service.selectChapter(bookKey: 'k'));
  }
}
'''),
        hasLength(1),
      );
    });

    test('tear-off 交给按钮：红', () {
      expect(
        scan('''
class A {
  Widget build() {
    return Button(onTap: () => _switchToChapter(1));
  }
}
'''),
        hasLength(1),
      );
    });

    test('try 只接 StateError：红；接 Exception：绿', () {
      expect(
        scan('''
class A {
  Future<void> _a() async {
    try {
      await _openShelfChapter(row: r);
    } on StateError {
      return;
    }
  }
}
'''),
        hasLength(1),
      );
      expect(
        scan('''
class A {
  Future<void> _a() async {
    try {
      await _openShelfChapter(row: r);
    } on StateError {
      return;
    } on Exception catch (error, stack) {
      report(error, stack);
    }
  }
}
'''),
        isEmpty,
      );
    });

    test('写在边界闭包里：绿；Unguarded 方法只经边界调用：绿', () {
      expect(
        scan('''
class A {
  Future<void> _a() => guardMangaChapterNavigation(
    'a',
    () => service.selectChapter(bookKey: 'k'),
    mounted: () => mounted,
  );

  Future<void> _b() => guardMangaChapterNavigation(
    'b',
    _bUnguarded,
    mounted: () => mounted,
  );

  Future<void> _bUnguarded() async {
    await _switchToChapter(2);
  }
}
'''),
        isEmpty,
      );
    });

    test('Unguarded 方法在边界外被直接调用：红', () {
      expect(
        scan('''
class A {
  void onTap() {
    unawaited(_bUnguarded());
  }

  Future<void> _bUnguarded() async {
    await _switchToChapter(2);
  }
}
'''),
        hasLength(1),
      );
    });
  });
}

/// [source]（路径 [rel]）里不在错误边界里的原语使用与 `...Unguarded` 引用，一条一行。
List<String> navigationBoundaryViolations(
  String rel,
  String source, {
  Map<String, String> allowed = _kAllowed,
}) {
  final String code = maskCommentsAndStrings(source);
  final List<_Member> members = _members(code);
  final Set<int> declarationSites = <int>{
    for (final _Member m in members) m.nameAt,
  };
  final List<String> out = <String>[];

  String where(int index) {
    final int line = '\n'.allMatches(code.substring(0, index)).length + 1;
    return '$rel:$line';
  }

  for (final String name in _kPrimitives) {
    for (final int at in _identifierSites(code, name)) {
      if (declarationSites.contains(at)) continue;
      final _Member? member = _enclosing(members, at);
      final String memberName = member?.name ?? '<top>';
      if (allowed.containsKey('$rel#$memberName')) continue;
      if (memberName.endsWith('Unguarded')) continue;
      if (_insideGuardCall(code, at, member?.start ?? 0)) continue;
      if (_insideCatchingTry(code, at, member?.start ?? 0)) continue;
      out.add('${where(at)} [#$memberName:] $name 不在错误边界里');
    }
  }

  // `...Unguarded` 这条约定只在漫画模块里成立（别的模块有同名后缀、各有各的边界）。
  if (!rel.startsWith('lib/src/media/manga/')) {
    return out;
  }
  for (final RegExpMatch m in RegExp(
    r'(?<![A-Za-z0-9_$])_?[A-Za-z0-9_$]*Unguarded(?![A-Za-z0-9_$])',
  ).allMatches(code)) {
    if (declarationSites.contains(m.start)) continue;
    final _Member? member = _enclosing(members, m.start);
    if (_insideGuardCall(code, m.start, member?.start ?? 0)) continue;
    out.add(
      '${where(m.start)} [#${member?.name ?? '<top>'}:] ${m[0]} '
      '只许交给 guardMangaChapterNavigation',
    );
  }
  return out;
}

class _Member {
  const _Member(this.name, this.start, this.nameAt, this.end);

  final String name;

  /// 声明行首。
  final int start;

  /// 名字在源码里的下标。
  final int nameAt;

  /// 体的右边界（不含）。
  final int end;
}

/// 顶格 / 两格缩进、带返回类型的函数 / 方法声明，及其体的范围。
List<_Member> _members(String code) {
  final RegExp declaration = RegExp(
    r'^(?:  )?(?:static\s+)?(?:Future<[^\n]*?>\??|Stream<[^\n]*?>|void|bool|int|double|num|String|dynamic|[A-Z][A-Za-z0-9_]*(?:<[^\n]*?>)?\??)\s+(?:get\s+|set\s+)?([A-Za-z_$][A-Za-z0-9_$]*)\s*(?:<[^>\n]*>)?\(',
    multiLine: true,
  );
  final List<_Member> members = <_Member>[];
  for (final RegExpMatch m in declaration.allMatches(code)) {
    final int open = m.end - 1;
    final int close = _matching(code, open, '(', ')');
    if (close < 0) continue;
    int i = _skipSpace(code, close + 1);
    for (final String modifier in <String>['async*', 'async', 'sync*']) {
      if (code.startsWith(modifier, i)) {
        i = _skipSpace(code, i + modifier.length);
        break;
      }
    }
    int end;
    if (code.startsWith('=>', i)) {
      end = _arrowEnd(code, i + 2);
    } else if (i < code.length && code[i] == '{') {
      end = _matching(code, i, '{', '}');
    } else {
      continue;
    }
    if (end < 0) continue;
    members.add(_Member(m[1]!, m.start, m.start + m[0]!.indexOf(m[1]!), end));
  }
  return members;
}

_Member? _enclosing(List<_Member> members, int at) {
  _Member? best;
  for (final _Member m in members) {
    if (m.start <= at && at < m.end && (best == null || m.start > best.start)) {
      best = m;
    }
  }
  return best;
}

Iterable<int> _identifierSites(String code, String name) => RegExp(
  r'(?<![A-Za-z0-9_$])' + RegExp.escape(name) + r'(?![A-Za-z0-9_$])',
).allMatches(code).map((RegExpMatch m) => m.start);

/// [at] 是否落在某个 `guardMangaChapterNavigation(` 调用的实参里（向外逐层找未配对的左括号）。
bool _insideGuardCall(String code, int at, int floor) {
  int depth = 0;
  for (int i = at - 1; i >= floor; i--) {
    final String c = code[i];
    if (c == ')') depth++;
    if (c == '(') {
      if (depth > 0) {
        depth--;
        continue;
      }
      int e = i;
      while (e > 0 && code[e - 1].trim().isEmpty) {
        e--;
      }
      int s = e;
      while (s > 0 && RegExp(r'[A-Za-z0-9_$.]').hasMatch(code[s - 1])) {
        s--;
      }
      final String callee = code.substring(s, e);
      if (callee == 'guardMangaChapterNavigation' ||
          callee.endsWith('.guardMangaChapterNavigation')) {
        return true;
      }
    }
  }
  return false;
}

/// [at] 是否落在一个带 `on Exception` / `on Object` / 裸 `catch` 子句的 `try` 块里。
bool _insideCatchingTry(String code, int at, int floor) {
  int depth = 0;
  for (int i = at - 1; i >= floor; i--) {
    final String c = code[i];
    if (c == '}') depth++;
    if (c != '{') continue;
    if (depth > 0) {
      depth--;
      continue;
    }
    final String before = code.substring(floor, i).trimRight();
    if (!RegExp(r'(?<![A-Za-z0-9_$])try$').hasMatch(before)) continue;
    final int close = _matching(code, i, '{', '}');
    if (close >= 0 && _catchesException(code, close + 1)) return true;
  }
  return false;
}

bool _catchesException(String code, int from) {
  final RegExp clause = RegExp(
    r'\s*(?:on\s+([A-Za-z_$][A-Za-z0-9_$.<>?]*)\s*)?(catch\s*\([^)]*\)\s*)?\{',
  );
  int i = from;
  while (true) {
    final Match? m = clause.matchAsPrefix(code, i);
    if (m == null || (m[1] == null && m[2] == null)) return false;
    final String? type = m[1];
    if (type == null || type == 'Exception' || type == 'Object') return true;
    final int close = _matching(code, m.end - 1, '{', '}');
    if (close < 0) return false;
    i = close + 1;
  }
}

int _matching(String code, int open, String l, String r) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    if (code[i] == l) depth++;
    if (code[i] == r) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

int _arrowEnd(String code, int from) {
  int depth = 0;
  for (int i = from; i < code.length; i++) {
    final String c = code[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    if (c == ';' && depth == 0) return i + 1;
  }
  return -1;
}

int _skipSpace(String code, int i) {
  while (i < code.length && code[i].trim().isEmpty) {
    i++;
  }
  return i;
}
