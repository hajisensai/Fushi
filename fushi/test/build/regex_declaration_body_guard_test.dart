import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// 源码守卫不许再用「正则从原文取声明的体 / 初值」（复审 #4778、#4785）：
///
/// ```dart
/// RegExp(r'void dispose\(\) \{(.*?)\n  \}', dotAll: true).firstMatch(src)!.group(1)
/// RegExp(r'bool\s+get\s+x\s*=>\s*([^;]+);').firstMatch(src)!.group(1)
/// RegExp(r'final Color captionFill =([^;]*);').firstMatch(src)!.group(1)
/// ```
///
/// 正则从原文起扫：前置一段注释掉的同名声明就先匹配到诱饵；取出的体带着注释，把要求的
/// 那一行注释掉 `contains` 照样命中；`\n  \}` 靠缩进猜收口；`=([^;]*);` 遇到初值里的
/// 字符串 / 闭包含分号就截早。Dart 源码一律改用
/// `test/helpers/dart_decl_ast.dart`（按语法树取声明 / 初值 / 箭头体 / 语句 / 赋值）或
/// `test/helpers/source_guard.dart` 的 `methodBody` / `topLevelFunctionBody`（词法配对、
/// 返回的体已掩掉注释）。
///
/// 判据：`test/` 下 `RegExp(...)` 的首个实参是字符串字面量（含插值：插值按源码原样拼进
/// 判定文本），且含下面任一形态——
/// - 抓花括号体：`\{` 后紧跟捕获组，组里以惰性任意（`.*?`、`[\s\S]*?`）或「非右花括号」
///   字符类（`[^}]`）打头；
/// - 抓声明初值 / 箭头体：`=` 或 `=>`（可隔空白）后紧跟一个捕获组、组后（可隔空白）就是
///   `;`，如 `=\s*([^;]+);`、`=>\s*([^;]+);`、`= ([0-9_*\s]+);`。
///
/// 只管**捕获**（取出体 / 初值再断言）；`(?:...)` 非捕获的整句匹配不在此列。
///
/// [_nonDart]：被扫的是**非 Dart** 语料（C++ / TypeScript / JS / Rust / Java / pbxproj /
/// CSS），Dart 的 AST 帮不上，按「文件 → 正则原文 → 语言」逐条写明（剩余风险登记在
/// BUG-5760）；另有一条是守卫自己的变异夹具（拿正则改写语料造旧写法，不读取体做断言），
/// 以及偏好键守卫的全库扫描器（扫 maskComments 后的 Dart 文本，AST 化登记在 BUG-5762）。
/// 按正则逐条豁免、不按文件整体豁免：同一文件里扫 Dart 的那条照样要改。新增条目必须属于
/// 这三类之一。
const Map<String, Map<String, String>> _nonDart = <String, Map<String, String>>{
  'test/build/ffi_status_parity_guard_test.dart': <String, String>{
    r'pub const ([A-Z_0-9]+): i32 = (-?\d+);': 'Rust（ffi_core status 常量）',
  },
  'test/build/gal_hook_toolbar_tooltip_guard_test.dart': <String, String>{
    r'constexpr const char\* $tableName\[$countName\] = \{([\s\S]*?)\};':
        'C++（runner 槽表）',
  },
  'test/build/linux_floating_lyric_runner_guard_test.dart': <String, String>{
    r'kAudiobookSlotActions\[kAudiobookSlotCount\] = \{([\s\S]*?)\};':
        'C++（runner 动作表）',
    r'static const std::vector<std::string> actions = \{([\s\S]*?)\};':
        'C++（runner 动作表）',
  },
  'test/build/music_plugin_sdk_sync_guard_test.dart': <String, String>{
    r'HOST_API_VERSION: u32 = (\d+);': 'Rust（manifest.rs）',
    r'export const LIMITS = \{([^}]*)\}': 'JS（rules.mjs）',
    r'const $name: \w+ = ([0-9_*\s]+);': 'Rust（plugin 常量）',
    r'interface Plugin \{([\s\S]*?)\n  \}': 'TypeScript（插件 SDK d.ts）',
  },
  'test/build/native_always_no_fallback_guard_test.dart': <String, String>{
    r'final int mask = FushiDicts\.probeDictContent\(probeDir\);\s*try \{([\s\S]*?)\} on Exception catch \(e, stack\) \{':
        '变异夹具（改写 app_model.dart 造旧写法，不读取体做断言）',
  },
  'test/build/native_library_spec_registry_guard_test.dart': <String, String>{
    r'pub const ABI_VERSION: i32 = (\d+);': 'Rust（ABI_VERSION）',
  },
  'test/build/popup_ctx_adjust_button_m3e_guard_test.dart': <String, String>{
    r'\}\s*${RegExp.escape(selector)}\s*\{([^}]*)\}': 'CSS',
  },
  'test/build/tracking_plugin_sdk_sync_guard_test.dart': <String, String>{
    r'export const $name = (\d+);': 'JS（validate.mjs）',
    r'fn valid_site_id\(id: &str\) -> bool \{([\s\S]*?)\n\}':
        'Rust（valid_site_id）',
    r'interface Plugin \{([\s\S]*?)\n  \}': 'TypeScript（插件 SDK d.ts）',
    r'type $name = ([^;]+);': 'TypeScript（插件 SDK d.ts）',
  },
  'test/build/windows_dart_symbols_guard_test.dart': <String, String>{
    r'kDartAotImageStreamType = (0x[0-9A-Fa-f]+);': 'C++ 头文件（dart_aot_image.h）',
  },
  'test/dictionary/fushidicts_ios_packaging_guard_test.dart': <String, String>{
    r'IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);': 'Xcode pbxproj',
    r'buildSettings = \{([\s\S]*?)\n\t\t\t\};': 'Xcode pbxproj',
  },
  'test/dictionary/popup_cards_nav_icon_guard_test.dart': <String, String>{
    r'\.mine-button:not\(\.duplicate\)\s*\{([^}]*)\}': 'CSS',
  },
  'test/dictionary/popup_conjugation_description_guard_test.dart':
      <String, String>{r'\.grammar-tooltip\s*\{([^}]*)\}': 'CSS'},
  'test/dictionary/popup_glossary_overflow_wrap_guard_test.dart':
      <String, String>{
        r'(?:^|\n)\.glossary-group\s*\{([^}]*)\}': 'CSS',
        r'(?:^|\n)a\s*\{([^}]*)\}': 'CSS',
      },
  'test/dictionary/popup_headword_wheel_scroll_bug3288_test.dart':
      <String, String>{
        '(?:^|\n)\${RegExp.escape(selector)}\\s*\\{([^}]*)\\}': 'CSS',
        r'([^{}]*\.expression-scroll[^{}]*)\{([^}]*)\}': 'CSS',
      },
  'test/dictionary/popup_link_overflow_wrap_guard_test.dart': <String, String>{
    r'(?:^|\n)a\s*\{([^}]*)\}': 'CSS',
  },
  'test/dictionary/popup_mine_button_visual_guard_test.dart': <String, String>{
    r'\.mine-button:not\(\.duplicate\)\s*\{([^}]*)\}': 'CSS',
    r'\.mine-button:not\(\.duplicate\)::before,\s*\.mine-button:not\(\.duplicate\)::after\s*\{([^}]*)\}':
        'CSS',
  },
  'test/dictionary/popup_round_button_press_radius_bug3308_test.dart':
      <String, String>{
        r'(?:^|\n)${RegExp.escape(selector)}\s*\{([^}]*)\}': 'CSS',
      },
  'test/floating_ball/system_floating_ball_native_guard_test.dart':
      <String, String>{
        r'static final int $name = (\d+);': 'Java（Android 悬浮球服务）',
      },
  'test/lookup/browser_extension_shadow_alignment_guard_test.dart':
      <String, String>{
        r'html\s*,\s*body\s*\{([^}]*)\}': 'CSS',
        r':where\(#entries-container\)\s*\{([^}]*)\}': 'CSS',
      },
  'test/lookup/global_lookup_media_resolve_test.dart': <String, String>{
    r'regs\[\]\s*=\s*\{([^}]*)\}': 'C++（runner 寄存器表）',
  },
  'test/media/audiobook/audiobook_clip_vertical_webview_guard_test.dart':
      <String, String>{
        r'\.clip-cue\s*\{([^}]*)\}': 'CSS',
        r'\.clip-cue\.current\s*\{([^}]*)\}': 'CSS',
      },
  'test/media/audiobook/lyrics_past_dim_hover_css_test.dart': <String, String>{
    r'([^{}\n]*body\.ly-past-dim[^{}\n]*\.cue[^{}\n]*)\{([^}]*)\}': 'CSS',
  },
  'test/media/audiobook/lyrics_sliding_window_test.dart': <String, String>{
    r'_lyBrowsing = (true|false);': 'JS（歌词文档脚本）',
  },
  'test/media/manga/manga_overlay_html_test.dart': <String, String>{
    r'(?<![,\w-])html\{([^}]*)\}': 'CSS',
    r'html,body\{([^}]*)\}': 'CSS',
  },
  'test/media/manga/manga_reader_transforms_js_test.dart': <String, String>{
    r'var SPREAD_GUTTER = (true|false);': 'JS（漫画阅读器脚本）',
  },
  'test/media/video/subtitle_capture_align_test.dart': <String, String>{
    r'AUTO_MIN_CAPTURED_MS = (\d+);': 'JS（浏览器扩展）',
  },
  'test/mining/netflix_bug2170_intro_overlay_gate_test.dart': <String, String>{
    r'const kNfIntroOverlaySec = (\d+);': 'JS（浏览器扩展）',
  },
  'test/mining/netflix_todo1364_clip_tail_pad_guard_test.dart':
      <String, String>{r'const kNfClipTailPadSec = ([0-9.]+);': 'JS（浏览器扩展）'},
  'test/models/preference_keys_guard_test.dart': <String, String>{
    r'\bString\s+(?:get\s+)?(\w+)\s*(?:\([^)]*\))?\s*=>\s*([^;]+);':
        'Dart 全库扫描器（DynamicPrefKeyScanner，扫的是 maskComments 后的文本）；AST 化见 BUG-5762',
    r'\$\{([^}]*)\}|\$([A-Za-z_]\w*)':
        'Dart 全库扫描器（DynamicPrefKeyScanner，扫的是 maskComments 后的文本）；AST 化见 BUG-5762',
    r'\bString\s+${RegExp.escape(name)}\s*=\s*([^;]+);':
        'Dart 全库扫描器（DynamicPrefKeyScanner，扫的是 maskComments 后的文本）；AST 化见 BUG-5762',
  },
  'test/pages/dictionary_popup_push_dedup_test.dart': <String, String>{
    r'window\.__fushiRenderToken = (\d+);': 'JS（弹窗脚本）',
  },
  'test/pages/popup_css_style_guards_merged_test.dart': <String, String>{
    r'\.frequency-section\s*\+\s*\.pitch-section\s*\{([^}]*)\}': 'CSS',
  },
  'test/pages/popup_dict_css_cannot_shrink_ruby_test.dart': <String, String>{
    r':where\([^)]*\bglossary-group\b[^)]*\)\s*\.ruby-rt\s+rt\s*\{([^}]*)\}':
        'CSS',
    r':where\([^)]*\bglossary-group\b[^)]*\)\s*\.ruby-rt\s*\{([^}]*)\}': 'CSS',
  },
  'test/pages/popup_glossary_dark_inline_bg_guard_test.dart': <String, String>{
    r'html\[data-theme="dark"\][^{]*\[class\^="gloss-sc-"\]\[style\*="background"\]\s*\{([^}]*)\}':
        'CSS',
  },
  'test/pages/popup_glossary_ruby_hspacing_guard_test.dart': <String, String>{
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*\.ruby-unit\s*\{([^}]*)\}':
        'CSS',
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*\.ruby-rt\s*\{([^}]*)\}':
        'CSS',
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*\.ruby-reserve\s*\{([^}]*)\}':
        'CSS',
  },
  'test/pages/popup_glossary_ruby_lineheight_guard_test.dart': <String, String>{
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*\.ruby-unit\s*\{([^}]*)\}':
        'CSS',
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*\.ruby-rt\s*\{([^}]*)\}':
        'CSS',
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*rt\s*\{([^}]*)\}':
        'CSS',
  },
  'test/pages/popup_glossary_ruby_per_base_anchor_guard_test.dart':
      <String, String>{
        r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*\.ruby-unit\s*\{([^}]*)\}':
            'CSS',
      },
  'test/pages/popup_glossary_ruby_touching_units_test.dart': <String, String>{
    r':where\([^)]*\bglossary-group\b[^)]*\)\s*\.ruby-reserve\s*\{([^}]*)\}':
        'CSS',
    r':where\([^)]*\bglossary-group\b[^)]*\)\s*\.ruby-unit\.ruby-tight\s*>\s*\.ruby-reserve\s*\{([^}]*)\}':
        'CSS',
  },
  'test/pages/popup_headword_native_ruby_bug2568_test.dart': <String, String>{
    '(?:^|\n)\${RegExp.escape(selector)}\\s*\\{([^}]*)\\}': 'CSS',
    r':where\([^)]*glossary-content[^)]*\)\s*\.ruby-rt\s*\{([^}]*)\}': 'CSS',
  },
  'test/pages/popup_headword_ruby_reserve_bug1098_test.dart': <String, String>{
    '(?:^|\n)\${RegExp.escape(selector)}\\s*\\{([^}]*)\\}': 'CSS',
  },
  'test/pages/popup_layout_width_columns_test.dart': <String, String>{
    r'\.pitch-entries\s*\{([^}]*)\}': 'CSS',
    r'html,\s*body\s*\{([\s\S]*?)\}': 'CSS',
  },
  'test/pages/popup_ruby_rt_descendant_scale_guard_test.dart': <String, String>{
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*\.ruby-rt\s+rt\s+\*\s*\{([^}]*)\}':
        'CSS',
  },
  'test/pages/popup_ruby_single_scale_guard_test.dart': <String, String>{
    r':where\([^)]*\bglossary-group\b[^)]*,[^)]*\bglossary-content\b[^)]*\)\s*${RegExp.escape(selector)}\s*\{([^}]*)\}':
        'CSS',
  },
  'test/platform/exit_watchdog_runner_wait_guard_test.dart': <String, String>{
    r'constexpr\s+\w+\s+kPreviousInstanceWaitMs\s*=\s*(\d+)\s*;':
        'C++（Windows runner）',
  },
  'test/reader/highlight_lanes_test.dart': <String, String>{
    r'var LANE_EM = ([0-9.]+);': 'JS（阅读器选区脚本）',
  },
  'test/reader/highlight_stroke_style_test.dart': <String, String>{
    r'var MARK_NATURAL_EM = \{([^}]*)\};': 'JS（阅读器选区脚本）',
  },
  'test/reader/popup_dict_card_guard_test.dart': <String, String>{
    r'\.gloss-image-scroll\s*\{([^}]*)\}': 'CSS',
  },
  'test/reader/vertical_ruby_line_box_contain_guard_test.dart':
      <String, String>{
        r'(?:^|[\s,}])p\s*\{([^}]*padding-block-start[^}]*)\}': 'CSS',
        r'p::after\s*\{([^}]*)\}': 'CSS',
      },
  'test/reader/webkit_paginated_scroll_end_css_test.dart': <String, String>{
    r'body::after\s*\{([^}]*)\}': 'CSS',
  },
  'test/srs/srs_card_clamp_toggle_test.dart': <String, String>{
    r'(^|\n)${RegExp.escape(selector)} \{([^}]*)\}': 'CSS',
  },
  'test/startup/startup_stall_deadline_test.dart': <String, String>{
    r'kStartupRevealDeadlineMs = (\d+);': 'C++ 头文件（startup_reveal_policy.h）',
  },
  'test/tools/gal_hook_overlay_buttons_guard_test.dart': <String, String>{
    r'$countName\s*=\s*(\d+)\s*;': 'C++（hook 工具栏）',
  },
  'test/tools/gal_overlay_shift_hover_pin_guard_test.dart': <String, String>{
    r'kGalHookSlotCount\s*=\s*(\d+)\s*;': 'C++ 头文件（hook 工具栏）',
    r'kAudiobookSlotCount\s*=\s*(\d+)\s*;': 'C++ 头文件（hook 工具栏）',
  },
  'test/tools/onnxruntime_apple_gate_guard_test.dart': <String, String>{
    r'$key = ([^;]+);': 'Xcode pbxproj',
  },
  'test/tools/voice_hook_ipc_contract_test.dart': <String, String>{
    r'constexpr uint32_t kSharedVersion = (\d+);': 'C++ 头文件（voice hook IPC）',
  },
  'test/widgets/wgc_pump_interval_guard_test.dart': <String, String>{
    r'const int kNumBuffers\s*=\s*(\d+)\s*;': 'C++（WebView 纹理桥）',
    r'kCompositorClockTimeoutMs\s*=\s*(\d+)\s*;': 'C++（WebView 纹理桥）',
  },
};

