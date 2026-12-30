// 声明成字符串数组的参数，调用器会把每个元素转成字符串再交给路由。路由自己从 `call.body` 里取那个
// 数组、按对象读元素时，经操作目录 / MCP 来的调用就永远失败，而直连 HTTP 的测试照样绿
// （`game.textproc.set` 的 `pipeline` 就是这样坏掉的）。对象数组用 `OpParam.objectList` 声明。
// tests-for-changes: fushi/lib/src/ops/*
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 裸读但元素确实是字符串的：文件名:参数名。
const Set<String> _readsStrings = <String>{
  'ctl_dictionary_routes.dart:fields',
  'ctl_video_player_routes.dart:fields',
  'ctl_tts_routes.dart:pages',
  'ctl_video_subtitle_fill_routes.dart:bookUids',
};

void main() {
  test('声明成 stringList 的参数，路由不得从 body 里裸读', () {
    final List<File> files = <File>[
      for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
        if (f is File && f.path.endsWith('.dart')) f,
    ];
    String name(File f) => f.uri.pathSegments.last;
    final Set<String> declared = <String>{
      for (final File f in files)
        if (name(f).startsWith('op_descriptions_'))
          for (final RegExpMatch m in RegExp(
            r"OpParam\.stringList\(\s*'(\w+)'",
          ).allMatches(f.readAsStringSync()))
            m.group(1)!,
    };
    expect(declared, isNotEmpty);
    final Set<String> bare = <String>{
      for (final File f in files)
        if (name(f).startsWith('ctl_'))
          for (final RegExpMatch m in RegExp(
            r"body\['(\w+)'\]",
          ).allMatches(f.readAsStringSync()))
            if (declared.contains(m.group(1))) '${name(f)}:${m.group(1)}',
    };
    expect(bare.difference(_readsStrings), isEmpty);
    expect(_readsStrings.difference(bare), isEmpty, reason: '登记过期，删掉');
  });
}
