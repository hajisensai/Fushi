// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
// （列 packages/ 这一层找包、再递归列各包的 lib/；包的增删改变扫描根，所以带 packages/*/*。）
import 'dart:io';

import 'source_corpus.dart';

/// 产品代码的源码根（工作目录是 `fushi/`）：app 的 `lib` 与 `../packages/<包>/lib`。
///
/// 只列 `packages/` 这一层、再交给调用方递归各包的 `lib/`，不递归整个 `packages/` 再按路径
/// 里有没有 `/lib/` 筛：后者把各包的 example / 平台工程 / 构建产物也拖进枚举（生成的插件
/// 符号链接还会指回包自身），扫描面也只能声明成整个 `packages/**`。新加的包自动纳入。
List<String> productSourceRoots() => <String>[
  'lib',
  for (final Directory pkg
      in Directory('../packages').listSync().whereType<Directory>().toList()
        ..sort((Directory a, Directory b) => a.path.compareTo(b.path)))
    if (Directory('${pkg.path}/lib').existsSync())
      '${pkg.path.replaceAll(r'\', '/')}/lib',
];

/// 全部产品代码（[productSourceRoots] 下的 `.dart`）的共享语料：进程内只读一次，生成文件默认
/// 不收（见 [GeneratedSources]）。
List<SourceFile> productDartSources({
  GeneratedSources generated = GeneratedSources.exclude,
}) => <SourceFile>[
  for (final String corpusRoot in productSourceRoots())
    ...dartSourcesUnder(corpusRoot, generated: generated),
];
