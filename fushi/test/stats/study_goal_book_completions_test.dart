import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/library_progress_reset.dart';
import 'package:fushi/src/stats/study_goal_book_completions.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookRepository;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/combo/combo_rows.dart';
import 'package:fushi_engine/profile/combo/settings_tree.dart';
import 'package:fushi_engine/sync/book_finish_mark_sync.dart';

FushiDatabase _open() {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

Future<int> _profile(FushiDatabase db, String name) => db.insertProfile(
  ProfilesCompanion.insert(name: name, createdAt: 1, updatedAt: 1),
);

Future<void> _book(
  FushiDatabase db,
  String key, {
  BookFormat format = BookFormat.epub,
}) async {
  await db.insertEpubBook(
    EpubBooksCompanion.insert(
      bookKey: key,
      title: 'Shared title',
      epubPath: '/books/$key',
      extractDir: StoredPath.external('/books/$key'),
      chapterCount: 3,
      chaptersJson: '[]',
      importedAt: 1,
      format: Value<String>(format.dbValue),
    ),
  );
}

Future<void> _read(
  FushiDatabase db,
  int profileId,
  String key, {
  int ms = 1000,
  String kind = kActivityMediaBook,
}) async {
  final int start = DateTime(2023, 1, 1, 12).millisecondsSinceEpoch;
  await db.upsertStudySegment(
    StudySegmentsCompanion.insert(
      uid: '$profileId-$key-$kind',
      profileId: Value<int>(profileId),
      deviceId: 'reader',
      mediaKind: kind,
      mediaKey: key,
      title: 'Shared title',
      startAt: start,
      endAt: start + ms,
      dateKey: '2023-01-01',
      hour: 12,
      durationMs: Value<int>(ms),
      updatedAt: start + ms,
    ),
  );
}

void main() {
  final DateTime first = DateTime(2025, 12, 31, 23);
  final DateTime second = DateTime(2026, 1, 2, 6);

  test(
    'only the current mark counts, independent of position or rereads',
    () async {
      final FushiDatabase db = _open();
      final int owner = await _profile(db, 'Owner');
      await _book(db, 'novel');
      await db.upsertReaderPosition(
        ReaderPositionsCompanion(
          bookUid: Value<String>((await db.resolveEpubBookUid('novel'))!),
          sectionIndex: const Value<int>(2),
          normCharOffset: const Value<int>(10000),
          updatedAt: const Value<int>(100),
        ),
      );
      expect(await loadStudyGoalBookCompletions(db), isEmpty);

      await db.markEpubBookCompletedIfUnset('novel', first);
      await db.markEpubBookCompletedIfUnset('novel', second);
      expect((await loadStudyGoalBookCompletions(db))[owner], {'novel': first});

      await setBooksFinished(
        db: db,
        tracking: LibraryFinishTracking.none,
        bookKeys: const ['novel', 'novel'],
        finished: true,
        now: second,
      );
      expect((await loadStudyGoalBookCompletions(db))[owner], {
        'novel': second,
      });
      await clearBooksFinished(db: db, bookKeys: const ['novel']);
      expect(await loadStudyGoalBookCompletions(db), isEmpty);

      await db.markEpubBookCompletedIfUnset('novel', second);
      await resetBookReadingState(
        db: db,
        bookKey: 'novel',
        title: 'Shared title',
      );
      expect(await loadStudyGoalBookCompletions(db), isEmpty);

      await db.markEpubBookCompletedIfUnset('novel', second);
      await db.deleteEpubBook('novel');
      expect(await loadStudyGoalBookCompletions(db), isEmpty);
    },
  );

  test(
    'distinct books, PDFs and manga volumes count once despite audio pairings',
    () async {
      final FushiDatabase db = _open();
      await _book(db, 'novel');
      await _book(db, 'pdf', format: BookFormat.pdf);
      await _book(db, 'vol1', format: BookFormat.manga);
      await _book(db, 'vol2', format: BookFormat.manga);
      await AudiobookRepository(db).ensureAudiobook('novel');
      await AudiobookRepository(db).ensureAudiobook('audio-only');
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: '${kEpubBackedSrtUidPrefix}novel',
          bookKey: const Value<String>('novel'),
          title: 'Shared title',
          srtPath: StoredPath.external('/books/novel.srt'),
          importedAt: 1,
        ),
      );
      await db.markEpubBookCompletedIfUnset('pdf', first);
      await db.markEpubBookCompletedIfUnset('vol1', first);
      await setBooksFinished(
        db: db,
        tracking: LibraryFinishTracking.none,
        bookKeys: const ['novel', 'vol2', 'audio-only'],
        finished: true,
        now: second,
      );
      expect((await loadStudyGoalBookCompletions(db))[0], {
        'novel': second,
        'pdf': first,
        'vol1': first,
        'vol2': second,
      });
    },
  );

  test(
    'selectable bindings win, otherwise only unique positive book history qualifies',
    () async {
      final FushiDatabase db = _open();
      final int a = await _profile(db, 'A');
      final int overlay = await _profile(db, 'Work overlay');
      await db.upsertProfileSetting(
        ProfileSettingsCompanion.insert(
          profileId: overlay,
          category: kComboSyntheticCategory,
          key: kComboRoleKey,
          value: ComboRole.workLocal.wire,
        ),
      );
      const List<String> keys = [
        'bound',
        'unique',
        'shared',
        'no-history',
        'video',
        'empty',
      ];
      for (final String key in keys) {
        await _book(db, key);
      }
      await db.setEpubBooksCompleted(keys, second);
      expect((await loadStudyGoalBookCompletions(db))[a]?.length, keys.length);

      final int b = await _profile(db, 'B');
      await db.setBookProfile('bound', b);
      await db.setBookProfile('unique', overlay);
      await _read(db, a, 'bound');
      await _read(db, a, 'unique');
      await _read(db, a, 'shared');
      await _read(db, b, 'shared');
      await _read(db, b, 'video', kind: kActivityMediaVideo);
      await _read(db, a, 'empty', ms: 0);
      await _book(db, 'unfinished');
      await _read(db, b, 'unfinished');
      for (final int active in [a, b]) {
        await db.setPref(kActiveProfileIdPrefKey, active.toString());
        expect(await loadStudyGoalBookCompletions(db), {
          a: {'unique': second},
          b: {'bound': second},
        });
      }
      await db.deleteBookProfile('bound');
      expect(await loadStudyGoalBookCompletions(db), {
        a: {'bound': second, 'unique': second},
      });
    },
  );

  test(
    'sync replays, older marks and a newer clear converge without duplicate counts',
    () async {
      final FushiDatabase source = _open();
      final FushiDatabase peer = _open();
      await _book(source, 'shared');
      await _book(source, 'absent');
      await _book(peer, 'shared');
      await source.setEpubBooksCompleted(
        ['shared', 'absent'],
        first,
        nowMs: 1000,
      );
      final BookFinishMarkManifest snapshot =
          await loadLocalBookFinishMarkManifest(source);
      await applyBookFinishMarkManifest(peer, snapshot);
      await applyBookFinishMarkManifest(peer, snapshot);
      expect((await loadStudyGoalBookCompletions(peer))[0], {'shared': first});

      await source.setEpubBookCompleted('shared', second, nowMs: 2000);
      await applyBookFinishMarkManifest(
        peer,
        await loadLocalBookFinishMarkManifest(source),
      );
      await applyBookFinishMarkManifest(peer, snapshot);
      expect((await loadStudyGoalBookCompletions(peer))[0], {'shared': second});

      await source.setEpubBookCompleted('shared', null, nowMs: 3000);
      await applyBookFinishMarkManifest(
        peer,
        await loadLocalBookFinishMarkManifest(source),
      );
      await applyBookFinishMarkManifest(peer, snapshot);
      expect(await loadStudyGoalBookCompletions(peer), isEmpty);
    },
  );
}
