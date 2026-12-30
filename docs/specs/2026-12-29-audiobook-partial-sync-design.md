# Audiobook sync: send only the chapters that changed

Status: proposal, nothing built. Three decisions are open (section 8). Base: `develop` 8cb267190a. No database schema change.

## 1. Problem

An audiobook made in the studio grows over time: the user renders some chapters, listens, then renders more. With "Upload audiobook files" on, the interconnect sweep notices the change (BUG-6374) and sends the book to the host. It always sends the **whole** book, and every other device then downloads the whole book again.

| Book so far | Added | Sent today, per device | Audio that is new |
|---|---|---|---|
| 10 h | one 10-minute chapter | ~430 MB | ~7 MB |
| 50 h | one 10-minute chapter | ~2.2 GB | ~7 MB |
| 100 h | one 10-minute chapter | ~4.3 GB | ~7 MB |

Computed from the studio's AAC setting (96 kbps, ~43 MB per hour), not measured. Opus chapters (48 kbps) halve both columns; the ratio stays the same.

Changing a single sentence has the same cost: one chapter file changes, all of them are sent.

## 2. What the code does today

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
2. The client hashes its files and asks `POST /api/library/audiobooks/<key>/resource-check` with `[{sha256, size}]`. The host answers with the ones it has **for that book** and its current `contentRevision`.
3. If that revision is not the one the decision was based on, the push is deferred to the next round, as with `412`.
4. The client builds the package without those files and sends it with the existing `PUT` and `X-Fushi-Expected-Revision`.
5. The host installs it (3.4).

A full package is sent when the host lacks the capability, does not have the book, or has none of the files.

### 3.3 Pull

1. `GET /api/library/audiobooks/<key>/resources` returns `{revision, files: [{sha256, size}]}`.
2. The client works out which files it is missing.
3. `POST /api/library/audiobooks/<key>/partial-package` with `{revision, need: [sha256]}` builds the package and returns its id, derived from the revision and the sorted `need` list, so repeating the request gives the same id.
4. `GET /api/library/audiobooks/<key>/partial-package/<id>` serves it through `ExportPackageCache` and `serveFileWithRange`, so resuming, `ETag` and `Repr-Digest` work as they do for the full package.

The sweep, the shelf's "Download update" and the sync compare page all use this through one shared entry point. A first download, and "Download again", stay a full package.

### 3.4 Install

One extra step in `_installAudiobook`, before the existing check for required files:

- For each `reuse` entry, find a file registered to this book with that SHA-256 and size, and put it in the new `rev-*/` folder.
- **Hard link** if the source is inside the book's own folder, where files are never rewritten in place. **Copy** if linking fails (other volume, exFAT, refused by the platform) or the source is outside that folder. Files in a user's own library folder are never linked, because the user may edit them in place.
- If a file is gone or no longer matches, the install is refused with `412` and the old version stays. The client then sends the full package once in the same round, so this cannot repeat forever.

The new folder is complete on its own, so `_requireExtracted`, the transaction, playback and the cleanup of old versions work unchanged. With hard links, the host only needs extra disk space for the new chapters.

### 3.5 Hashing

SHA-256 needs a full read of each file. It uses `ffcSha256File` in the background and is cached by path, size and modified time in a small device-local cache file. Losing that file only means hashing again. Files that arrive in a package are hashed while being unpacked. After that, only new or changed chapters are read.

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
- The number of entries and the request size are capped.

## 6. Limits

- The first upload is still the whole book, and an interrupted **upload** still starts again from the beginning. Option (b) in decision 2 would fix that.
- AIFF books that the receiver converts to FLAC never match by hash and are sent whole, as today. Studio books are AAC or Opus and are not affected.
- A single-file audiobook (one `.m4b`) gains nothing on an audio change. A subtitle-only change no longer re-sends the audio.
- Not included: the cloud backup channel, which only uploads a package when the folder has none, and adding chapters to the book while a render job is still running.

## 7. Tests

- Engine: add, change, remove, rename and reorder a chapter; the installed result equals a full install (rows, cues, files, fingerprint).
- Engine: hard link used; copy used when linking fails; a source outside the book folder is never linked.
- Engine: reuse file missing or altered → `412`, old version still plays and exports.
- Engine: process killed between linking and the switch → old version intact, leftover folder reclaimed.
- App: old host → full package; revision moved after `resource-check` → deferred; one full retry after a reuse failure.
- App: pull with resume; a book in the player is still deferred.
- Real run before calling it done: a studio book on a desktop, `fushi_server` and a phone. Add one chapter and record the bytes sent in each direction and the hashing time for a large book.

## 8. Decisions

1. **Build this?** do / skip / later. Recommended: **do**.
2. **Transfer shape.**
   - **(a) Partial package** (this document). Reuses the package, the install and the resume of downloads. Smaller change.
   - **(b) One request per file**, with an upload session on the host. Also makes a first upload resumable chapter by chapter, but the host has to keep, expire and clean up half-finished uploads, and it is a second install path beside the package.
   - Recommended: **(a)**. (b) can be added later on top of the same `resource-check`.
3. **Scope of the first PR.**
   - **(a) Both directions.** One manifest format, and the phone benefits too.
   - **(b) Upload only.** Smaller PR, but every phone still downloads the whole book after each change.
   - Recommended: **(a)**.
