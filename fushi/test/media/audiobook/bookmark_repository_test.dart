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
}
