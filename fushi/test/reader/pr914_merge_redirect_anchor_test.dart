import 'package:analyzer/dart/ast/ast.dart' show IfStatement, Block;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// PR#914 阻塞③：冷启动恢复重定向到「宿主正文章」时，必须把恢复目标（progress /
/// charOffset / charOffsetEnd）一起归零。
///
/// `_loadChapterDirectly` 拿阅读位置机的恢复目标建恢复脚本。`onLoadStop` 里的
/// TODO-1128 重定向原来只改章号，锚原封不动 —— 于是宿主章会被按**旧章**的位置恢复。
///
/// 真实可达路径：合并关闭时用户往回翻到独立插图章 → `_handlePageTurnLimit` 走
/// `progress:0.99`；纯图片章 `totalChars==0` 让真实滚动值永远覆盖不掉它，退出落库
/// `normCharOffset=9900`。合并默认翻成 ON 后冷开该书 → 重定向到宿主正文章却保留
/// 0.99 → 整章正文被跳过。
///
/// 现在章号与恢复目标 / 可信位置都归位置机，重定向是一条事件（`SectionRedirected`），
/// 「三项一起归章首」是位置机的行为测（fushi_engine
/// `test/epub/reading_position_machine_test.dart`「TODO-1128」）。本守卫钉的是三个
/// 重定向点都走这条事件（或在导航前自己归零），不再各写各的。
void main() {
  test('onLoadStop 的宿主章重定向交给位置机（PR#914 ③）', () {
    final String block = redirect('webview');
    expect(
      block,
      contains('_dispatchPosition(SectionRedirected(section: hostChapter));'),
      reason: '保留旧章 progress（可能是 0.99）= 冷开被甩到宿主章章末（PR#914 ③）',
    );
  });

  test('另两个重定向点仍保持同一归零口径（防单点漂移）', () {
    final DartSource nav = DartSource.file(
      'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
    );
    final IfStatement branch = nodesOf<IfStatement>(
      nav.body('_navigateToChapter'),
    ).singleWhere((s) => s.expression.toSource() == 'resolvedChapter != index');
    final String navBlock = nav.code(branch.thenStatement);
    expect(
      nav.bodyCode('_navigateToChapter'),
      contains('final int resolvedChapter = _resolveNavChapter(index);'),
    );
    expect(navBlock, contains('progress = 0.0;'));
    expect(navBlock, contains('charOffset = null;'));
    expect(navBlock, contains('charOffsetEnd = -1;'));

    final String chromeBlock = redirect('chrome');
    expect(
      chromeBlock,
      contains('_dispatchPosition(SectionRedirected(section: hostChapter));'),
    );
  });
}

String redirect(String part) {
  final DartSource page = DartSource.file(
    'lib/src/pages/implementations/reader_fushi/$part.part.dart',
  );
  final IfStatement branch = nodesOf<IfStatement>(page.units.single)
      .singleWhere(
        (s) => s.expression.toSource() == 'hostChapter != _currentChapter',
      );
  final Block surrounding = branch.parent! as Block;
  final int at = surrounding.statements.indexOf(branch);
  expect(at, greaterThan(0));
  expect(
    page.code(surrounding.statements[at - 1]),
    contains('final int hostChapter = _resolveNavChapter(_currentChapter);'),
  );
  expect(
    page.code(surrounding.statements[at + 1]),
    contains(
      part == 'webview'
          ? '_loadChapterDirectly(_currentChapter);'
          : 'if (_lyrics.mode)',
    ),
  );
  return page.code(branch.thenStatement);
}
