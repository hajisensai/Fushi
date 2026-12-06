// tests-for-changes: fushi/lib/**
// BUG-4933：查词弹窗点 ✓ 选「覆盖这张」走 [BaseSourcePageState.onUpdateFromPopup]，
// 基类默认是空实现（不写卡、不报错）。漫画 / PDF / 音乐歌词页都覆写了制卡
// `onMineFromPopup`，却没覆写覆写入口，于是「覆盖」静默无效。
//
// 本守卫按目录枚举 lib/ 下所有 `extends BaseSourcePageState<` 的宿主（连同它的
// `part` 文件，以及它从自己目录树里 import 的 controller——拆上帝对象后制卡 / 覆写
// 由页面持有的 controller 执行）：只要宿主自己实现了制卡，就必须同时实现覆写，并且
// 覆写真的落到 `updateMinedNote`——新加的宿主漏接时这里先红。
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// 宿主主文件 + 它 `part` 进来的文件 + 它从自己目录树里 import 的文件（页面持有的
/// controller），掩掉注释后折叠空白。part / import 指令按语法树取（注释掉的指令不算）。
String _hostCorpus(File host) {
  final String source = host.readAsStringSync();
  final StringBuffer corpus = StringBuffer(compactCode(source));
  final CompilationUnit unit = parseString(
    content: source.replaceAll('\r\n', '\n'),
    throwIfDiagnostics: false,
  ).unit;
  final String hostDir = p.posix.normalize(
    p.relative(host.parent.path, from: 'lib').replaceAll(r'\', '/'),
  );
  const String fushiPackage = 'package:fushi/';
  for (final Directive d in unit.directives) {
    final String? uri = switch (d) {
      PartDirective(:final StringLiteral uri) => uri.stringValue,
      ImportDirective(:final StringLiteral uri) => uri.stringValue,
      _ => null,
    };
    if (uri == null) continue;
    if (d is PartDirective) {
      corpus.write(
        compactCode(File(p.join(host.parent.path, uri)).readAsStringSync()),
      );
    } else if (uri.startsWith(fushiPackage)) {
      final String rel = uri.substring(fushiPackage.length);
      if (!p.posix.isWithin(hostDir, rel)) continue;
      corpus.write(compactCode(File('lib/$rel').readAsStringSync()));
    }
  }
  return corpus.toString();
}

void main() {
  test(
    'every source page that mines from the popup also overwrites for real',
    () {
      final List<File> hosts = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .where(
            (File f) =>
                f.readAsStringSync().contains('extends BaseSourcePageState<'),
          )
          .toList();
      // 防目录枚举失效假绿：已知至少有 EPUB / 漫画 / PDF / 音乐歌词四个宿主。
      expect(hosts.length, greaterThanOrEqualTo(4));

      const String mineOverride =
          '@overrideFuture<MinePopupResult>onMineFromPopup(';
      const String updateOverride =
          '@overrideFuture<MinePopupResult>onUpdateFromPopup(';
      final List<String> offenders = <String>[];
      int miningHosts = 0;
      for (final File host in hosts) {
        final String corpus = _hostCorpus(host);
        if (!corpus.contains(mineOverride)) continue;
        miningHosts++;
        if (!corpus.contains(updateOverride) ||
            !corpus.contains('repo.updateMinedNote(')) {
          offenders.add(host.path);
        }
      }
      expect(miningHosts, greaterThanOrEqualTo(4));
      expect(
        offenders,
        isEmpty,
        reason:
            '这些宿主实现了 onMineFromPopup，却没把 onUpdateFromPopup 接到 '
            'repo.updateMinedNote：点 ✓「覆盖这张」会落到基类空实现，静默不写卡',
      );
    },
  );
}
