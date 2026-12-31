# Hindi (Devanagari) Audiobook Alignment Fold & Parity Design

- **Date**: 2026-12-22
- **Scope**: PR 3 of Hindi (`hi` / Devanagari) first-class support — audiobook alignment folding (`fold.rs` / JS / Dart parity), TTS sentence splitting (`tts_split.rs`), and Devanagari / Hindi detection across books and subtitles.

## 1. Devanagari Alignment Folding Contract

`native/fushi_compute/src/parse/fold.rs` (`fold_code_point` / `is_keepable`) defines the shared matchable coordinate system used by `AudioTextNormalizer`, `EpubSrtMatcher`, `ChapterTextMap`, TTS book planning, PDF text search, and WebView reader highlighting.

### Keepable & Folding Rules (`U+0900..=U+097F`)

| Code point range | Unicode category / contents | Rule | Rationale |
|---|---|---|---|
| `U+0900..=U+0963` | Signs (`ऀ ँ ं ः`), independent vowels (`ऄ..औ`), consonants (`क..ह`), vowel signs & Nukta (`ऺ ऻ ़`), Avagraha (`ऽ`), matras (`ा..ौ`), Virama/Halant (`्`, `U+094D`), Om (`ॐ`), accents/vowel signs (`0x0951..0x0957`), precomposed Nukta consonants (`क़..य़`, `0x0958..0x095F`), vocalic `ॠ ॡ ॢ ॣ` | **Keep as-is** (1:1 BMP) | Matras, halant, nukta, anusvara, chandrabindu, and visarga carry lexical/phonemic contrast (`है` vs `हैं`, `कि` vs `की`, `क` vs `क़`, conjuncts). |
| `U+0964..=U+0965` | Danda (`।`), Double Danda (`॥`) (`Po`) | **Drop** | Sentence punctuation (analogous to `。` / `.`). Visually attached to highlighted cues via `sentence_audio_ownership.js` (`TRAILING`) and used as sentence boundaries in `tts_split.rs` and `CueSentenceResegmenter`. |
| `U+0966..=U+096F` | Devanagari digits `०..९` (`Nd`) | **Keep & fold `-0x0936` → ASCII `0..9`** (`0x30..=0x39`) | 1:1 BMP fold matching fullwidth `０..９ → 0..9` so EPUB Devanagari digits align with SRT/ASR ASCII digits. |
| `U+0970` | Abbreviation sign (`॰`) (`Po`) | **Drop** | Punctuation (analogous to `.` in abbreviations such as `डॉ॰`). |
| `U+0971..=U+097F` | High Spacing Dot (`ॱ`, `Lm`) & additional letters (`ॲ..ॿ`, `Lo`) | **Keep as-is** (1:1 BMP) | Active Devanagari letters (notably `ॲ` in loanwords like `ॲप`). |
| `U+200C`, `U+200D` | ZWNJ, ZWJ | **Drop** (unchanged) | Invisible shaping controls rarely match between EPUB and SRT/ASR; keeping them would also perturb non-Devanagari ZWJ emoji sequences. |

This partition aligns 1:1 with `study_char_table.rs` (every non-`Breaker` code point in `U+0900..=U+097F` is keepable; every `Breaker` — `।`, `॥`, `॰` — is dropped).

### Normalization & 1:1 Code-Unit Invariant

`fold_code_point(cp: u32) -> Option<u32>` remains strictly per-codepoint, stateless, and 1:1 BMP-to-BMP (or dropped). That preserves:

1. `out_len <= input_len` buffer bounds in `ffc_parse_fold_audio_utf16` (`packages/fushi_compute/lib/src/parse/fold.dart`).
2. 1:1 UTF-16 offset mapping in `AudioTextNormalizer.normalizeWithOffsets` and `core.js:buildSentenceAudioNormIndex`.
3. `R.textMapTally` (`normalizeText(text).length === matchableLength`) and `selection.js:documentMatchableOffset`.

Under Unicode NFC (`CompositionExclusions.txt`), precomposed Devanagari Nukta letters `U+0958..=U+095F` are full composition exclusions whose canonical NFC form is always `<base> + U+093C`. Keeping both `U+093C` and `U+0958..=U+095F` preserves standard NFC text losslessly and avoids dropping legacy precomposed text without violating the 1:1 invariant.

