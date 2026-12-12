# Fushi review-history donation: data format

This document is for the anki-rwkv maintainers who receive Fushi donations. It describes what is in each
file and how it differs from a native Anki export. Every statement here comes from the exporter source
(`packages/fushi_engine/lib/srs/apkg/srs_donation_export.dart`, `srs_apkg_export.dart` and
`srs_revlog_dataset.dart`).

Since December 2026 every new donation is a **`.revlog`** file: Anki's research dataset, the same format that
Anki writes with `Collection::export_dataset`. It holds review records and card / deck ids only, with **no card
content of any kind**. Next to it a donor may have a small optional **extras file** (`.extras.json.gz`) with the
few numbers that `Dataset` has no field for: where each review came from, the time before the answer was shown,
and the donor's day boundary and app version (section 5). Files uploaded before that were `.apkg` packages that
could include headwords and readings; they stay in the feed until the donor re-uploads (section 6).

## 1. Download feed

The Fushi maintainer gives you one private, long-lived feed link. It stays valid until it is revoked:

```
https://rank.fushi.moe/d/srs-donations/<token>/                     JSON manifest (live)
https://rank.fushi.moe/d/srs-donations/<token>/<donorId>.revlog     one donor's file (new format)
https://rank.fushi.moe/d/srs-donations/<token>/<donorId>.apkg       one donor's file (old format, until replaced)
https://rank.fushi.moe/d/srs-donations/<token>/<donorId>.extras.json.gz  that donor's extras file (optional)
https://rank.fushi.moe/d/srs-donations/<token>/withdrawn.txt        withdrawn donor IDs, one per line
```

- The token is 32 random bytes. It is the only credential, so please don't forward the link. There is no expiry.
  If the link leaks or is lost, the Fushi maintainer revokes it (every URL under it then returns 404) and sends
  a new one.
- The manifest is **live**, not a snapshot. Every request returns the current state:
  `{"format":"fushi-srs-donation-feed","version":1,"files":[{"donorId","format","reviews","cards","bytes","updatedAt","etag","url","extrasUrl"?,"extrasBytes"?,"extrasEtag"?}],"withdrawn":[{"donorId","withdrawnAt"}],"withdrawnUrl"}`.
  `files` lists every current donation, and `withdrawn` lists every donor who has withdrawn and not donated again.
- `extrasUrl` / `extrasBytes` / `extrasEtag` are present only when the donor has an extras file (section 5).
  Older Fushi versions never send one, and a new upload may briefly have none until the app sends it. The extras
  file belongs to the `.revlog` with the same `updatedAt`: when the donor re-uploads, the old extras file is
  deleted and a new one follows. Its URL also answers `If-None-Match: <extrasEtag>` with 304.
- `format` is `revlog` or `apkg`, and `url` already ends in the matching extension. A donor's file is served only
  under its current extension; the other one returns 404.
- Each donor has exactly one file. When a donor re-uploads, the new file is a complete export that **replaces**
  the previous one under the same `donorId` (also when the format changes from `apkg` to `revlog`), and
  `updatedAt` / `etag` change. It is not an increment.
- `donorId` is 32 lowercase hex characters. It stays the same for a given Fushi profile on every device.
- **Polling** (for example every 30 minutes) is cheap:
  - The manifest and `withdrawn.txt` carry an `ETag`. Send it back as `If-None-Match`; if nothing changed, the
    response is `304 Not Modified` with no body.
  - For each entry in `files`, download the file only if you don't have that `donorId` yet or its `etag`
    (equivalently `updatedAt`) differs from your copy. A file URL also answers `If-None-Match: <etag>` with 304.
  - When a donor's `format` changes, drop your copy of the old file and keep only the new one.
- **Withdrawals**: delete all data of every donor in `withdrawn`, and of every donor you hold who is no longer in
  `files`, and exclude it from future training. Fushi has already deleted the stored file, so its URL returns
  404. A donor who withdrew can donate again later. They then leave `withdrawn` and reappear in `files` with a
  new `updatedAt`, and that file is a new consent.

