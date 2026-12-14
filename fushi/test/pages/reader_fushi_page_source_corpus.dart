// tests-for-changes: fushi/assets/reader_engine/**
// tests-for-changes: fushi/lib/src/pages/implementations/reader_fushi/**

import 'dart:io';

import '../helpers/part_corpus.dart';

/// TODO-589: `reader_fushi_page.dart` 正被分批拆成主壳 + `reader_fushi/*.part.dart`
/// 一组 part 文件（零行为重构）。原来逐文件硬编码读单文件的静态守卫，凡断言落在已搬出
/// 主壳的方法体里，必须改读这份「合并语料」：主壳 + 全部 part 文件按固定顺序拼接。
///
/// part 文件里的方法仍是 2 空格缩进的 `extension on _ReaderFushiPageState` 成员，主壳
/// 顶层 class / 常量 / 其它方法照搬不动，所以基于方法签名 / 字符串切片的守卫逻辑零改写，
/// 只把数据源从「单文件」换成「合并语料」。
///
/// **part 清单是从磁盘枚举出来的，不是手写常量**：清单一旦手写，新增/改名一个 part 就
/// 意味着它的内容不在语料里，而 90+ 个消费方里那些 `isNot(contains(...))` 的**负向**断言
/// 会因此「真空通过」——不是符号真的没了，是根本没读到那个文件。枚举 + 排序（确定性）
/// 让新 part 自动进语料，负向断言不可能因为漏登记而假绿。
const String _readerFushiShell =
    'lib/src/pages/implementations/reader_fushi_page.dart';
const String kReaderFushiPartDir = 'lib/src/pages/implementations/reader_fushi';

/// 主壳 + 磁盘上全部 `*.part.dart`（按路径排序，保证跨机器/跨次运行顺序确定）。
List<String> readerFushiPageFiles() =>
    partCorpusFiles(shell: _readerFushiShell, partDir: kReaderFushiPartDir);

/// G6：从阅读器 State 拆出的子域 controller（`reader_fushi/controllers/*.dart`，独立
/// 库、自带状态）。它们是这一页的组成部分，守卫在页语料里断言的判据 / 接线搬进去后
/// 仍要被读到——不进语料的话负向断言会真空通过。
const String kReaderFushiControllerDir =
    'lib/src/pages/implementations/reader_fushi/controllers';

/// 子域 controller 文件（磁盘枚举 + 排序，理由同 part 清单）。
List<String> readerFushiControllerFiles() {
  final Directory dir = Directory(kReaderFushiControllerDir);
  if (!dir.existsSync()) {
    throw StateError('$kReaderFushiControllerDir 不存在——controller 目录被搬走了');
  }
  final List<String> files =
      dir
          .listSync()
          .whereType<File>()
          .map((File f) => f.path.replaceAll(r'\', '/'))
          .where((String p) => p.endsWith('.dart'))
          .toList()
        ..sort();
  if (files.isEmpty) {
    throw StateError('$kReaderFushiControllerDir 下一个 controller 都没有');
  }
  return files;
}

/// 阅读器页注入正文文档的 JS 引擎源码目录（`assets/reader_engine/*.js`）。
const String kReaderEngineAssetDir = 'assets/reader_engine';

/// 引擎 JS 文件（磁盘枚举 + 排序，理由同 part 清单）。引擎以前是 webview.part.dart 里的
/// Dart 字符串，守卫在页语料里断言它的语句；搬成真源码文件后仍是这一页的一部分，不进语料
/// 的话那些负向断言会真空通过。
List<String> readerEngineAssetFiles() {
  final Directory dir = Directory(kReaderEngineAssetDir);
  if (!dir.existsSync()) {
    throw StateError('$kReaderEngineAssetDir 不存在——引擎源码目录被搬走了');
  }
  return dir
      .listSync()
      .whereType<File>()
      .map((File f) => f.path.replaceAll(r'\', '/'))
      .where((String p) => p.endsWith('.js'))
      .toList()
    ..sort();
}

/// 读「阅读器页合并语料」：主壳 + 全部 part 文件 + 子域 controller + 引擎 JS 文件拼成
/// 单个字符串，供静态守卫切片/断言。统一把 CRLF 归一成 LF，与逐文件守卫此前的隐式
/// 假设一致。
String readReaderPageSource() => readPartCorpus(<String>[
  ...readerFushiPageFiles(),
  ...readerFushiControllerFiles(),
  ...readerEngineAssetFiles(),
]);
