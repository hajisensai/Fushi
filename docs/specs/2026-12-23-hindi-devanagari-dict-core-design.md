# Hindi (`hi`) / Devanagari Dictionary Core & Lookup Engine Design (PR 1)

- **Date**: 2026-12-23
- **Scope**: PR 1 of Hindi (`hi` / Devanagari) first-class support — Devanagari dictionary lookup, word/sentence boundaries, `headword_fold` v3 fix, Devanagari text preprocessing variants, Hindi morphological deinflection (`hi.json`), and default `scanLength`.
- **Out of scope (sibling PRs)**: Reader caret / content-language picker / WTY catalog / Devanagari font CSS (PR 2); `fold.rs` / `core.js` / `tts_split.rs` / language detection (PR 3); OCR (PR 4); ASR / `VideoSubtitleLanguage` (PR 5); App UI localization (PR 6).
- **Hard blacklist compliance (`docs/agent/feature-blacklist.md`)**: No NLP/morphological tokenizer (Stanza, IndicNLP, etc.) and no auto-transliteration/ruby overlay. All lookup boundaries remain rule-based space-delimited scanning + longest-match prefix lookup + suffix/wholeWord deinflection.

---

## 1. Devanagari Character-Class & Delimiter Contract

A single space-delimited letter contract is kept aligned across all three layers:
- C++ engine: `native/fushidicts/fushidicts_src/scan/word_scan.{hpp,cpp}` (`is_space_delimited_letter`, `is_word_internal`) + `tokenize.cpp` (`walk_corpus`).
- Dart core & lookup: `packages/fushi_dictionary/lib/src/lookup/lookup_text.dart` (`spaceDelimitedLetterClass`) and `fushi/lib/src/lookup/latin_word_lookup.dart`.
- Selection scripts (character-for-character guarded by `fushi/test/lookup/space_delimited_letter_parity_test.dart`):
  - `fushi/assets/popup/selection.js`
  - `fushi/assets/browser_extension/vendor/selection.js`
  - `tools/browser-extension/vendor/selection.js`
  - `fushi/assets/reader_engine/selection.js`

### Included Devanagari Ranges
| Range | Contents | Notes |
| --- | --- | --- |
| `U+0900–0963` | Devanagari letters (`Lo`), dependent vowel signs/matras (`Mc` & `Mn`), halant/virama (`U+094D`), nukta (`U+093C`), anusvara (`U+0902`), chandrabindu (`U+0901`), visarga (`U+0903`), avagraha (`U+093D`), OM (`U+0950`), Vedic stress signs (`U+0951–0954`), precomposed nukta consonants (`U+0958–095F`), vocalic signs | Zero punctuation or digits in this range |
| `U+0971–097F` | High spacing dot (`Lm`), extended Devanagari vowels & consonants (`Lo`) | Excludes `U+0970` (`॰`) |
| `U+1CD0–1CD2`, `U+1CD4–1CFA` | Vedic Extensions (`Mn`/`Mc`/`Lo`) | Excludes `U+1CD3` (`Po` NIHSHVASA) & unassigned |
| `U+A8E0–A8F7`, `U+A8FD–A8FF` | Devanagari Extended (`Mn`/`Lo`) | Excludes `U+A8F8–A8FC` (`Po`/headstroke) |

### Explicitly Excluded Code Points
- `U+0964` (`।` Danda, `Po`), `U+0965` (`॥` Double Danda, `Po`), `U+0970` (`॰` Abbreviation Sign, `Po`): never word characters.
- `U+0966–096F` (`०–९` Devanagari digits, `Nd`): consistent with excluding ASCII `0–9` and Arabic-Indic `U+0660–0669`.

### Word-Internal Joiners (`ZWJ` / `ZWNJ`)
- `U+200C` (ZWNJ) and `U+200D` (ZWJ) are **not** placed in `is_space_delimited_letter` / `spaceDelimitedLetterClass` so Emoji ZWJ sequences (`👨‍👩‍👧`) never trigger false positives in `reflow_spaced_text`, `abbreviationPeriodAt`, or `isIntraWordApostrophe`.
- Instead, `0x200C` and `0x200D` belong to `is_word_internal` in C++ (`word_scan.cpp` + `tokenize.cpp`), `isIntraWordJoiner` in `reader_engine/selection.js` (`spaceDelimitedWordBounds`), `_isJoinerChar` in `latin_word_lookup.dart`, and `_refineRunRegExp` in `lookup_refine.dart` (flanked by word characters only, keeping ZWJ/ZWNJ words like `कम्‍पनी` intact as one lookup-refine chip).

