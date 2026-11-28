# Progress-only records on the interconnect host

Status: design, decisions taken 2026-11-28 (section 12). Base: `develop` 357f7d1cc4. Schema: v182 → **v183**.

Kinds covered by this branch: book reading progress (EPUB / PDF / single-volume manga), audiobook positions, video positions. Chapter states of chaptered manga from online sources (Mihon / web) are section 7, implemented in a stacked PR (schema v184).

## 1. Problem and what the code really does today

A user keeps the same local item (typical case: a `.mokuro` manga volume) on two clients (phone, desktop). Both are paired to one host (headless `fushi_server` or the desktop app). The host does not have the item, and the user does not want it to store the files. Their progress never meets.

Real code path (verified):

- **Books.** `SyncOrchestrator._syncBookProgressLive` (`fushi/lib/src/sync/sync_orchestrator/books.part.dart`) syncs all `epub_books` rows for which `InterconnectBookProgressSync.syncsBookProgress` is true. That predicate only drops chaptered interconnect manga. It does **not** filter out books the host lacks. The exit-book path (`sync_auto_trigger.dart` `syncExitedBookOnChannel`) works the same way. For a book the host lacks: the batch `GET /api/library/book-progress` has nothing for the key, so the remote side is `empty`, `resolveBookProgressThreeWay` returns `pushLocal`, `PUT /api/library/books/<key>/progress` goes out, and the host answers `LiveWriteResult.missing` (`local_library_host_service/books.part.dart` `putBookProgressChecked`). The client maps that to `LivePushStatus.rejected` (`interconnect_sync_backend.dart` `_putLive`) and drops its pending row. This repeats every round.
- **Audiobooks.** `_syncAudiobookProgressLive` (`sync_orchestrator/audiobooks.part.dart`) only syncs keys in `listRemoteAudiobooks()` (`hostKeys`); the host's `putAudiobookPositionChecked` (`local_library_host_service/audiobooks.part.dart`) also gates on an `audiobooks` / `srt_books` row and returns `missing`. Positions live in the frozen prefs `audiobook_pos_<identity>` / `audiobook_pos_at_<identity>`.
- **Videos.** `_syncVideoProgressLive` (`sync_orchestrator/videos.part.dart`) only syncs uids in `listRemoteVideos()`; the host route `GET/PUT /api/library/videos/<id>/position` (`fushi_sync_server/video.part.dart`) answers 404 when `videoExists` is false. Positions live in the frozen prefs `video_remote_position_<uid>` / `_at_` plus the `video_books.lastPositionMs` mirror.
- The gates were added on purpose: without them, orphan `reader_positions` rows / position prefs (no FK, no GC) would later be "adopted" when the host imports a same-key item. This feature makes that adoption the intended behaviour, in a controlled way (section 5).
- **Interconnect clients no longer write the WebDAV file box** for progress (`sync_orchestrator.dart`, feedback kM-Gb_Xnu-), so there is no other channel either.
- The host is the same engine class in both deployments. `LocalLibraryHostService` is built by `packages/fushi_server/lib/src/headless_host.dart` and by `fushi/lib/src/models/app_model.dart` (passed to `FushiServerController` as `libraryServiceFactory`). One implementation covers both.
- Progress has no change feed. `/api/srs/changes` is SRS-only. Progress converges by sweep and exit-item sync, so this design adds no feed.

## 2. Decision summary

| Topic | Decision |
|---|---|
| Wire endpoints | Unchanged paths for books, audiobooks and videos. One new optional PUT body field `createProgressOnly`. One new batch read for media kinds. |
| Capability | `liveLibrary.progressOnly: true` in `/api/capabilities`, from `_libraryService is ProgressOnlyHost`. Constant `kLiveLibraryProgressOnlyCapability`. Covers books, audiobooks, videos. The chapter-state kind has its own bit `liveLibrary.progressOnlyMangaChapters` (section 7.3). |
| Storage | Two new Drift tables, schema v183: `progress_only_books` (book shape) and `progress_only_positions` (media shape, `kind` column). Not stored in `reader_positions` or prefs. |
| Creation rule | The host creates a record only when the PUT carries `createProgressOnly: true` (new clients, eligible items only). It updates an existing record from any client. |
| Cap | 20 000 records per host, summed over both tables. A refused creation answers `missing` with `progressOnlyLimitReached: true`; the client surfaces it in the sync report. |
| Adoption | When the real item enters the host library, the record is moved into the real store in the same transaction (newer `updatedAt` wins) and deleted. Plus a once-per-process startup sweep and a source-scan guard over every insert site. |
| Deletion | Deleting an item on a client never touches the host record (no tombstone, no removal, no tombstone veto on creation). Records never expire. |
| Old host | No fallback channel. The client keeps today's behaviour and notes a peer gap `progressOnly` ("update the host") through the existing `_notePeerGapLive` mechanism. |
| Cleanup | Host admin surface lists and deletes records: `fushi_server` admin API + WebUI page; app-as-host surface see section 8.3. |
| Fingerprint matching | Not in this branch (section 10). |
| Rust fat core | Does not apply (section 11). |

