# Audiobook sync: send only the chapters that changed

Status: built in PR #5992 with options ②(a) and ③(a) (section 8), awaiting the maintainer's decision. Base: `develop` 8cb267190a. No database schema change.

## 1. Problem

An audiobook made in the studio grows over time: the user renders some chapters, listens, then renders more. With "Upload audiobook files" on, the interconnect sweep notices the change (BUG-6374) and sends the book to the host. It always sends the **whole** book, and every other device then downloads the whole book again.

| Book so far | Added | Sent today, per device | Audio that is new |
|---|---|---|---|
| 10 h | one 10-minute chapter | ~430 MB | ~7 MB |
| 50 h | one 10-minute chapter | ~2.2 GB | ~7 MB |
| 100 h | one 10-minute chapter | ~4.3 GB | ~7 MB |

Computed from the studio's AAC setting (96 kbps, ~43 MB per hour), not measured. Opus chapters (48 kbps) halve both columns; the ratio stays the same.

Changing a single sentence has the same cost: one chapter file changes, all of them are sent.

## 2. What the code did before

- **Push.** `_syncAudiobooksLive` (`fushi/lib/src/sync/sync_orchestrator/audiobooks.part.dart`) builds the full package with `SyncAssetPackageService.exportAudioDatabasePackage`, then sends it with `putRemoteAudiobook` (`PUT /api/library/audiobooks/<key>`).
- **Pull.** The sweep and the shelf's "Download update" call `getRemoteAudiobook` (`GET` on the same path), which returns the full package from `ExportPackageCache`.
- **The package** is a zip with the audio stored uncompressed: `manifest.json` (rows, all cues, and `resources`: source path → file name) plus every audio file, chapter manifest, subtitle file, token timing file and cover.
- **Install** (`_installAudiobook`) unpacks into a new `<book folder>/rev-*/`, checks that every required file is there, and only then switches the rows and cues in one transaction. Any earlier failure leaves the old version complete.
- **Safety checks.** `X-Fushi-Expected-Revision` refuses the install (`412`) if the copy changed after the decision; `423` means the book is in the player.
- **What to compare.** `contentRevision` and `contentFingerprint` answer "is it the same book content?" for the whole book. Neither says *which files* differ.

Two facts make a partial transfer straightforward:

- The studio stores one audio file per chapter (`tts_sNNNN.m4a`) with its own manifest. When more chapters are added, `commitTtsChapterPlan` keeps the untouched files in place, so they stay byte-identical.
- A version folder is never written to after it is installed. Its files can therefore be hard-linked into the next version, and `tryCreateHardLink` (`packages/fushi_engine/lib/platform/file_hard_link.dart`) already does that on every platform and reports when it can't.

## 3. Design

**A partial package.** Same zip, same endpoints for the push, same install and the same single switch. The manifest still lists every file. Files the receiver already has are named by SHA-256 instead of being included:

```json
{
  "resources": { "<source path 1>": "tts_s0001.m4a", "<source path 2>": "tts_s0002.m4a" },
  "reuse": { "tts_s0001.m4a": { "sha256": "<hex>", "size": 7340032 } }
}
```

Files are matched by content, never by name or by position, so renamed and reordered chapters are recognised too. Cues, subtitles and the manifest rows are always sent whole. They are text, and sending them whole keeps one source of truth for the timeline.

### 3.1 Capability

`HostCapability.audiobookPartialPackage` in `liveLibrary`. Without it, the client does exactly what it does today.

### 3.2 Push

1. The sweep decides "push" as it does now (`decideRemoteAudiobookUpdate` is not touched).
2. The client hashes its files and asks `POST /api/library/audiobooks/<key>/resource-check` with `[{sha256, size}]`. The host answers with the ones it has **for that book**.
3. The client builds the package without those files and sends it with the existing `PUT` and `X-Fushi-Expected-Revision`. If the host's copy changed since the decision, that header defers the push to the next round (`412`), as before.
4. The host installs it (3.4).

A full package is sent when the host lacks the capability, does not have the book, or has none of the files.

### 3.3 Pull

1. The client sends the files it already has to `POST /api/library/audiobooks/<key>/partial-package`, same body as `resource-check`. The host keeps the ones it can leave out and answers `{id}`, or `{id: null}` when none match. The id is derived from the book and the sorted list, so repeating the request gives the same id.
2. `GET /api/library/audiobooks/<key>/partial-package/<id>` builds the package and serves it through `ExportPackageCache` and `serveFileWithRange`, so resuming, `ETag` and `Repr-Digest` work as they do for the full package. The host remembers the last 16 ids in memory. An id it no longer knows is a `404`, and the client then downloads the full package.

