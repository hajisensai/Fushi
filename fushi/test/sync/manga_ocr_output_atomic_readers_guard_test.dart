// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show CompilationUnit, FunctionBody, MethodInvocation;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf;
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 锁外探测目标的调用：`exists` / `stat` / `length`（含同步版）在 Windows 内核里
/// 都会短暂打开目标（BUG-5651）。
const Set<String> _probes = <String>{
  'exists',
  'existsSync',
  'stat',
  'statSync',
  'length',
  'lengthSync',
};

final RegExp _atomicRead = RegExp(
  r'\breadAtomicallyWrittenTextFile(?:IfExists)?\s*\(',
);

/// [source] 里每次原子读之前、同一函数体内锁外探测的位置（`行号: 那一行`）。
List<String> outsideLockProbesBeforeAtomicReads(String source) {
  final CompilationUnit unit = DartSource(source).unit;
  final List<String> lines = source.split('\n');
  final List<String> hits = <String>[];
  for (final MethodInvocation read in nodesOf<MethodInvocation>(unit)) {
    if (!const <String>{
      'readAtomicallyWrittenTextFile',
      'readAtomicallyWrittenTextFileIfExists',
    }.contains(read.methodName.name)) {
      continue;
    }
    final FunctionBody? body = read.thisOrAncestorOfType<FunctionBody>();
    for (final MethodInvocation probe in nodesOf<MethodInvocation>(
      body ?? unit,
    )) {
      if (probe.methodName.offset >= read.methodName.offset ||
          !_probes.contains(probe.methodName.name)) {
        continue;
      }
      if (probe.thisOrAncestorOfType<FunctionBody>() != body) continue;
      final int line = unit.lineInfo
          .getLocation(probe.methodName.offset)
          .lineNumber;
      final String text = lines[line - 1].trim();
      hits.add('$line: $text');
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

  test('整卷产物落盘时走 readAtomicallyWrittenBytes 读', () {
    // 任务注册表与向导只交路径，读在 persistMangaOcrResult 的后台那一段。
    final String source = read('lib/src/media/manga/manga_json_writeback.dart');
    expect(source, contains('readAtomicallyWrittenBytes('));
    for (final String caller in <String>[
      'lib/src/media/manga/ocr/manga_ocr_job_registry.dart',
      'lib/src/media/manga/manga_ocr_wizard_dialog.dart',
    ]) {
      expect(read(caller), isNot(contains('File(resultPath)')), reason: caller);
    }
  });

  test('互联 host 回传整卷产物走 readAtomicallyWrittenTextFile', () {
    final String body = DartSource.file(
      '../packages/fushi_engine/lib/sync/fushi_manga_ocr_host.dart',
    ).bodyCode('resultJson');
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
    final Map<String, List<String>> offenders = <String, List<String>>{};
    int callers = 0;
    for (final SourceFile entity in productDartSources()) {
      if (p.basename(entity.path) == 'atomic_text_file.dart') continue;
      final String source = entity.text;
      if (!_atomicRead.hasMatch(source)) continue;
      callers += 1;
      final List<String> hits = outsideLockProbesBeforeAtomicReads(source);
      if (hits.isNotEmpty) offenders[entity.path] = hits;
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