## 2. Rust ↔ Dart ↔ JS Parity Contract

All four whitelist copies and all three value-folding copies must match on every code point in `0x0000..=0x10FFFF`:

- **Whitelist**:
  1. `native/fushi_compute/src/parse/fold.rs` (`is_keepable`) — runtime authority
  2. `fushi/assets/reader_engine/core.js` (`readerRegex` / `readerRegexNegated`, using `/u` / `/gu` without `/i` so Unicode case-folding does not drag in `U+017F` `ſ` or `U+212A` `K`) — WebView reader core
  3. `fushi/lib/src/media/audiobook/audiobook_bridge.dart` (`window.__fushiIsSkippable`) — WebView bridge
  4. `fushi/lib/src/reader/reader_pagination_scripts.dart` (`_jsIsMatchableCodePoint`) — Dart test shadow
- **Value folding**:
  1. `native/fushi_compute/src/parse/fold.rs` (`fold_code_point`)
  2. `fushi/assets/reader_engine/sentence_audio_relocation.js` (`foldCodePoint`)
  3. `fushi/lib/src/reader/reader_pagination_scripts.dart` (`_jsFoldCodePoint`)

**Enforcement**:
- `FOLD_FNV1A = 0x2cdc_06ee` (32-bit FNV-1a over `0..=0x10FFFF`, dropped = `-1`) is locked in:
  - Rust: `native/fushi_compute/src/parse/fold.rs` (`fold_matches_dart_digest`)
  - Dart (native): `packages/fushi_audio/test/matching/audio_text_normalizer_native_test.dart` (`_kPerCodePointDigest`)
  - Dart (shadow): `fushi/test/reader/sentence_audio_cue_mapping_drift_test.dart` (`ReaderPaginationScripts.foldNormalizeForTesting` over `0..=0x10FFFF`)
  - JS: `test/js/reader_engine_modes.test.mjs` (reads `FOLD_FNV1A` from `fold.rs`, sweeps all `0..=0x10FFFF` through `core.js` (`readerRegex` + `readerRegexNegated`) + `sentence_audio_relocation.js`, and verifies `!__fushiIsSkippable(cp) === isMatchableChar(cp)`).
- Shared cross-language text-map fixture `test/js/fixtures/chapter_text_map_cases.json` includes a Devanagari case verified across Rust (`epub.rs`), Dart (`chapter_text_map_test.dart`), and all three JS view modes (`paginated`, `continuous`, `vn`).

## 3. Downstream Cache & Index Invalidation Strategy

| Artifact | Storage | Decision | Reasoning |
|---|---|---|---|
| `ChapterTextMap` (`text_map.rs`) | Ephemeral in-memory LRU (max 3 chapters) | **No bump** | Recomputed on serve; reconciled live with `core.js` (`R.reconcileTextMap`). |
| `EpubBooks.chaptersJson` (`kChapterCharCountCaliber = 4`) | SQLite | **Do not bump** | Uses `countStudyChars` (`study_char_table.rs`), which already classified Devanagari in v4; independent of `fold.rs`. |
| `AudioCues.text_fragment_id` (`fushi-cue://s=..&ns=..&ne=..`) | SQLite `audio_cues` & sync packages | **No migration / no wire bump** | Non-Devanagari books are bit-for-bit unchanged. Pure Devanagari books previously folded to `""` and produced no matched `fushi-cue://` rows. Rare pre-existing mixed-script chapters self-heal at render time via `sentence_audio_relocation.js` (`WINDOW = 256`), and extreme mixed chapters can use the existing audiobook re-match action. |
| `audiobook_text_coverage` sidecar | JSON sidecar | **No bump** | Display metadata from the most recent alignment; refreshed automatically on re-match. |
| PDF search / Manga drama track / `LyricsCueTextResolver` | In-memory on demand | **No bump** | Automatically inherit Devanagari folding. |
| `fushidicts` `headwords.index` (`fold_version`) | C++ dictionary index | **Unrelated** | Separate C++ pipeline (PR 1); does not call `fold.rs`. |
