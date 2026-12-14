// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*
// 守卫：一个包的测试用哪个 runner 跑，全仓只有一条规则（按包的 pubspec，
// tool/test_flow/test_entry.dart），每个会起测试的入口都走它。
//
// 背景（2026-11-29）：CI 对所有包跑 `flutter test`，dist worker 按 pubspec 判，
// tool/heavy.dart 又按「import 闭包碰不碰 dart:ui」把 fushi/ 里的纯 Dart 测试改成
// `dart test`。`flutter test` 会加载 fushi/test/flutter_test_config.dart（装套件级
// 默认），`dart test` 不会，同一个测试文件于是在 CI 上带着套件级默认、在本机不带，
// 红了本机复现不出来（BUG-5621 返修两轮）。
//
// 纯 dart:io，不依赖 Flutter 运行时。
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/test_entry.dart';

/// 会起测试进程的入口：每个都必须经 [testCommandFor] 定 runner。
const Map<String, String> _entries = <String, String>{
  'tool/heavy.dart': '本机重活租约（代理与人直接敲的 flutter test / dart test）',
  'tool/pre_push_check.dart': '推送前检查与 PR 快门的 affected-tests',
  'tool/flutter_test_failures.dart': 'CI 的包循环、应用分片、server-gate',
};

void main() {
  final Directory repo = Directory.current.parent;
  String pubspecOf(String dir) =>
      File('${repo.path}/$dir/pubspec.yaml').readAsStringSync();

  test('规则：依赖 Flutter SDK 的包走 flutter test，纯 Dart 包走 dart test', () {
    expect(testRunnerOfPubspec(pubspecOf('fushi')), TestRunner.flutter);
    expect(
      testRunnerOfPubspec(pubspecOf('packages/fushi_engine')),
      TestRunner.dart,
    );
    expect(
      testRunnerOfPubspec(pubspecOf('packages/fushi_server')),
      TestRunner.dart,
    );
    expect(
      testRunnerOfPubspec('dependencies:\n  flutter:\n    sdk: flutter\n'),
      TestRunner.flutter,
    );
    // 环境约束里的 flutter: 版本不是对 SDK 的依赖。
    expect(
      testRunnerOfPubspec('environment:\n  sdk: ^3.9.0\n  flutter: ">=3.0"\n'),
      TestRunner.dart,
    );
    expect(testRunnerOfDir('${repo.path}/docs'), isNull);
  });

  group('命令按包的 runner 改写或拒绝', () {
    final String app = '${repo.path}/fushi';
    final String engine = '${repo.path}/packages/fushi_engine';

    test('入口本来就对：原样返回（同一个列表）', () {
      final List<String> flutter = <String>['flutter', 'test', 'a_test.dart'];
      expect(identical(testCommandFor(app, flutter), flutter), isTrue);
      final List<String> dart = <String>['dart', 'test', 'a_test.dart'];
      expect(identical(testCommandFor(engine, dart), dart), isTrue);
    });

    test('纯 Dart 包里的 flutter test 改成同文件同参数的 dart test', () {
      expect(
        testCommandFor(engine, <String>[
          '/sdk/bin/flutter.bat',
          'test',
          '--no-pub',
          '--reporter',
          'json',
          '--concurrency=4',
          'test/a_test.dart',
        ]),
        <String>[
          '/sdk/bin/dart.bat',
          'test',
          '--reporter',
          'json',
          '--concurrency=4',
          'test/a_test.dart',
        ],
      );
    });

    test('纯 Dart 包里带 flutter 专有参数：拒绝，不换入口硬跑', () {
      expect(
        () => testCommandFor(engine, <String>[
          'flutter',
          'test',
          '--dart-define=A=1',
          'test/a_test.dart',
        ]),
        throwsA(
          isA<TestEntryMismatch>().having(
            (TestEntryMismatch e) => e.message,
            'message',
            contains('pure Dart package'),
          ),
        ),
      );
    });

    test('Flutter 包里的 dart test：拒绝（它不加载 flutter_test_config.dart）', () {
      expect(
        () => testCommandFor(app, <String>[
          'dart',
          'test',
          'test/tools/a_test.dart',
        ]),
        throwsA(
          isA<TestEntryMismatch>().having(
            (TestEntryMismatch e) => e.message,
            'message',
            allOf(
              contains('flutter_test_config.dart'),
              contains('flutter test test/tools/a_test.dart'),
            ),
          ),
        ),
      );
    });

    test('不是测试命令、或不在包目录里：原样', () {
      final List<String> analyze = <String>['dart', 'analyze'];
      expect(identical(testCommandFor(app, analyze), analyze), isTrue);
      final List<String> elsewhere = <String>['dart', 'test'];
      expect(
        identical(testCommandFor('${repo.path}/docs', elsewhere), elsewhere),
        isTrue,
      );
    });
  });

  test('每个起测试的入口都经 testCommandFor 定 runner', () {
    for (final MapEntry<String, String> e in _entries.entries) {
      final String source = File(
        '${repo.path}/fushi/${e.key}',
      ).readAsStringSync();
      expect(
        source,
        contains('testCommandFor('),
        reason: '${e.key}（${e.value}）自己决定了用哪个 runner：入口又分叉了',
      );
    }
    // 按 import 闭包改入口的那条路已删：heavy.dart 不再看闭包碰不碰 dart:ui。
    final String heavy = File(
      '${repo.path}/fushi/tool/heavy.dart',
    ).readAsStringSync();
    expect(heavy, isNot(contains('needsFlutter')));
  });

  test('dist worker 的 bash 版规则与 Dart 版同形', () {
    final String worker = File(
      '${repo.path}/fushi/tool/dist_test/worker_run.sh',
    ).readAsStringSync();
    expect(
      worker,
      contains(
        r"grep -Eq '^[[:space:]]+sdk:[[:space:]]*flutter[[:space:]]*$' pubspec.yaml ||",
      ),
    );
    expect(worker, contains('runner=dart'));
  });

  // dart test 不认 flutter_test_config.dart：纯 Dart 包里放一个，等于写了一份
  // 永远不生效的套件级默认。
  test('走 dart test 的包不带 flutter_test_config.dart；走 flutter test 的入口只有一种', () {
    final List<String> packages = <String>[
      'fushi',
      for (final Directory d in Directory(
        '${repo.path}/packages',
      ).listSync().whereType<Directory>())
        if (File('${d.path}/pubspec.yaml').existsSync())
          'packages/${d.uri.pathSegments.lastWhere((String s) => s.isNotEmpty)}',
    ];
    expect(packages.length, greaterThan(20), reason: '包的枚举塌了');
    int pure = 0;
    for (final String package in packages) {
      if (testRunnerOfPubspec(pubspecOf(package)) != TestRunner.dart) continue;
      pure++;
      final Directory tests = Directory('${repo.path}/$package/test');
      if (!tests.existsSync()) continue;
      final List<String> configs = <String>[
        for (final File f in tests.listSync(recursive: true).whereType<File>())
          if (f.uri.pathSegments.last == 'flutter_test_config.dart') f.path,
      ];
      expect(
        configs,
        isEmpty,
        reason: '$package 是纯 Dart 包（dart test），这份套件级配置不会被加载',
      );
    }
    expect(pure, greaterThan(5), reason: '纯 Dart 包的枚举塌了');
  });
}
