import 'package:fushi_lints/src/ledger/tree_bytes_via_storage_walk.dart';
import 'package:fushi_lints/src/rules/tree_bytes_via_storage_walk.dart';
import 'package:test/test.dart' show expect, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<TreeBytesWalkTest>(
    TreeBytesWalkTest.new,
    <String, RuleCase<TreeBytesWalkTest>>{
      'plusEquals_lengthSync_reported': (TreeBytesWalkTest t) async {
        const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}
''';
        await t.assertWalkReported(src, 'listSync');
      },
      'fold_reported': (TreeBytesWalkTest t) async {
        const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) => d
    .listSync(recursive: true)
    .whereType<File>()
    .fold<int>(0, (int s, File f) => s + f.lengthSync());
''';
        await t.assertWalkReported(src, 'listSync');
      },
      'mapClosure_reported': (TreeBytesWalkTest t) async {
        const String src = '''
import 'dart:io';

import 'io_mock.dart';

Iterable<int> sizes(Directory d) => d
    .listSync(recursive: true)
    .whereType<File>()
    .map((File f) => f.lengthSync());
''';
        await t.assertWalkReported(src, 'listSync');
      },
      'asyncStatSize_inMethod_reported': (TreeBytesWalkTest t) async {
        const String src = '''
import 'dart:io';

import 'io_mock.dart';

class Sizer {
  Future<num> bytes(Directory d) async {
    num total = 0;
    await for (final FileSystemEntity e in d.list(recursive: true)) {
      total += (await e.stat()).size;
    }
    return total;
  }
}
''';
        await t.assertWalkReported(src, 'list');
      },
      'statSyncSize_inClosure_reported': (TreeBytesWalkTest t) async {
        const String src = '''
import 'dart:io';

import 'io_mock.dart';

final num Function(Directory) bytes = (Directory d) {
  num sum = 0;
  d.listSync(recursive: true).forEach((FileSystemEntity e) {
    sum = sum + e.statSync().size;
  });
  return sum;
};
''';
        await t.assertWalkReported(src, 'listSync');
      },
      'recursiveCopy_clean': (TreeBytesWalkTest t) async {
        await t.assertWalkClean('''
import 'dart:io';

import 'io_mock.dart';

void copy(Directory d, int max) {
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File && e.lengthSync() > max) continue;
  }
}
''');
      },
      'nonRecursive_clean': (TreeBytesWalkTest t) async {
        await t.assertWalkClean('''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: false)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}
''');
      },
      'listAndSumInDifferentDeclarations_clean': (TreeBytesWalkTest t) async {
        await t.assertWalkClean('''
import 'dart:io';

import 'io_mock.dart';

List<FileSystemEntity> all(Directory d) => d.listSync(recursive: true);
int sum(List<File> files) {
  int total = 0;
  for (final File f in files) {
    total += f.lengthSync();
  }
  return total;
}
''');
      },
      'otherTypes_clean': (TreeBytesWalkTest t) async {
        await t.assertWalkClean('''
class Box {
  List<Box> listSync({bool recursive = false}) => <Box>[];
  int lengthSync() => 0;
}

int f(Box b) {
  int total = 0;
  for (final Box e in b.listSync(recursive: true)) {
    total += e.lengthSync();
  }
  return total;
}
''');
      },
      'walkEntry_uncounted': (TreeBytesWalkTest t) async {
        await t.assertWalkCleanInEngineFile(
          'lib/storage/storage_tree_walk.dart',
        );
      },
      'allowance_exact_clean': (TreeBytesWalkTest t) async {
        await t.assertWalkCleanInEngineFile(
          'lib/media/manga/manga_archive_importer.dart',
        );
      },
    },
  );
  test('入口文件只在账里登记一处、不带豁免额度', () {
    expect(
      TreeBytesWalks.ledger.uncounted[TreeBytesWalks.sizedWalkKind],
      <String>[TreeBytesWalks.walkEntry],
    );
    expect(
      TreeBytesWalks.exemptions.any((a) => a.path == TreeBytesWalks.walkEntry),
      false,
    );
  });
  defineRuleTests<TreeBytesWalkStaleTest>(
    TreeBytesWalkStaleTest.new,
    <String, RuleCase<TreeBytesWalkStaleTest>>{
      'allowance_unused_isStale': (TreeBytesWalkStaleTest t) async {
        final String path = t.writePackageFile(
          'lib/media/manga/manga_archive_importer.dart',
          'void f() {}\n',
        );
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
      'allowance_exceeded_reportsAll': (TreeBytesWalkStaleTest t) async {
        const String src = '''
import 'dart:io';

import 'io_mock.dart';

int a(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}

int b(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}
''';
        final String path = t.writePackageFile(
          'lib/media/manga/manga_archive_importer.dart',
          src,
        );
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'listSync'),
          t.lintAt(src, 'listSync', occurrence: 1),
        ]);
      },
    },
  );
}

/// mock SDK 的 dart:io 没有 list / length 这些成员：测试源码经这几个扩展补上（规则解析
/// 不到 `dart:io` 自己的成员时按接收者的静态类型认，与真实 SDK 上两条路都通）。
const String _ioMock = '''
import 'dart:io';

extension DirectoryListing on Directory {
  List<FileSystemEntity> listSync({bool recursive = false}) => const [];
  Stream<FileSystemEntity> list({bool recursive = false}) =>
      const Stream<FileSystemEntity>.empty();
}

extension FileLength on File {
  int lengthSync() => 0;
  Future<int> length() async => 0;
}
''';

const String _sizedWalk = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}
''';

class TreeBytesWalkTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = TreeBytesViaStorageWalk();
    super.setUp();
    writePackageFile('lib/src/io_mock.dart', _ioMock);
  }

  Future<void> assertWalkReported(String src, String needle) async {
    final String path = writePackageFile('lib/src/a.dart', src);
    await assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
      lintAt(src, needle),
    ]);
  }

  Future<void> assertWalkClean(String src) async {
    final String path = writePackageFile('lib/src/a.dart', src);
    await assertNoDiagnosticsInFile(path);
  }

  /// 在 fushi_engine 包里 [inPackage] 这个位置放一份占用遍历：只有入口与登记了一处的
  /// 文件不报。
  Future<void> assertWalkCleanInEngineFile(String inPackage) async {
    final TreeBytesWalkStaleTest engine = TreeBytesWalkStaleTest()..setUp();
    try {
      final String path = engine.writePackageFile(inPackage, _sizedWalk);
      await engine.assertNoDiagnosticsInFile(path);
    } finally {
      await engine.tearDown();
    }
  }
}

/// 测试包放在 `packages/fushi_engine`：入口文件与豁免都在这个包里。
class TreeBytesWalkStaleTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_engine';

  @override
  void setUp() {
    rule = TreeBytesViaStorageWalk();
    super.setUp();
    // 源码按相对路径 import 它：两个用到的目录各放一份。
    writePackageFile('lib/storage/io_mock.dart', _ioMock);
    writePackageFile('lib/media/manga/io_mock.dart', _ioMock);
  }
}