### Sentence & Scan Delimiters
- `।` (`U+0964`) and `॥` (`U+0965`) are appended to:
  - `scanDelimiters` (all 4 `selection.js` files)
  - `sentenceDelimiters` (`'。！？.!?।॥'`, all 4 `selection.js` files and `fushi/assets/reader_engine/mode_vn.js`) and `kSentenceDelimiters` (`'。！？.!?।॥\n\r'`, `fushi/lib/src/lookup/sentence_extraction.dart`)
  - `trailingSentenceChars` / `kTrailingSentenceChars` (`'。、！？…‥」』）)】〉》〕｝}］]।॥'`)
  - `FUSHI_PAGE_SENTENCE_END` (`tools/browser-extension/content.js` & mirror `fushi/assets/browser_extension/content.js`) so Hindi page sentences longer than 200 UTF-16 code units terminating in `।`/`॥` are preserved during browser-extension mining
- Cross-layer delimiter parity remains enforced by `fushi/test/lookup/sentence_extraction_test.dart`.

---

## 2. `headword_fold` v3 Root Fix & Migration Impact

### Root Cause
`text_processor::headword_fold` previously deleted every Unicode `Mn` mark except kana dakuten/handakuten (`U+3099`/`U+309A`). In Brahmic abugidas, essential orthography—Devanagari halant (`्`), `Mn` matras (`ु ू ृ े ै`), anusvara (`ं`), chandrabindu (`ँ`), and nukta (`़`)—is `Mn`, whereas `ा ि ी ो ौ` are `Mc`. Stripping all `Mn` corrupted headwords (`हिन्दी` → `हिनदी`, `किताबें` → `किताब`, `मेरा` → `मरा`).

### Fix (`fold v3`)
`is_fold_stripped_mark(char32_t)` keeps deleting every `UTF8PROC_CATEGORY_MN` mark **by default** (diacritics, vowel points, cantillation, variation selectors `U+FE00–FE0F` / IVS `U+E0100–E01EF`, Mongolian FVS, Cyrillic combining marks, …) and only exempts marks that are part of the spelling:
- kana dakuten / handakuten `U+3099` / `U+309A` (as in v2)
- abugida blocks listed in `kSpellingMarkBlocks` (Devanagari … Sinhala, Thai, Lao, Tibetan, Myanmar, Khmer, Philippine and Indonesian scripts, Thaana, supplementary-plane Brahmic scripts)

The predicate is "delete unless registered as spelling", not a strip allowlist: an allowlist silently keeps every optional mark nobody thought of (variation selectors made `葛` + IVS and `葛` different headwords).

Properties:
- Preserves 100% of existing (v2) behavior for every script outside `kSpellingMarkBlocks`: ASCII, Latin, Greek, Cyrillic, Armenian, Hebrew, Arabic, Japanese, Korean, and Chinese.
- Preserves all essential Devanagari `Mn` marks (including nukta `U+093C`, keeping `सज़ा`/`सजा` and `ड़`/`ढ़` distinct while NFKD→NFC unifies precomposed `U+0958–095F` with canonical `base + U+093C`).
- Preserves the MDX StripKey invariant (`mdx_strip_key(a) == mdx_strip_key(b) != "" => headword_fold(a) == headword_fold(b)`).

### Dictionary DB / Migration Impact
- `text_processor::kHeadwordFoldVersion` is bumped `2 → 3`.
- **No dictionary database rebuild or re-import is required**: `.fushidicts_3`, `key.index`, and `blobs.bin` are untouched.
- Both optional browse-mode sidecars store `kHeadwordFoldVersion` at header offset 12:
  - `headwords.index` (simple dicts: MDX/StarDict/DSL; Yomitan dicts do not build one)
  - `search_scopes.index` (dictionaries with Monokakido search scopes, opened via `hash::search_scopes::open`)
- Existing v2 sidecars are rejected cleanly on open and regenerated once automatically in the background by `DictionaryMaintenanceService` (`ensure_headword_index` → `headword_index::build` + `fushi::scope_sources::ensure`), producing byte-identical v3 files.