## 3. Wire and capability

### 3.1 PUT bodies

`PUT /api/library/books/<bookKey>/progress`, `PUT /api/library/audiobooks/<identity>/position` and `PUT /api/library/videos/<id>/position` keep their current bodies (including the BUG-4431 expected-position preconditions) and add:

- `createProgressOnly` (bool, optional, constant `kLiveCreateProgressOnlyKey`). It asks the host to keep a progress-only record if it has no library item for the key. Old hosts ignore it: the receipt parsers ignore unknown keys and the routes never read it.

The response is unchanged: a `LiveBookProgressWriteOutcome` / `LivePositionWriteOutcome` receipt with `kLiveWriteHeader`. A write against a progress-only record returns the same `applied` / `unchanged` / `stale` / `preconditionFailed` results, computed by the same pure functions (`resolveLiveBookProgressWrite`, `resolveLivePositionWrite`). `missing` now means: no record and creation not asked for, or the cap was hit. The cap case adds `progressOnlyLimitReached: true` (constant `kLiveProgressOnlyLimitReachedKey`) to the receipt so the client can tell the two apart. A new enum value was rejected on purpose: older clients' `tryParse` would drop the whole receipt.

Videos: only `episodeIndex == 0` (the whole-item key the sweep uses) can create or update a progress-only record. Eligible videos are single-file rows (5.1), so per-episode keys of host playlists never apply. A PUT with `episode>0` for a video the host lacks keeps answering 404.

Why creation is opt-in, not implicit: old clients already PUT every local book, including rows whose book-level position has no self-contained identity. Online-source manga (Mihon runtimes) are the example: `reader_positions` holds "page in the current chapter", exactly the BUG-5352 shape. If the host accepted implicit creation, two old clients sharing such a row would start cross-applying chapter-less page numbers the moment the server is upgraded. With opt-in, only a client that runs the eligibility predicates (5.1) can create records.

### 3.2 GETs

- Books: `getBookProgress(key)` reads the library book's `reader_positions` row; with no library book, the `progress_only_books` row; otherwise `empty`. `getAllBookProgress()` (batch `GET /api/library/book-progress`) returns the union. Library rows win, and after adoption no key is in both.
- Audiobooks: `getAudiobookPosition(identity)` reads prefs when the audiobook exists, else the `progress_only_positions` row of kind `audiobook`, else `0@0`.
- Videos: the route answers the progress-only row (kind `video`) when `videoExists` is false and a record exists; 404 otherwise (as today).
- New batch read for the media sweeps: `GET /api/library/progress-only-positions?kind=audiobook|video` → `{"positions": {key: {"positionMs": int, "positionUpdatedAtMs": int}}}`. New prefix so an old host never misroutes it (same reason as `kMangaChapterProgressPath`); only called when the capability bit is set. Media listings (`listRemoteAudiobooks` / `listRemoteVideos`) do not include records: records are never listed as items.

Old clients therefore also *read* progress-only book records (batch GET). That is safe because only eligible books can create them, and a same-key book on another device is the same kind of book.

### 3.3 Capability

`_capabilitiesBase()` (`fushi_sync_server/pairing.part.dart`) gets `kLiveLibraryProgressOnlyCapability: _libraryService is ProgressOnlyHost` inside `liveLibrary`. Clients read it with the existing `liveLibraryCapabilityState(caps, key)`: `supported` / `declaredOff` / `undeclared`. The bit drives three things: the media sweeps include eligible local-only keys only when it is `supported`; the compare dialog lists live rows for local-only items only when it is `supported`; the old-host peer gap is noted when it is not. Books need no gate for the PUT itself: a `createProgressOnly` PUT to an old host just gets `missing`, as today.

## 4. Storage (v183)

### 4.1 Tables

`packages/fushi_core/lib/src/database/tables.dart`:

`progress_only_books` (`@DataClassName('ProgressOnlyBookRow')`):

| column | type | note |
|---|---|---|
| `book_key` | TEXT PK | wire key (fingerprint hook: section 10) |
| `section_index` | INT | same meaning as `reader_positions` |
| `norm_char_offset` | INT | |
| `char_offset` | INT default -1 | |
| `updated_at` | INT | host LWW / CAS stamp, same rules as `reader_positions.updatedAt` |
| `created_at` | INT | first-write time; admin listing and diagnostics, never on the wire |

`progress_only_positions` (`@DataClassName('ProgressOnlyPositionRow')`), PK `(kind, item_key)`:

| column | type | note |
|---|---|---|
| `kind` | TEXT | `audiobook` / `video` (`ProgressOnlyPositionKind.wireValue`) |
| `item_key` | TEXT | audiobook identity (`audiobooks.bookKey`) / video `bookUid` |
| `position_ms` | INT | |
| `updated_at` | INT | same rules as the `*_at_` prefs |
| `created_at` | INT | as above |

