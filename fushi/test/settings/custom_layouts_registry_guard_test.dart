// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_custom_layouts.dart';

/// 「外观 › 自定义布局」集中入口的守卫（拍板台 JONk4qmF8V：自定义布局拆出来统一
/// 管理）。
///
/// 一类问题：每加一个拖放布局编辑器，都要记得把它接进集中页，否则它又只能从
/// 某个播放器 / 阅读器内部的菜单里找到（歌词模式按钮、沉浸模式按钮、遥控器按钮
/// 原来就是这样漏掉的）。机制：[customLayoutEntries] 是唯一登记源，集中页从它
/// 派生；本守卫扫 `lib/` 里全部布局编辑器 widget，没登记就红。
/// 名字带 LayoutEditor 但编辑的不是界面布局的：卡片字段 HTML 的排版（加粗 / 颜色
/// 等文字格式），是内容编辑器。
const Set<String> _notUiLayouts = <String>{'SrsHtmlLayoutEditor'};

void main() {
  /// 布局编辑器的命名约定：公开 widget，类名以 `LayoutEditor` / `ControlEditor`
  /// 结尾。排除两类不是「一个编辑器」的：泛型底座 `ControlLayoutEditor` 本身、
  /// 只在外面套一层手机 / 平板目标切换的 `*TargetEditor`（它里面那个才是编辑器）。
  /// 按语法树认类声明（注释里的同名文本不算，regex_declaration_body_guard_test）。
  const Set<String> widgetBases = <String>{'StatelessWidget', 'StatefulWidget'};

  Set<String> scanEditors() {
    final Set<String> found = <String>{};
    for (final FileSystemEntity entity in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('.g.dart')) continue;
      final CompilationUnit unit = parseString(
        content: entity.readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit;
      for (final CompilationUnitMember d in unit.declarations) {
        if (d is! ClassDeclaration) continue;
        final String name = d.namePart.typeName.lexeme;
        if (name.startsWith('_')) continue;
        if (!name.endsWith('LayoutEditor') && !name.endsWith('ControlEditor')) {
          continue;
        }
        final String? base = d.extendsClause?.superclass.name.lexeme;
        if (!widgetBases.contains(base)) continue;
        if (name == 'ControlLayoutEditor') continue;
        if (name.endsWith('TargetEditor')) continue;
        if (_notUiLayouts.contains(name)) continue;
        found.add(name);
      }
    }
    return found;
  }

  test('every layout editor widget is registered in customLayoutEntries', () {
    final Set<String> scanned = scanEditors();
    // 扫描本身不能空转：已知编辑器一个都扫不到说明判据或路径坏了。
    expect(scanned, contains('ReaderControlLayoutEditor'));
    expect(scanned, contains('VideoRemoteControlEditor'));

    final Set<String> registered = <String>{
      for (final CustomLayoutEntry e in customLayoutEntries())
        e.editor.toString(),
    };
    expect(
      scanned.difference(registered),
      isEmpty,
      reason:
          '这些布局编辑器没接进「外观 › 自定义布局」：在 '
          'settings_schema_custom_layouts.dart 的 customLayoutEntries 里登记',
    );
    expect(
      registered.difference(scanned),
      isEmpty,
      reason: '登记表里有已不存在（或改了名）的编辑器',
    );
  });

  test('registry entries are unique and each lands in a visible section', () {
    final List<CustomLayoutEntry> entries = customLayoutEntries();
    expect(
      entries.map((CustomLayoutEntry e) => e.id).toSet().length,
      entries.length,
    );
    expect(
      entries.map((CustomLayoutEntry e) => e.editor).toSet().length,
      entries.length,
      reason: '一个编辑器只登记一次',
    );

    final SettingsDestination page = buildCustomLayoutsDestination();
    final Map<String, SettingsNavigationItem> rows =
        <String, SettingsNavigationItem>{
          for (final SettingsSection section in page.sections)
            for (final SettingsItem item in section.items)
              if (item is SettingsNavigationItem) item.id: item,
        };
    for (final CustomLayoutEntry entry in entries) {
      expect(rows.keys, contains(entry.id), reason: '${entry.id} 没落进任何小节');
    }
    expect(
      page.sections.where((SettingsSection s) => s.items.isEmpty),
      isEmpty,
      reason: '空小节',
    );
  });

  test('every entry opens a sub-page that actually hosts an editor', () {
    for (final CustomLayoutEntry entry in customLayoutEntries()) {
      // 对话框式编辑器（高级制卡布局）点行直接开对话框，没有子页。
      if (entry.open != null) continue;
      final SettingsDestination sub = entry.destination!();
      final bool hasEditor = sub.sections.any(
        (SettingsSection s) =>
            s.items.any((SettingsItem i) => i is SettingsCustomItem),
      );
      expect(hasEditor, isTrue, reason: '${entry.id} 子页里没有编辑器');
    }
  });
}
