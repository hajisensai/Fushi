import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/reader/page/manga_progress_recorder.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';

final class _Host implements MangaProgressHost {
  @override
  String get progressBookUid => 'u';
  @override
  String progressShelfChapterKey = 'a';
  @override
  bool get progressAlive => true;
  @override
  bool get progressSuspended => false;
  @override
  bool progressHasContent = true;
  @override
  bool get progressIsContinuous => true;
  @override
  List<MangaSpreadEntry> progressSpreads = const <MangaSpreadEntry>[];
  @override
  int get progressPageCount => 10;
  @override
  (int, double) get progressCurrentPosition => position;
  (int, double) position = (9, 0.0);
  @override
  bool get progressPayloadEndCompletesBook => progressShelfChapterKey == 'b';

  int completions = 0;
  int reports = 0;
  final List<String> saved = <String>[];
  @override
  void onChapterPageSaved(String key, int page, {bool readToEnd = false}) =>
      saved.add(key);
  @override
  Future<void> markBookCompleted() async {
    completions++;
  }

  @override
  void reportTrackingProgress() => reports++;
  @override
  void followProgressLanding(int page, double fraction) => followed.add(page);
  final List<int> followed = <int>[];
}

void main() {
  late _Host host;
  late FushiDatabase db;
  late MangaProgressRecorder recorder;
  Future<void> open(String key) async {
    host.progressShelfChapterKey = key;
    await recorder.openChapterSession(
      bookUid: 'u',
      shape: const MangaChapteredProgress(),
      chapterKey: key,
    );
  }

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db
        .into(db.epubBooks)
        .insert(
          EpubBooksCompanion.insert(
            bookKey: 'series',
            uid: const Value<String>('u'),
            title: 'Series',
            epubPath: 'manga.json',
            extractDir: StoredPath.external('/books/series'),
            chapterCount: 2,
            chaptersJson: '[]',
            importedAt: 1,
            format: const Value<String>('manga'),
            sourceMetadata: const Value<String?>(
              '{"type":"hibiki-online-manga","version":3,"runtime":"interconnect","extensionPackage":"pkg","sourceId":"src","series":{"key":"series","title":"T","raw":{"chaptered":true}},"chapters":[{"key":"b","name":"B"},{"key":"a","name":"A"}]}',
            ),
          ),
        );
    host = _Host();
    recorder = MangaProgressRecorder(host: host, database: () => db);
    addTearDown(recorder.dispose);
    await open('a');
    recorder.markChapterPresented(presented: true);
  });

  test('BUG-6080 旧末页防抖在已换章、未呈现新载荷的窗口内不得判整书完成', () async {
    await recorder.markCurrentChapterRead();
    expect(
      (await db.getMangaChapterState(bookUid: 'u', chapterKey: 'a'))?.readAt,
      isNotNull,
    );
    fakeAsync((FakeAsync clock) {
      recorder.schedule(9, 0);
      host.progressShelfChapterKey = 'b';
      clock.elapse(const Duration(seconds: 1));
    });
    expect(host.completions, 0);
    expect(host.saved, <String>['a']);
    expect(host.reports, 1);
    await open('b');
    await recorder.persist(9, 0);
    expect(host.completions, 0);
    expect(host.reports, 1);
    expect(
      await db.getMangaChapterState(bookUid: 'u', chapterKey: 'b'),
      isNull,
    );
    recorder.markChapterPresented(presented: true);
    await recorder.persist(9, 0);
    expect(host.completions, 1);
    expect(host.reports, 2);
    expect(host.saved, <String>['a', 'b']);
  });

  // 双页展开、刚翻的页还压在防抖里时按命令跳到第 5 页（采用 Kavita 的进度）：旧页不能再落库，
  // 随后落进来的那一行就是它，不再跳一次，停着不动也不把它改成一屏的首页。
  test('页面销毁：先交出最后一次位置再关会话，这一笔照样写进去', () async {
    host.position = (4, 0.0);
    final Future<void> last = recorder.flush();
    recorder.dispose();
    await last;
    expect(
      (await db.getMangaChapterState(bookUid: 'u', chapterKey: 'a'))?.lastPage,
      4,
    );
  });

  test('按命令跳页：防抖里的旧页作废，停在落点不落库，翻走才落', () async {
    host.progressSpreads = const <MangaSpreadEntry>[
      MangaSpreadEntry(<int>[2, 3]),
      MangaSpreadEntry(<int>[4, 5]),
      MangaSpreadEntry(<int>[6, 7]),
    ];
    host.position = (2, 0);
    await recorder.persist(2, 0);
    Future<int?> stored() async => (await db.getMangaChapterState(
      bookUid: 'u',
      chapterKey: 'a',
    ))?.lastPage;
    expect(await stored(), 2);
    host.position = (6, 0);
    recorder.schedule(6, 0);
    expect(
      await recorder.jumpOnCommand(5, () async {
        host.position = (4, 0);
        recorder.schedule(4, 0);
        return true;
      }),
      isTrue,
    );
    await MangaProgressStore(db).adoptChapters(
      bookUid: 'u',
      writes: <MangaChapterStateWrite>[
        (
          chapterKey: 'a',
          lastPage: 5,
          pageCount: 10,
          readAt: null,
          clearRead: false,
        ),
      ],
    );
    await pumpEventQueue();
    expect(host.followed, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await recorder.flush();
    expect(await stored(), 5);
    host.position = (6, 0);
    await recorder.flush();
    expect(await stored(), 6);
  });

  test('切章前结清旧章末页，重开另一章时不带入旧页码', () async {
    recorder.schedule(9, 0);
    await recorder.saveCurrentChapter();
    final MangaChapterStateRow? old = await db.getMangaChapterState(
      bookUid: 'u',
      chapterKey: 'a',
    );
    expect(old?.lastPage, 9);
    expect(old?.readAt, isNotNull);
    await open('b');
    recorder.markChapterPresented(presented: true);
    await recorder.persist(2, 0.65);
    final MangaChapterStateRow? current = await db.getMangaChapterState(
      bookUid: 'u',
      chapterKey: 'b',
    );
    expect(current?.lastPage, 2);
    expect(current?.lastFraction, 650);
    expect(current?.readAt, isNull);
    expect(host.completions, 0);
  });

  group('读完的章从头看（落点与存着的页不同）', () {
    Future<MangaChapterStateRow?> chapterA() =>
        db.getMangaChapterState(bookUid: 'u', chapterKey: 'a');

    Future<void> reopenFinished() async {
      await recorder.persist(9, 0);
      host.position = (0, 0.0);
      await open('a');
      recorder.markChapterPresented(presented: true, resumed: true);
    }

    test('没翻页就换章：存着的页不改成落点', () async {
      await reopenFinished();
      await recorder.saveCurrentChapter();
      expect((await chapterA())?.lastPage, 9);
      expect((await chapterA())?.readAt, isNotNull);
    });

    test('翻走再翻回落点：照常落库', () async {
      await reopenFinished();
      recorder
        ..schedule(1, 0)
        ..schedule(0, 0);
      await recorder.saveCurrentChapter();
      expect((await chapterA())?.lastPage, 0);
    });

    test('用户点名打开的页：不算落点，照常落库', () async {
      await recorder.persist(9, 0);
      host.position = (0, 0.0);
      await open('a');
      recorder.markChapterPresented(presented: true);
      await recorder.saveCurrentChapter();
      expect((await chapterA())?.lastPage, 0);
    });
  });

  test('跟到别处写进来的页，双页展开停在那一屏的首页：不算翻页，不把存的页改掉', () async {
    host
      ..progressSpreads = const <MangaSpreadEntry>[
        MangaSpreadEntry(<int>[0, 1]),
        MangaSpreadEntry(<int>[2, 3]),
        MangaSpreadEntry(<int>[4, 5]),
      ]
      ..position = (0, 0.0);
    await recorder.persist(0, 0);
    await MangaProgressStore(db).adoptChapters(
      bookUid: 'u',
      writes: <MangaChapterStateWrite>[
        (
          chapterKey: 'a',
          lastPage: 3,
          pageCount: 10,
          readAt: null,
          clearRead: false,
        ),
      ],
    );
    await pumpEventQueue();
    expect(host.followed, <int>[3]);
    host.position = (2, 0.0);
    await recorder.saveCurrentChapter();
    expect(
      (await db.getMangaChapterState(bookUid: 'u', chapterKey: 'a'))?.lastPage,
      3,
    );
  });

  test('正文还没装好时落进来的书级位置：装好后再裁决，没翻过就跟过去', () async {
    await db
        .into(db.epubBooks)
        .insert(
          EpubBooksCompanion.insert(
            bookKey: 'vol',
            uid: const Value<String>('v'),
            title: 'Vol',
            epubPath: 'manga.json',
            extractDir: StoredPath.external('/books/vol'),
            chapterCount: 10,
            chaptersJson: '[]',
            importedAt: 1,
            format: const Value<String>('manga'),
          ),
        );
    final EpubBookRow row = (await db.getEpubBook('vol'))!;
    host
      ..progressHasContent = false
      ..position = (0, 0.0);
    recorder.openVolumeSession(
      bookUid: 'v',
      shape: row.progressShape,
      opened: null,
    );
    await ReaderProgressStore(db).commit(
      const AdoptedProgressWrite(
        bookUid: 'v',
        sectionIndex: 6,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.exact(0),
        sourceStamp: 2000,
        guard: DecidedAgainst(0),
      ),
    );
    await pumpEventQueue();
    expect(host.followed, isEmpty);
    host.progressHasContent = true;
    recorder.restoreSaved();
    await pumpEventQueue();
    expect(host.followed, <int>[6]);
  });
}