## 2. File layout (`.revlog`)

The file is the protobuf encoding of `anki.stats.Dataset` (ankitects/anki `proto/anki/stats.proto`), with no
header or wrapper. Decode it with Anki's own schema:

```proto
message RevlogEntry {
  enum ReviewKind { LEARNING = 0; REVIEW = 1; RELEARNING = 2; FILTERED = 3; MANUAL = 4; RESCHEDULED = 5; }
  int64 id = 1; int64 cid = 2; int32 usn = 3; uint32 button_chosen = 4; int32 interval = 5;
  int32 last_interval = 6; uint32 ease_factor = 7; uint32 taken_millis = 8; ReviewKind review_kind = 9;
}
message CardEntry { int64 id = 1; int64 note_id = 2; int64 deck_id = 3; uint32 template_idx = 4; int64 notetype_id = 5; }
message DeckEntry { int64 id = 1; int64 parent_id = 2; int64 preset_id = 3; }
message Dataset { repeated RevlogEntry revlogs = 1; repeated CardEntry cards = 2; repeated DeckEntry decks = 3; int64 next_day_at = 4; }
```

The bytes are identical to what prost (Anki's protobuf library) produces for the same values.

Scope: the file covers all decks of one Fushi profile. A note is included only if at least one of its cards has
at least one review log. Cards hidden in Fushi and deleted notes are left out. Unreviewed sibling cards of an
included note are still in `cards`, but they have no revlog entries.

## 3. Fields

Legend: **real** = meaningful data; **derived** = computed by Fushi (see notes); **placeholder** = constant.

### `revlogs` (sorted by `cid`, then `id`)

| Field | Status | Meaning |
|---|---|---|
| `id` | real | The answer time in epoch ms. For logs that were imported from Anki, this is the **original Anki revlog id**. If two entries would get the same ms value, the later one is shifted by +1 ms (ordered by time, then by Fushi log id). |
| `cid` | real | The card id (see the id note below). |
| `usn` | placeholder | Always 0, as in Anki's own dataset export. |
| `button_chosen` | real | The rating, 1–4 (Again / Hard / Good / Easy). `FILTERED` entries imported from Anki keep their original Anki rating. |
| `interval` | derived | The interval that Fushi's scheduler chose after this answer. A positive value is days. A negative value is seconds until the next learning or relearning step. `0` means no state (only on `FILTERED` entries). |
| `last_interval` | derived | The `interval` of the **previous entry for the same card**, or 0 for the card's first entry. Fushi recomputes it, so it does not come from Anki. |
| `ease_factor` | placeholder | Fushi does not use SM-2 ease. For native Fushi reviews this is always `2500` (or `0` if the card was still new after the answer). For logs imported from Anki it is the original Anki factor. Do not use it. |
| `taken_millis` | real | The answer duration in ms (front + back, the same meaning as in Anki), **not capped**. See section 4.4. |
| `review_kind` | real | The queue the card was in **before** the answer: `LEARNING` (also a new card's first answer), `REVIEW`, `RELEARNING`, or `FILTERED` (only on entries imported from Anki). `MANUAL` and `RESCHEDULED` are never written. |

Only Fushi logs of kind `review` are exported, then filtered the same way as Anki's dataset export
(`(ease between 1 and 4) or (ease = 0 and factor = 0)`). These are left out:

- manual reschedules, "set due date", resets, and Anki revlog rows of types 4 and 5 (Anki rows of types 0–2 with
  ease 0 are also manual operations in Fushi, so they are left out too);
- import anchors and Fushi-internal events;
- reviews that the user undid.

### `cards` (sorted by `id`)

| Field | Status | Meaning |
|---|---|---|
| `id`, `note_id`, `deck_id` | real | Stable ids (see the id note below). |
| `template_idx` | real | Template index (for cloze notes: cloze number − 1). |
| `notetype_id` | real | The note-type id. Cards of the same note type share it. |

### `decks` (sorted by `id`)

| Field | Status | Meaning |
|---|---|---|
| `id` | real | The deck id. The default deck is `1`. |
| `parent_id` | real | The direct parent deck, or `0` for a top-level deck. Every ancestor of an included deck is included. |
| `preset_id` | real | In Fushi, a deck either owns its scheduling settings or inherits them from an ancestor. The preset id is the id of the deck that owns the settings, so decks that inherit share their owner's preset. The default deck is preset 1. |

### `next_day_at`

The start of the review day after "today" at export time, in epoch **seconds** (Anki's `timing_today().next_day_at`).
Together with the review timestamps it gives the donor's day boundary (section 4.1).

**Ids.** Card, note, note-type, and non-default deck and preset ids are 53-bit hashes of Fushi's internal
UUIDs. They are stable across re-uploads from the same profile. They are **not** the original Anki ids, even for
content that was imported from Anki. Only revlog `id` keeps the original Anki value.

## 4. Differences from native Anki

### 4.1 Review days

Fushi uses the same day model as Anki: a day starts at a fixed local hour. `next_day_at` marks one day boundary;
the others are 24 h apart, so the review day of an entry is `floor((id / 1000 - next_day_at) / 86400)` relative to
"tomorrow" (−1 = the export day).

Limitation: this assumes one fixed UTC offset. There is no daylight-saving adjustment and no per-review offset.
Reviews from before a donor moved time zones, or from the other side of a daylight-saving change, can be off by
the difference.

### 4.2 Scheduler

Fushi schedules with its own FSRS implementation, based on fsrs-rs. Each deck uses one of these algorithms:
FSRS-6, FSRS-7, or RWKV (anki-rwkv's model, with an FSRS-7 shadow state). Fushi does not use SM-2. As a result:

- `interval` and `last_interval` show what Fushi scheduled, so they are not comparable to SM-2 intervals.
- `ease_factor` carries no information (section 3).
- The algorithm is not recorded in the file.

Reviews imported from Anki were scheduled by Anki. Their `interval` is Anki's value, rounded to whole days for
review-queue answers.

### 4.3 Learning steps

- Default steps are 1 m and 10 m.
- RWKV decks without explicit steps have **no** learning steps. New cards and lapsed cards go straight to the
  review queue, so you will see `LEARNING` or `RELEARNING` entries followed directly by day intervals.
- Native Fushi reviews never have `FILTERED`: their kind is always derived from the queue the card was in before
  the answer.

### 4.4 Durations

- The exporter writes the stored duration as-is, with no 60 s cap.
- Fushi reviews recorded by builds that can export donation files or later carry the **real** duration, with no
  upper limit. Reviews recorded by older Fushi builds were capped at 60 000 ms when they were saved, the same as
  Anki's default `maxTaken`, so a value of exactly 60 000 may be a capped value. A value above 60 000 is always
  real.
- Entries imported from Anki carry whatever Anki recorded, so they were capped by that collection's `maxTaken`.
- The timer starts when the card is shown and stops when it is answered. Since December 2026 it pauses while the
  review screen is not in front of the user (app in the background, window unfocused, another screen on top).

### 4.5 Not in the file

The `Dataset` format has no place for these, so the `.revlog` does not contain them: card content of any kind
(words, readings, meanings, other fields), tags, deck / preset / note-type names, media and FSRS memory states.
Whether an entry was answered in Fushi or imported from Anki, the time before the card was flipped, the donor's
UTC offset / day rollover hour and the app version are not in the `.revlog` either; they are in the optional
extras file (section 5).

## 5. Extras file (`.extras.json.gz`, optional)

The `.revlog` stays a plain Anki `Dataset` with no private fields. The few extra numbers go into a separate file:
gzip-compressed UTF-8 JSON, with the per-review values stored **column-wise** (one array per field) so that the
key names are not repeated for every review. Read it with, for example,
`json.load(gzip.open(path, "rt", encoding="utf-8"))`. It contains numbers and a few fixed enum strings only, no
card content.

```json
{
  "format": "fushi-srs-donation-extras",
  "version": 1,
  "appVersion": "3.4.0+3400",
  "exportedAt": 1765432100000,
  "utcOffsetMin": 540,
  "rolloverHour": 4,
  "nextDayAt": 1765479600,
  "originNames": ["fushi", "anki"],
  "revlogs": {
    "id":         [1764000000000, 1764000600000, 1700000000123],
    "origin":     [0, 0, 1],
    "questionMs": [4200, null, null]
  }
}
```

| Field | Meaning |
|---|---|
| `format`, `version` | Always `fushi-srs-donation-extras` and `1` for this layout. A future incompatible layout gets a new `version`. |
| `appVersion` | The Fushi version that made the export (`<version>+<build>`). |
| `exportedAt` | When the export was made, ms since the Unix epoch. |
| `utcOffsetMin` | The donor's UTC offset at export time, in minutes east of UTC (Japan = 540). It is the offset Fushi uses for day boundaries; Fushi does not store an IANA zone name. |
| `rolloverHour` | The local hour (0–23) at which a new study day starts (Anki's "next day starts at"). |
| `nextDayAt` | Same value as the `.revlog`'s `next_day_at`, so the two files can be checked against each other. |
| `originNames` | Names for the values in `revlogs.origin`, by index. `fushi` = answered in Fushi; `anki` = imported from an Anki collection. Only names that occur are listed, so look the index up here instead of assuming `0` = `fushi`. |
| `revlogs.id` | The revlog id of each entry, in **exactly the same order** as the `.revlog`'s `revlogs` (sorted by `cid`, then `id`). |
| `revlogs.origin` | Index into `originNames` for each entry. |
| `revlogs.questionMs` | Time from showing the card to showing the answer, in ms, or `null` when it was not recorded (entries imported from Anki, and some reviews recorded by older Fushi builds). `taken_millis` in the `.revlog` is the whole answer time; the time spent on the back is `taken_millis - questionMs`. |

The three `revlogs` arrays have the same length as the `.revlog`'s `revlogs`, entry `i` describes revlog `i`, and
`revlogs.id[i]` equals that entry's `id`, so you can either zip by position or join on `id`. Size: about 2 MB for
300 000 reviews.

## 6. Old `.apkg` files (before December 2026)

Donations uploaded by older Fushi versions are legacy Anki `.apkg` packages (`collection.anki21`, schema 11, plus
an empty `media`), with names redacted to `Deck <n>` / `NoteType <n>` / `Field <n>`, tags blanked, and every field
blank except an optional headword and reading. They also carry three extra tables: `fushi_revlog_origin`
(`fushi` / `anki` per revlog row), `fushi_revlog_timing` (time before flipping) and `fushi_donation_meta`
(`utc_offset_min`, `rollover_hour`, app version). The ids, revlog values and scope rules are the same as in
section 3, so `Collection::export_dataset` on such a collection gives the same data as a `.revlog` from the same
profile (apart from the dropped manual entries, which these files never contained).

Fushi now asks donors with an old file, once, to update their donation; the update replaces the `.apkg` with a
`.revlog` under the same `donorId`.

## 7. Deduplication

Use revlog `id`:

- For entries imported from Anki, it is the original Anki revlog id. These overlap with any direct Anki donation
  from the same person and merge on that id.
- For native Fushi entries, it is the real answer time in ms. It is unique within a file, apart from the rare
  +1 ms shift.

Do not dedupe on `cid` or `note_id`, because these ids differ from the ids in the original Anki collection
(section 3). A donor's newer file replaces their earlier file (section 1).