final RegExp _braceBodyCapture = RegExp(
  r'\\\{\((?:\.\*\?|\[\\s\\S\]\*\?|\[\^\}\])',
);

final RegExp _initializerCapture = RegExp(
  r'=>?(?:\\s[*+?]?| )*\((?!\?)[^)]*\)(?:\\s[*+?]?| )*;',
);

/// [pattern] 是「正则抓声明体 / 初值」的写法。
bool capturesDeclarationBody(String pattern) =>
    _braceBodyCapture.hasMatch(pattern) ||
    _initializerCapture.hasMatch(pattern);

/// [source] 里「正则抓声明体 / 初值」的 `RegExp(`：行号（1 起算）→ 判定用的正则原文。
List<({int line, String pattern})> declarationBodyRegexes(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _Finder finder = _Finder();
  unit.accept(finder);
  return <({int line, String pattern})>[
    for (final (AstNode n, String pattern) in finder.found)
      (line: unit.lineInfo.getLocation(n.offset).lineNumber, pattern: pattern),
  ];
}

/// 字符串字面量的判定文本：插值按源码原样（`$name`、`${a.b}`）拼进去。
String? _patternText(StringLiteral literal) => switch (literal) {
  SimpleStringLiteral() => literal.value,
  StringInterpolation() => <String>[
    for (final InterpolationElement e in literal.elements)
      switch (e) {
        InterpolationString() => e.value,
        InterpolationExpression() => e.toSource(),
      },
  ].join(),
  AdjacentStrings() => <String?>[
    for (final StringLiteral s in literal.strings) _patternText(s),
  ].join(),
};

