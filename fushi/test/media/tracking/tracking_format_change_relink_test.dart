import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/tracking/page/tracking_page_data.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/tracking/bangumi_api_client.dart';
import 'package:fushi_engine/media/tracking/book_tracking_link.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:fushi_engine/media/tracking/tracking_provider.dart';

// BUG-1318: a book link's kind, progress unit, number and site entry are
// chosen from the book's format when it is linked. After a book <-> manga
// conversion the one link the book has is for the other kind. On every site
// (Bangumi included) it must send nothing, be listed for the user, and be
// replaced only by the confirmed "link again".

const String _siteId = 'fake_default';

class _FakeBangumiApi implements BangumiTrackingApi {
  List<BangumiSubject> searchResults = const <BangumiSubject>[];
  final List<int> writtenSubjectIds = <int>[];
  final List<({String keyword, int subjectType})> searches =
      <({String keyword, int subjectType})>[];

  @override
  Future<BangumiUser> getMe() async =>
      const BangumiUser(username: 'alice', nickname: 'Alice');

  @override
  Future<List<BangumiWatchedItem>> getWatchedAnime(String username) async =>
      const <BangumiWatchedItem>[];

  @override
  Future<List<BangumiSubject>> searchSubjects({
    required String keyword,
    required int subjectType,
  }) async {
    searches.add((keyword: keyword, subjectType: subjectType));
    return searchResults;
  }

  @override
  Future<BangumiSubject> getSubject(int subjectId) async => BangumiSubject(
    id: subjectId,
    type: 1,
    name: 'Remote',
    nameCn: '',
    platform: '小说',
    episodeCount: 0,
    volumeCount: 0,
  );

  @override
  Future<BangumiUserCollection?> getCollection(
    String username,
    int subjectId,
  ) async => null;

  @override
  Future<void> createCollection(
    int subjectId, {
    required Map<String, dynamic> payload,
  }) async {
    writtenSubjectIds.add(subjectId);
  }

  @override
  Future<void> patchCollection(
    int subjectId, {
    required Map<String, dynamic> payload,
  }) async {
    writtenSubjectIds.add(subjectId);
  }

  @override
  Future<List<BangumiEpisode>> getMainEpisodes(int subjectId) async =>
      const <BangumiEpisode>[];

  @override
  Future<void> markEpisodesDone(int subjectId, List<int> episodeIds) async {
    writtenSubjectIds.add(subjectId);
  }

  @override
  void close() {}
}

final class _FakeSession implements TrackingProviderSession {
  @override
  void close() {}
}

/// An in-memory book site that is searched by title for books and manga.
final class _FakeBookSite implements TrackingProvider, TrackingBookLinker {
  @override
  String get id => _siteId;

  @override
  String get displayName => 'Fake site';

  @override
  String get siteHost => 'example.org';

  @override
  final TrackingProviderCapabilities capabilities =
      const TrackingProviderCapabilities(
        kinds: <TrackingKind>{TrackingKind.novel, TrackingKind.manga},
        progressModes: <TrackingProgressMode>{
          TrackingProgressMode.chapter,
          TrackingProgressMode.volume,
        },
        onByDefault: <TrackingKind>{TrackingKind.novel, TrackingKind.manga},
      );

  final List<TrackingBookSubject> catalogue = <TrackingBookSubject>[];
  final List<PendingTrackingUpdate> pushed = <PendingTrackingUpdate>[];

  @override
  bool get isConfigured => true;

  @override
  Future<TrackingProviderSession> openSession() async => _FakeSession();

  @override
  Future<void> push(
    TrackingProviderSession session,
    PendingTrackingUpdate update,
  ) async {
    pushed.add(update);
  }

  @override
  TrackingFailureKind classify(Object error) => TrackingFailureKind.transient;