---

## 3. Devanagari Text Preprocessing Variants & Bounds

Added `get_devanagari_processors()` in `native/fushidicts/fushidicts_src/text_processor/text_processor.cpp`, chained after `get_diacritic_removal_processors()` and **before** `get_korean_processors()` (preserving the tail-order invariant after `nfkc`). Every processor early-exits with zero allocation on non-Devanagari input; the unmodified input always remains at `steps = 0`.

1. **`strip_devanagari_joiners` (`options = 1`)**: strips `U+200C`/`U+200D` when Devanagari is present (ordered first so `हिन्‌दी` → `हिन्दी` → `हिंदी`).
2. **`devanagari_nukta` (`options = 2`)** + **post-chain bounded nukta insertion (`devanagari_nukta_insertion_variants`)**:
   - `opt 1` (strip): nukta-omission fallback (strips `U+093C` and maps `U+0958–095F`, `U+0929/0931/0934` to plain consonants: `क़िताब` → `किताब`, `ज़रूरत` → `जरूरत`, `फ़ैसला` → `फैसला`).
   - `opt 2` (precompose): canonical NFC `base + U+093C` → precomposed `U+0958–095F` (complements chain-head `nfkc`, which normalizes precomposed → NFC).
   - **Bidirectional nukta insertion** (post-chain `append_devanagari_nukta_variants`, gated by `has_devanagari(source)` so non-Devanagari pays zero overhead): generates NFC `base + U+093C` variants for bare occurrences of the 7 standard Hindi nukta consonants (`क ख ग ज ड ढ फ`, skipping word-initial, non-letter-preceded like `।`/`०`/`॰`, and post-virama `ड`/`ढ` because retroflex flaps `ड़`/`ढ़` never occur there, e.g. `डर`, `पण्डित`). Combinations are emitted in increasing edit count (`k = 1, 2, ...`, scoring `steps = base_steps + k`), deduplicated against existing variants, and globally capped at `kMaxDevanagariNuktaVariants = 16` new variants per `process()` call. This resolves nukta-less queries against prescriptive nukta headwords in already-imported dictionaries without any index format migration (`जिंदगी` → `ज़िंदगी`/`ज़िन्दगी`, `बाजार` → `बाज़ार`, `रोज` → `रोज़`, `फिल्म` → `फ़िल्म`, `फर्क` → `फ़र्क़`, `कागज` → `काग़ज़`, and inflected forms like `बाजारों` → `बाज़ार`, `फिल्मों` → `फ़िल्म`, `इंतजार कर रहा है` → `इंतज़ार करना`), while exact matches always stay at `steps = 0` (`सजा` ranks ahead of `सज़ा`, and `सज़ा` ahead of `सजा`).
3. **`devanagari_nasal` (`options = 2`)** — 5-varga homorganic half-nasal ↔ anusvara (`क`..`घ` ↔ `ङ+्`, `च`..`झ` ↔ `ञ+्`, `ट`..`ढ` ↔ `ण+्`, `त`..`ध` ↔ `न+्`, `प`..`भ` ↔ `म+्`, including nukta stops):
   - `opt 1`: folds `nasal + ्` → `ं` only when preceded by a Devanagari letter/matra/nukta (never word-initial or after `्`/`ं`/`ँ`/`ः`) and immediately followed by a same-varga stop (`हिन्दी` → `हिंदी`, `सम्बन्ध` → `संबंध`). Never touches geminates or non-homorganic clusters (`अन्न`, `अम्मा`, `सम्मान`, `जन्म`, `अन्य`).
   - `opt 2`: expands `ं` → `nasal + ्` only before a varga stop (`हिंदी` → `हिन्दी`, `संबंध` → `सम्बन्ध`). Never expands before sibilants/semivowels/space/end-of-word (`संस्कृत`, `सिंह`, `किताबें`, `मैं`).
