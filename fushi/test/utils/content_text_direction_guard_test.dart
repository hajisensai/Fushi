import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// BUG-6163 守卫：「按内容决定文字方向」只有一份实现，逐字 / 逐词可查词组件都接它。
///
/// 起因：视频字幕、剪贴板查词条、texthooker 行都是把字一个个放进 `Wrap` / `Row`，
/// 排布方向继承界面方向，阿拉伯语界面下英文 / 日文被整行倒排（GitHub #5187）。
/// 同一时期仓库里还并存四套互不一致的「内容是不是 RTL」判定（含任意 RTL 字符 /
/// 首个强方向字符 / 首个字母 / intl `Bidi`），同一句话在歌词与字幕里可能判出不同
/// 方向。两类都收进 `lib/src/utils/content_text_direction.dart`。
void main() {
  const String helperPath = 'lib/src/utils/content_text_direction.dart';

  /// 逐字 / 逐词拼出可查词文本的组件。新写一个这类组件就登记到这里，并在
  /// `content_text_direction` 的行为测试旁补一条 RTL 界面下的字序断言
  /// （三处现有的在 `video_subtitle_overlay_test.dart`、
  /// `clipboard_lookup_text_panel_test.dart`、`texthooker_page_test.dart`）。
  const List<String> glyphFlowHosts = <String>[
    'lib/src/media/video/video_subtitle_overlay.dart',
    'lib/src/utils/components/clipboard_lookup_text_panel.dart',
    'lib/src/pages/implementations/texthooker_page.dart',
  ];

  test('逐字可查词组件都经 ContentDirectionWrap 排字', () {
    for (final String path in glyphFlowHosts) {
      final String code = maskComments(File(path).readAsStringSync());
      expect(
        containsIdentifierCall(code, 'ContentDirectionWrap'),
        isTrue,
        reason: '$path 逐字排布必须用 ContentDirectionWrap，否则继承界面方向',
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
    for (final FileSystemEntity entity in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (entity is! File) continue;
      final String path = entity.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
      if (path == helperPath) continue;
      final String code = maskComments(entity.readAsStringSync());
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
          'isRtlContent / ContentDirectionWrap / ContentDirectionRow），'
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
