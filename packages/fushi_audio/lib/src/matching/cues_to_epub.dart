import 'dart:io';

import '../audiobook/audiobook_model.dart';
import 'cue_chapter_plan.dart';
import 'epub_builder.dart';

/// Converts a flat [AudioCue] list into a valid EPUB 3 file.
///
/// ### Paragraph strategy
/// Consecutive cues are merged into a single `<p>` element.
/// A new paragraph is started when the gap between the end of the previous
/// cue and the start of the next exceeds [kParagraphGapMs] (default 2 s).
///
/// ### Chapter strategy
/// [planCueChapters]: embedded chapter markers of the audio files, then
/// audio-file boundaries, else buckets of at most [kMaxCuesPerChapter] cues /
/// [kMaxChapterDurationMs] of audio. The body is the only record of the plan:
/// the reader reads the cue → chapter mapping back out of it
/// ([GeneratedBodyCueChapters]) instead of re-planning, so a book keeps the
/// chapters it was generated with until its body is rebuilt.
///
/// ### Fragment IDs
/// Every cue is wrapped in a `<span>` with three data attributes:
/// ```html
/// <span data-cue-id="N" data-start="X.XXX" data-end="Y.YYY">text</span>
/// ```
/// The bridge can locate each span with the CSS selector
/// `[data-cue-id="N"]` and highlight it during audio playback.
///
/// ### Half-width `!` / `?` in Japanese text
/// ASR (and many hand-made subtitles) write Japanese exclamations with ASCII
/// `!` / `?` (`断る!`, `何を?`). In vertical writing `text-orientation: mixed`
/// lays those sideways like Latin letters — correct CSS, wrong Japanese
/// typesetting. A run of one or two of them right after a Japanese character
/// is wrapped in `<span class="tcy">` (縦中横, `text-combine-upright: all`), the
/// same markup a typeset Japanese EPUB uses; the text itself is untouched (no
/// full-width conversion), so cue text ↔ book text matching, lookup and mining
/// see exactly what the subtitle said. Horizontal writing ignores the rule.
///
/// Container assembly (ZIP/OPF/NCX/nav) is shared with the app-side
/// text importer via [EpubBuilder].
class CuesToEpub {
  // ── thresholds (adjust here without touching logic) ──────────────────────

  /// Maximum number of cues per chapter when the audio gives no structure.
  static const int kMaxCuesPerChapter = kMaxFallbackChapterCues;

  /// Maximum audio duration per chapter when the audio gives no structure, in
  /// milliseconds (10 min).
  static const int kMaxChapterDurationMs = kMaxFallbackChapterMs;

  /// The attribute every cue span carries (`data-cue-id="<sentenceIndex>"`).
  /// [GeneratedBodyCueChapters] reads it back; the reader bridge selects it.
  static const String cueIdAttribute = 'data-cue-id';

  /// Inter-cue gap that triggers a new paragraph, in milliseconds (2 s).
  static const int kParagraphGapMs = 2000;

  // ── public API ────────────────────────────────────────────────────────────

  /// Generates an EPUB 3 file at [outputPath] from [cues].
  ///
  /// [title] and optional [author] are embedded in the OPF metadata.
  /// [audioFiles] (index-aligned with [AudioCue.audioFileIndex]; empty = no
  /// audio or not probed) decides the chapter boundaries, see
  /// [planCueChapters]. [language] is the book's content language (see
  /// [EpubBuilder.assemble]; null = unknown, never a guessed default). Returns
  /// the created [File].
  static Future<File> convert({
    required String title,
    required List<AudioCue> cues,
    required List<AudioFileChapterSource> audioFiles,
    required String outputPath,
    required String? language,
    String? author,
  }) async {
    final List<CueChapter> chapters = planCueChapters(
      cues,
      audioFiles,
    ).chapters;
    // Untitled chapters keep the historical labels: "Chapter N" in the table of
    // contents, and the book title as the heading of a one-chapter book.
    final List<String> tocTitles = <String>[
      for (int i = 0; i < chapters.length; i++)
        chapters[i].title ?? 'Chapter ${i + 1}',
    ];

    final List<String> chapterXhtmls = <String>[
      for (int i = 0; i < chapters.length; i++)
        _chapterXhtml(
          chapterLabel:
              chapters[i].title ?? (chapters.length > 1 ? tocTitles[i] : title),
          cues: chapters[i].cues,
          language: language,
        ),
    ];

    final file = File(outputPath);
    await file.writeAsBytes(
      EpubBuilder.assemble(
        title: title,
        author: author,
        uidPrefix: 'fushi-',
        language: language,
        chapterXhtmls: chapterXhtmls,
        chapterTitles: tocTitles,
      ),
      flush: true,
    );
    return file;
  }

