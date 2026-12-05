// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
// 源码守卫（video-36k）：对一批路径逐个判重 / 认行的循环必须先建一次
// [VideoPathIndex]，不能在循环里逐个 `findByVideoPath`——后者每次都整表读
// 视频行再逐行归一，N 个文件就是 N 次整表读 + N×M 次归一。
//
// 拖入合集（media_collection_detail_page.dart）在 c16 已改；这里钉下载任务导入后
// 认行归来源那一处，并按类守住全部产品代码：循环体里不得逐个 `findByVideoPath`。
// （原先钉的第二处「删番剧下载计划时清掉已入库行」随第 3 批删掉旧 JSON 下载计划
// 系统一起消失，同类写法由下面的全量 AST 扫描兜住。）
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../helpers/control_dependence_scan.dart';

String _read(String relative) {
  final List<String> candidates = <String>[relative, '../$relative'];
  for (final String path in candidates) {
    final File file = File(path);
    if (file.existsSync()) return file.readAsStringSync();
  }
  throw StateError('source not found: $relative');
}

void main() {
  test('download pipeline maps imported files through one path index', () {
    // 管线库 = 主文件 + 按形态拆出的 part（batch4 N5）。
    final String src =
        <String>[
              'video_download_pipeline_service.dart',
              'video_download_pipeline/stages.part.dart',
              'video_download_pipeline/stage_enqueue.part.dart',
              'video_download_pipeline/stage_download.part.dart',
              'video_download_pipeline/library_video_stages.part.dart',
              'video_download_pipeline/legacy_video_stages.part.dart',
              'video_download_pipeline/discovery_pack_stages.part.dart',
              'video_download_pipeline/organized_video_import.part.dart',
            ]
            .map(
              (String f) =>
                  _read('packages/fushi_engine/lib/media/video/download/$f'),
            )
            .join('\n');
    expect(src, isNot(contains('findByVideoPath(')));
    expect(
      src,
      matches(
        RegExp(r'await _pipeline\._videoRepository\s*\.videoPathIndex\(\)'),
      ),
    );
  });

  test('no product loop looks rows up one path at a time', () {
    // 按类：任何 `for` / `while` / `do` / 集合 for 元素里调 findByVideoPath 都是
    // N 次整表读；批量认行先建一次 VideoPathIndex。闭包体单独成一个函数，不算
    // 进外层循环（它的调用次数由它自己的调用方决定）。
    final String repoRoot = p.normalize(p.join(Directory.current.path, '..'));
    final List<Directory> roots = <Directory>[
      Directory(p.join(repoRoot, 'fushi', 'lib')),
      ...Directory(p.join(repoRoot, 'packages'))
          .listSync()
          .whereType<Directory>()
          .map((Directory d) => Directory(p.join(d.path, 'lib')))
          .where((Directory d) => d.existsSync()),
    ];
    int scanned = 0;
    final List<String> offenders = <String>[];
    for (final Directory root in roots) {
      for (final File file
          in root.listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final String source = file.readAsStringSync();
        if (!source.contains('findByVideoPath(')) continue;
        scanned++;
        final CompilationUnit unit = parseDartUnit(source);
        for (final MethodInvocation call in invocationsNamed(
          unit,
          'findByVideoPath',
        )) {
          final AstNode? loop = call.thisOrAncestorMatching(
            (AstNode n) =>
                n is FunctionBody ||
                n is ForStatement ||
                n is ForElement ||
                n is WhileStatement ||
                n is DoStatement,
          );
          if (loop != null && loop is! FunctionBody) {
            final int line = unit.lineInfo.getLocation(call.offset).lineNumber;
            offenders.add(
              '${p.relative(file.path, from: repoRoot).replaceAll(r'\', '/')}'
              ':$line',
            );
          }
        }
      }
    }
    // 定义所在的仓库文件至少要扫到，扫空说明根目录算错了。
    expect(scanned, greaterThanOrEqualTo(1));
    expect(
      offenders,
      isEmpty,
      reason: '循环里逐个 findByVideoPath 要改成先建一次 videoPathIndex() 再 find',
    );
  });
}
