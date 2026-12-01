import 'dart:io';

/// 阅读器引擎 JS 搬家前住在哪个 Dart 源文件里 → 现在的 `assets/reader_engine/<name>.js`。
///
/// 引擎 JS 以前是这些 Dart 文件里的字符串，几十条源码守卫按文件路径读它们、在里面断言
/// JS 语句。JS 搬成真源码文件后，守卫读的「那个文件」要连同搬走的 JS 一起读，否则正向
/// 断言变红、负向断言（`isNot(contains(...))`）真空通过。清单是唯一出处：守卫一律经
/// [readReaderSourceCorpus] 读，`reader_source_corpus_test.dart` 核对清单覆盖了 manifest
/// 里的每个引擎文件。
const Map<String, List<String>> kReaderEngineJsHomes = <String, List<String>>{
  'lib/src/reader/reader_pagination_scripts.dart': <String>[
    'core',
    'mode_paginated',
    'mode_continuous',
  ],
  'lib/src/reader/reader_selection_scripts.dart': <String>[
    'selection',
    'long_press_drag',
  ],
  'lib/src/reader/reader_caret_scripts.dart': <String>['caret'],
  'lib/src/reader/reader_visual_novel_scripts.dart': <String>['mode_vn'],
  'lib/src/reader/reader_study_unit_script.dart': <String>['study_unit'],
  'lib/src/reader/reader_sentence_audio_ownership_script.dart': <String>[
    'sentence_audio_ownership',
  ],
  'lib/src/reader/reader_sentence_audio_relocation_script.dart': <String>[
    'sentence_audio_relocation',
  ],
  'lib/src/reader/reader_sentence_audio_ruby_gap_script.dart': <String>[
    'part_ruby_gap',
  ],
  'lib/src/reader/reader_page_turn_script.dart': <String>['part_page_turn'],
  'lib/src/reader/reader_ruby_metrics_script.dart': <String>['ruby_metrics'],
  'lib/src/reader/reader_seamless_chapters_script.dart': <String>[
    'part_seamless_chapters',
  ],
  'lib/src/pages/implementations/reader_fushi/webview.part.dart': <String>[
    'install',
    'wheel_paged',
  ],
};

/// 读 [path]（相对 `fushi/`）的源码语料：文件本身（已删除的就没有这一段）+ 原先住在
/// 它里面的引擎 JS 文件（[kReaderEngineJsHomes]，按清单顺序）。统一 LF。
String readReaderSourceCorpus(String path) {
  final List<String> engine = kReaderEngineJsHomes[path] ?? const <String>[];
  final File dart = File(path);
  if (engine.isEmpty && !dart.existsSync()) {
    throw StateError('$path does not exist and hosts no reader engine JS');
  }
  final StringBuffer out = StringBuffer();
  if (dart.existsSync()) out.writeln(dart.readAsStringSync());
  for (final String name in engine) {
    out.writeln(File('assets/reader_engine/$name.js').readAsStringSync());
  }
  return out.toString().replaceAll('\r\n', '\n');
}