  // ── chapter splitting ─────────────────────────────────────────────────────

  /// The no-structure rule alone (see [splitCuesIntoFallbackChapters]).
  static List<List<AudioCue>> splitChapters(List<AudioCue> cues) =>
      splitCuesIntoFallbackChapters(cues);

  // ── paragraph grouping ────────────────────────────────────────────────────

  /// Groups [cues] into paragraphs based on timing gaps.
  ///
  /// Returns a list of paragraphs; each paragraph is a list of cues.
  static List<List<AudioCue>> _groupParagraphs(List<AudioCue> cues) {
    if (cues.isEmpty) {
      return [];
    }

    final List<List<AudioCue>> paragraphs = [];
    List<AudioCue> para = [cues.first];

    for (int i = 1; i < cues.length; i++) {
      final int gap = cues[i].startMs - cues[i - 1].endMs;
      if (gap > kParagraphGapMs) {
        paragraphs.add(para);
        para = [];
      }
      para.add(cues[i]);
    }
    paragraphs.add(para);
    return paragraphs;
  }

  // ── chapter XHTML (cue spans; unique to this converter) ───────────────────

  static String _chapterXhtml({
    required String chapterLabel,
    required List<AudioCue> cues,
    required String? language,
  }) {
    final List<List<AudioCue>> paragraphs = _groupParagraphs(cues);
    final StringBuffer body = StringBuffer();
    for (final List<AudioCue> para in paragraphs) {
      body.write('  <p>\n');
      for (final AudioCue cue in para) {
        final String start = (cue.startMs / 1000).toStringAsFixed(3);
        final String end = (cue.endMs / 1000).toStringAsFixed(3);
        body.write(
          '    <span $cueIdAttribute="${cue.sentenceIndex}"'
          ' data-start="$start"'
          ' data-end="$end">${typesetCueText(cue.text)}</span>\n',
        );
      }
      body.write('  </p>\n');
    }

    return '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml"'
        '${EpubBuilder.languageAttributes(language)}>\n'
        '<head>\n'
        '  <meta charset="utf-8"/>\n'
        '  <title>${_esc(chapterLabel)}</title>\n'
        '  <style type="text/css">body{margin:1em 1.5em;line-height:1.8;}p{margin:0.5em 0;}'
        '.tcy{-webkit-text-combine:horizontal;text-combine-upright:all;}</style>\n'
        '</head>\n'
        '<body>\n'
        '  <h1>${_esc(chapterLabel)}</h1>\n'
        '$body'
        '</body>\n'
        '</html>\n';
  }

  static String _esc(String s) => EpubBuilder.escXml(s);

  /// XML-escapes [text] and wraps each run of one or two half-width `!` / `?`
  /// that directly follows a Japanese character in a `tcy` span (see the class
  /// doc). Longer runs (`!!!`) stay as they are: three glyphs do not fit one
  /// em box. Latin context (`Hello!`) is never touched.
  static String typesetCueText(String text) {
    final StringBuffer out = StringBuffer();
    final List<int> runes = text.runes.toList();
    int i = 0;
    while (i < runes.length) {
      if (!_isBang(runes[i])) {
        out.write(_esc(String.fromCharCode(runes[i])));
        i++;
        continue;
      }
      int j = i;
      while (j < runes.length && _isBang(runes[j])) {
        j++;
      }
      final String run = String.fromCharCodes(runes.sublist(i, j));
      final bool afterJapanese = i > 0 && _isJapanese(runes[i - 1]);
      out.write(
        afterJapanese && j - i <= 2 ? '<span class="tcy">$run</span>' : run,
      );
      i = j;
    }
    return out.toString();
  }

  static bool _isBang(int c) => c == 0x21 || c == 0x3F;

  /// Kana, ー, CJK ideographs, CJK punctuation / brackets, full-width forms.
  static bool _isJapanese(int c) =>
      (c >= 0x3000 && c <= 0x30FF) ||
      (c >= 0x31F0 && c <= 0x31FF) ||
      (c >= 0x3400 && c <= 0x4DBF) ||
      (c >= 0x4E00 && c <= 0x9FFF) ||
      (c >= 0xF900 && c <= 0xFAFF) ||
      (c >= 0xFF01 && c <= 0xFF9F);
}

/// One cue span of a body generated by [CuesToEpub], read back out of a chapter
/// document ([readGeneratedBodyCueSpans]).
final class GeneratedBodyCueSpan {
  const GeneratedBodyCueSpan({
    required this.cueId,
    required this.startMs,
    required this.text,
  });

  /// `data-cue-id` (the `AudioCue.sentenceIndex` the body was generated from).
  final int cueId;

