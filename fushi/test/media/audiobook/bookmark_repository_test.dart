import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_audio/fushi_audio.dart';

void main() {
  late FushiDatabase db;
  late BookmarkRepository repo;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = BookmarkRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('stores bookmarks as rows and removes by stable id', () async {
    final first = Bookmark(
      sectionIndex: 1,
      normCharOffset: 1000,
      label: 'first',
      createdAt: DateTime.utc(2026, 5, 15, 1),
      bookUid: 'Book',
      bookTitle: 'Book',
    );
    final second = Bookmark(
      sectionIndex: 2,
      normCharOffset: 2000,
      label: 'second',
      createdAt: DateTime.utc(2026, 5, 15, 2),
      bookUid: 'Book',
      bookTitle: 'Book',
    );

    final int firstId = await repo.addBookmark('Book', first);
    final int secondId = await repo.addBookmark('Book', second);

    await repo.removeBookmarkById(secondId);
    final bookmarks = await repo.getBookmarks('Book');

    expect(bookmarks, hasLength(1));
    expect(bookmarks.single.id, firstId);
    expect(bookmarks.single.label, 'first');
  });

  group('编辑标题 / 备注（v188，反馈 8li6TW_S6h）', () {
    final DateTime createdAt = DateTime.fromMillisecondsSinceEpoch(1000);

    Future<int> add({String label = '第二章'}) => repo.addBookmark(
      'Book',
      Bookmark(
        sectionIndex: 1,
        normCharOffset: 1000,
        label: label,
        createdAt: createdAt,
        bookUid: 'Book',
        pageInChapter: 3,
        totalPagesInChapter: 9,
        charOffset: 512,
        chapterKey: 'ch-1',
      ),
    );

    test('只改标题与备注：定位锚点、自动标题、创建时间都不动', () async {
      final int id = await add();
      final Bookmark? saved = await repo.editBookmarkText(
        id,
        customTitle: ' 名场面 ',
        note: '第一行\n第二行\n',
        now: DateTime.fromMillisecondsSinceEpoch(5000),
      );
      final Bookmark read = (await repo.getBookmarks('Book')).single;
      expect(read.toJson(), saved!.toJson());
      expect(read.toJson(), <String, Object?>{
        'id': id,
        'sectionIndex': 1,
        'normCharOffset': 1000,
        'label': '第二章',
        'createdAt': createdAt.toIso8601String(),
        'bookKey': 'Book',
        'pageInChapter': 3,
        'totalPagesInChapter': 9,
        'charOffset': 512,
        'chapterKey': 'ch-1',
        'customTitle': '名场面',
        'note': '第一行\n第二行',
        'textEditedAt': 5000,
      });
      expect(read.displayTitle, '名场面');
      expect(Bookmark.fromJson(read.toJson()).toJson(), read.toJson());
    });

    test('清空 = 回到自动标题，戳照样前进；内容没变不动戳；时钟倒退戳仍递增', () async {
      final int id = await add();
      DateTime at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);
      await repo.editBookmarkText(
        id,
        customTitle: 'A',
        note: 'n',
        now: at(5000),
      );
      final Bookmark? same = await repo.editBookmarkText(
        id,
        customTitle: 'A',
        note: 'n',
        now: at(9000),
      );
      expect(same!.textEditedAt, 5000);
      final Bookmark? cleared = await repo.editBookmarkText(
        id,
        customTitle: '  ',
        note: '',
        now: at(4000),
      );
      expect(cleared!.customTitle, null);
      expect(cleared.note, null);
      expect(cleared.displayTitle, '第二章');
      expect(cleared.textEditedAt, 5001);
    });

    test('旧 JSON 没有新字段照常读；书签已删时返回 null、不新建行', () async {
      final Bookmark legacy = Bookmark.fromJson(<String, dynamic>{
        'sectionIndex': 1,
        'normCharOffset': 2,
        'label': 'old',
        'createdAt': createdAt.toIso8601String(),
      });
      expect(legacy.customTitle, null);
      expect(legacy.note, null);
      expect(legacy.textEditedAt, 0);
      final int id = await add();
      await repo.removeBookmarkById(id);
      expect(
        await repo.editBookmarkText(id, customTitle: 'x', note: null),
        null,
      );
      expect(await repo.getBookmarks('Book'), isEmpty);
    });
  });
}
