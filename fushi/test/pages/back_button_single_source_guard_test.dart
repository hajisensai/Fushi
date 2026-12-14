import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 拍板项 2NHqfoODxG「各界面按钮位置不一致（原盘菜单 vs 合集菜单）」：返回键 / 顶栏
/// 在各页各写一份，图标（`Icons.arrow_back` vs `FushiIcons.back`）、文案
/// （`t.back` vs `MaterialLocalizations`）、canPop 判据都各自漂移。
///
/// 收敛后：
/// 1. 顶栏 / 悬浮条 leading 的返回键只经 `fushiBackToolbarItem` /
///    `fushiRouteBackLeading` 构造（`fushi_floating_toolbar.dart`），页面不再手写
///    `FushiToolbarItem(icon: FushiIcons.back, …)`；
/// 2. 「返回」语义的图标一律 `FushiIcons.back`，不再用 `Icons.arrow_back`。
///    `Icons.arrow_back` 只在语义不是「返回上一页」的方向箭头里允许（见 [_arrowBackAllowed]）。
void main() {
  final Directory lib = Directory('lib/src');
  final List<File> sources = <File>[
    for (final FileSystemEntity e in lib.listSync(recursive: true))
      if (e is File && e.path.endsWith('.dart')) e,
  ];

  test('顶栏返回键只经共享构造器，页面不手写 FushiToolbarItem(icon: back)', () {
    final RegExp handRolled = RegExp(
      r'FushiToolbarItem\(\s*(?:key:\s*[^,]+\([^)]*\)\s*,\s*)?icon:\s*(?:FushiIcons\.back|_videoControlItemIcon\(VideoControlItem\.back\))',
    );
    final List<String> offenders = <String>[
      for (final File f in sources)
        if (!f.path
                .replaceAll('\\', '/')
                .endsWith('utils/components/fushi_floating_toolbar.dart') &&
            handRolled.hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(
      offenders,
      isEmpty,
      reason: '顶栏返回键改用 fushiBackToolbarItem / fushiRouteBackLeading',
    );
  });

  test('「返回」图标统一 FushiIcons.back，不用 Icons.arrow_back', () {
    // 方向箭头 / 查词历史回退不是「返回上一页」，沿用 Material 字形。
    const Set<String> allowed = <String>{
      'pages/implementations/dictionary_popup_layer.dart',
      'media/manga/reader/page/manga_reader_chrome_layer.dart',
    };
    final List<String> offenders = <String>[
      for (final File f in sources)
        if (!allowed.any(
              (String a) => f.path.replaceAll('\\', '/').endsWith(a),
            ) &&
            RegExp(r'Icons\.arrow_back\b').hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(offenders, isEmpty, reason: '返回键图标用 FushiIcons.back');
  });

  test('页头 leading 的返回键走 FushiRouteBackButton，不用裸 Material BackButton', () {
    // 裸 BackButton 是 Material 原生箭头，与页头统一的悬浮圆胶囊返回键位置 / 形状不一致。
    final RegExp bare = RegExp(r'(?<![A-Za-z])BackButton\(');
    final List<String> offenders = <String>[
      for (final File f in sources)
        if (!f.path
                .replaceAll('\\', '/')
                .endsWith('utils/components/glass/fushi_glass_bars.dart') &&
            bare.hasMatch(f.readAsStringSync()))
          f.path,
    ];
    expect(offenders, isEmpty, reason: '页头返回键改用 FushiRouteBackButton');
  });
}