  /// `data-start` in milliseconds (the cue's start inside its audio file).
  final int startMs;

  /// The cue text as written by the subtitle (markup and XML escapes undone).
  final String text;

  @override
  String toString() => 'GeneratedBodyCueSpan($cueId, $startMs, $text)';
}

/// The cue spans of one chapter document generated by [CuesToEpub], in document
/// order (the inverse of `_chapterXhtml`; lives next to the generator so the
/// markup is written and read in one file). A chapter that is not a generated
/// body yields an empty list.
List<GeneratedBodyCueSpan> readGeneratedBodyCueSpans(String xhtml) =>
    <GeneratedBodyCueSpan>[
      for (final RegExpMatch m in _cueSpanPattern.allMatches(xhtml))
        GeneratedBodyCueSpan(
          cueId: int.parse(m.group(1)!),
          startMs: (double.parse(m.group(2)!) * 1000).round(),
          text: _unescapeXml(m.group(3)!.replaceAll(_tagPattern, '')),
        ),
    ];

/// `<span data-cue-id="N" data-start="X" data-end="Y">text</span>` ended where
/// the generator ends it: a newline, then the next cue span or the paragraph
/// close. The text may hold `tcy` spans and raw newlines (multi-line
/// subtitles), but never a literal `<` (escaped), so that end is unambiguous.
final RegExp _cueSpanPattern = RegExp(
  '<span ${CuesToEpub.cueIdAttribute}="(\\d+)" data-start="([0-9.]+)"'
  ' data-end="[0-9.]+">(.*?)</span>\\n(?=[ \\t]*(?:<span '
  '${CuesToEpub.cueIdAttribute}=|</p>))',
  dotAll: true,
);

final RegExp _tagPattern = RegExp('<[^>]*>');

/// Undoes [EpubBuilder.escXml] (`&amp;` last so `&amp;lt;` stays `&lt;`).
String _unescapeXml(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

/// The cue → chapter mapping of a body generated by [CuesToEpub], read back out
/// of its chapter documents (the inverse of the generator; the body is the
/// only record of which chapters a book was generated with).
///
/// Index-aligned with the body's spine: [ranges] has one entry per chapter
/// document, null for a chapter without cue spans. A body with no cue spans at
/// all (a user's EPUB a subtitle book was matched into) gives an empty
/// [chapterOfCue].
final class GeneratedBodyCueChapters {
  GeneratedBodyCueChapters._(this.chapterOfCue, this.ranges);

  /// No mapping (body unreadable / not generated).
  GeneratedBodyCueChapters.empty()
    : chapterOfCue = const <int, int>{},
      ranges = const <(int, int)?>[];

  /// Builds the mapping from the chapter documents in spine order; a null
  /// entry is a chapter that could not be read.
  factory GeneratedBodyCueChapters.fromChapterXhtmls(List<String?> xhtmls) {
    final Map<int, int> chapterOf = <int, int>{};
    final List<(int, int)?> ranges = <(int, int)?>[];
    for (int chapter = 0; chapter < xhtmls.length; chapter++) {
      final String? xhtml = xhtmls[chapter];
      int? first;
      int? last;
      if (xhtml != null) {
        for (final RegExpMatch m in _cueIdPattern.allMatches(xhtml)) {
          final int id = int.parse(m.group(1)!);
          chapterOf.putIfAbsent(id, () => chapter);
          if (first == null || id < first) first = id;
          if (last == null || id > last) last = id;
        }
      }
      ranges.add(first == null || last == null ? null : (first, last));
    }
    if (chapterOf.isEmpty) return GeneratedBodyCueChapters.empty();
    return GeneratedBodyCueChapters._(
      Map<int, int>.unmodifiable(chapterOf),
      List<(int, int)?>.unmodifiable(ranges),
    );
  }

  /// Reads the chapter documents at [paths] (spine order; null / unreadable =
  /// a chapter without cues). Synchronous file IO: run it off the UI isolate.
  static GeneratedBodyCueChapters readChapterFiles(List<String?> paths) =>
      GeneratedBodyCueChapters.fromChapterXhtmls(<String?>[
        for (final String? path in paths) _readOrNull(path),
      ]);

  static String? _readOrNull(String? path) {
    if (path == null) return null;
    try {
      return File(path).readAsStringSync();
    } on FileSystemException {
      return null;
    }
  }

  static final RegExp _cueIdPattern = RegExp(
    '${CuesToEpub.cueIdAttribute}="(\\d+)"',
  );

  /// `AudioCue.sentenceIndex` → chapter index (spine order).
  final Map<int, int> chapterOfCue;

  /// Per chapter: (first, last) `sentenceIndex` it carries; null = no cues.
  final List<(int first, int last)?> ranges;
}
