// 重新生成目录季号判定矩阵的对照表 `scrape_season_matrix_baseline.dart`。
//
//   cd packages/fushi_engine
//   dart run tool/season_matrix.dart            # 两张表都重跑
//   dart run tool/season_matrix.dart --current  # 只重跑当前工作树那张
//
// 基线 = 拆分决策模块那一版（[baselineCommit]）的 `lib` 配**当前**的测试，在系统临时目录里跑，
// 不动工作树；未解决清单 = 当前工作树。两边都让测试只记结果、不判对错
// （`SEASON_MATRIX_DUMP`），再由这里写成表。
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:path/path.dart' as p;

const String baselineCommit = 'fb652ba67c1';
const String testFile =
    'test/media/video/metadata/scrape_matching_contrast_test.dart';
const String tableFile =
    'test/media/video/metadata/scrape_season_matrix_baseline.dart';

/// 换成旧版 `lib` 的包；其余依赖用当前工作树的。
const List<String> swappedPackages = <String>['fushi_engine', 'fushi_core'];

Future<void> main(List<String> args) async {
  final Directory engine = Directory.current;
  final Directory repo = engine.parent.parent;
  if (!File(p.join(engine.path, tableFile)).existsSync()) {
    stderr.writeln('请在 packages/fushi_engine 下运行');
    exitCode = 64;
    return;
  }
  final Directory work = await Directory.systemTemp.createTemp(
    'season-matrix-',
  );
  try {
    final File table = File(p.join(engine.path, tableFile));
    final Map<String, ({String right, bool noted})> current = await _run(
      engine: engine.path,
      dump: p.join(work.path, 'current.txt'),
    );
    final Map<String, String> baseline = args.contains('--current')
        ? _readBaseline(table)
        : await _runBaseline(repo, engine, work);
    table.writeAsStringSync(_render(baseline, current));
    stdout.writeln(
      '${table.path}：基线 ${baseline.length} 格，当前 ${current.length} 格',
    );
  } finally {
    await work.delete(recursive: true);
  }
}

Future<Map<String, String>> _runBaseline(
  Directory repo,
  Directory engine,
  Directory work,
) async {
  final String export = p.join(work.path, 'baseline');
  Directory(export).createSync();
  final String tar = p.join(work.path, 'baseline.tar');
  final ProcessResult top = Process.runSync('git', const <String>[
    'rev-parse',
    '--show-toplevel',
  ], workingDirectory: engine.path);
  _check('git rev-parse', top);
  _check(
    'git archive',
    Process.runSync('git', <String>[
      'archive',
      '--format=tar',
      '--output=$tar',
      baselineCommit,
      for (final String name in swappedPackages) ...<String>[
        'packages/$name/lib',
        'packages/$name/pubspec.yaml',
      ],
    ], workingDirectory: (top.stdout as String).trim()),
  );
  // 相对路径：GNU tar 把 `C:` 当成远端主机名。
  _check(
    'tar',
    Process.runSync('tar', <String>[
      '-xf',
      '../baseline.tar',
    ], workingDirectory: export),
  );
  final String oldEngine = p.join(export, 'packages', 'fushi_engine');
  final Directory tests = Directory(p.join(engine.path, p.dirname(testFile)));
  final Directory copied = Directory(p.join(oldEngine, p.dirname(testFile)))
    ..createSync(recursive: true);
  for (final File file in tests.listSync().whereType<File>()) {
    if (p.basename(file.path).startsWith('scrape_')) {
      file.copySync(p.join(copied.path, p.basename(file.path)));
    }
  }
  final File source = File(
    p.join(repo.path, '.dart_tool', 'package_config.json'),
  );
  final Map<String, Object?> config =
      jsonDecode(source.readAsStringSync()) as Map<String, Object?>;
  for (final Object? entry in config['packages']! as List<Object?>) {
    final Map<String, Object?> package = entry! as Map<String, Object?>;
    package['rootUri'] = swappedPackages.contains(package['name'])
        ? p
              .toUri(p.join(export, 'packages', package['name']! as String))
              .toString()
        : source.uri.resolve(package['rootUri']! as String).toString();
  }
  final File patched = File(
    p.join(oldEngine, '.dart_tool', 'package_config.json'),
  )..createSync(recursive: true);
  patched.writeAsStringSync(jsonEncode(config));
  // `dart test` 自己会写这份表；这里绕开了它（它要先解析依赖），指到工作树已经下好的那份。
  final String sqlite =
      Directory(p.join(repo.path, '.dart_tool', 'hooks_runner'))
          .listSync(recursive: true)
          .whereType<File>()
          .map((File file) => file.path)
          .firstWhere(
            (String path) => p.basename(path) == Abi.current().sqliteName,
          );
  File(p.join(oldEngine, '.dart_tool', 'native_assets.yaml')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'format-version': <int>[1, 0, 0],
      'native-assets': <String, Object?>{
        '${Abi.current()}': <String, Object?>{
          'package:sqlite3/src/ffi/libsqlite3.g.dart': <String>[
            'absolute',
            sqlite,
          ],
        },
      },
    }),
  );
  final Map<String, ({String right, bool noted})> cells = await _run(
    engine: oldEngine,
    config: patched.path,
    dump: p.join(work.path, 'baseline.txt'),
  );
  return <String, String>{
    for (final MapEntry<String, ({String right, bool noted})> cell
        in cells.entries)
      cell.key: cell.value.right,
  };
}