4. **`devanagari_chandrabindu` (`options = 2`)**: orthography-aware bidirectional `ँ` ↔ `ं`:
   - `opt 1` (`ँ → ं`): converts chandrabindu to anusvara (`गाँव` → `गांव`, `आँख` → `आंख`, `हँसना` → `हंसना`).
   - `opt 2` (`ं → ँ`): converts anusvara to chandrabindu **only** when preceded by a Devanagari letter/matra/vowel that does **not** carry a stroke above the shirorekha (skips `ि ी े ै ो ौ ॅ ॆ ॉ ॊ ई ऐ ओ औ ऑ ऒ`; converts after `अ आ उ ऊ ए`, `ा ु ू ृ`, and bare consonants). This turns `गांवों` → `गाँवों` (never `*गाँवोँ`), `आंखें` → `आँखें`, `हंसेंगे` → `हँसेंगे`, `पहुंचेंगे` → `पहुँचेंगे`, and `महिलाएं` → `महिलाएँ`, while avoiding spurious variants and wasted fan-out on `किताबें`, `में`, `हैं`, and `लड़कों`.

### Variant Bounds
- Non-Devanagari input: **0 overhead**, identical variant set.
- Plain Devanagari without nukta-capable consonants (`समय`, `तैयार`, `याद`): **1 variant**.
- Single-site nukta-less Devanagari (`बाजार`, `रोज`, `फिल्म`, `किताब`): **2 variants** (`steps = 0` exact, `steps = 1` nukta-inserted).
- Multi-site / multi-feature worst case: nukta-insertion additions are globally capped at `kMaxDevanagariNuktaVariants = 16` (sorted by lowest total `steps`), preventing multiplicative blowup on long 32-char scan prefixes (e.g., 6+ bare nukta sites produces `1 + 16 = 17` variants; combined 32-codepoint 4-feature torture input stays well bounded ≤ 128 variants with source at `steps = 0`).

---

## 4. Hindi Deinflection (`hi.json`), Language Alias & `scanLength`

- **Language alias**: `{"hin", "hi"}` added to `native/fushidicts/fushidicts_include/fushidicts/language_tag.hpp`.
- **Per-language POS condition bit isolation (`Deinflector` / `Lookup`)**: `Deinflector::load_transforms_json` allocates condition bit indices starting from `0` per language; `pos_to_condition_by_language_` scopes `Lookup::filter_by_pos` POS bitmask resolution to `d.language` so shared bare POS tags (`n`, `v`, `adj`) in other loaded transform files never collide with Hindi condition bits (e.g., noun `लड़का` with `n` resolves `लड़के` via `oblique / plural`, never `adjective inflection`).
- **Manifest & i18n**: `"hi"` registered in `fushi/assets/transforms/manifest.json`; all new transform names and descriptions localized in both `fushi/assets/transforms/i18n/zh-CN.json` and `ja.json`.
- **Default `scanLength`**: `Fushidicts.hindiDefaultScanLength = 32` returned by `defaultScanLengthFor` for `hi` / `hi-*` (Devanagari consonants + matras/halants make 2–3 word idioms & conjunct verbs routinely exceed 16 UTF-16 code units).

### `hi.json` Rule Architecture
- **Conditions**:
  - `v` → `["v_infl", "v_conjunct", "v_base"]`
  - `n` → `["n_infl", "n_base"]`
  - `adj` → `["adj_infl", "adj_base"]`
  - Single-step `*_infl` / `v_conjunct` → `*_base` prevents recursive double-stripping and cycles while matching both POS-tagged (`v`/`n`/`adj`) and POS-less (`*`) dictionaries.
