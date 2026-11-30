import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 锁外探测目标的调用：`exists` / `stat` / `length`（含同步版）在 Windows 内核里
/// 都会短暂打开目标（BUG-5651）。
final RegExp _outsideLockProbe = RegExp(
  r'\b(?:exists|existsSync|stat|statSync|length|lengthSync)\(',
);

final RegExp _atomicRead = RegExp(
  r'\breadAtomicallyWrittenTextFile(?:IfExists)?\(',
);

const Set<String> _controlKeywords = <String>{
  'if',
  'for',
  'while',
  'switch',
  'catch',
};

/// 把 `//` 注释换成等长空格（偏移不变），免得注释里的字眼被当成代码。
String _blankLineComments(String source) => source.replaceAllMapped(
  RegExp(r'//[^\n]*'),
  (Match m) => ' ' * m.group(0)!.length,
);

/// [index] 所在函数体从 `{` 到 [index] 的那一段（[source] 已去注释）。从 [index]
/// 往外逐层找没配对的 `{`，第一个前面是参数表（`)`，可带 `async` / `async*` /
/// `sync*`）且不是 if / for / while / switch / catch 的就是函数体。找不到时
/// 返回从文件开头起的一段。
String enclosingBodyPrefix(String source, int index) {
  int depth = 0;
  for (int i = index - 1; i >= 0; i--) {
    final String c = source[i];
    if (c == '}') {
      depth += 1;
    } else if (c == '{') {
      if (depth > 0) {
        depth -= 1;
        continue;
      }
      String before = source.substring(0, i).trimRight();
      for (final String marker in <String>['async*', 'sync*', 'async']) {
        if (before.endsWith(marker)) {
          before = before.substring(0, before.length - marker.length);
          before = before.trimRight();
          break;
        }
      }
      if (!before.endsWith(')')) continue;
      int parens = 0;
      int open = -1;
      for (int j = before.length - 1; j >= 0; j--) {
        if (before[j] == ')') parens += 1;
        if (before[j] == '(') {
          parens -= 1;
          if (parens == 0) {
            open = j;
            break;
          }
        }
      }
      if (open < 0) continue;
      final Match? word = RegExp(
        r'(\w+)\s*$',
      ).firstMatch(before.substring(0, open));
      if (word != null && _controlKeywords.contains(word.group(1))) continue;
      return source.substring(i, index);
    }
  }
  return source.substring(0, index);
}

/// [source] 里每次原子读之前、同一函数体内锁外探测的位置（`行号: 那一行`）。
List<String> outsideLockProbesBeforeAtomicReads(String source) {
  final String code = _blankLineComments(source);
  final List<String> hits = <String>[];
  for (final Match read in _atomicRead.allMatches(code)) {
    final String prefix = enclosingBodyPrefix(code, read.start);
    final int bodyStart = read.start - prefix.length;
    for (final Match probe in _outsideLockProbe.allMatches(prefix)) {
      final int at = bodyStart + probe.start;
      final int line = '\n'.allMatches(code.substring(0, at)).length + 1;
      hits.add('$line: ${source.split('\n')[line - 1].trim()}');
    }
  }
  return hits;
}

/// 路线图 #3722 c41 遗留的两处接线，源码守卫（Windows 文件锁与「关了立刻再开」的
/// 控制器生命周期都没有可在 CI 上跑的行为测试）：
///
/// - 整卷 OCR 产物 `manga_ocr_out/manga.json` 由 `writeTextFileAtomically` 写；可能与
///   写者同时发生的两处读（app 任务注册表收结果、互联 host 回传结果）走配套的
///   `readAtomicallyWrittenTextFile`，否则 Windows 上开着读会让同一刻的替换以
///   「拒绝访问」失败（BUG-4801）。
/// - app 每次开互联新建的 OCR 任务管理器，队列接在上一个管理器执行体停下之后。
/// - 全仓每一处 `readAtomicallyWrittenTextFile*` 调用之前，同一函数体里不在锁外
///   探测目标（`exists` / `stat` / `length`，BUG-5651）：不存在、超过上限都交给
///   `readAtomicallyWrittenTextFileIfExists` 在锁里判。
void main() {
  String read(String path) {
    final File file = File(path);
    expect(file.existsSync(), isTrue, reason: '须在 fushi/ 下运行：$path');
    return file.readAsStringSync();
  }

  test('任务注册表读整卷产物走 readAtomicallyWrittenTextFile', () {
    final String source = read(
      'lib/src/media/manga/ocr/manga_ocr_job_registry.dart',
    );
    expect(source, contains('readAtomicallyWrittenTextFile(File(resultPath))'));
    expect(source, isNot(contains('File(resultPath).readAsString()')));
  });

  test('互联 host 回传整卷产物走 readAtomicallyWrittenTextFile', () {
    final String source = read(
      '../packages/fushi_engine/lib/sync/fushi_manga_ocr_host.dart',
    );
    final int start = source.indexOf('Future<String?> resultJson(');
    expect(start, isNonNegative);
    final String body = source.substring(start, source.indexOf('\n  }', start));
    expect(body, contains('readAtomicallyWrittenTextFileIfExists(File(path))'));
    expect(body, isNot(contains('readAsString')));
    // 不存在由锁里那次打开判，不在锁外先探测（BUG-5651）。
    expect(body, isNot(contains('existsSync()')));
    expect(body, isNot(contains('.exists()')));
  });

  test('控制器新建的 OCR 管理器接在上一个管理器执行体停下之后', () {
    final String source = read('lib/src/sync/fushi_server_controller.dart');
    expect(
      source,
      contains('runAfter: _lastMangaOcrJobs?.whenExecutorsStopped'),
    );
    expect(source, contains('_lastMangaOcrJobs = manager;'));
  });

  test('全仓原子读之前不在锁外探测目标（exists / stat / length）', () {
    final List<Directory> roots = <Directory>[
      Directory('lib'),
      for (final FileSystemEntity package in Directory(
        '../packages',
      ).listSync())
        if (package is Directory &&
            Directory(p.join(package.path, 'lib')).existsSync())
          Directory(p.join(package.path, 'lib')),
    ];
    final Map<String, List<String>> offenders = <String, List<String>>{};
    int callers = 0;
    for (final Directory root in roots) {
      for (final FileSystemEntity entity in root.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (p.basename(entity.path) == 'atomic_text_file.dart') continue;
        final String source = entity.readAsStringSync();
        if (!_atomicRead.hasMatch(source)) continue;
        callers += 1;
        final List<String> hits = outsideLockProbesBeforeAtomicReads(source);
        if (hits.isNotEmpty) offenders[entity.path] = hits;
      }
    }
    expect(callers, greaterThanOrEqualTo(6), reason: '扫描范围不对：没找到调用方');
    expect(offenders, isEmpty);
  });

  test('扫描器认得出锁外探测（含 BUG-5651 的两种写法），不误报函数体外的', () {
    expect(
      outsideLockProbesBeforeAtomicReads('''
Future<String?> read(File file) async {
  if (!file.existsSync()) return null;
  try {
    if (await file.length() > 10) return null;
    return await readAtomicallyWrittenTextFile(file);
  } catch (_) {
    return null;
  }
}
'''),
      hasLength(2),
    );
    expect(
      outsideLockProbesBeforeAtomicReads('''
bool other(File file) => file.existsSync();

Future<String?> read(File file) async {
  // 不在锁外先 existsSync() 探测。
  final String? source = await readAtomicallyWrittenTextFileIfExists(file);
  if (source == null) return null;
  return source.length.toString();
}
'''),
      isEmpty,
    );
  });
}