  @override
  Future<List<TrackingBookSubject>> searchBooks(
    String query,
    TrackingKind kind,
  ) async => <TrackingBookSubject>[
    for (final TrackingBookSubject subject in catalogue)
      if (subject.kind == kind &&
          <String>[
            subject.name,
            ...subject.titles,
          ].any((String title) => title.contains(query)))
        subject,
  ];

  @override
  Future<TrackingBookSubject?> bookById(int subjectId) async {
    for (final TrackingBookSubject subject in catalogue) {
      if (subject.subjectId == subjectId) return subject;
    }
    return null;
  }

  @override
  Future<TrackingBookSubject?> bookForLinkedId(
    String providerId,
    int subjectId,
  ) async => null;
}

final class _NoTimer implements Timer {
  @override
  void cancel() {}

  @override
  bool get isActive => false;

  @override
  int get tick => 0;
}

const String _book = '化物語 第1巻';
const int _novelEntry = 84547;
const int _mangaEntry = 7426;

const TrackingBookSubject _siteNovel = TrackingBookSubject(
  subjectId: _novelEntry,
  name: 'Bakemonogatari',
  kind: TrackingKind.novel,
  titles: <String>['化物語', 'Bakemonogatari'],
  finalVolume: 2,
  isFinished: true,
);

const TrackingBookSubject _siteManga = TrackingBookSubject(
  subjectId: _mangaEntry,
  name: 'Bakemonogatari',
  kind: TrackingKind.manga,
  titles: <String>['化物語', 'Bakemonogatari'],
  finalVolume: 22,
  isFinished: true,
);