Why two typed tables, and not one generic table or per-kind tables:

- Each table mirrors the shape of the store it is adopted into: books → `reader_positions` (three ints), media → `(positionMs, updatedAt)` prefs pairs. Adoption stays a typed, set-based copy, and the CAS write path reuses the same row → value conversion as the real store.
- A single table for all kinds would need either a JSON payload (no typed SQL, every reader re-parses) or nullable per-kind columns (invalid combinations representable). Audiobook and video positions have the identical shape and identical rules, so they share one table with a `kind` column; a separate table per media kind would only duplicate code.
- The chapter-state kind (section 7) has a third shape (`lastPage`, `lastFraction`, `pageCount`, `readAt` per `(bookKey, chapterKey)`) and gets its own tables with its own schema bump (v184, section 7.4).

Why not synthetic `reader_positions.bookUid` values or orphan prefs: `reader_positions` and `preferences` are read wholesale by backup, the shelf, the sweep snapshots, delete cascades and statistics. Synthetic keys would leak into all of them, and they are exactly the "orphan rows" the existing gates forbid. Separate tables keep the invariant "real stores belong to library items"; adoption becomes an explicit move.

Migration: `if (from < 183)` create both tables when missing (`_tableExists`). Bump `kFushiDbSchemaVersion` to 183. Table doc comments start with `v183：`. Update the schema snapshot numbers in `packages/fushi_core/CLAUDE.md` and `docs/agent/repo-map.md`. Frozen names are not touched; the new names follow `naming.md`.

### 4.2 DB API (`database_progress_only.part.dart`)

- Books: `getProgressOnlyBook(key)`, `getAllProgressOnlyBooks()`, `upsertProgressOnlyBook(companion)`, `deleteProgressOnlyBook(key)`.
- Media: `getProgressOnlyPosition(kind, key)`, `getProgressOnlyPositions(kind)`, `upsertProgressOnlyPosition(...)`, `deleteProgressOnlyPosition(kind, key)`.
- `countProgressOnlyRecords()` (both tables).
- Adoption: `adoptProgressOnlyBooks({String? bookKey})`, `adoptProgressOnlyAudiobooks({String? bookKey})`, `adoptProgressOnlyVideos({String? bookUid})`, and `adoptAllProgressOnlyRecords()` (all three, one transaction).

### 4.3 Backup

All three backup rule sets (`backup_service/table_rules.part.dart`, `_deviceLocalTables` / `_deviceLocalTablesParentFirst` in `backup_service.dart`): **deviceLocal**. The rows are host-side copies of client state that clients rebuild: if the host loses a record, the next round reads `empty` and the client pushes again. Carrying them to another device would plant progress for items that device may host under different keys. `backup_table_rules_guard_test` makes classification mandatory.

## 5. Host side (engine, shared by fushi_server and the desktop app)

### 5.1 Optional interface

`ProgressOnlyHost` in `fushi_library_host_service.dart`, following the `MangaLibraryHost` / `BookProgressBatchHost` pattern. Its doc states the contract (opt-in creation, cap, adoption, no tombstone coupling). Members: `getProgressOnlyPositions(kind)` (batch read for 3.2), `listProgressOnlyRecords()` and `deleteProgressOnlyRecord(...)` (admin, section 8). It exists so the capability bit is `is`-negotiated and the dozen test fakes of `FushiLibraryHostService` stay untouched. `LocalLibraryHostService` implements it. `putBookProgressChecked` / `putAudiobookPositionChecked` / `putVideoPositionChecked` (`LivePositionWriteHost`) gain an optional named `createProgressOnly` parameter (default false).

### 5.2 Write path

Inside the existing `_runSyncStateExclusive(() => _db.transaction(...))`, so CAS stays atomic, for each kind:

1. Library item with this key: adopt any stale record for this key first (normally a no-op), then continue exactly as today on the real store.
2. No library item, a record exists: `current` = the record. Run the kind's resolver. On `applied`, upsert the record. `createProgressOnly` is not required, so old clients can update a record a new client created.
3. No library item, no record:
   - `createProgressOnly` false: `missing` (today's behaviour; the existing gate tests stay valid as written).
   - `countProgressOnlyRecords() >= kProgressOnlyRecordLimit` (20 000, roughly 2 MB): `missing` + `progressOnlyLimitReached`.
   - Otherwise `current = empty`, the same resolver gives `applied`, and the record is inserted with `created_at = now`.

Video route: when `videoExists` is false the route no longer answers 404 right away if the host is a `ProgressOnlyHost`, `episode == 0`, and (a record exists or the body asks `createProgressOnly`); it delegates to `putVideoPositionChecked(createProgressOnly: ...)`, which answers by the rules above.

The gate comments ("no orphan rows") become "no orphan rows in the real stores; progress-only records live in their own tables and are adopted on import".

### 5.3 Adoption when the host gets the real item

Invariant: **a key is never both a library item and a progress-only record after any committed transaction.** Enforced at the choke points, in `fushi_core`:

| Kind | Real store | Single insert point (adopts in its transaction) | Bulk paths (adopt all at the end) |
|---|---|---|---|
| book | `reader_positions` of the new `uid` | `FushiDatabase.insertEpubBook` (every importer: EPUB, manga package, mokuro, PDF, server scanner, interconnect push, cloud recover) | backup merge (`backup_merge_engine.dart` `INSERT INTO epub_books`), overwrite restore |
| audiobook | prefs `audiobook_pos_<bookKey>` / `_at_` | `FushiDatabase.ensureAudiobookRow` | backup merge (`audiobooks`), overwrite restore |
| video | prefs `video_remote_position_<uid>` / `_at_`, mirrored into `video_books.lastPositionMs` / `lastPlayedAt` like `_writeVideoPositionWinner` | `FushiDatabase.upsertVideoBook` | backup merge (`INSERT INTO video_books`), overwrite restore |

Rule per key: when the real store has no position, write the record's values; when it has one, keep the one with the larger `updatedAt`. Then delete the record.

- Overwrite restore keeps device-local tables from the pre-restore database, so records may now collide with restored items: the restore calls `adoptAllProgressOnlyRecords()` after its DB phase. Merge import calls it at the end of its DB phase.
- `LocalLibraryHostService` runs `adoptAllProgressOnlyRecords()` once per process before its first progress access. This is the safety net for databases written by an older build or by a path the guard does not see (same once-per-lifetime idea as `ensureBaselinesAdopted`).
- A source-scan guard (`progress_only_adoption_guard_test.dart`) asserts that every insert into `epub_books`, `audiobooks`, `video_books` (Drift `into(...)` or raw `INSERT INTO`) outside the generated code is either one of the single insert points above or in a file on the bulk-path whitelist that calls `adoptAllProgressOnlyRecords`. That closes the whole class of "new insert path forgets adoption".

User-visible result: if the desktop host later imports the volume, its own reader opens where the phone left off. That is also what the next sweep would converge to anyway.

### 5.4 Deletion

- Client deletes an item (any scope, including "delete from all devices"): the host record is untouched. `deleteBook` / `deleteAudiobook` / video deletion of an absent item stay no-ops for records. No host tombstone is written and no tombstone vetoes creation: deletion and progress-only records are decoupled. A client that still holds the item keeps syncing its progress; a client that deleted it simply stops sending.
- Host deletes its real item: the real store goes with it (existing cascades). A later `createProgressOnly` PUT from a client that kept the item starts a fresh record.
- No time-based expiry. Records disappear on adoption or on an explicit delete from the admin surface (section 8).

### 5.5 Surfaces with no change

- `listBooks` / media listings / remote shelf: records are never listed as items, so clients never see placeholder "not downloaded" cards.
- `docs/agent/server-parity-gaps.md`: no gap; both deployments share the engine.

**Privacy:** the wire key is the sanitized title (for mokuro "title volume"), the audiobook's book key, or the video's name-derived uid. So local-only item names, plus positions, now land in the host DB. Paired hosts are the user's own devices and already receive these keys in every book PUT today (they are just dropped). The PR description states it.

## 6. Client side

### 6.1 Eligibility predicates (single source: `progress_only_eligibility.dart`)

One function per kind, used by the sweeps, the exit-item path, the compare dialog and the CLI mirror:

- `progressOnlyEligibleBook(EpubBookRow book)`: `InterconnectBookProgressSync.hostBookKeyOf(book) == book.bookKey` (excludes interconnect manga rows, whose host already has the book under the peer key) and the row has no online-source descriptor: not an `OnlineMangaLibraryEntry` of any runtime (Mihon, Aidoku, interconnect, web, Kavita) and not an online novel (`isLnReaderOnlineBookMetadata`). So: local EPUB, PDF, local manga volumes / mokuro.
- `progressOnlyEligibleAudiobook(AudiobookRow row)`: a local `audiobooks` row (identity = `bookKey`, the backing book's sanitized-title key, stable across devices). Standalone SRT books (identity = per-device `srt_books.uid`) and prefs-only keys (remote audiobooks streamed from the host) are not eligible.
- `progressOnlyEligibleVideo(VideoBookRow row)`: a single-file local video (`streamSpecJson == null`, `playlistJson == null`, not a network or disc-member path; the same test as `_isUploadableLocalVideo`) whose uid is name-derived (`video/<name>`, not `video/ext/<path hash>`, which differs per device). Streamed host videos (prefs-only uids) are not eligible.

Wire keys: the existing keys (book key, audiobook `bookKey`, video uid). No separate wire-key wrapper is added; the fingerprint branch (section 10) introduces one where it changes the key. `isSingleFileLocalVideo` is shared with the interconnect video upload (`_isUploadableLocalVideo` delegates to it), and the `video/ext/` prefix is the engine constant `kExternalVideoBookUidPrefix`.

### 6.2 Sweeps and exit-item sync

- Books: `pushLocal` / `alignSynced` pass `createProgressOnly: progressOnlyEligibleBook(book)` through `InterconnectSyncBackend.putLiveBookProgress` into the `_putLive` body. The legacy (pre-BUG-4431) PUT path does not send it; very old hosts do not have the feature anyway. Baselines (`progress_live@<host tag>`), pending rows, expected preconditions and host pinning all apply unchanged, because the host returns the same receipts.
- Audiobooks / videos: when the capability is `supported`, the sweep adds eligible local keys the host listing lacks to the key set, reads their host side from the new batch read (one GET per kind per round), and pushes with `createProgressOnly: true` (through `InterconnectPlaybackPositionSync.pushLocal` / `alignSynced` → `putLiveAudiobookPosition` / `putLiveVideoPosition`). The lock-time re-read (`remotePosition`) hits the single GETs, which fall back to the record (3.2). Everything else in `_syncPositionsLive` (baselines, pending, preconditions, conflicts) is unchanged.
- `LivePushStatus` gains `hostMissing` (from `LiveWriteResult.missing`) and `hostLimitReached` (from `missing` + `progressOnlyLimitReached`). Callers treat both like `rejected` (drop pending, no baseline); diagnostics can tell "host refused stale" from "host has no such item" from "host is full".

### 6.3 Reporting

- Old host: in each sweep, when at least one eligible item is local-only (books: a `createProgressOnly` PUT came back `hostMissing`, or, on a pre-BUG-4431 host that only has the legacy PUT, came back `rejected` while the host had no progress for the key; media: eligible keys outside the host listing) and the capability is not `supported`, `_notePeerGapLive(report, backend, SyncPeerGapDimension.progressOnly)` — the existing peer-gap path: one line per round, localized in the task panel, counted in the manual-sync "update the peer" summary. Capability unreadable → the existing "peer capabilities unreadable" error line.
- Cap: a `hostLimitReached` result calls `report.noteProgressOnlyLimitReached()`: a typed flag on `SyncRunReport` plus one structured error line (`SyncFailure`) per round, rendered with a localized sentence in the task panel and appended to the manual-sync summary.

### 6.4 Compare dialog and CLI mirror

`_fetchCompareData` (`sync_compare_dialog.dart`) builds live book rows only for local books whose title is in the host's book listing. Under this feature a first-contact conflict can exist for a progress-only book (phone and desktop both read before their first sync). The dialog would show nothing — the phantom-conflict class this codebase has fixed repeatedly. Change: also build a live row when the host declares `progressOnly` and `progressOnlyEligibleBook(b)` holds; the same per-row fetch and resolution then apply, since `InterconnectBookProgressSync` is already the shared IO layer. Live audiobook rows for progress-only audiobooks are a follow-up: the dialog's audiobook column comes from the host audiobook listing (`_fetchLiveCompareExtras`), and an audiobook conflict is still reported by the sweep and resolvable through `playback_position_conflict_dialog.dart`, which works per key. `sync_compare_cli.dart` mirrors the dialog. Video conflicts go through `playback_position_conflict_dialog.dart`, which works per key and needs no listing change.

## 7. Online chaptered manga chapter states (stacked PR, schema v184)

Decided 2026-11-28 (section 12, D1 = a): a separate PR on top of this branch. The host keeps chapter states for chaptered manga read from **online sources that keep no reading progress of their own**, so the progress no longer stays on one device.

### 7.1 Why the base eligibility rule does not cover them

`manga_chapter_states` rows exist only for shelf entries backed by an `OnlineMangaLibraryEntry` (`manga_fushi_page.dart` `_shelfChapterKey`). Local manga volumes and mokuro files never write chapter states; their progress is the book-level `reader_positions`, covered by the book kind. Decision 2 excludes online-source rows from the **book** kind because their book-level position is "page in the current chapter" with no chapter identity (BUG-5352). Chapter states carry their own identity `(bookKey, chapterKey)`, so the objection does not apply to them.

### 7.2 Identity and eligibility per runtime (verified in code)

The shelf row's `bookKey` is `onlineMangaBookKeyFor` (`fushi/lib/src/media/manga/library/online_manga_shelf_row.dart`): `<runtime>-` + the first 32 hex chars of SHA-256 over `extensionPackage`, `sourceId`, `seriesKey`. The chapter key is the source's own chapter identity (`OnlineMangaChapter.key`). A runtime is eligible when all three identity parts and the chapter key are the same on every device that adds the same series from the same source:

| Runtime | `extensionPackage` / `sourceId` / `seriesKey` | `chapterKey` | Cross-device | Eligible |
|---|---|---|---|---|
| `mihon` | extension `packageName` / Mihon source id (decimal string, derived by the extension from name, language and version id) / `SManga.url` | `SChapter.url` | yes, for the same extension package | **yes** |
| `web` | `fushi.web` / page host, lower-cased / bundled site rule capture `host/<id>`, else the chapter page URL (`web_comic_chapter.dart` `webComicEntryFromScan`) | rule capture, else the URL without fragment (`webComicChapterKey`) | yes, for the same host and the same bundled rule set; a mirror host or a rule change gives another key (no match, never a wrong match) | **yes** |
| `aidoku` | install package id / package id / series key | `chapter['key']` | yes | no (2026-11-28 decision): the runtime is removed (`LegacyAidokuLibraryAdapter`); records would only relay states between devices that both kept a frozen old row, not worth the code path |
| `kavita` | `kKavitaMangaPackage` / **per-device server config id** / Kavita series id | Kavita chapter | no (config id) | no: progress already goes back to the Kavita server (`kavita_progress_sync.dart`) |
| `interconnect` | `fushi.interconnect` / `library` / host `bookKey` | host chapter key | n/a | no: the host has the item; existing `InterconnectMangaChapterSync` |

The predicate is `progressOnlyEligibleMangaChapters(EpubBookRow)` in `progress_only_eligibility.dart` (the single source of truth): a row whose descriptor runtime is `mihon` or `web`, with a non-empty `uid`, and whose stored `bookKey` equals `onlineMangaBookKeyOf(entry)` (a row whose key is not reproducible from its identity would never match another device, so it does not ask). The wire key is the row's own `bookKey`.

Interplay with interconnect rows: an interconnect row's host key is the host's `bookKey`. When the host has the same Mihon series on its own shelf, that key is the same `mihon-<hash>`, so a device with its own Mihon row and a device reading the host's row through interconnect converge on the host's real `manga_chapter_states`. When the host lacks the series, both converge on the record.

iOS: the online manga hosts are absent there (`StoreRestrictedCapability.onlineMangaSource`), so iOS normally has no eligible rows. A Mihon / web row restored from a backup is still synced: this is progress data only, no source is contacted. No platform check is added.

### 7.3 Wire and capability

- Capability `liveLibrary.progressOnlyMangaChapters: true` (constant `kLiveLibraryProgressOnlyMangaChaptersCapability`), from `_libraryService is ProgressOnlyMangaChapterHost`. Its own bit, independent of `progressOnly`.
- Existing route `/api/library/manga-chapter-progress/<bookKey>`:
  - `GET`: the host's item when it has one (as today); else the record's chapter states; else 404 (as today, so old clients keep their "host deleted the book" path).
  - `PUT` body gains `createProgressOnly` (bool, the existing `kLiveCreateProgressOnlyKey`) and `title` (string, display only, `kMangaChapterProgressTitleKey`). No item, no record, flag absent: 404 as today. Flag set and the cap reached: `200 {"states": {}, "progressOnlyLimitReached": true}`. Old clients never send the flag, so they never see that answer.
- The merge is the existing per-chapter LWW (`mangaChapterStateReplaces`, `cappedMangaChapterState`), applied to the record rows. No three-way baseline (the chapter sync never had one).

### 7.4 Storage (v184)

Two tables, because the record has a per-series part (display title, creation time, the unit the cap counts) and a per-chapter part:

- `progress_only_manga_series` (`ProgressOnlyMangaSeriesRow`): `book_key` TEXT PK, `title` TEXT default `''`, `created_at` INT.
- `progress_only_manga_chapters` (`ProgressOnlyMangaChapterRow`): `book_key`, `chapter_key`, `last_page` (default 0), `last_fraction` (default -1), `page_count` (nullable), `read_at` (nullable), `updated_at`; PK `(book_key, chapter_key)`. Same columns as `manga_chapter_states`, with the wire key in place of `book_uid`.

A series row exists exactly when it has chapter rows: both are created in one transaction (only from a non-empty PUT) and deleted together (admin delete, adoption). Chapter rows are never deleted one by one, as in `manga_chapter_states`.

Cap: one series counts as one record against the shared 20 000 (`countProgressOnlyRecords` adds `progress_only_manga_series`). Counting chapter rows would let one long series eat the budget meant for books; chapter rows per series are bounded by what a person reads, like the real `manga_chapter_states`, which has no bound either.

Backup: both tables device-local (section 4.3).

### 7.5 Host

- `ProgressOnlyMangaChapterHost` (engine, `manga_chapter_progress_sync.dart`): `mergeMangaChapterProgressChecked(bookKey, incoming, {createProgressOnly, title})` returns `MangaChapterProgressMerge` (`states`, null = missing; `progressOnlyLimitReached`). `LocalLibraryHostService` implements it; `mergeMangaChapterProgress` delegates with `createProgressOnly: false`, so old clients update a record but never create one.
- The write runs inside `_runSyncStateExclusive` + one transaction (cap check and insert are atomic): item → land into `manga_chapter_states` as today; record → land into the record; neither → create only on request and below the cap.
- **Adoption: yes, the host can gain the item.** The desktop app as host can add the same series from the same extension (its `bookKey` is the same `mihon-<hash>`), and backup merge / restore can bring the row in. `insertEpubBook` (online shelf rows go through `insertOnlineMangaShelfRow` → `insertEpubBook`) calls `adoptProgressOnlyMangaChapters(bookKey:)` in its transaction: the chapter rows move into `manga_chapter_states` for the new `uid` (set-based upsert; per chapter the newer `updated_at` wins, ties keep the existing row), then both record tables lose the key. `adoptAllProgressOnlyRecords` includes it, so backup merge, overwrite restore and the host's startup sweep are covered, and the existing source-scan guard keeps covering every `epub_books` insert path.
- Deletion: unchanged rules (section 5.4). Deleting the host's real series deletes its `manga_chapter_states` (existing cascade); a later create starts a fresh record.

### 7.6 Client

- `InterconnectMangaChapterSync.syncProgressOnly(book, {hostKeepsRecords})`: `GET`; a 404 with no local chapter states ends the step; a 404 with local states asks `hostKeepsRecords()` and, when true, treats the host side as empty. The plan is the existing `planMangaChapterStateSync`; pulls land as today; the push carries `createProgressOnly: true` and the series title. A refused creation returns `limitReached`.
- The capability is the only proof that the host has the route before a PUT for a key it lacks (an old host without the chapter module would take the PUT as a WebDAV file write). The sweep reads it once per round (`_roundHostCapabilities`); the exit-book path reads it only in the 404-with-local-states case.
- Sweep (`_syncMangaChapterProgressLive`): eligible rows are synced only when the bit is `supported`. Otherwise, if at least one eligible row has local chapter states (one `SELECT DISTINCT book_uid` query), the peer gap `progressOnlyMangaChapters` is noted (one line per round, localized). A `limitReached` step calls `report.noteProgressOnlyLimitReached()` (shared message: the cap is shared).
- Exit-book sync (`syncExitedBookOnChannel`) runs `syncProgressOnly` for eligible rows. No conflict dialog: per-chapter LWW, as for interconnect rows.

### 7.7 Admin

`ProgressOnlyRecordKind.mangaChapters` (wire `manga_chapters`). `listProgressOnlyRecords` adds one entry per series (`title`, `chapterCount`, `readChapterCount`, `updatedAtMs` = newest chapter, `createdAtMs` = series row). `deleteProgressOnlyRecord(mangaChapters, key)` removes the series and its chapters. Admin API, WebUI "progress" page (kind label, title above the key, "N chapters · M read") and `ctl progress-only rm manga_chapters <key> --yes` follow.

### 7.8 Known cost

The chapter sweep issues one `GET` per eligible series per round, as the interconnect chapter sweep already does. A batch read would have to be a union of host items and records keyed by `bookKey` (the host's own shelf can hold the same series); it is a possible follow-up if large online shelves make the sweep slow.

## 8. Admin surface (cleanup)

### 8.1 Engine

`ProgressOnlyHost.listProgressOnlyRecords()` → list of `ProgressOnlyRecordInfo` (`kind`: book / audiobook / video, `key`, a display summary of the position, `updatedAtMs`, `createdAtMs`), newest first; plus `progressOnlyRecordLimit`. `deleteProgressOnlyRecord(kind, key)` removes one record. Deletion is plain removal: a client that still holds the item recreates the record on its next push (by design, section 5.4).

### 8.2 fushi_server

- Admin API (`admin/admin_progress_only.dart`, routed from `admin_api.dart`): `GET /api/admin/progress-only` returns `{supported, count, limit, records}`; `DELETE /api/admin/progress-only/<kind>/<key>` (each segment URL-encoded, the key may contain `/`) returns `{ok: true}`, 404 when the record is gone, 400 for an unknown kind, 409 `progress_only_unsupported` when the library service is not a `ProgressOnlyHost`.
- WebUI page in the existing admin UI (`admin/web_ui.dart`, strings in `web_ui_en.dart` / its i18n mechanism), matching the existing pages' layout and styles: table of records (kind, item, position, last update), per-row delete with a confirmation dialog, count / limit header.
- Server CLI mirrors the admin page family, so it gets `fushi_server ctl progress-only [ls]` and `ctl progress-only rm <kind> <key> --yes` (refuses without `--yes`). The delete is user-confirmed and recreatable by design, so it is not an AI write op: it is listed under "not described" in `admin_ops.dart` and stays out of the remote AI operation catalog. No `fushi/lib/src/ops/ctl_*` route is added (that catalog belongs to the app).

### 8.3 App as host

The equivalent place exists: the server-mode block of the interconnect settings (`_ServerModeWidget` in `fushi/lib/src/sync/sync_settings_schema/interconnect.part.dart`), whose host is the `LocalLibraryHostService` built by `FushiServerController`. The app as host already keeps records (same engine code), and they are adopted the same way; only the list / delete UI is missing. It is not in this branch: a follow-up adds a "Progress kept for paired devices" entry there that calls the same `ProgressOnlyHost.listProgressOnlyRecords()` / `deleteProgressOnlyRecord()` (both design systems, confirmation dialog, entrance motion per the UI rules).

## 9. Tests

### 9.1 New tests

- **Migration:** `migration_v183_progress_only_test.dart`: v182 → v183 creates both tables, rerun is idempotent, fresh `onCreate` has them.
- **Core adoption:** `insertEpubBook` / `ensureAudiobookRow` / `upsertVideoBook` adopt (moved, record gone, newer-wins when both exist); `adoptAllProgressOnlyRecords()` after SQL-level inserts.
- **Engine host** (per kind): creation only with the flag; update without the flag once a record exists; precondition 409 on a record; future-stamp cap; record cap with `progressOnlyLimitReached`; GET single / batch union; client deletion leaves the record; startup sweep adopts.
- **Server route:** body flag parsed; video route delegates instead of 404; batch media read; capability bit present for `LocalLibraryHostService`, absent for a fake that does not implement `ProgressOnlyHost`; the headless host declares it.
- **Client:** eligibility tables (online manga / online novel / interconnect rows never send the flag; `video/ext/` and stream videos, standalone SRT not eligible); `hostMissing` / `hostLimitReached` mapping; two clients against one real `LocalLibraryHostService` over the in-process server — book, audiobook, video absent on host: A pushes, B pulls; first-contact divergence is a conflict and the compare dialog lists it; exit-book sync pushes; old host (no bit) → peer gap `progressOnly`, no media PUTs for local-only keys; cap → report flag and line.
- **Admin:** API list / delete; WebUI page renders.

### 9.2 New guard

`progress_only_adoption_guard_test.dart` (source scan, section 5.3).

### 9.3 Existing guards and tests that must stay green

- Database and backup: `backup_table_rules_guard_test`, `schema_doc_version_matches_migration_guard_test`, `package_schema_version_literal_guard_test`, the `publish_update_manifest.sh` regex on `kFushiDbSchemaVersion`.
- Sweep and live push: `interconnect_progress_sweep_db_ops_test` (the sweep's DB-op budget: eligibility checks use the rows already read, no extra queries), `interconnect_manga_progress_key_test`, `interconnect_host_sync_lock_test`, `outbound_progress_landing_cas_test`, `interconnect_live_push_confirmation_test`.
- Compare: `sync_compare_live_book_test`, `sync_compare_live_choice_revalidate_test`.
- Exit-book: `book_exit_sync_scope_test`, `book_exit_sync_no_blocking_guard_test`.
- Capabilities and peer gaps: `interconnect_capability_outcome_test`, peer-gap message tests.
- After merge: the directory-enumerating guard batch from `fast-workflow.md`.

## 10. Fingerprint hook (out of scope, separate stacked PR)

Identity is concentrated in two places per kind:

- Client: `progressOnlyWireKey*` in `progress_only_eligibility.dart`. They return the existing key today.
- Host: the adoption matchers in `adoptProgressOnly*`, which match on key equality today.

A later PR can add an optional `contentFingerprint` body field and a nullable `content_fingerprint` column (its own schema bump). The host then matches a record by fingerprint first and key second, on PUT / GET and on adoption. The key stays the PK, so old clients keep working. Standalone SRT books and `video/ext/` videos (per-device identities, excluded today) become eligible only through fingerprints. No placeholder column now.

## 11. Why not Rust

The fat-core rule targets new **computational** subsystems that own state and logic. This feature is two small tables plus a few branches in an existing Dart host service (`LocalLibraryHostService`, engine package) and the existing Dart sync client. The rule says existing Dart moves only for measured performance or when folded into a fat core, and neither applies. Moving one branch of the host's progress CAS to Rust would split one atomic transaction across FFI.

## 12. Decisions (maintainer, 2026-11-28)

1. Fallback A (WebDAV file box for old hosts) dropped entirely, together with its `progress_shared` baseline slot. Old hosts: peer-gap notice (6.3).
2. Scope: books, audiobooks, videos, chapter states. Eligibility: local content-backed items only, online-source rows excluded.
3. Client deletion never touches host records; no expiry.
4. Cleanup surface on the host (section 8).
5. Cap 20 000 records per host; refusal surfaced in the client sync report.
6. Fingerprint matching in a later stacked PR (section 10).
7. D1 (chapter states): option (a). Chapter states of online-source chaptered manga whose identity is device-independent (Mihon, web) are eligible for this kind only; legacy Aidoku rows are not; Kavita and interconnect rows are not (section 7.2). Separate stacked PR.
