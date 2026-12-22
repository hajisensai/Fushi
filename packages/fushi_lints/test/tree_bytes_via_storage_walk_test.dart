import 'package:fushi_lints/src/ledger/tree_bytes_via_storage_walk.dart';
import 'package:fushi_lints/src/rules/tree_bytes_via_storage_walk.dart';
import 'package:test/test.dart' show expect, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<TreeBytesWalkTest>(TreeBytesWalkTest.new, <
    String,
    RuleCase<TreeBytesWalkTest>
  >{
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
    // 复审变异 M0：平铺列举（不带 recursive:）+ 累加，TtsAudioCache.sizeBytes 原来的写法。
    'flatList_awaitLength_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

Future<int> bytes(Directory d) async {
  int total = 0;
  await for (final FileSystemEntity e in d.list()) {
    if (e is File) total += await e.length();
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'list');
    },
    'recursiveFalse_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: false)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 复审变异 M1：手写递归，listSync() 不带 recursive、遇到子目录递归调自己。
    'handRolledRecursion_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int walk(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync()) {
    if (e is Directory) {
      total += walk(e);
    } else if (e is File) {
      total += e.lengthSync();
    }
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 复审变异 M2：读文件大小放在同一个库的另一个声明里。
    'sizeHelperInAnotherDeclaration_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int _sizeOf(FileSystemEntity e) => e is File ? e.lengthSync() : 0;

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    total += _sizeOf(e);
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    'asyncSizeHelperMethod_byPath_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

class Sizer {
  Future<int> _length(String path) async => File(path).length();

  Future<int> bytes(Directory d) async {
    int total = 0;
    await for (final FileSystemEntity e in d.list()) {
      total += await _length(e.path);
    }
    return total;
  }
}
''';
      await t.assertWalkReported(src, 'list');
    },
    'listingHelper_statVariable_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

List<FileSystemEntity> _entries(Directory d) => d.listSync();

int bytes(Directory d) {
  int total = 0;
  final List<FileSystemEntity> all = _entries(d);
  for (final FileSystemEntity e in all) {
    final stat = e.statSync();
    final int size = stat.size;
    total += size;
  }
  return total;
}
''';
      await t.assertWalkReported(src, '_entries', occurrence: 1);
    },
    'newFileFromEntityPath_fold_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) => d
    .listSync()
    .map((FileSystemEntity e) => File(e.path))
    .fold<int>(0, (int s, File f) => s + f.lengthSync());
''';
      await t.assertWalkReported(src, 'listSync');
    },
    'sizesNotFromListing_clean': (TreeBytesWalkTest t) async {
      await t.assertWalkClean('''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d, List<File> parts) {
  d.listSync();
  int total = 0;
  for (final File f in parts) {
    total += f.lengthSync();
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
    // 复审变异 M3：大小作为 collection-for 的元素流进列表字面量，再对列表 fold。
    'collectionForLiteral_fold_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) => <int>[
  for (final FileSystemEntity e in d.listSync(recursive: true))
    if (e is File) e.lengthSync(),
].fold(0, (int a, int b) => a + b);
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 复审变异 M4：大小经 add 写进局部列表，再 reduce。
    'addThenReduce_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  final List<int> sizes = <int>[];
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) sizes.add(e.lengthSync());
  }
  return sizes.reduce((int a, int b) => a + b);
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：异步大小的 Future 列表经 Future.wait 变成大小列表，再手写循环累加。
    'futureWait_thenLoop_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

Future<int> bytes(Directory d) async {
  final List<int> sizes = await Future.wait(<Future<int>>[
    for (final FileSystemEntity e in d.listSync())
      if (e is File) e.length(),
  ]);
  int total = 0;
  for (final int s in sizes) {
    total += s;
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // wave1f 复审 (a)：实体经 add 收进列表，再遍历列表累加——「实体的集合」与「大小的
    // 集合」走同一套构造 / 取元素规则。
    'entitiesAdded_thenLoop_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  final List<File> files = <File>[];
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) files.add(e);
  }
  int total = 0;
  for (final File f in files) {
    total += f.lengthSync();
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // wave1f 复审 (b)：实体经 collection-for 进列表字面量，再 fold。
    'entityCollectionFor_fold_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) => <File>[
  for (final FileSystemEntity e in d.listSync(recursive: true))
    if (e is File) e,
].fold(0, (int s, File f) => s + f.lengthSync());
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // wave1f 复审 (c)：FileStat 经 Future.wait 收进列表，再遍历累加 size。
    'statsFutureWait_thenLoop_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