class _Finder extends RecursiveAstVisitor<void> {
  final List<(AstNode, String)> found = <(AstNode, String)>[];

  void _check(AstNode node, String name, ArgumentList args) {
    if (name != 'RegExp' || args.arguments.isEmpty) return;
    final Argument first = args.arguments.first;
    if (first is StringLiteral) {
      final String? pattern = _patternText(first);
      if (pattern != null && capturesDeclarationBody(pattern)) {
        found.add((node, pattern));
      }
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _check(node, node.constructorName.type.name.lexeme, node.argumentList);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null) {
      _check(node, node.methodName.name, node.argumentList);
    }
    super.visitMethodInvocation(node);
  }
}

void main() {
  test('判据自检', () {
    const String src = r"""
final a = RegExp(r'void dispose\(\) \{(.*?)\n  \}', dotAll: true);
final b = RegExp(r'html\s*\{([\s\S]*?)\}');
final c = RegExp(r'regs\[\]\s*=\s*\{([^}]*)\}');
// final d = RegExp(r'void f\(\) \{(.*?)\n\}');
final e = RegExp(r'bool\s+get\s+x\s*=>\s*([^;]+);');
final f = RegExp(r'final Color captionFill =([^;]*);');
final g = RegExp('const Set<String> $name = <String>\\{([^}]*)\\}');
final h = RegExp('const int $name = ([0-9_*\\s]+);');
final i = RegExp(r'^\s*(\w+):\s*([0-9_*\s]+),', multiLine: true);
final j = RegExp(r'(?<==)\s*(\w+)');
final k = RegExp(r"key:\s*'(\w+)'");
""";
    final List<({int line, String pattern})> hits = declarationBodyRegexes(src);
    expect(hits.map((({int line, String pattern}) r) => r.line).toList(), <int>[
      1,
      2,
      3,
      5,
      6,
      7,
      8,
    ]);
    expect(
      hits[5].pattern,
      r'const Set<String> $name = <String>\{([^}]*)\}',
      reason: '插值按源码原样拼进判定文本',
    );
  });

  test('test/ 下的 Dart 源码守卫不用正则抓声明体 / 初值', () {
    final Map<String, Map<String, List<int>>> found =
        <String, Map<String, List<int>>>{};
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (path == 'test/build/regex_declaration_body_guard_test.dart') continue;
      for (final ({int line, String pattern}) r in declarationBodyRegexes(
        e.readAsStringSync(),
      )) {
        ((found[path] ??= <String, List<int>>{})[r.pattern] ??= <int>[]).add(
          r.line,
        );
      }
    }
    final List<String> problems = <String>[
      for (final MapEntry<String, Map<String, List<int>>> f in found.entries)
        for (final MapEntry<String, List<int>> r in f.value.entries)
          if (!(_nonDart[f.key]?.containsKey(r.key) ?? false))
            '${f.key}:${r.value.join(',')} ${r.key} —— 改用 dart_decl_ast.dart'
                '（initializer / arrowExpression / body）/ methodBody',
      for (final MapEntry<String, Map<String, String>> f in _nonDart.entries)
        for (final String pattern in f.value.keys)
          if (!(found[f.key]?.containsKey(pattern) ?? false))
            '${f.key} 的 $pattern 已不再命中，从 _nonDart 删掉',
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
