// PR#457 审查 §10-5 守卫（源码扫描层）：设置页 Lapis 区两个真缺陷不得回归。
//
// 1. `_restoreLapisBackup` 的在途标记 `_lapisBusy` 原本在 `listBackups()` 之后
//    才置位 —— 那段异步窗口里 `_lapisBusy ? null : ...` 的门还开着，连点两下
//    会开出两条恢复流程写同一个 note type。要求：置位必须先于本方法的第一个
//    `await`。
// 2. Lapis CSS 编辑器持有的 controller 必须随页面 dispose。旧弹窗曾在
//    `setLapisCustomCss` 抛错时漏掉 controller；改成独立页面后生命周期守卫移到
//    `LapisStyleEditorPage.dispose`。
//
// 这两条都是时序/生命周期，widget 测试要真跑整个 Anki 设置页（依赖 AppModel /
// 平台通道），源码扫描是本仓能落地的最强层。
import 'package:analyzer/dart/ast/ast.dart'
    show Expression, IfStatement, ReturnStatement;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  late final DartSource pageAst;
  late final DartSource editorAst;

  setUpAll(() {
    pageAst = DartSource.library(
      'lib/src/pages/implementations/anki_settings_page.dart',
    );
    editorAst = DartSource.library('lib/src/anki/lapis_style_editor_page.dart');
  });

  test('_restoreLapisBackup 在第一个 await 之前就置 _lapisBusy', () {
    final String body = pageAst.bodyCode('_restoreLapisBackup');
    final int busyAt = body.indexOf('_lapisBusy = true');
    final int awaitAt = body.indexOf('await ');
    expect(busyAt, greaterThanOrEqualTo(0), reason: '在途标记没了？');
    expect(awaitAt, greaterThanOrEqualTo(0));
    expect(
      busyAt,
      lessThan(awaitAt),
      reason: '_lapisBusy 必须先于任何 await 置位，否则连点两下能开两条恢复流程',
    );
    expect(
      body,
      contains('finally'),
      reason: '置位后必须在 finally 里复位，异常路径不能把按钮永久卡死',
    );
  });

  test('_runRestoreLapisBackup 的刷新失败仍会呈现给用户（不落 finally）', () {
    // 回归守卫：把 refreshSettingsFromStore 放进 finally 会让它跑到 catch 之外，
    // 抛出即成为没人接的异步异常——页面继续显示恢复前的值，用户什么也看不到。
    // 那正是本 PR 要修的「谎报」同一类问题，不能在修它的过程中引入。
    final String body = pageAst.bodyCode('_runRestoreLapisBackup');
    expect(
      body.contains('finally'),
      isFalse,
      reason: 'finally 里的 await 抛出会绕过 catch，变成未捕获异步异常',
    );
    final int refreshAt = body.indexOf('refreshSettingsFromStore');
    expect(refreshAt, greaterThanOrEqualTo(0), reason: '刷新调用没了？');
    expect(
      body.indexOf('catch', refreshAt),
      greaterThan(refreshAt),
      reason: '刷新必须被 catch 包住，失败要走 restore_failed 提示',
    );
    expect(body, contains('anki_lapis_restore_failed'));
  });

  test('字段映射保留为独立子页，首页只展示配置入口', () {
    final DartSource schemaAst = DartSource.library(
      'lib/src/settings/settings_schema_card_creation.dart',
    );
    final List<Expression> entryCalls =
        callsNamed(schemaAst.unit, 'SettingsNavigationItem')
            .where(
              (Expression e) => sameCode(
                namedArgumentsOf(e)['id']?.toSource() ?? '',
                "'card_creation.fields.open'",
              ),
            )
            .toList();
    expect(entryCalls, hasLength(1), reason: '非 Lapis 卡型仍需要全量字段映射入口');
    final String entry = schemaAst.code(entryCalls.single);
    expect(entry, contains('title: t.anki_field_mappings'));
    expect(entry, contains('isConfigured'));
    expect(entry, contains('child:'));
    expect(entry, contains('_buildAnkiPanel('));
    expect(entry, contains('AnkiSettingsPanel.fields'));

    final String panelFactory = schemaAst.bodyCode('_buildAnkiPanel');
    expect(panelFactory, contains('AnkiSettingsBody(panel: panel)'));

    final List<IfStatement> panelGuards = <IfStatement>[
      for (final IfStatement s in nodesOf<IfStatement>(
        pageAst.body('build', owner: '_AnkiSettingsBodyState'),
      ))
        if (sameCode(s.expression.toSource(), 'widget.panel != null')) s,
    ];
    expect(panelGuards, hasLength(1));
    final String routing = pageAst.code(panelGuards.single);
    expect(routing, contains('if (widget.panel != null)'));
    expect(routing, contains('AnkiSettingsPanel.fields =>'));
    expect(routing, contains('_buildFieldsPanel(uiState, vm)'));

    final List<ReturnStatement> mainReturns = <ReturnStatement>[
      for (final ReturnStatement r in nodesOf<ReturnStatement>(
        pageAst.body('build', owner: '_AnkiSettingsBodyState'),
      ))
        if (pageAst.code(r).contains('FushiEntranceScope(')) r,
    ];
    expect(mainReturns, hasLength(1));
    expect(
      pageAst.code(mainReturns.single),
      isNot(contains('_buildFieldMappings(')),
      reason: '首页不应再平铺低频的全量字段映射表单',
    );

    final String fieldsPanel = pageAst.bodyCode('_buildFieldsPanel');
    expect(fieldsPanel, contains('title: t.anki_field_mappings'));
    expect(fieldsPanel, contains('_buildFieldMappings(settings, vm)'));
    expect(
      fieldsPanel,
      contains("id: 'card_creation.anki.field_mappings'"),
      reason: '搜索命中必须定位到子页真实字段映射表单',
    );
  });

  test('LapisStyleEditorPage 随页面 dispose 高级 CSS controller', () {
    final String body = editorAst.bodyCode(
      'dispose',
      owner: '_LapisStyleEditorPageState',
    );
    expect(body, contains('_advancedCssController'));
    expect(body, contains('removeListener(_handleAdvancedCssChanged)'));
    expect(
      body,
      contains('dispose()'),
      reason: '独立编辑页退出时必须释放 TextEditingController',
    );
  });
}
