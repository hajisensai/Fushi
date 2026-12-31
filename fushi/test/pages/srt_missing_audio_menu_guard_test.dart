import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// 反馈 IHgBrvHizT：「音频文件丢失」书卡必须在书架卡菜单里就能处理（不用进书），
/// 且不随听书模块门控——以前唯一出路「重新定位」挂在 `ModuleId.listening` 后面，
/// 关了听书模块就彻底关不掉提示。
void main() {
  final DartSource books = DartSource.file(
    'lib/src/pages/implementations/reader_history/books.part.dart',
  );

  test('card meta warning honours the dismissal', () {
    final String card = books.bodyCode('_buildSrtCard');
    expect(card, contains('_srtMissingAudio.showsWarning('));
    // gap-novelmisc-2：卡片 build 只读异步缓存的断链结论，不现场同步探盘。
    expect(card, contains('srtBookMissingAudioUidsProvider'));
  });

  test('shelf card menu carries the missing-audio actions, ungated', () {
    // BUG-5827：卡菜单由登记表（BookMenuAction）一处构建；处置项是登记在两种字幕书
    // 卡上的 missingAudioHandling，它的 case 只看「有没有这行字幕书」，不看模块。
    final String menu = nodesOf<SwitchMember>(books.body('_bookMenuAction'))
        .map(books.code)
        .singleWhere(
          (String member) =>
              member.startsWith('case BookMenuAction.missingAudioHandling:'),
        );
    expect(menu, contains('return _srtMissingAudioActions(menu, book);'));
    expect(menu, isNot(contains('listening')), reason: '处置项不能套在 listening 门控里');
    expect(menu, isNot(contains('ModuleId.')));
    final String table = File(
      'lib/src/pages/implementations/reader_history/book_menu_actions.part.dart',
    ).readAsStringSync();
    expect(table, contains('missingAudioHandling(_srtHosts)'));
    final String actions = books.bodyCode('_srtMissingAudioActions');
    expect(actions, isNot(contains('ModuleId.')));
    for (final String key in <String>[
      'audiobook_missing_audio_dismiss_action',
      'audiobook_missing_audio_undismiss_action',
      'audiobook_missing_audio_convert_action',
      'audiobook_missing_audio_restore_action',
    ]) {
      expect(actions, contains('t.$key'));
    }
  });
}
