// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// 「按住即开」的对齐守卫：点按会弹菜单 / 锚定面板的按钮，触摸按住也要立刻展开
/// （iOS 26 起系统菜单的手感），手指不抬滑到某项松开即选。没接的按钮长按只会震动
/// 并弹出名称提示。
///
/// 公共件（`FushiPopupMenuButton` / `FushiMenuAnchor` / `FushiDropdownButton` /
/// `FushiDropdownMenu` / `FushiOverflowMenu`）自带；自己调 `showFushiMenu` 或
/// push `FushiAnchoredPopoverRoute` 的地方，触发按钮要么外包 `FushiMenuPressHold`，
/// 要么是 `FushiIconButton(opensMenu: true)`。
///
/// 按文件判：直接打开菜单的文件自己有标记，或 [_triggerFiles] 登记的触发文件都有
/// 标记，或在 [_exempt] 里写明为什么不接。
const List<String> _openers = <String>[
  'showFushiMenu',
  'FushiAnchoredPopoverRoute',
];

/// 菜单函数与触发按钮不在同一个文件：打开菜单的文件 → 画触发按钮的文件。
const Map<String, List<String>> _triggerFiles = <String, List<String>>{
  // 倍速面板：两套播放器皮肤的倍速键。
  'src/media/audiobook/lyrics_player/lyrics_speed_panel.dart': <String>[
    'src/media/audiobook/lyrics_player/lyrics_player_md3.dart',
    'src/media/audiobook/lyrics_player/lyrics_player_apple.dart',
  ],
  // 歌词页的「⋯」/ 文字 / 音画同步面板：页面打开，按钮在播放器皮肤里。
  'src/pages/implementations/reader_fushi/lyrics.part.dart': <String>[
    'src/media/audiobook/lyrics_player/lyrics_player_md3.dart',
    'src/media/audiobook/lyrics_player/lyrics_player_apple.dart',
  ],
  // 内置浏览器的「⋯」主菜单。
  'src/pages/implementations/web_browser/web_browser_menus.dart': <String>[
    'src/pages/implementations/fushi_web_browser_page.dart',
  ],
  // 库页筛选面板：游戏库与视频库的筛选键。
  'src/pages/implementations/library_filter_panel.dart': <String>[
    'src/pages/implementations/games_library_page.dart',
    'src/pages/implementations/home_video_page.dart',
  ],
};

/// 直接打开菜单、但没有「按住即开」按钮的文件 → 理由。
const Map<String, String> _exempt = <String, String>{
  'src/media/audiobook/lyrics_player/lyrics_control_layout_editor.dart':
      '布局编辑器的按钮块触摸长按是拖动换位，菜单只由点按打开',
  'src/media/manga/reader/manga_control_layout_editor.dart':
      '布局编辑器的按钮块触摸长按是拖动换位，菜单只由点按打开',
  'src/reader/reader_control_layout_editor.dart': '布局编辑器的按钮块触摸长按是拖动换位，菜单只由点按打开',
  'src/media/download_tasks/apple/apple_download_task_browser.dart':
      '触发按钮是自带按住即开的 FushiOverflowMenu，这里打开的是选完一级后的第二层',
  'src/media/downloads/apple/apple_download_subscriptions.dart':
      '整行的右键 / 长按菜单，长按本来就打开',
  'src/pages/implementations/media_server/media_server_routes.dart':
      '卡片的右键 / 长按菜单，长按本来就打开',
};

const String _howToFix =
    '点按打开菜单 / 锚定面板的按钮，触摸按住也要立刻展开：\n'
    '- 触发按钮是 FushiIconButton：加 `opensMenu: true`；\n'
    '- 其它按钮：外包 `FushiMenuPressHold(onOpen: <与点按同一个动作>, child: 按钮)`，'
    '按钮禁用、或此刻点按不弹菜单时 onOpen 传 null'
    '（package:fushi/src/utils/components/glass/fushi_menu_finger.dart）；\n'
    '- 能用 FushiPopupMenuButton / FushiOverflowMenu / FushiMenuAnchor 就直接用，'
    '它们自带；\n'
    '- 触发按钮在别的文件：在那个文件里接好，再登记到本测试的 _triggerFiles；\n'
    '- 确实不该接（长按是拖动，或整行 / 整卡的长按菜单）：登记到 _exempt 并写理由。';