void main() {
  late FushiDatabase db;
  late PreferencesRepository preferences;
  late MediaTrackingRepository repository;
  late _FakeBangumiApi api;
  late _FakeBookSite site;
  late MediaTrackingService service;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    preferences = PreferencesRepository(db);
    await preferences.loadFromDb();
    await preferences.setPref(kBangumiAccessTokenPref, 'token');
    repository = MediaTrackingRepository(db);
    api = _FakeBangumiApi();
    site = _FakeBookSite();
    service = MediaTrackingService(
      repository: repository,
      preferences: preferences,
      userAgent: 'test',
      apiFactory: (_) => api,
      retryTimerFactory: (Duration delay, void Function() callback) =>
          _NoTimer(),
      extraProviders: <TrackingProvider>[site],
    );
  });

  tearDown(() async {
    service.dispose();
    preferences.dispose();
    await db.close();
  });

  Future<void> insertBook({String format = 'epub'}) => db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: _book,
      title: _book,
      epubPath: '/tmp/$_book',
      extractDir: rootRegistry.toStored('/tmp/$_book'),
      chapterCount: 10,
      chaptersJson: '[]',
      importedAt: 1,
      format: Value<String>(format),
    ),
  );

  /// The conversion's own database write (`BookFormatRebuild.convert`).
  Future<void> convertTo(BookFormat format) => db.updateEpubBookFormat(
    _book,
    format: format,
    epubPath: '/tmp/$_book',
    chapterCount: 10,
    chaptersJson: '[]',
  );

  Future<int> link(
    String provider, {
    required TrackingKind kind,
    required TrackingProgressMode mode,
    required int subjectId,
    int offset = 0,
    TrackingMediaType mediaType = TrackingMediaType.book,
  }) => repository.saveMapping(
    mediaType: mediaType,
    mediaKey: _book,
    mediaTitle: _book,
    kind: kind,
    subjectId: subjectId,
    subjectName: 'Bakemonogatari',
    progressMode: mode,
    progressOffset: offset,
    provider: provider,
    linkSource: TrackingLinkSource.auto,
  );

  /// Linking runs in the background and asks for a sync without waiting for
  /// it: both are settled here, before the database closes.
  Future<void> syncAll() async {
    await service.whenBookLinksSettled();
    await service.syncNow();
  }

  Future<List<MediaTrackingMappingRow>> linksOf(TrackingMediaType type) =>
      repository.itemMappings(mediaType: type, mediaKey: _book);

  group('a link made before the format changed', () {
    test('Bangumi: a chapter link of a book that became a manga sends '
        'nothing and is listed', () async {
      await insertBook();
      final int id = await link(
        kTrackingProviderBangumi,
        kind: TrackingKind.novel,
        mode: TrackingProgressMode.chapter,
        subjectId: _novelEntry,
      );
      await service.recordBookProgress(
        bookKey: _book,
        completedChapterCount: 3,
        completed: false,
      );
      await syncAll();
      expect(
        api.writtenSubjectIds,
        contains(_novelEntry),
        reason: 'the link sends while the book is a book',
      );
      expect(await service.formatStaleBookLinks(_book), isEmpty);

      await convertTo(BookFormat.manga);
      api.writtenSubjectIds.clear();
      await db.setEpubBookCompleted(_book, DateTime(2026));
      await service.recordPagedBookProgress(_book);
      await syncAll();

      expect(api.writtenSubjectIds, isEmpty);
      expect(
        await repository.loadPersistedBookTrackingProgress(afterMs: -1),
        isEmpty,
      );
      expect(
        (await service.formatStaleBookLinks(
          _book,
        )).map((MediaTrackingMappingRow row) => row.id),
        <int>[id],
      );
      final MediaTrackingHomeSnapshot snapshot = await service
          .loadHomeSnapshot();
      expect(snapshot.formatStaleMappingIds, <int>{id});
      final TrackingAttentionEntry entry = TrackingPageData.of(snapshot)
          .attention
          .singleWhere(
            (TrackingAttentionEntry e) =>
                e.reason == TrackingAttentionReason.formatChanged,
          );
      expect(entry.mapping?.id, id);
      expect(entry.siteId, kTrackingProviderBangumi);
    });

    test('Bangumi: a manga volume link of a manga that became a book no '
        'longer sends volumes to the manga entry', () async {
      await insertBook(format: 'manga');
      await link(
        kTrackingProviderBangumi,
        kind: TrackingKind.manga,
        mode: TrackingProgressMode.volume,
        subjectId: _mangaEntry,
        offset: 3,
      );
      await convertTo(BookFormat.epub);

      await service.recordBookProgress(
        bookKey: _book,
        completedChapterCount: 10,
        completed: true,
      );
      await syncAll();

      expect(api.writtenSubjectIds, isEmpty);
      expect(await repository.pendingCount(), 0);
      expect(
        await linksOf(TrackingMediaType.bookChapter),
        isEmpty,
        reason: 'no chapter companion is built on a manga entry',
      );
      expect(await service.formatStaleBookLinks(_book), hasLength(1));
    });

    test('a PDF may be either kind: neither link is stale', () async {
      await insertBook(format: 'pdf');
      await link(
        _siteId,
        kind: TrackingKind.manga,
        mode: TrackingProgressMode.volume,
        subjectId: _mangaEntry,
        offset: 1,
      );
      await link(
        kTrackingProviderBangumi,
        kind: TrackingKind.novel,
        mode: TrackingProgressMode.volume,
        subjectId: _novelEntry,
        offset: 1,
      );
      expect(await service.formatStaleBookLinks(_book), isEmpty);
      expect((await service.loadHomeSnapshot()).formatStaleMappingIds, isEmpty);
    });

    test('the Track sheet marks the stale link of a site', () async {
      await insertBook();
      await link(
        _siteId,
        kind: TrackingKind.novel,
        mode: TrackingProgressMode.volume,
        subjectId: _novelEntry,
        offset: 1,
      );
      expect(
        (await service.loadBookTracking(_book))!.sites.single.linkFormatStale,
        isFalse,
      );
      await convertTo(BookFormat.manga);
      final BookTrackingSite sheet = (await service.loadBookTracking(
        _book,
      ))!.sites.single;
      expect(sheet.link, isNotNull);
      expect(sheet.linkFormatStale, isTrue);
    });

    test('a hand link of a kind the format is not tracked as is refused '
        'on Bangumi too', () async {
      await insertBook();
      expect(
        () => service.saveManualMappingAndSync(
          mediaType: TrackingMediaType.book,
          mediaKey: _book,
          mediaTitle: _book,
          kind: TrackingKind.manga,
          subjectId: _mangaEntry,
          subjectName: 'Bakemonogatari',
          progressMode: TrackingProgressMode.volume,
          progressOffset: 1,
        ),
        throwsArgumentError,
      );
      expect(await linksOf(TrackingMediaType.book), isEmpty);
    });
  });

  group('linking again', () {
    test('replaces every stale link with one of the new kind and sends '
        'the current progress', () async {
      await insertBook();
      await link(
        kTrackingProviderBangumi,
        kind: TrackingKind.novel,
        mode: TrackingProgressMode.volume,
        subjectId: _novelEntry,
        offset: 1,
      );
      await link(
        kTrackingProviderBangumi,
        kind: TrackingKind.novel,
        mode: TrackingProgressMode.chapter,
        subjectId: _novelEntry,
        mediaType: TrackingMediaType.bookChapter,
      );
      await link(
        _siteId,
        kind: TrackingKind.novel,
        mode: TrackingProgressMode.volume,
        subjectId: _novelEntry,
        offset: 1,
      );
      await convertTo(BookFormat.manga);
      await db.setEpubBookCompleted(_book, DateTime(2026));
      api.searchResults = const <BangumiSubject>[
        BangumiSubject(
          id: 999,
          type: 1,
          name: 'Other',
          nameCn: '',
          platform: '漫画',
          episodeCount: 0,
          volumeCount: 1,
        ),
        BangumiSubject(
          id: _mangaEntry,
          type: 1,
          name: '化物語',
          nameCn: '',
          platform: '漫画',
          episodeCount: 0,
          volumeCount: 22,
        ),
      ];
      site.catalogue.add(_siteManga);

      final List<MediaTrackingMappingRow> stale = await service
          .formatStaleBookLinks(_book);
      final List<BangumiRelinkChoice> choices = await service
          .bangumiRelinkChoices(
            stale.singleWhere(
              (MediaTrackingMappingRow row) =>
                  row.provider == kTrackingProviderBangumi,
            ),
          );
      expect(choices.map((BangumiRelinkChoice hit) => hit.id), <int>[
        999,
        _mangaEntry,
      ]);
      expect(api.writtenSubjectIds, isEmpty);
      expect(
        (await service.relinkBookAfterFormatChange(
          _book,
          confirmedLinks: stale,
          bangumi: null,
        )).replaced,
        isEmpty,
      );
      expect(await service.formatStaleBookLinks(_book), stale);
      api.searchResults = const <BangumiSubject>[];
      final BookFormatRelinkResult result = await service
          .relinkBookAfterFormatChange(
            _book,
            confirmedLinks: stale,
            bangumi: choices.last,
          );
      await syncAll();

      expect(result.replaced.toSet(), <String>{
        kTrackingProviderBangumi,
        _siteId,
      });
      expect(result.linked.toSet(), <String>{
        kTrackingProviderBangumi,
        _siteId,
      });
      final List<MediaTrackingMappingRow> links = await linksOf(
        TrackingMediaType.book,
      );
      expect(links, hasLength(2));
      for (final MediaTrackingMappingRow row in links) {
        expect(row.kind, TrackingKind.manga.value, reason: row.provider);
        expect(row.subjectId, _mangaEntry, reason: row.provider);
        expect(
          row.progressMode,
          TrackingProgressMode.volume.value,
          reason: row.provider,
        );
        expect(row.progressOffset, 1, reason: row.provider);
      }
      expect(
        await linksOf(TrackingMediaType.bookChapter),
        isEmpty,
        reason: 'the chapter companion goes with its book link',
      );
      expect(await service.formatStaleBookLinks(_book), isEmpty);
      expect(api.writtenSubjectIds, contains(_mangaEntry));
      expect(api.writtenSubjectIds, isNot(contains(_novelEntry)));
      expect(
        site.pushed.map((PendingTrackingUpdate u) => u.mapping.subjectId),
        <int>[_mangaEntry],
      );
      for (final String provider in <String>[
        kTrackingProviderBangumi,
        _siteId,
      ]) {
        expect(
          await repository.isLinkRemovedByUser(
            provider: provider,
            mediaType: TrackingMediaType.book,
            mediaKey: _book,
          ),
          isFalse,
          reason: 'linking again is not "removed by the user"',
        );
      }
    });

    test('without a sure match the stale link is removed and the site '
        'is left without one', () async {
      await insertBook(format: 'manga');
      await link(
        _siteId,
        kind: TrackingKind.manga,
        mode: TrackingProgressMode.volume,
        subjectId: _mangaEntry,
        offset: 1,
      );
      await convertTo(BookFormat.epub);

      final BookFormatRelinkResult result = await service
          .relinkBookAfterFormatChange(
            _book,
            confirmedLinks: await service.formatStaleBookLinks(_book),
            bangumi: null,
          );

      expect(result.replaced, <String>[_siteId]);
      expect(result.linked, isEmpty);
      expect(await linksOf(TrackingMediaType.book), isEmpty);
      expect(site.pushed, isEmpty);
    });

    test('does nothing for a book whose links fit its format', () async {
      await insertBook();
      final int id = await link(
        _siteId,
        kind: TrackingKind.novel,
        mode: TrackingProgressMode.volume,
        subjectId: _novelEntry,
        offset: 1,
      );
      final BookFormatRelinkResult result = await service
          .relinkBookAfterFormatChange(
            _book,
            confirmedLinks: await service.formatStaleBookLinks(_book),
            bangumi: null,
          );
      expect(result.replaced, isEmpty);
      expect(
        (await linksOf(
          TrackingMediaType.book,
        )).map((MediaTrackingMappingRow r) => r.id),
        <int>[id],
      );
    });
  });

  group('suggestions kept from before the format change', () {
    Future<void> suggestNovel() => repository.saveSuggestions(
      provider: _siteId,
      mediaType: TrackingMediaType.book,
      mediaKey: _book,
      suggestions: <TrackingSuggestionDraft>[
        (
          subjectId: _novelEntry,
          subjectName: 'Bakemonogatari',
          subjectKind: TrackingKind.novel,
          score: 0.8,
          details: const <String, Object?>{},
        ),
      ],
    );

    test('do not stop the book from being linked as its new kind', () async {
      await insertBook();
      await suggestNovel();
      await convertTo(BookFormat.manga);
      site.catalogue.addAll(<TrackingBookSubject>[_siteNovel, _siteManga]);

      await service.recordPagedBookProgress(_book);
      await syncAll();

      final MediaTrackingMappingRow row = (await linksOf(
        TrackingMediaType.book,
      )).single;
      expect(row.provider, _siteId);
      expect(row.kind, TrackingKind.manga.value);
      expect(row.subjectId, _mangaEntry);
    });

    test('still leave a book of the same kind to the user', () async {
      await insertBook();
      await suggestNovel();
      site.catalogue.add(_siteNovel);

      await service.recordBookProgress(
        bookKey: _book,
        completedChapterCount: 1,
        completed: false,
      );
      await syncAll();

      expect(await linksOf(TrackingMediaType.book), isEmpty);
    });

    test('a link the user removed stays removed after the change', () async {
      await insertBook();
      await repository.rejectSubject(
        provider: _siteId,
        mediaType: TrackingMediaType.book,
        mediaKey: _book,
        subjectId: _novelEntry,
        subjectName: 'Bakemonogatari',
        subjectKind: TrackingKind.novel.value,
      );
      await convertTo(BookFormat.manga);
      site.catalogue.add(_siteManga);

      await service.recordPagedBookProgress(_book);
      await syncAll();

      expect(await linksOf(TrackingMediaType.book), isEmpty);
    });
  });
}
