import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 视频「字幕」分类里外挂字幕行的长按 / 右键「删除字幕文件」入口的源码守卫。
///
/// 行为住在 `_VideoFushiPageState` 的 part（`subtitle.part.dart`）里，字幕轨行由
/// State 的十几个私有字段驱动，脱离整个视频页（media_kit 播放器）无法实例化，
/// 所以按本仓惯例锁调用点不变量：
///  - 四处外挂字幕行（主 / 副 × 本地 / 远端导入）都经 `_withSubtitleFileMenu` 包装
///    （远端两处经共享行模型 `_remoteSubtitleFileTile` 包，BUG-3984）；
///  - 包装只给外挂源挂手势，内嵌轨原样返回（没有可删的东西、不给菜单）；
///  - 长按与右键都落到同一个菜单；菜单坐标交统一右键菜单 showFushiContextMenu 换算（BUG-781）；
///  - 删除前经共享 FushiDestructiveConfirmDialog 二次确认并显示路径；菜单与对话框
///    都经 guardOverlay 归还焦点；
///  - **先**清掉当前主 / 副字幕的 cue 与持久化指针，**再**删文件（顺序不是风格：
///    file.delete() 是一次真 IO await，用户在这期间退出视频页就不再 mounted，后面
///    每道 mounted 门会把持久化清理一起挡掉，于是文件没了而指针还指着它，BUG-081
///    落库的 cue 会把已删字幕显示回来且列表里找不到它）：主字幕清回 `null` 无偏好
///    （不是 `off:` 显式关闭——删错档
///    ≠ 不要字幕，下次起播仍要自动选 sidecar / 内嵌轨），副字幕复用既有关闭路径；
///    再从枚举 / 登记两份列表都移除（渲染是两份合并，只删一份会合回来）。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  void expectFileMenu(Expression menu, String source) {
    final ArgumentList args = (menu as MethodInvocation).argumentList;
    expect(args.arguments.take(3).map((Argument a) => a.toSource()), <String>[
      'context',
      'controller',
      source,
    ]);
    expect(
      args.arguments[3].argumentExpression,
      same(callsNamed(menu, 'FushiListTileControl').single),
    );
  }

  // 本机入口直接包菜单，远端由共享行模型在确认是本机档后再包。
  for (final (String kind, String local, String remote)
      in const <(String, String, String)>[
        ('主', '_libraryPrimarySubtitleRows', '_remotePrimarySubtitleRows'),
        (
          '副',
          '_buildLibrarySecondarySubtitleRows',
          '_buildRemoteSecondarySubtitleRows',
        ),
      ]) {
    test('$kind字幕轨行：本地列表 + 远端导入档案两处外挂行都挂上下文菜单', () {
      final FunctionBody library = page.body(local);
      final FunctionBody host = page.body(remote);
      expectFileMenu(
        callsNamed(library, '_withSubtitleFileMenu').single,
        'source',
      );
      expect(callsNamed(library, '_remoteSubtitleFileTile'), isEmpty);
      expect(callsNamed(host, '_remoteSubtitleFileTile'), hasLength(1));
      expect(callsNamed(host, '_withSubtitleFileMenu'), isEmpty);
    });
  }

  test('远端行模型：本机档行包删除菜单，后端默认字幕行不可删', () {
    final FunctionBody tile = page.body('_remoteSubtitleFileTile');
    expect(variableInitializerIn(tile, 'local').toSource(), 'entry.local');
    final IfStatement backend = nodesOf<IfStatement>(tile).singleWhere(
      (IfStatement s) => s.expression.toSource() == 'local == null',
    );
    final ReturnStatement backendRow = nodesOf<ReturnStatement>(
      backend.thenStatement,
    ).single;
    expect(
      backendRow.expression,
      same(callsNamed(backendRow, 'FushiListTileControl').single),
    );
    final Expression menu = callsNamed(tile, '_withSubtitleFileMenu').single;
    expect(menu.parent, isA<ReturnStatement>());
    expect(menu.offset, greaterThan(backend.end));
    expectFileMenu(menu, 'local');
  });

  test('包装器：只给外挂源挂手势，内嵌轨原样返回；长按与右键落同一菜单', () {
    final FunctionBody wrap = page.body('_withSubtitleFileMenu');
    final Statement bypass = singleStatement(
      wrap,
      'if (source.isEmbedded) return row;',
    );
    final Expression trigger = callsNamed(wrap, 'ContextMenuTrigger').single;
    expect(trigger.offset, greaterThan(bypass.end));
    expect(callsNamed(wrap, '_showSubtitleFileMenu'), hasLength(2));
    expect(
      countExpressions(
        namedArgumentOf(trigger, 'onInvoke')!,
        '_showSubtitleFileMenu(context, controller, source, position)',
      ),
      1,
    );
    expect(
      countExpressions(
        namedArgumentIn(trigger, 'onLongPressStart'),
        '_showSubtitleFileMenu(context, controller, source, d.globalPosition)',
      ),
      1,
    );
  });

  MethodInvocation guardedDialog(FunctionBody body, String name, String type) {
    final MethodInvocation guard =
        callsNamed(body, 'guardOverlay').single as MethodInvocation;
    expect(receiverOf(guard)?.toSource(), '_focusOwnership');
    expect(guard.parent, isA<AwaitExpression>());
    final FunctionExpression callback =
        guard.argumentList.arguments.single.argumentExpression
            as FunctionExpression;
    final MethodInvocation dialog =
        callsNamed(callback, name).single as MethodInvocation;
    expect((callback.body as ExpressionFunctionBody).expression, same(dialog));
    expect(dialog.typeArguments?.toSource(), type);
    return dialog;
  }

  test('菜单：抽取时不弹，统一窗口坐标、唯一删除项并经 guardOverlay 归还焦点', () {
    final FunctionBody menu = page.body('_showSubtitleFileMenu');
    final MethodInvocation popup = guardedDialog(
      menu,
      'showFushiContextMenu',
      '<bool>',
    );
    expect(
      singleStatement(menu, 'if (_subtitleLoadingShown) return;').offset,
      lessThan(popup.offset),
    );
    expect(
      namedArgumentOf(popup, 'globalPosition')?.toSource(),
      'globalPosition',
    );
    expect(identifiersIn(menu), isNot(contains('RelativeRect')));
    expect(callsNamed(menu, 'PopupMenuItem'), isEmpty);
    final Expression item = callsNamed(menu, 'FushiPopupMenuItem').single;
    expect((item as MethodInvocation).typeArguments?.toSource(), '<bool>');
    expect(
      namedArgumentOf(item, 'label')?.toSource(),
      't.video_subtitle_delete',
    );
    expect(
      singleStatement(
        menu,
        'await _deleteSubtitleFile(controller, source);',
      ).offset,
      greaterThan(popup.end),
    );
  });

  test('删除：先确认（共享销毁确认框、带路径），再清当前主 / 副字幕，然后才删文件，最后从两份列表移除', () {
    final FunctionBody del = page.body('_deleteSubtitleFile');
    final MethodInvocation confirm = guardedDialog(
      del,
      'showAppDialog',
      '<FushiDestructiveConfirmResult>',
    );
    final Expression dialog = callsNamed(
      confirm,
      'FushiDestructiveConfirmDialog',
    ).single;
    expect(
      namedArgumentOf(dialog, 'message')?.toSource(),
      't.video_subtitle_delete_confirm(path: path)',
    );
    expect(callsNamed(del, 'AlertDialog'), isEmpty);
    final Statement gate = singleStatement(
      del,
      'if (confirmed == null || !mounted) return;',
    );
    expect(gate.offset, greaterThan(confirm.end));
    final Statement primary = singleStatement(
      del,
      'await _forgetDeletedSubtitleSelection(controller);',
    );
    final Statement secondary = singleStatement(
      del,
      'await _driver.subtitleRoute.turnOffSecondary(controller);',
    );
    final Statement remove = singleStatement(del, 'await file.delete();');
    for (final Statement clear in <Statement>[primary, secondary]) {
      expect(
        clear.offset,
        allOf(greaterThan(gate.end), lessThan(remove.offset)),
        reason: '先停止引用，再销毁文件；否则删除期间退出视频页会残留已删字幕的持久化选择',
      );
    }
    expect(
      page.code(del),
      contains("'[video-playback] delete external subtitle failed"),
    );
    expect(callsNamed(del, '_selectSubtitleOff'), isEmpty);
    expect(callsNamed(del, '_clearRemoteSubtitle'), isEmpty);
    expect(
      countExpressions(del, 'sameExternalSubtitlePathForMenu(source, primary)'),
      1,
    );
    for (final (String owner, String method) in const <(String, String)>[
      ('_LibrarySubtitleRoute', '_selectSecondarySubtitleOff'),
      ('_RemoteSubtitleRoute', '_clearRemoteSecondarySubtitle'),
    ]) {
      expect(
        sameCode(
          page.declarationCode('turnOffSecondary', owner: owner),
          'Future<void> turnOffSecondary(VideoPlayerController controller) => _state.$method(controller);',
        ),
        isTrue,
      );
    }
    final Statement enumerated = singleStatement(
      del,
      '_subtitleMenuSources = _subtitleMenuSources.where(notDeleted).toList();',
    );
    final Statement imported = singleStatement(
      del,
      'session.state.importedSubtitleSources = session.state.importedSubtitleSources.where(notDeleted).toList();',
    );
    expect(enumerated.offset, greaterThan(remove.end));
    expect(imported.offset, greaterThan(enumerated.end));
  });

  test('清当前主字幕：落 null（无偏好）而非 off: 哨兵，三种落库形状齐全', () {
    final FunctionBody forget = page.body('_forgetDeletedSubtitleSelection');
    expect(
      hasStatement(forget, 'controller.setCues(const <AudioCue>[]);'),
      isTrue,
    );
    expect(
      countExpressions(
        forget,
        '_subtitleStore.savePrimary(_progressKeyOf(choice.session), null)',
      ),
      1,
    );
    expect(
      identifiersIn(forget),
      isNot(contains('remoteSubtitleUserDismissed')),
    );
    expect(identifiersIn(forget), isNot(contains('SubtitleTrackOff')));
    expect(hasAssignment(forget, '_currentSubtitleSource', 'null'), isTrue);
  });
}