- **Conjunct/light verb resolution**:
  - Standalone irregulars (`गया → जाना`, `किया → करना`, `दिया → देना`, `लिया → लेना`, `हुआ → होना`, `हूजिए`/`हूजिये`/`हूजिएगा`/`हूजियेगा → होना`, etc.) live in `"irregular verb"` (`type: "wholeWord"`, `conditionsIn: ["v_infl"]`, `blocksRegular: true`), blocking noisy regular verb suffixes on irregular surfaces (e.g. `था` cannot produce `*थाना`). Regular `होइए` is kept out of `"irregular verb"` so both standalone `होइए` and conjunct `तैयार होइए` resolve cleanly via `"polite imperative"`.
  - Multi-word conjunct irregulars (`" गया" → " जाना"`, `" किया" → " करना"`, `" की" → " करना"`, `" दिया" → " देना"`, `" लिया" → " लेना"`, `" हुआ" → " होना"`, `" हूजिए"`/`" हूजिये"`/`" हूजिएगा"`/`" हूजियेगा" → " होना"`, etc.) live in `"conjunct verb"` (`type: "suffix"`, `conditionsIn: ["v_conjunct"]`). Because `v_infl` and `v_conjunct` are disjoint, `blocked_by_irregular` does not block conjunct rules, while the leading space prevents false hits inside unrelated words (`तकिया`, `दलिया`).
  - Regular verb suffixes (`ता/ते/ती`, `ने/नी`, `ेगा/ूँगा`, `" रहा"/" रही"/" रहे"`, bare-stem `र → रना`) also apply directly to multi-word scan prefixes (`शुरू करता` / `शुरू कर रहा` / `शुरू कर` → `शुरू करना`).
  - Spaced `" के" → "ना"` and `" कर" → "ना"` are intentionally omitted from `"conjunctive participle"` because `Lookup::lookup` ranks longer match lengths above exact matches, which would otherwise hijack `<noun> के ...` / `<noun> कर रहा है` phrases (`खेल के मैदान`, `काम के लिए`, `काम कर रहा है`, `मन कर रहा है`) onto verbs (`खेलना`/`कामना`/`मनना`). Attached `पढ़कर`/`पढ़के` resolve via `"conjunctive participle"`, while spaced `पढ़ कर` resolves via `"verb stem"` on `पढ़`.
- **Noise guards**:
  - `stemExclude` enforces Hindi phonotactic stem-length floors on single-codepoint / matra suffix rules: no modern Hindi consonant-stem verb (`Cना`), masculine `-आ` noun/adjective (`Cा`), or `-ाँ` adjective (`Cाँ`) has a 1-Devanagari-codepoint (3-UTF-8-byte) stem, so `(?:.* )?[^ ]{0,3}ना`, `(?:.* )?[^ ]{0,3}ा`, `(?:.* )?[^ ]{0,3}ाँ`, `(?:.* )?[^ ]{0,3}`, empty-prefix guards on `या`/`याँ`/`आँ`, and `क्या`/`.*्या`/`कोना`/`तूना` systematically prevent Top-50 Hindi function words (`में`, `से`, `को`, `के`, `की`, `का`, `ने`, `ये`, `क्यों`, `तो`, `जो`, `कोई`, `ही`, `भी`, `था`, `तू`) from generating spurious POS-less dictionary hits (`माँ`, `सा`, `का`, `या`, `क्या`, `तना`, `जना`, `कना`, `कोना`, `मना`, `सना`, `ना`).
  - Note: `Deinflector::deinflect_recursive` returns early when `text_len == 1`, so bare 1-codepoint `आ` does not run suffix rules standalone, while multi-codepoint forms (`आया`, `आता`, `आ रहा`, `याद आ`) all resolve to `आना` / `याद आना`.

