// fushi_compute 的失败状态码只有一处映射：`throwFfcStatus`（lib/src/fushi_compute_library.dart）。
//
// 各域绑定曾在映射之前自己判状态码再抛（AES 填充非法抛 ArgumentError、galcal 越界抛
// RangeError、整文件哈希取消抛第二种取消类型……），同一个状态码在不同域里变成不同的失败
// 分类，运行期数据的失败以 Error 冲出 `on Exception` 边界（BUG-5711）。域的细化一律经
// `throwFfcStatus` 的参数（`inputFailure` / `inputStatuses` / `path`）。
//
// 守的形状：`lib/` 里（`throwFfcStatus` 自己除外）一个以 `FfcStatus.<码>` 作判据的分支
// ——`if` 的条件、`switch` 表达式 / 语句的分支——它的体里不许出现 `throw`（交给
// `throwFfcStatus` 的不算）。不抛的分支（`return null`、映射成枚举值）照常允许。
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

/// 把 `//` 行注释、`/* */` 块注释与字符串字面量的内容抹成空格（保留长度与换行）。
String _mask(String s) {
  final StringBuffer out = StringBuffer();
  int i = 0;
  while (i < s.length) {
    if (s.startsWith('//', i)) {
      while (i < s.length && s[i] != '\n') {
        out.write(' ');
        i++;
      }
      continue;
    }
    if (s.startsWith('/*', i)) {
      final int end = s.indexOf('*/', i + 2);
      final int stop = end < 0 ? s.length : end + 2;
      for (; i < stop; i++) {
        out.write(s[i] == '\n' ? '\n' : ' ');
      }
      continue;
    }
    final String c = s[i];
    if (c == "'" || c == '"') {
      final bool triple = s.startsWith(c * 3, i);
      final String quote = triple ? c * 3 : c;
      out.write(quote);
      i += quote.length;
      while (i < s.length && !s.startsWith(quote, i)) {
        if (s[i] == r'\') {
          out.write('  ');
          i += 2;
          continue;
        }
        out.write(s[i] == '\n' ? '\n' : ' ');
        i++;
      }
      out.write(quote);
      i += quote.length;
      continue;
    }
    out.write(c);
    i++;
  }
  return out.toString();
}

/// 从 [open]（`(` / `{` 的位置）配对到对应的右括号，返回右括号之后的下标。
int _balanced(String s, int open) {
  final String o = s[open];
  final String c = o == '(' ? ')' : (o == '{' ? '}' : ']');
  int depth = 0;
  for (int i = open; i < s.length; i++) {
    if (s[i] == o) depth++;
    if (s[i] == c) {
      depth--;
      if (depth == 0) return i + 1;
    }
  }
  return s.length;
}

/// `if (… FfcStatus.x …) 体` 的体：`{…}` 或到分号为止的单条语句。
String _ifBody(String s, int afterCondition) {
  int i = afterCondition;
  while (i < s.length && s[i].trim().isEmpty) {
    i++;
  }
  if (i < s.length && s[i] == '{') return s.substring(i, _balanced(s, i));
  final int semi = s.indexOf(';', i);
  return s.substring(i, semi < 0 ? s.length : semi + 1);
}

/// 违规：判据含 `FfcStatus.` 的分支体里有 `throw`（不含 `throwFfcStatus(`）。
List<String> statusBranchThrows(String source) {
  final String s = _mask(source);
  final List<String> out = <String>[];
  final RegExp throwOutsideMapping = RegExp(r'\bthrow\b');
  for (final RegExpMatch m in RegExp(r'\bif\s*\(').allMatches(s)) {
    final int open = m.end - 1;
    final int close = _balanced(s, open);
    if (!s.substring(open, close).contains('FfcStatus.')) continue;
    if (throwOutsideMapping.hasMatch(_ifBody(s, close))) {
      out.add(source.substring(m.start, close).split('\n').first.trim());
    }
  }
  // switch 分支：`FfcStatus.x => throw …` / `case FfcStatus.x: … throw`。
  for (final RegExpMatch m in RegExp(
    r'FfcStatus\.\w+\s*(?:=>|:)\s*throw\b',
  ).allMatches(s)) {
    out.add(source.substring(m.start, m.end));
  }
  return out;
}

void main() {
  test('自检：认得出各种「判状态码后自己抛」的写法，放过不抛的分支与映射本身', () {
    const String bad = '''
void a(int code) {
  if (code == FfcStatus.badInput) {
    throw ArgumentError('pad');
  }
  if (status == FfcStatus.cancelled) throw FfcCancelledException(path);
  final x = switch (status) { FfcStatus.ioError => throw FileSystemException('x'), _ => 1 };
}
''';
    expect(statusBranchThrows(bad), hasLength(3));
    const String good = '''
void b(int status) {
  if (status == FfcStatus.badInput) return null;
  if (status != FfcStatus.ok) {
    throwFfcStatus('sym', status, inputFailure: (_) => const FormatException('x'));
  }
  // if (status == FfcStatus.badInput) throw ArgumentError('comment');
  final f = switch (status) { FfcStatus.badInput => Failure.corrupt, _ => null };
}
''';
    expect(statusBranchThrows(good), isEmpty);
  });

  test('lib/ 里失败状态码只经 throwFfcStatus 映射', () {
    final List<File> files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'))
        .toList();
    expect(files.length, greaterThan(20), reason: '扫描面塌了守卫就是假绿');
    final Map<String, List<String>> violations = <String, List<String>>{};
    for (final File f in files) {
      // 映射本身：throwFfcStatus 的定义在这里。
      if (f.path.replaceAll(r'\', '/').endsWith('fushi_compute_library.dart')) {
        continue;
      }
      final List<String> hits = statusBranchThrows(f.readAsStringSync());
      if (hits.isNotEmpty) violations[f.path] = hits;
    }
    expect(
      violations,
      isEmpty,
      reason:
          '这些分支判了 FfcStatus 状态码后自己抛：改成 throwFfcStatus(symbol, status, …)，'
          '域的细化走它的 inputFailure / inputStatuses / path 参数',
    );
  });
}