/// [unit] 里直接打开菜单的调用数（函数 / 类自身的声明不是调用，不算）。
int _openerCalls(CompilationUnit unit) => <Expression>[
  for (final String name in _openers) ...callsNamed(unit, name),
].length;

/// [unit] 里有没有「按住即开」的触发按钮。
bool _hasPressHold(CompilationUnit unit) =>
    callsNamed(unit, 'FushiMenuPressHold').isNotEmpty ||
    namedArgumentNodes(
      unit,
      'opensMenu',
    ).any((Expression value) => value.toSource() != 'false');

void main() {
  /// `lib/` 下直接打开菜单的文件（相对 `lib/`）。
  late final Map<String, SourceFile> sources = <String, SourceFile>{
    for (final SourceFile file in dartSourcesUnder('lib'))
      file.path.substring('lib/'.length): file,
  };
  late final List<String> openers = <String>[
    for (final MapEntry<String, SourceFile> e in sources.entries)
      if (mentionsAny(e.value.text, _openers) && _openerCalls(e.value.unit) > 0)
        e.key,
  ];

  test('点按打开菜单的按钮都接了按住即开', () {
    expect(openers, isNotEmpty, reason: '没扫到任何菜单调用：入口改名了，要同步 _openers');
    final List<String> violations = <String>[];
    for (final String rel in openers) {
      if (_exempt.containsKey(rel) || _hasPressHold(sources[rel]!.unit)) {
        continue;
      }
      final List<String>? triggers = _triggerFiles[rel];
      if (triggers == null) {
        violations.add('$rel：打开菜单，但没有按住即开的触发按钮');
        continue;
      }
      for (final String trigger in triggers) {
        final SourceFile? file = sources[trigger];
        if (file == null || !_hasPressHold(file.unit)) {
          violations.add('$trigger：画着 $rel 的触发按钮，但没有接按住即开');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '$_howToFix\n\n${violations.join('\n')}',
    );
  });

  test('登记项只减不增：已经不需要的条目要删', () {
    final Set<String> opening = openers.toSet();
    final List<String> stale = <String>[
      for (final String rel in <String>{..._exempt.keys, ..._triggerFiles.keys})
        if (!File('lib/$rel').existsSync())
          '$rel：文件不存在'
        else if (!opening.contains(rel))
          '$rel：不再直接打开菜单'
        else if (_hasPressHold(sources[rel]!.unit))
          '$rel：自己已经接了按住即开',
      for (final String rel in _exempt.keys)
        if (_triggerFiles.containsKey(rel)) '$rel：同时登记在两张表里',
    ];
    expect(
      stale,
      isEmpty,
      reason: '从 _exempt / _triggerFiles 删掉这些条目：\n${stale.join('\n')}',
    );
    expect(
      <String>[
        for (final MapEntry<String, String> e in _exempt.entries)
          if (e.value.trim().isEmpty) e.key,
      ],
      isEmpty,
      reason: '_exempt 每条都要写理由',
    );
  });

  test('检测只认真实调用与真实标记', () {
    CompilationUnit parse(String source) => parseString(content: source).unit;

    expect(
      _openerCalls(
        parse('''
Future<T?> showFushiMenu<T>() async => null; // showFushiMenu(
class FushiAnchoredPopoverRoute<T> { FushiAnchoredPopoverRoute(); }
const String hint = 'showFushiMenu(';
'''),
      ),
      0,
      reason: '声明、注释、字符串都不是打开菜单',
    );
    expect(
      _openerCalls(
        parse('''
void f() {
  showFushiMenu<int>(context: c);
  showFushiMenu(context: c);
  Navigator.of(c).push(FushiAnchoredPopoverRoute<void>(builder: b));
}
'''),
      ),
      3,
    );
    expect(
      _hasPressHold(
        parse('''
// FushiMenuPressHold(
final Object a = FushiIconButton(opensMenu: false);
'''),
      ),
      isFalse,
    );
    expect(
      _hasPressHold(
        parse('final Object a = FushiMenuPressHold(onOpen: null, child: b);'),
      ),
      isTrue,
    );
    expect(
      _hasPressHold(
        parse('final Object a = FushiIconButton(opensMenu: true);'),
      ),
      isTrue,
    );
  });
}