### Grammar Test Matrix (covered by `hi_inflection_lookup_test.cpp`)
| Category | Inflected / Variant Input | Expected Lemma | Mechanism |
| --- | --- | --- | --- |
| Noun direct plural | `किताबें`, `महिलाएँ`, `महिलाएं`, `लड़कियाँ`, `दवाइयाँ`, `बहुएँ`, `जातियाँ`, `चिड़ियाँ` | `किताब`, `महिला`, `लड़की`, `दवाई`, `बहू`, `जाति`, `चिड़िया` | `plural` |
| Noun oblique sg / direct pl | `लड़के`, `रुपये`, `रुपए`, `कुएँ` | `लड़का`, `रुपया`, `कुआँ` | `oblique / plural` |
| Noun oblique plural | `घरों`, `लड़कों`, `महिलाओं`, `हिंदुओं`, `लड़कियों`, `जातियों`, `चिड़ियों`, `भाइयों`, `रुपयों` | `घर`, `लड़का`, `महिला`, `हिंदू`, `लड़की`, `जाति`, `चिड़िया`, `भाई`, `रुपया` | `oblique plural` |
| Noun vocative plural | `दोस्तो`, `बच्चो`, `महिलाओ`, `लड़कियो`, `भाइयो` | `दोस्त`, `बच्चा`, `महिला`, `लड़की`, `भाई` | `vocative plural` |
| Adjective agreement | `अच्छे`, `अच्छी`, `नए`, `नये`, `नई`, `बाएँ`, `पाँचवें` | `अच्छा`, `नया`, `बायाँ`, `पाँचवाँ` | `adjective inflection` |
| Verb inflected infinitive | `पढ़ने`, `पढ़नी` | `पढ़ना` | `inflected infinitive` |
| Verb habitual / perfective | `पढ़ता`, `पढ़ती`, `पढ़ा`, `पढ़ी`, `आया`, `आई`, `पिया`, `छुआ` | `पढ़ना`, `आना`, `पीना`, `छूना` | `habitual participle`, `perfective participle` |
| Verb progressive | `पढ़ रहा`, `शुरू कर रहा है` | `पढ़ना`, `शुरू करना` | `progressive` + multi-word scan |
| Verb future / subjunctive | `पढ़ूँगा`, `पढ़ेगा`, `आएँगे`, `पियेंगे`, `जियेंगे`, `छुयेगा`, `पढ़ें`, `पढ़ूँ`, `पियें`, `छुयें` | `पढ़ना`, `आना`, `पीना`, `जीना`, `छूना` | `future`, `subjunctive` |
| Verb imperative / polite / conjunctive / stem | `पढ़ो`, `आओ`, `पढ़िए`, `आइए`, `होइए`, `छुइए`, `पढ़कर`, `पढ़के`, `पढ़ कर`, `पढ़`, `देख`, `खा`, `पी`, `सो` | `पढ़ना`, `आना`, `होना`, `छूना`, `देखना`, `खाना`, `पीना`, `सोना` | `imperative`, `polite imperative`, `conjunctive participle`, `verb stem` |
| Irregular verbs | `गया`, `गई`, `किया`, `कीजिए`, `दिया`, `दूँगा`, `लिया`, `लेगा`, `हुआ`, `था`, `हैं`, `हूजिये`, `हूजिएगा`, `चाहिए` | `जाना`, `करना`, `देना`, `लेना`, `होना`, `चाहना` | `irregular verb` (`blocksRegular`) |
| Conjunct / light verbs | `शुरू किया`, `शुरू की`, `शुरू करता`, `शुरू कर रहा है`, `शुरू कर`, `ध्यान दिया`, `भाग लिया`, `तैयार हुआ`, `तैयार होइए`, `तैयार हूजिए`, `खो गया`, `याद आया`, `याद आ` | `शुरू करना`, `ध्यान देना`, `भाग लेना`, `तैयार होना`, `खो जाना`, `याद आना` | `conjunct verb` + regular verb rules + multi-word scan |
| Orthography variants (bidirectional) | `हिन्दी` ↔ `हिंदी`, `सम्बन्ध` ↔ `संबंध`, `ज़रूरत` ↔ `जरूरत`, `क़िताब` ↔ `किताब`, `ज़िंदगी` ↔ `जिंदगी`/`जिन्दगी`, `बाज़ार` ↔ `बाजार`, `रोज़` ↔ `रोज`, `फ़िल्म` ↔ `फिल्म`, `फ़र्क़` ↔ `फर्क`, `काग़ज़` ↔ `कागज`, `बाजारों` → `बाज़ार`, `फिल्मों` → `फ़िल्म`, `इंतजार कर रहा है` → `इंतज़ार करना`, `गाँव` ↔ `गांव`, `गांवों` → `गाँव`, `आंखें`/`आंखों` → `आँख`, `हंसेंगे` → `हँसना`, `पहुंचेंगे` → `पहुँचना`, `महिलाएं` → `महिलाएँ`, `हिन्‌दी` → `हिंदी`, `सजा`/`सज़ा` exact priority | Exact / normalized headword | `text_processor` Devanagari variants + `hi.json` |
| Negative noise & longest-match guards | `खेल के मैदान`, `काम के लिए`, `काम कर रहा है`, `मन कर रहा है`, `के`, `की`, `को`, `में`, `से`, `का`, `ने`, `ये`, `क्यों`, `तो`, `जो`, `कोई`, `था`, `रहा`, `कर` | Exact noun wins (`खेल`/`काम`/`मन`); no spurious `ना`, `माँ`, `सा`, `का`, `या`, `क्या`, `तना`, `जना`, `कना`, `कोना`, `मना`, `सना`, `काना`, `थाना`; `रहा` → `रहना`, `कर` → `करना` | Phonotactic `stemExclude` + `blocksRegular` |
