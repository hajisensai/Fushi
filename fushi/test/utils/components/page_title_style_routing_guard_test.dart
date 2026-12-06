// 守卫（拍板台 DN2p82rNPg）：页面标题字样必须经用户的「页面标题」样式出口。
//
// 设置 → 外观 →「页面标题」的字号比例 / 粗细 / 颜色要对每一种页头生效（MD3 页头
// 大字、Apple 大标题、收起后的内联小标题、顶栏 / 页头胶囊标题、设置页头）。
// 早先的实现只接了大标题，内联小标题、设置渲染器、一级切换各自另算字样，调了
// 设置只变一半。这里把「页面标题字样函数」收成一类：公共组件 / 外壳 / 设置目录
// 里凡是名字带 `TitleStyle` 的 TextStyle 工厂，函数体必须经出口
// （[fushiPageTitleTextStyle] / [FushiPageTitleStyle.applyTo] / 页头字阶
// `titleScaleOf` / `fushiMastheadTitleStyle`，或转调已经过出口的同类函数），
// 否则就得写进下面的豁免表并说明它为什么不是页面标题。新写一个绕开出口的页面
// 标题字样函数就红。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 函数体里出现任一记号即视为已经过出口。
const List<String> _routers = <String>[
  'fushiPageTitleTextStyle(',
  '.applyTo(',
  'titleScaleOf(',
  'fushiMastheadTitleStyle(',
  // 已经过出口的同类函数（转调它们等于经过出口）。
  '_glassTitleStyle(',
  '_glassLargeTitleStyle(',
  '_glassInlineTitleStyle(',
  '_md3BarTitleStyle(',
  'fushiAppleNavTitleStyle(',
];

/// 豁免：名字带 TitleStyle、但不是页面标题的字样（`文件:函数名` → 理由）。
const Map<String, String> _exempt = <String, String>{
  'utils/components/fushi_fit_title.dart:fushiFitTitleStyle':
      '主页块 / 卡片里的自适应大字（内容），不是页头',
  'utils/components/fushi_page_title_metrics.dart:titleStyle':
      '出厂字阶本身（FushiPageTitleMetrics），出口 titleScaleOf 在它之上叠用户样式',
  'utils/components/glass/fushi_glass_bars.dart:fushiAppleInlineTitleStyle':
      'Apple 内联标题的出厂字阶，工具栏 / 选择条也用；页头处经 _glassTitleStyle 等出口',
  'utils/components/glass/fushi_glass_overlays.dart:_glassDialogTitleStyle':
      '对话框标题，不是页面标题',
  'utils/components/glass/fushi_glass_lists.dart:titleStyle': '列表行标题',
  'utils/components/settings_shared.dart:settingsAppleSectionTitleStyle':
      '设置分组小标题，不是页名',
  'utils/components/settings_shared.dart:settingsSectionTitleActionStyle':
      '设置分组标题旁的动作字',
  'utils/components/shelf_card_widgets.dart:shelfCardTitleStyle': '书架卡片标题（内容）',
  'utils/components/shelf_cover_material.dart:_titleStyle': '封面上的作品名（内容）',
  'settings/settings_kit_core.dart:groupTitleStyle': '设置分组标题，不是页名',
};

final RegExp _signature = RegExp(
  r'^\s*(?:static\s+)?TextStyle\??\s+(_?[A-Za-z0-9]*[Tt]itle[A-Za-z0-9]*Style[A-Za-z0-9]*)\s*\(',
  multiLine: true,
);

/// 从 [start]（签名起点）取函数体：箭头函数取到深度 0 的 `;`，块函数取到配对
/// 的 `}`。
String _bodyFrom(String src, int start) {
  int depth = 0;
  int i = start;
  // 先跳过参数表。
  while (i < src.length && src[i] != '(') {
    i++;
  }
  for (; i < src.length; i++) {
    final String c = src[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) {
        i++;
        break;
      }
    }
  }
  final int arrow = src.indexOf('=>', i);
  final int brace = src.indexOf('{', i);
  final bool isArrow = arrow != -1 && (brace == -1 || arrow < brace);
  final int bodyStart = isArrow ? arrow : brace;
  depth = 0;
  for (int k = bodyStart; k < src.length; k++) {
    final String c = src[k];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (!isArrow && depth == 0) return src.substring(bodyStart, k + 1);
    }
    if (isArrow && c == ';' && depth == 0) {
      return src.substring(bodyStart, k + 1);
    }
  }
  return src.substring(bodyStart);
}

void main() {
  test('页面标题字样函数都经用户的页面标题样式出口', () {
    final List<String> roots = <String>[
      'lib/src/utils/components',
      'lib/src/utils/adaptive',
      'lib/src/settings',
    ];
    final List<String> offenders = <String>[];
    final Set<String> seenExempt = <String>{};
    int scanned = 0;
    for (final String root in roots) {
      for (final FileSystemEntity entity in Directory(
        root,
      ).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final String rel = entity.path
            .replaceAll(r'\', '/')
            .replaceFirst('lib/src/', '');
        final String src = entity.readAsStringSync();
        for (final RegExpMatch m in _signature.allMatches(src)) {
          final String name = m.group(1)!;
          if (name.toLowerCase().contains('subtitle')) continue;
          scanned++;
          final String id = '$rel:$name';
          if (_exempt.containsKey(id)) {
            seenExempt.add(id);
            continue;
          }
          final String body = _bodyFrom(src, m.start);
          if (!_routers.any(body.contains)) offenders.add(id);
        }
      }
    }
    expect(scanned, greaterThan(10), reason: '扫描范围没扫到函数，守卫失效');
    expect(
      offenders,
      isEmpty,
      reason:
          '这些页面标题字样没经 fushiPageTitleTextStyle（用户的页面标题样式）：'
          '接上出口，或确属非页面标题时写进 _exempt 并说明理由',
    );
    expect(
      _exempt.keys.toSet().difference(seenExempt),
      isEmpty,
      reason: '豁免表里有已不存在的函数，删掉',
    );
  });
}
