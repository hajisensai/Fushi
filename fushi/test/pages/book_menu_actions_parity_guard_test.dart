import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart'
    show BookMenuAction, BookMenuHost, bookBackedSrtCardExemptions;

import '../helpers/source_guard.dart';
import 'reader_history_source_corpus.dart';

/// BUG-5827：一本书配上音频后，书架上它的书卡被有声书卡（配对 `srt_books` 行）顶替，
/// 而有声书卡的菜单是另一份手抄清单——书卡后加的「制作有声书」「追踪」「同一作品」
/// 「统计」「打开文件位置」都没抄过去，有声书工作室就从书架上消失了。
///
/// 现在每个动作只在 [BookMenuAction] 登记一次，两张卡由同一个构建点派生。本守卫钉住：
/// 书卡上的动作不在有声书卡上时，必须在 [bookBackedSrtCardExemptions] 里写明理由；
/// 菜单入口不能绕开登记表另起炉灶。（参照 `op_catalog_ratchet_guard_test.dart`。）
void main() {
  group('登记表：书卡动作不能悄悄缺席有声书卡', () {
    test('书卡上的动作，要么也在有声书卡上，要么有写明理由的豁免', () {
      final List<String> missing = <String>[
        for (final BookMenuAction action in BookMenuAction.values)
          if (action.hosts.contains(BookMenuHost.bookCard) &&
              !action.hosts.contains(BookMenuHost.bookBackedSrtCard) &&
              (bookBackedSrtCardExemptions[action]?.trim() ?? '').isEmpty)
            action.name,
      ];
      expect(
        missing,
        isEmpty,
        reason:
            '这些书卡动作没登记到有声书卡（BookMenuHost.bookBackedSrtCard），也没在 '
            'bookBackedSrtCardExemptions 里写理由：$missing',
      );
    });

    test('豁免不过期：被豁免的动作确实只在书卡上', () {
      for (final MapEntry<BookMenuAction, String> e
          in bookBackedSrtCardExemptions.entries) {
        expect(
          e.key.hosts.contains(BookMenuHost.bookCard),
          isTrue,
          reason: '${e.key.name} 不在书卡上，豁免没有意义',
        );
        expect(
          e.key.hosts.contains(BookMenuHost.bookBackedSrtCard),
          isFalse,
          reason: '${e.key.name} 已登记到有声书卡上，删掉过期的豁免',
        );
      }
    });

    test('BUG-5827 报出的几项都在有声书卡上（不许靠豁免退回去）', () {
      for (final BookMenuAction action in <BookMenuAction>[
        BookMenuAction.makeAudiobook,
        BookMenuAction.tracking,
        BookMenuAction.workLinks,
        BookMenuAction.stats,
        BookMenuAction.fileLocation,
        BookMenuAction.remoteAudiobookRefetch,
      ]) {
        expect(
          action.hosts.contains(BookMenuHost.bookBackedSrtCard),
          isTrue,
          reason: '${action.name} 必须出现在顶替书卡的有声书卡上',
        );
        expect(bookBackedSrtCardExemptions.containsKey(action), isFalse);
      }
    });

    test('没有书行的纯字幕书卡不登记按书行落地的动作', () {
      final List<String> wrong = <String>[
        for (final BookMenuAction action in BookMenuAction.values)
          if (action.needsBookRow &&
              action.hosts.contains(BookMenuHost.standaloneSrtCard))
            action.name,
      ];
      expect(wrong, isEmpty, reason: '纯字幕书没有 epub_books 行：$wrong');
    });

    test('有声工作台：导入类入口排在制作类入口之前（拍板 Ew0AxAgycu）', () {
      final List<BookMenuAction> entries = <BookMenuAction>[
        for (final BookMenuAction a in BookMenuAction.values)
          if (a.isAudioWorkbenchEntry) a,
      ];
      expect(entries, <BookMenuAction>[
        BookMenuAction.importAudiobook,
        BookMenuAction.reimportAudiobook,
        BookMenuAction.removeAudiobook,
        BookMenuAction.importMangaAudio,
        BookMenuAction.makeAudiobook,
        BookMenuAction.mangaAudioWorkbench,
      ]);
      // 入口组本身三种卡都有（组内各项各看登记表）。
      expect(BookMenuAction.audioWorkbench.hosts, BookMenuHost.values.toSet());
    });
  });

  group('构建点：两张卡都只经登记表出菜单（源码守卫）', () {
    final String src = readReaderHistorySource();

    test('书卡与字幕书卡的菜单函数只委托给 _bookMenuActions', () {
      for (final String signature in <String>[
        'List<DialogAction> _epubExtraActions(',
        'List<DialogAction> _srtExtraActions(',
      ]) {
        final String body = methodBody(src, signature);
        expect(body, contains('_bookMenuActions('), reason: signature);
        expect(
          RegExp(r'Dialog\w*Action\(').hasMatch(body),
          isFalse,
          reason: '$signature 不得在登记表之外手写菜单项',
        );
      }
    });

    test('构建点按登记表过滤卡片种类，分派是穷尽 switch', () {
      final String build = methodBody(
        src,
        'List<DialogAction> _bookMenuActions(',
      );
      expect(build, contains('BookMenuAction.values'));
      expect(build, contains('action.hosts.contains(target.host)'));
      final String perAction = methodBody(
        src,
        'List<DialogAction> _bookMenuAction(',
      );
      expect(perAction, contains('switch (action)'));
      expect(
        perAction,
        isNot(contains('default:')),
        reason: '不留 default：新登记的动作没写实现就编译不过',
      );
    });

    test('工作台组内每一项都先问登记表', () {
      // 菜单与详情页共用的那份判据。
      final String workbench = methodBody(
        src,
        '_BookAudioEntries _bookAudioEntries(',
      );
      for (final BookMenuAction entry in BookMenuAction.values.where(
        (BookMenuAction a) => a.isAudioWorkbenchEntry,
      )) {
        expect(
          workbench,
          contains('offers(BookMenuAction.${entry.name})'),
          reason: '${entry.name} 要按登记表决定出不出现',
        );
      }
      // 有声书工作室只有一个判据（阅读器听书入口 / 有声书面板同一个）。
      expect(workbench, contains('audiobookStudioAvailable('));
    });

    test('书卡与合集成员卡同一个入口（BUG-2969），「移出合集」也走登记表', () {
      final String epubMenu = methodBody(
        src,
        'Future<void> _showEpubItemMenu(',
      );
      expect(
        epubMenu,
        contains('removeFromCollection: removeFromCollection'),
        reason: '合集语境经同一构建点补「移出合集」、藏「加入合集」',
      );
      expect(epubMenu, isNot(contains('_removeFromCollectionActions(')));
      final String srtMenu = methodBody(
        src,
        'Future<void> _showSrtBookDialog(',
      );
      expect(srtMenu, contains('removeFromCollection: removeFromCollection'));
    });
  });
}
