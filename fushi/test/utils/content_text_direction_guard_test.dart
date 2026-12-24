// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// BUG-6191 / BUG-6391 守卫：
/// 1. 「按内容决定文字方向」只有一份实现（`lib/src/utils/content_text_direction.dart`）。
/// 2. 全部可查词 / 字幕文本渲染表面都经 `contentTextDirection` 定方向，且以整段塑形
///    `Text.rich` / `RichText` 渲染（不再把字素簇逐个拆成独立 `Text(char)` 塞进 `Wrap`
///    破坏波斯语 / 阿拉伯语连写塑形与 UAX#9 双向排布）。
void main() {
  const String helperPath = 'lib/src/utils/content_text_direction.dart';

  /// 整段塑形的字幕 / 查词文本宿主：每一处都必须由内容决定方向（不继承界面方向、
  /// 不硬编码 TextDirection.ltr）。
  const List<String> contentDirectionHosts = <String>[
    'lib/src/media/video/video_subtitle_overlay.dart',
    'lib/src/media/video/subtitle_transcript_text.dart',
    'lib/src/media/video/video_subtitle_jump_panel.dart',
    'lib/src/media/video/video_clip_subtitle_image.dart',
    'lib/src/media/video/subtitle_style_preview.dart',
    'lib/src/utils/components/clipboard_lookup_text_panel.dart',
    'lib/src/pages/implementations/texthooker_page.dart',
  ];

  /// 曾逐字拆 `Wrap` 导致连写断字的三处交互查词宿主：必须走整段塑形原语
  /// （`shaped_lookup_text.dart`），不再退回 `ContentDirectionWrap` / 逐字 `Wrap`。
  const List<String> shapedLookupHosts = <String>[
    'lib/src/media/video/video_subtitle_overlay.dart',
    'lib/src/utils/components/clipboard_lookup_text_panel.dart',
    'lib/src/pages/implementations/texthooker_page.dart',
  ];

  test('字幕与查词文本表面都按内容定文字方向', () {
    for (final String path in contentDirectionHosts) {
      final String code = maskComments(File(path).readAsStringSync());
      expect(
        containsIdentifierCall(code, 'contentTextDirection'),
        isTrue,
        reason: '$path 必须经 contentTextDirection 定段落方向，不得继承界面方向或硬写 ltr',
      );
    }
  });

  test('三处交互查词表面都走整段塑形（不再逐字拆成 Wrap）', () {
    for (final String path in shapedLookupHosts) {
      final String code = maskComments(File(path).readAsStringSync());
      expect(
        code.contains('shaped_lookup_text.dart'),
        isTrue,
        reason: '$path 必须经 shaped_lookup_text.dart 做整段塑形与 RenderParagraph 命中',
      );
      expect(
        containsIdentifierCall(code, 'ContentDirectionWrap'),
        isFalse,
        reason: '$path 不得退回逐字 ContentDirectionWrap（会打断阿拉伯 / 波斯文连写）',
      );
    }
  });

  test('lib 里没有第二份内容 RTL 判定', () {
    // 另写一份判定的几种写法：intl 的 Bidi、Unicode 脚本属性、RTL 码位区的
    // 十六进制 / 转义边界、正则字面量里直接写希伯来 / 阿拉伯字符。只看有没有命中
    // （group(0)），分组一律不捕获（regex_declaration_body_guard_test）。
    final List<RegExp> banned = <RegExp>[
      RegExp(r'\bBidi\s*\.'),
      RegExp(
        r'Script(?:_Extensions)?=(?:Arabic|Hebrew|Syriac|Thaana|Nko|Adlam)',
      ),
      RegExp(r'\b0x0?(?:590|591|5[dD]0|600|8[fF]{2})\b'),
      RegExp(r'\\u0?(?:590|591|5[dD]0|600|8[fF]{2})\b'),
      RegExp(r'RegExp\([^\n]*[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFF]'),
    ];
    final List<String> offenders = <String>[];
    for (final SourceFile f in dartSourcesUnder('lib')) {
      final String path = f.path;
      if (path == helperPath) continue;
      final String code = f.masked;
      for (final RegExp pattern in banned) {
        final RegExpMatch? match = pattern.firstMatch(code);
        if (match != null) offenders.add('$path: ${match.group(0)}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '内容方向只在 $helperPath 判一次（contentTextDirection / '
          'isRtlContent / ContentDirectionality），'
          '不要另写 RTL 正则或码位表',
    );
  });

  test('守卫自检：helper 自己确实含被禁的码位写法', () {
    // 扫描靠这些写法认出「又一份判定」；helper 里要是不再出现，说明判定换了
    // 写法，上面的禁用清单得跟着换，否则恒绿。
    final String helper = File(helperPath).readAsStringSync();
    expect(helper.contains('0x0590'), isTrue);
    expect(helper.contains('0x08FF'), isTrue);
  });
}
