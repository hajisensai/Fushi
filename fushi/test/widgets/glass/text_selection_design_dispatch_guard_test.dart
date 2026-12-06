// tests-for-changes: fushi/lib/**
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/design_predicate_scan.dart';
import '../../helpers/source_guard.dart';

// 拍板台 design-arch-b1-platform-look 选 a：文本选区的长按 / 右键菜单、选区手柄、
// 放大镜的外观只按设计系统（`isGlassDesign`）分，不按宿主平台分。
//
// SDK 的 TextField / TextFormField / CupertinoTextField / SelectableText /
// SelectionArea 不传 `selectionControls` / `contextMenuBuilder` /
// `magnifierConfiguration` 时，各自按 `Theme.of(context).platform` 选外观（iOS /
// macOS 上是 Cupertino）——不写任何平台判据，平台外观就漏进来了，平台分派棘轮
// （`sdk_platform_dispatch_ratchet_test`）看不到这种「缺参数」。这条守卫让同类写不
// 出来：
//
// 1. `lib/src/utils/components/` 之外不直接构造这些 SDK 控件——页面用
//    `FushiSelectableText` / `FushiSelectionArea` / `FushiTextField` 系列。
// 2. 组件层里直接构造它们的地方三个参数都要给，手柄与放大镜的值要经过
//    `fushiTextSelectionHandleControls` / `fushiTextMagnifierConfiguration`。
//
// 唯一的实现文件 `fushi_text_selection.dart` 本身不数（包装层就在那里）。

const String _implFile = 'lib/src/utils/components/fushi_text_selection.dart';
const String _componentsDir = 'lib/src/utils/components/';

final RegExp _sdkTextWidget = RegExp(
  r'(?<![\w.$])(TextField|TextFormField|CupertinoTextField|SelectableText|SelectionArea)(?:\.\w+)?\s*\(',
);

/// [code]（已遮掉注释与字符串）里 `(` 在 [open] 处的参数表中，最外层出现的
/// 命名参数 → 值的原文。
Map<String, String> _namedArgs(String code, int open) {
  final Map<String, String> args = <String, String>{};
  int depth = 0;
  int i = open;
  int argStart = open + 1;
  void flush(int end) {
    final String arg = code.substring(argStart, end).trim();
    final RegExpMatch? m = RegExp(r'^(\w+)\s*:(?!:)').firstMatch(arg);
    if (m != null) args[m.group(1)!] = arg.substring(m.end).trim();
  }

  for (; i < code.length; i++) {
    final String c = code[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0) {
        flush(i);
        break;
      }
    } else if (c == ',' && depth == 1) {
      flush(i);
      argStart = i + 1;
    }
  }
  return args;
}

/// 违规清单（`路径:行 说明`）。
List<String> textSelectionOffenders(String path, String code) {
  if (path == _implFile) return const <String>[];
  final bool component = path.startsWith(_componentsDir);
  final List<String> offenders = <String>[];
  for (final RegExpMatch m in _sdkTextWidget.allMatches(code)) {
    final String where = '$path:${lineOf(code, m.start)} ${m.group(1)}';
    if (!component) {
      offenders.add(
        '$where — 页面不直接用 SDK 文本控件（菜单 / 手柄 / 放大镜会按平台选外观），'
        '改用 FushiSelectableText / FushiSelectionArea / FushiTextField',
      );
      continue;
    }
    final Map<String, String> args = _namedArgs(code, m.end - 1);
    final String? controls = args['selectionControls'];
    final String? magnifier = args['magnifierConfiguration'];
    if (controls == null ||
        !controls.contains('fushiTextSelectionHandleControls')) {
      offenders.add(
        '$where — selectionControls 要经 fushiTextSelectionHandleControls',
      );
    }
    if (!args.containsKey('contextMenuBuilder')) {
      offenders.add('$where — 缺 contextMenuBuilder（默认是按平台的菜单）');
    }
    if (magnifier == null ||
        !magnifier.contains('fushiTextMagnifierConfiguration')) {
      offenders.add(
        '$where — magnifierConfiguration 要经 fushiTextMagnifierConfiguration',
      );
    }
  }
  return offenders;
}

void main() {
  test('文本选区外观只按设计系统分：SDK 文本控件只在组件层构造且三个参数都给', () {
    final MaskedSources sources = MaskedSources(readLibSources());
    final List<String> offenders = <String>[
      for (final String path in sources.raw.keys)
        ...textSelectionOffenders(path, sources.code(path)),
    ];
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('实现文件里不再读宿主平台选外观', () {
    final MaskedSources sources = MaskedSources(readLibSources());
    final String code = sources.code(_implFile);
    expect(code, isNot(contains('Platform.is')));
    expect(code, isNot(contains('defaultTargetPlatform')));
    expect(code, isNot(contains('AdaptiveTextSelectionToolbar(')));
    expect(code, isNot(contains('adaptiveMagnifierConfiguration')));
  });

  group('守卫自检', () {
    String mask(String s) => maskCommentsAndStrings(s);

    test('页面里的裸 SelectableText / SelectionArea / TextField 红', () {
      for (final String call in <String>[
        "SelectableText('a')",
        "SelectableText.rich(const TextSpan(text: 'a'))",
        'SelectionArea(child: child)',
        'TextField(controller: c)',
        'CupertinoTextField.borderless(controller: c)',
      ]) {
        expect(
          textSelectionOffenders(
            'lib/src/pages/x.dart',
            mask('Widget b() => $call;'),
          ),
          hasLength(1),
          reason: call,
        );
      }
    });

    test('包装类、注释与字符串里的同名文本不算', () {
      const String source = '''
Widget b() {
  // SelectableText('a')
  const String s = 'TextField(';
  return FushiSelectableText('a', style: s);
}
Widget c() => FushiSelectionArea(child: FushiTextField());
''';
      expect(
        textSelectionOffenders('lib/src/pages/x.dart', mask(source)),
        isEmpty,
      );
    });

    test('组件层缺参数或值不经设计系统判据就红，齐了就绿', () {
      const String missing = 'Widget b() => TextField(controller: c);';
      expect(
        textSelectionOffenders('${_componentsDir}x.dart', mask(missing)),
        hasLength(3),
      );
      const String platformValue = '''
Widget b() => TextField(
  selectionControls: cupertinoTextSelectionHandleControls,
  contextMenuBuilder: builder,
  magnifierConfiguration: TextMagnifier.adaptiveMagnifierConfiguration,
);
''';
      expect(
        textSelectionOffenders('${_componentsDir}x.dart', mask(platformValue)),
        hasLength(2),
      );
      const String ok = '''
Widget b(BuildContext context) => SelectionArea(
  selectionControls: x ?? fushiTextSelectionHandleControls(context),
  contextMenuBuilder: fushiSelectableRegionContextMenuBuilder,
  magnifierConfiguration: fushiTextMagnifierConfiguration(context),
  child: Text(f(a, b)),
);
''';
      expect(
        textSelectionOffenders('${_componentsDir}x.dart', mask(ok)),
        isEmpty,
      );
    });
  });
}