Future<num> bytes(Directory d) async {
  final List<FileSystemEntity> es = d.listSync();
  final stats = await Future.wait(es.map((FileSystemEntity e) => e.stat()));
  num total = 0;
  for (final s in stats) {
    total += s.size;
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：FileStat 经下标写进 map，再在 values 上的闭包里累加。
    'statsIndexWrite_valuesForEach_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

num bytes(Directory d) {
  final Map<String, Object> stats = <String, Object>{};
  for (final FileSystemEntity e in d.listSync()) {
    stats[e.path] = e.statSync();
  }
  num total = 0;
  stats.values.forEach((dynamic s) {
    total = total + s.size;
  });
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：实体经 List.of 拷贝、按下标取出再累加。
    'entitiesListOf_index_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  final List<FileSystemEntity> all = List.of(d.listSync());
  int total = 0;
  for (int i = 0; i < all.length; i++) {
    final FileSystemEntity e = all[i];
    if (e is File) total += e.lengthSync();
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：FileStat 经级联 add 进列表，取 first 的 size 累加进字段。
    'statsCascadeAdd_first_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

class Sizer {
  num total = 0;

  void scan(Directory d) {
    for (final FileSystemEntity e in d.listSync()) {
      final List<Object> one = <Object>[]..add(e.statSync());
      total += (one.first as dynamic).size;
    }
  }
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：实体收进集合后经展开进另一个字面量，在闭包形参上 reduce 大小。
    'entitiesSpread_mapReduce_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  final List<File> files = d.listSync().whereType<File>().toList();
  final List<File> copy = <File>[...files];
  return copy
      .map((File f) => f.lengthSync())
      .reduce((int a, int b) => a + b);
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 反例：实体收进集合后只数个数、比单个文件大小，不求和。
    'entitiesCollected_countOnly_clean': (TreeBytesWalkTest t) async {
      await t.assertWalkClean('''
import 'dart:io';

import 'io_mock.dart';

int bigFiles(Directory d, int max) {
  final List<File> files = <File>[];
  for (final FileSystemEntity e in d.listSync()) {
    if (e is File) files.add(e);
  }
  int count = 0;
  for (final File f in files) {
    if (f.lengthSync() > max) count++;
  }
  return count + files.length;
}
''');
    },
    // 自拟同类变体：大小经字段跨声明流转——一个方法写进字段，另一个按下标循环累加。
    'fieldAcrossDeclarations_indexLoop_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

class Sizer {
  final List<int> _sizes = <int>[];

  void scan(Directory d) {
    for (final FileSystemEntity e in d.listSync()) {
      if (e is File) _sizes.add(e.lengthSync());
    }
  }

  int get total {
    int sum = 0;
    for (int i = 0; i < _sizes.length; i++) {
      sum += _sizes[i];
    }
    return sum;
  }
}
''';
      await t.assertWalkReported(src, '_sizes[i]');
    },
    // 自拟同类变体：大小作为 map 字面量的值，再对 values 归约。
    'mapLiteralValues_reduce_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) => <String, int>{
  for (final FileSystemEntity e in d.listSync())
    if (e is File) e.path: e.lengthSync(),
}.values.reduce((int a, int b) => a + b);
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：sync* 生成器把大小 yield 给看不见的调用方。
    'syncStarYield_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

Iterable<int> sizes(Directory d) sync* {
  for (final FileSystemEntity e in d.listSync()) {
    if (e is File) yield e.lengthSync();
  }
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：fold 的合并函数是同单元函数的引用。
    'foldWithTearOff_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int _add(int a, int b) => a + b;

int bytes(Directory d) => d
    .listSync()
    .whereType<File>()
    .map((File f) => f.lengthSync())
    .fold(0, _add);
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：大小集合交给一个累加形参的同单元 helper。
    'handOffToSummingHelper_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int _sum(List<int> xs) {
  int t = 0;
  for (final int x in xs) {
    t += x;
  }
  return t;
}

int bytes(Directory d) => _sum(<int>[
  for (final FileSystemEntity e in d.listSync())
    if (e is File) e.lengthSync(),
]);
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：级联 addAll 写进大小，再用 sum 扩展归约。
    'cascadeAddAll_sumExtension_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

extension on Iterable<int> {
  int get sum => fold(0, (int a, int b) => a + b);
}

int bytes(Directory d) {
  final List<int> sizes = <int>[]
    ..addAll(d.listSync().whereType<File>().map((File f) => f.statSync().size));
  return sizes.sum;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 私有 helper 的返回值只在本库里用：按调用方的数据流判。调用方求和就报在调用方。
    'privateHelperSummedByCaller_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

List<int> _sizes(Directory d) => <int>[
  for (final FileSystemEntity e in d.listSync())
    if (e is File) e.lengthSync(),
];

int bytes(Directory d) {
  int total = 0;
  for (final int s in _sizes(d)) {
    total += s;
  }
  return total;
}
''';
      await t.assertWalkReported(src, '_sizes', occurrence: 1);
    },
    // 同上，调用方只按大小查重（媒体去重的写法）、不求和：不报。
    'privateSizeIndex_notSummed_clean': (TreeBytesWalkTest t) async {
      await t.assertWalkClean('''
import 'dart:io';

import 'io_mock.dart';

Map<String, int> _sizes(Directory d) => <String, int>{
  for (final FileSystemEntity e in d.listSync())
    if (e is File) e.path: e.lengthSync(),
};

bool hasSameSize(Directory d, int n) => _sizes(d).containsValue(n);
''');
    },
    'largestFileAndCount_clean': (TreeBytesWalkTest t) async {
      await t.assertWalkClean('''
import 'dart:io';
import 'dart:math';

import 'io_mock.dart';

int largest(Directory d) {
  final List<int> sizes = <int>[
    for (final FileSystemEntity e in d.listSync())
      if (e is File) e.lengthSync(),
  ];
  return sizes.isEmpty ? 0 : sizes.reduce(max) + sizes.length;
}
''');
    },
    'sharedTreeListing_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'package:fushi_core/storage/long_path_tree.dart';

import 'io_mock.dart';

int bytes(String d) {
  int total = 0;
  for (final FileSystemEntity e in listTreeSync(d)) {
    if (e is File) total += e.lengthSync();
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listTreeSync');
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
    // wave1g 复审 (a)：if-case 的模式绑定把实体交给模式变量。
    'ifCaseBinding_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e case final File f) total += f.lengthSync();
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // wave1g 复审 (b)：大小在 switch 表达式的分支里，整个 switch 表达式作 `+=` 的操作数。
    'switchExpressionArm_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    total += switch (e) {
      File() => e.lengthSync(),
      _ => 0,
    };
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // wave1g 复审 (c)：逐项明细收进 record 列表，再按字段求总数。
    'recordRows_foldField_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  final List<(String, int)> rows = <(String, int)>[];
  for (final FileSystemEntity e in d.listSync(recursive: true)) {
    if (e is File) rows.add((e.path, e.lengthSync()));
  }
  return rows.fold(0, (int s, (String, int) r) => s + r.\$2);
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：switch 语句的 case 模式绑定。
    'switchStatementCaseBinding_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync()) {
    switch (e) {
      case File f:
        total += f.lengthSync();
      default:
        break;
    }
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：带命名字段的 record 收进列表，for-in 的 record 模式按名字解构。
    'namedRecord_forInPattern_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  final List<({String path, int bytes})> rows = <({String path, int bytes})>[
    for (final File f in d.listSync().whereType<File>())
      (path: f.path, bytes: f.lengthSync()),
  ];
  int total = 0;
  for (final (:String path, :int bytes) in rows) {
    if (path.isNotEmpty) total += bytes;
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：模式变量声明按位置解构 record。
    'patternVariableDeclaration_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  for (final File f in d.listSync().whereType<File>()) {
    final (String _, int n) = (f.path, f.lengthSync());
    total += n;
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：对象模式的字段按读成员取回构造函数存进字段的大小。
    'objectPatternField_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

class Entry {
  Entry(this.bytes);
  final int bytes;
}

int bytes(Directory d) {
  int total = 0;
  for (final FileSystemEntity e in d.listSync()) {
    final Object row = e is File ? Entry(e.lengthSync()) : e;
    if (row case Entry(:final int bytes)) total += bytes;
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：`??` 在变量初始化里（透明表达式只有一份名单，求值与归约都经它）。
    'nullCoalescingInitializer_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d, Map<String, int> cache) {
  int total = 0;
  for (final File f in d.listSync().whereType<File>()) {
    final int n = cache[f.path] ?? f.lengthSync();
    total += n;
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：大小经同单元构造函数的字段形参进字段，再在元素回调里按字段累加。
    'constructorFieldFormal_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

class Row {
  Row(this.bytes);
  final int bytes;
}

int bytes(Directory d) {
  final List<Row> rows = <Row>[
    for (final File f in d.listSync().whereType<File>()) Row(f.lengthSync()),
  ];
  return rows.fold(0, (int s, Row r) => s + r.bytes);
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：factory 体把实体的大小交给私有构造函数的初始化列表。
    'factoryInitializerList_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

class Row {
  Row._(int n) : bytes = n;
  factory Row.of(File f) => Row._(f.lengthSync());
  final int bytes;
}

int bytes(Directory d) {
  int total = 0;
  for (final File f in d.listSync().whereType<File>()) {
    total += Row.of(f).bytes;
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 自拟同类变体：局部函数捕获外层累加器，大小经实参进它的形参。
    'localFunctionCapture_reported': (TreeBytesWalkTest t) async {
      const String src = '''
import 'dart:io';

import 'io_mock.dart';

int bytes(Directory d) {
  int total = 0;
  void add(int n) {
    total += n;
  }

  for (final File f in d.listSync().whereType<File>()) {
    add(f.lengthSync());
  }
  return total;
}
''';
      await t.assertWalkReported(src, 'listSync');
    },
    // 反例：record 明细只取路径、switch 表达式只分类不求大小：不报。
    'recordAndSwitch_noSizeSum_clean': (TreeBytesWalkTest t) async {
      await t.assertWalkClean('''
import 'dart:io';

import 'io_mock.dart';

int count(Directory d, int max) {
  final List<(String, int)> rows = <(String, int)>[
    for (final File f in d.listSync().whereType<File>())
      (f.path, f.lengthSync()),
  ];
  int n = 0;
  for (final (String path, int size) in rows) {
    n += switch (path) {
      _ when size > max => 1,
      _ => 0,
    };
  }
  return n + rows.map(((String, int) r) => r.\$1).length;
}
''');
    },
    'walkEntry_uncounted': (TreeBytesWalkTest t) async {
      await t.assertWalkCleanInEngineFile('lib/storage/storage_tree_walk.dart');
    },
    'allowance_exact_clean': (TreeBytesWalkTest t) async {
      await t.assertWalkCleanInEngineFile(
        'lib/media/manga/manga_archive_importer.dart',
      );
    },
  });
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

extension EntityPath on FileSystemEntity {
  String get path => '';
}

extension FileLength on File {
  int lengthSync() => 0;
  Future<int> length() async => 0;
}

// mock SDK 的 Iterable 没有 reduce。
extension IterableReduce<T> on Iterable<T> {
  T reduce(T Function(T a, T b) combine) => throw 0;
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
    newPackage('fushi_core').addFile('lib/storage/long_path_tree.dart', '''
import 'dart:io';

List<FileSystemEntity> listTreeSync(String root) => <FileSystemEntity>[];
Stream<FileSystemEntity> listTree(String root) => const Stream.empty();
''');
    super.setUp();
    writePackageFile('lib/src/io_mock.dart', _ioMock);
  }

  Future<void> assertWalkReported(
    String src,
    String needle, {
    int occurrence = 0,
  }) async {
    final String path = writePackageFile('lib/src/a.dart', src);
    await assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
      lintAt(src, needle, occurrence: occurrence),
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