All whole-audiobook downloads in the app go through one function, `fetchRemoteAudiobook` (`fushi/lib/src/sync/remote_audiobook_fetch.dart`): the sweep, the shelf's downloads and the sync compare page. A guard test keeps it the only one. "Download again" always fetches the full package, because the user may be replacing damaged local files.

The three endpoints are rows in the host's route table under one feature, so "not installed" and the capability flag come from the same declaration.

### 3.4 Install

One extra step (`_unpackVersion`), used for both EPUB audiobooks and standalone subtitle books, before the existing check for required files:

- The files in the package are unpacked first. Then, for each `reuse` entry, the installer finds a file registered to this book with that SHA-256 and size and puts it in the new `rev-*/` folder. This order matters: unpacking over a hard link would change the old version's file. If the package also contains a file with a reused name, it is rejected.
- **Hard link** for audio that is already in one of the book's `rev-*/` folders, where files are never rewritten in place. **Copy** for everything else, and when linking fails (exFAT, refused by the platform). Files in a user's own folder are never linked, because the user may edit them in place.
- If a file is gone, the install is refused with `424` and the old version stays. The sender then sends the full package once in the same round, so this cannot repeat forever. A download does the same: it fetches the full package once.

The new folder is complete on its own, so `_requireExtracted`, the transaction, playback and the cleanup of old versions work unchanged. With hard links, the host only needs extra disk space for the new chapters.

### 3.5 Hashing

SHA-256 needs a full read of each file, done with the native `ffcSha256FileSync` in a background isolate. It only happens when a book both sides have needs an update; a first upload or download hashes nothing.

Results are kept in memory by path, size and modified time. For a `rev-*/` folder they are also written to `.fushi-digests.json` inside it, so they survive a restart and disappear with the folder, and a partial install carries them over to the next version. Nothing is written into the user's own folders, so a studio book there is read again once after each app start, at its next update.

Measured on a desktop PC: 1000 MiB in 100 files took 0.85 s with the files already in the system's file cache (so this is hashing speed, not disk speed), and 14 ms the second time.

## 4. Compatibility

| Client | Host | Result |
|---|---|---|
| new | new | partial |
| new | old | full, as today (capability missing) |
| old | new | full, as today (endpoints unchanged) |

If a partial package ever reached an old installer, it would be rejected as incomplete before the switch, and the old version would stay.

`fushi_server` and the app as host share the same engine code, so both get this together. Any new endpoint also has to be added to the parity notes in `docs/agent/server-parity-gaps.md`.

## 5. Security

- `resource-check` only answers for files of the book in the URL. A paired device can already download that book, so it learns nothing new. It cannot be used to probe for other files on the host.
- `reuse` carries only a hash and a size. The host picks the source path from its own rows. File names go through the existing path checks.
- The number of entries (60,000) and the request size (8 MiB) are capped.

## 6. Limits

- The first upload is still the whole book, and an interrupted **upload** still starts again from the beginning. Option (b) in decision 2 would fix that.
- AIFF books that the receiver converts to FLAC never match by hash and are sent whole, as today. Studio books are AAC or Opus and are not affected.
- A single-file audiobook (one `.m4b`) gains nothing on an audio change. A subtitle-only change no longer re-sends the audio.
- Not included: the cloud backup channel, which only uploads a package when the folder has none, and adding chapters to the book while a render job is still running.

## 7. Tests

- `packages/fushi_engine/test/sync/audiobook_partial_package_test.dart`: add, rename and reorder a chapter for both kinds of book, with the same result as a full install; originals in a user folder are copied, not linked; missing file, unsafe name, malformed list and duplicate entry are refused with the old version untouched; digest records.
- `fushi/test/sync/sync_orchestrator_live_audio_test.dart`, over real HTTP between two databases: push and pull send only the new chapter and end up byte-identical; old host → full package; a file lost on either side after the check → full package; endpoint status codes.
- `fushi/test/pages/reader_remote_audiobook_update_test.dart`: "Download update" is partial, "Download again" is full.
- Not done yet: a run with real devices (desktop, `fushi_server`, phone), hashing time on a phone or NAS, and linking versus copying on file systems without hard links.

## 8. Decisions

The PR implements the recommended option of each. The maintainer can still choose otherwise.

1. **Build this?** do / skip / later. Recommended: **do**.
2. **Transfer shape.**
   - **(a) Partial package** (this document). Reuses the package, the install and the resume of downloads. Smaller change.
   - **(b) One request per file**, with an upload session on the host. Also makes a first upload resumable chapter by chapter, but the host has to keep, expire and clean up half-finished uploads, and it is a second install path beside the package.
   - Recommended: **(a)**. (b) can be added later on top of the same `resource-check`.
3. **Scope of the first PR.**
   - **(a) Both directions.** One manifest format, and the phone benefits too.
   - **(b) Upload only.** Smaller PR, but every phone still downloads the whole book after each change.
   - Recommended: **(a)**.
