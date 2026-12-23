import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_settings_sheet.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_guard.dart';

/// 漫画阅读器的「保存 / 分享 / 复制图片」与小说正文、插图册、缩放看图共用
/// 一套动作本体（`reader/image_actions_sheet.dart` 的 `runImageAction`；保存 =
/// 手机写系统相册、桌面另存为）。旧实现把页图复制进 app 自己的
/// `<书目录>/saved/...` 并受「保存目录」设置控制——用户 2026-10-25 拍板统一，
/// 这里钉住不许长回第二份保存实现。
List<MethodInvocation> _callsIn(AstNode root, String name) {
  final _CallsNamed finder = _CallsNamed(name);
  root.accept(finder);
  return finder.calls;
}

class _CallsNamed extends RecursiveAstVisitor<void> {
  _CallsNamed(this.name);

  final String name;
  final List<MethodInvocation> calls = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == name) calls.add(node);
    super.visitMethodInvocation(node);
  }
}

void main() {
  String read(String path) =>
      maskComments(File(path).readAsStringSync().replaceAll('\r\n', '\n'));

  String slice(String source, String start, String end) {
    final int s = source.indexOf(start);
    expect(s, isNonNegative, reason: '找不到起始标记：$start');
    final int e = source.indexOf(end, s + start.length);
    expect(e, isNonNegative, reason: '找不到结束标记：$end');
    return source.substring(s, e);
  }

  // 落点动作（右键菜单 / 长按页图 / 图片动作 / 设为封面）归
  // MangaPageActionsController，页内 JS 消息归 MangaWebViewBridge（L4 第三轮）。
  const String actionsPath =
      'lib/src/media/manga/reader/page/manga_page_actions_controller.dart';
  const String bridgePath =
      'lib/src/media/manga/reader/page/manga_webview_bridge.dart';

  String tail(String source, String start) {
    final int s = source.indexOf(start);
    expect(s, isNonNegative, reason: '找不到起始标记：$start');
    return source.substring(s);
  }

  test('漫画右键菜单的图片动作走全局图片动作实现', () {
    final String source = read(actionsPath);

    final String runner = slice(
      source,
      'Future<void> _runPageImageAction(',
      'Future<void> _setPageAsCover(int pageIndex)',
    );
    // 动作本体只有全局 runImageAction 一份：恰好一次、等它做完，原样传入动作与页图。
    final List<MethodInvocation> runs = _callsIn(
      DartSource.file(actionsPath).body('_runPageImageAction'),
      'runImageAction',
    );
    expect(runs, hasLength(1));
    expect(runs.single.realTarget, isNull, reason: '全局函数，不是某个对象的方法');
    expect(runs.single.parent, isA<AwaitExpression>());
    expect(
      runs.single.argumentList.arguments
          .skip(1)
          .map((Argument a) => a.toSource())
          .toList(),
      <String>['action', 'file'],
    );
    expect(runner, isNot(contains('.copy(')), reason: '不得自己复制文件落盘');
    // BUG-4717（反馈 NfaXdQeLyD）：取右键落点那一页，不是当前跨页主页。
    expect(
      runner,
      contains('await _host.pageActionsHostPageFileAt(pageIndex);'),
    );
    expect(runner, isNot(contains('CurrentPageFile')));

    final String menu = tail(
      source,
      'Future<void> showContextMenu(String payloadJson)',
    );
    // 只认调用形态，不认缩进：外层嵌套一变 `dart format` 就换缩进。
    expect(
      menu,
      matches(
        RegExp(r'imageActionsFor\(\s*defaultTargetPlatformForImageSave\(\),'),
      ),
      reason: '图片项按平台列，与长按面板同一判据',
    );
    expect(menu, contains('imageActionLabel(imageAction)'));
    // BUG-4717（反馈 NfaXdQeLyD）：双页跨页右键左页却复制出右页。图片项与「设为封面」
    // 绑 payload 的落点页号，没落在页上就不列，不回落当前页。
    expect(menu, contains('mangaHitPageIndex('));
    expect(menu, contains('if (hitPage != null) ...<PopupMenuEntry'));
    expect(menu, contains('_runPageImageAction(action.imageAction!, hitPage)'));
    expect(menu, contains('_setPageAsCover(hitPage)'));
    expect(menu, isNot(contains('CurrentPageFile')));
    final String cover = slice(
      source,
      'Future<void> _setPageAsCover(int pageIndex)',
      'Future<void> showContextMenu(',
    );
    expect(
      cover,
      contains('await _host.pageActionsHostPageFileAt(pageIndex);'),
    );
    expect(cover, isNot(contains('CurrentPageFile')));
    expect(menu, isNot(contains('shareImageFile(')));
    expect(menu, isNot(contains('copyImageFileToClipboard(')));

    // 旧保存实现与它读的「保存目录」设置都已删除。
    for (final String path in <String>[
      actionsPath,
      'lib/src/media/manga/reader/manga_fushi_page.dart',
    ]) {
      final String file = read(path);
      expect(file, isNot(contains('_saveCurrentMangaPage')), reason: path);
      expect(file, isNot(contains('_saveDirectory')), reason: path);
      expect(file, isNot(contains("'saved'")), reason: path);
    }
  });

  test('触屏长按页图弹全局图片动作面板，作用于被按住的那一页', () {
    final String bridge = read(bridgePath);
    expect(bridge, contains("handlerName: 'onMangaPageLongPress'"));
    expect(
      bridge,
      contains('unawaited(_actions.onPageLongPress(args[0] as String));'),
    );
    final String handler = slice(
      read(actionsPath),
      'Future<void> onPageLongPress(String payloadJson)',
      'MangaLookupSentence? _hitSentenceAt(',
    );
    expect(
      handler,
      contains('mangaHitPageIndex('),
      reason: '与右键菜单同一落点页号口径：越界页号不得被夹到首 / 末页',
    );
    expect(
      handler,
      contains('await _host.pageActionsHostPageFileAt(pageIndex);'),
      reason: '取被按住那页，不是当前页',
    );
    expect(handler, isNot(contains('CurrentPageFile')));
    expect(handler, contains('fushiLiftHaptic(context);'));
    expect(
      handler,
      matches(
        RegExp(r'await showImageActionsSheet\(\s*context,\s*file: file,'),
      ),
    );
  });

  test('OCR 文本复制（反馈 hjUlprxxKI）：长按面板与右键菜单都按落点给复制项', () {
    final String source = read(actionsPath);
    final String longPress = slice(
      source,
      'Future<void> onPageLongPress(String payloadJson)',
      'MangaLookupSentence? _hitSentenceAt(',
    );
    expect(longPress, contains('_ocrCopyTextsAt(decoded)'));
    expect(longPress, contains('ImageSheetExtraAction('));
    expect(longPress, contains("id: 'manga_favorite_text'"));
    expect(longPress, contains('favorite.apply('));
    expect(longPress, contains('t.manga_ocr_copy_text'));
    expect(longPress, contains('t.manga_ocr_copy_page_text'));

    final String resolver = slice(
      source,
      '_MangaOcrCopyTexts _ocrCopyTextsAt(',
      'Future<void> _runPageImageAction(',
    );
    // 文本真值在 Dart 侧按页 OCR 块算，与查词 / 朗读同一次分组，不读 DOM 文字。
    expect(resolver, contains('mangaSentenceGroupCopyText(image,'));
    expect(resolver, contains('mangaPageCopyText(image,'));
    expect(resolver, contains('Clipboard.setData(ClipboardData(text: text))'));

    final String menu = tail(
      source,
      'Future<void> showContextMenu(String payloadJson)',
    );
    expect(menu, contains('_ocrCopyTextsAt(decoded)'));
    expect(menu, contains("decoded['selectedText']"));
    expect(menu, contains('value: _MangaContextAction.favoriteText'));
    expect(menu, contains('case _MangaContextAction.favoriteText:'));
    expect(menu, contains('favorite.apply('));
    expect(menu, contains('value: _MangaContextAction.copyText'));
    expect(menu, contains('value: _MangaContextAction.copyPageText'));
    expect(menu, contains('case _MangaContextAction.copyText:'));
    expect(menu, contains('case _MangaContextAction.copyPageText:'));
  });

  test('「保存目录」设置不再出现在漫画阅读设置里', () {
    final Set<String> keys = <String>{
      for (final MangaReaderPreferenceDescriptor d
          in mangaReaderPreferenceDescriptors(<String>{}))
        d.key,
    };
    expect(keys, isNot(contains('saveDirectory')));
    expect(
      const MangaReaderPreferences().toJson().containsKey('saveDirectory'),
      isFalse,
    );
    // 旧存档里的冻结键只是不再读取：带着它解析不报错，也不会被当成覆盖项留下。
    expect(
      MangaReaderPreferences.normalizedOverride(<String, Object?>{
        'saveDirectory': 'flat',
      }),
      isEmpty,
    );
  });
}