extension on Abi {
  String get sqliteName => switch (toString().split('_').first) {
    'windows' => 'sqlite3.dll',
    'macos' => 'libsqlite3.dylib',
    _ => 'libsqlite3.so',
  };
}

/// 在 [engine] 里只记结果跑一遍矩阵。[config] 给出时绕开 `dart test`、按这份包表直接起测试器。
Future<Map<String, ({String right, bool noted})>> _run({
  required String engine,
  required String dump,
  String? config,
}) async {
  final List<String> runner = switch (config) {
    null => <String>['test'],
    final String config => <String>[
      '--packages=$config',
      p.join(_packageRoot(config, 'test'), 'bin', 'test.dart'),
    ],
  };
  final Process process = await Process.start(
    Platform.resolvedExecutable,
    <String>[
      ...runner,
      testFile,
      '--name',
      'matrix：',
      '--concurrency=1',
      // 只记结果、不判对错：机器忙时慢几十秒不该让整张表作废。
      '--timeout=none',
      '--reporter=failures-only',
    ],
    workingDirectory: engine,
    environment: <String, String>{'SEASON_MATRIX_DUMP': dump},
    mode: ProcessStartMode.inheritStdio,
  );
  final int code = await process.exitCode;
  if (code != 0) throw StateError('矩阵没跑完（退出码 $code）：$engine');
  return <String, ({String right, bool noted})>{
    for (final String line in File(dump).readAsLinesSync())
      if (line.split('\t') case [
        final String key,
        final String right,
        final String noted,
        ...,
      ])
        key: (right: right, noted: noted == 'true'),
  };
}

String _packageRoot(String config, String name) {
  final Map<String, Object?> json =
      jsonDecode(File(config).readAsStringSync()) as Map<String, Object?>;
  final Map<String, Object?> package = (json['packages']! as List<Object?>)
      .cast<Map<String, Object?>>()
      .firstWhere((Map<String, Object?> it) => it['name'] == name);
  return File(config).uri.resolve(package['rootUri']! as String).toFilePath();
}

void _check(String step, ProcessResult result) {
  if (result.exitCode != 0) throw StateError('$step 失败：${result.stderr}');
}

Map<String, String> _readBaseline(File table) => <String, String>{
  for (final Match cell in RegExp(
    r"^  '(.+)': '([01]+)',$",
    multiLine: true,
  ).allMatches(table.readAsStringSync()))
    cell.group(1)!: cell.group(2)!,
};

String _render(
  Map<String, String> baseline,
  Map<String, ({String right, bool noted})> current,
) {
  final StringBuffer out = StringBuffer()
    ..writeln('// 由 `dart run tool/season_matrix.dart` 生成，不手改。')
    ..writeln()
    ..writeln('/// $baselineCommit（#5757）上每一格各文件是否绑对（1 / 0），绑对的不许变差。')
    ..writeln(
      'const Map<String, String> seasonMatrixBaseline = <String, String>{',
    );
  baseline.forEach((String key, String right) {
    out.writeln("  '$key': '$right',");
  });
  out
    ..writeln('};')
    ..writeln()
    ..writeln('/// 现在仍有文件没绑对、只发了说明的格子。名字与已有数据都分不出对错，不是通过。')
    ..writeln('const Set<String> seasonMatrixUnresolved = <String>{');
  current.forEach((String key, ({String right, bool noted}) cell) {
    if (cell.right.contains('0')) out.writeln("  '$key',");
  });
  out.writeln('};');
  return out.toString();
}
