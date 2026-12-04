import 'package:path/path.dart' as p;

import '../audiobook/audiobook_model.dart';

/// One chapter marker embedded in an audio container (`.m4b` / `.m4a` chapter
/// atoms, Matroska chapters, ID3 `CHAP` frames…), in the file's own time.
final class AudioChapterMarker {
  const AudioChapterMarker({required this.startMs, this.title});

  /// Start of the chapter, milliseconds from the start of its file.
  final int startMs;

  /// Chapter title from the container; null / blank = untitled.
  final String? title;
}

/// What is known about one audio file of a subtitle book when the chapters of
/// its generated body are planned ([planCueChapters]). Index-aligned with the
/// book's audio files, i.e. with [AudioCue.audioFileIndex].
final class AudioFileChapterSource {
  const AudioFileChapterSource({
    required this.fileName,
    this.titleTag,
    this.durationMs,
    this.markers = const <AudioChapterMarker>[],
  });

  /// File name as stored (with extension); its stem titles a file-boundary
  /// chapter when the files carry no usable title tags. Empty = unknown
  /// (streamed tracks).
  final String fileName;

  /// The container's `title` tag; null when absent.
  final String? titleTag;

  /// Container duration; null when it could not be read. Used only to detect a
  /// timeline that was never split across the files (see [planCueChapters]).
  final int? durationMs;

  /// Embedded chapter markers, any order; empty when the file has none or the
  /// probe failed.
  final List<AudioChapterMarker> markers;

  /// A file whose properties are unknown (no probe ran, or it failed).
  const AudioFileChapterSource.unknown() : this(fileName: '');
}

/// One planned chapter of a generated subtitle-book body.
final class CueChapter {
  const CueChapter({required this.cues, this.title});

  /// The chapter's cues, in book order. Never empty, except for the single
  /// chapter of a book without cues.
  final List<AudioCue> cues;

  /// Heading / table-of-contents title; null = numbered ("Chapter N").
  final String? title;
}

/// Where the chapter boundaries of a plan came from (diagnostics, tests).
enum CueChapterPlanSource {
  /// Fixed-size buckets ([kMaxFallbackChapterCues] / [kMaxFallbackChapterMs]):
  /// a single audio file without chapter markers, no audio, or a timeline that
  /// does not fit the files.
  fallback,

  /// Audio-file boundaries and / or embedded chapter markers.
  audioStructure,
}

/// A planned chapter list plus where its boundaries came from.
final class CueChapterPlan {
  const CueChapterPlan({required this.chapters, required this.source});

  final List<CueChapter> chapters;
  final CueChapterPlanSource source;
}

/// Maximum cues per chapter when the audio gives no structure.
const int kMaxFallbackChapterCues = 500;

/// Maximum chapter span when the audio gives no structure (10 min).
const int kMaxFallbackChapterMs = 10 * 60 * 1000;

/// An authored chapter (marker or whole file) longer than this many cues is
/// cut into equal parts. 2000 subtitle lines is roughly 60k Japanese
/// characters: the upper end of a light-novel chapter, which the reader
/// renders as one XHTML document anyway. Below it, the author's boundary wins.
const int kMaxAuthoredChapterCues = 2000;

/// An authored chapter spanning more than this (2 h) is cut into equal parts:
/// a multi-hour file without markers (a long book split into two files) must
/// not become one giant document.
const int kMaxAuthoredChapterMs = 2 * 60 * 60 * 1000;

/// A file whose cues end more than this past its probed duration was not split
/// out of a single timeline; its structure cannot be trusted.
const int kChapterTimelineToleranceMs = 2000;

/// Plans the chapters of a body generated from [cues] (a subtitle-only book).
///
/// Boundaries, in priority:
/// 1. embedded chapter markers of the audio files (with their titles);
/// 2. audio-file boundaries when the cues span several files (titled by the
///    files' title tags when every file has a distinct one, else by the file
///    names);
/// 3. otherwise fixed-size buckets of at most [kMaxFallbackChapterCues] cues /
///    [kMaxFallbackChapterMs] — byte-for-byte the rule every subtitle book was
///    generated with before markers were read, so a single-file book without
///    markers gets the same body on every rebuild.
///
/// Inside (1) and (2) a chapter is only cut further when it exceeds
/// [kMaxAuthoredChapterCues] / [kMaxAuthoredChapterMs], into equal parts.
///
/// [audioFiles] is index-aligned with [AudioCue.audioFileIndex]; entries may be
/// [AudioFileChapterSource.unknown]. A cue belongs to the marker its midpoint
/// falls in. Markers that leave no cue produce no chapter (music-only intros).
///
/// The audio structure is ignored as a whole (fallback) when any file's cues
/// run past that file's probed duration: the subtitle is then one timeline that
/// was never split across the files, and its cue times do not mean file time.
CueChapterPlan planCueChapters(
  List<AudioCue> cues,
  List<AudioFileChapterSource> audioFiles,
) {
  CueChapterPlan fallback() => CueChapterPlan(
    chapters: <CueChapter>[
      for (final List<AudioCue> bucket in splitCuesIntoFallbackChapters(cues))
        CueChapter(cues: bucket),
    ],
    source: CueChapterPlanSource.fallback,
  );

  if (cues.isEmpty) return fallback();

  final Set<int> filesUsed = <int>{
    for (final AudioCue c in cues) c.audioFileIndex,
  };
  AudioFileChapterSource fileAt(int index) =>
      index >= 0 && index < audioFiles.length
      ? audioFiles[index]
      : const AudioFileChapterSource.unknown();

  for (final int file in filesUsed) {
    final int? duration = fileAt(file).durationMs;
    if (duration == null || duration <= 0) continue;
    final int lastEnd = cues
        .where((AudioCue c) => c.audioFileIndex == file)
        .fold<int>(0, (int m, AudioCue c) => c.endMs > m ? c.endMs : m);
    if (lastEnd > duration + kChapterTimelineToleranceMs) return fallback();
  }

  final Map<int, List<AudioChapterMarker>> markersByFile =
      <int, List<AudioChapterMarker>>{
        for (final int file in filesUsed) file: _usableMarkers(fileAt(file)),
      };
  final bool anyMarkers = markersByFile.values.any(
    (List<AudioChapterMarker> m) => m.length >= 2,
  );
  if (filesUsed.length < 2 && !anyMarkers) return fallback();

  final List<String?> fileTitles = _fileTitles(audioFiles);
  String? fileTitle(int file) =>
      file >= 0 && file < fileTitles.length ? fileTitles[file] : null;

  // Walk the cues in book order; a new segment starts whenever the file or the
  // marker (within the file) changes.
  final List<({String? title, List<AudioCue> cues})> segments =
      <({String? title, List<AudioCue> cues})>[];
  int? segmentFile;
  int? segmentMarker;
  for (final AudioCue cue in cues) {
    final int file = cue.audioFileIndex;
    final List<AudioChapterMarker> markers =
        markersByFile[file] ?? const <AudioChapterMarker>[];
    final int marker = markers.length >= 2
        ? _markerAt(markers, (cue.startMs + cue.endMs) ~/ 2)
        : -1;
    if (segments.isEmpty || file != segmentFile || marker != segmentMarker) {
      // An untitled marker stays numbered: titling every marker of a file
      // with the file name would repeat one title down the whole list.
      final String? title = marker >= 0
          ? _clean(markers[marker].title)
          : (markers.length == 1 ? _clean(markers.first.title) : null) ??
                (filesUsed.length >= 2 ? fileTitle(file) : null);
      segments.add((title: title, cues: <AudioCue>[]));
      segmentFile = file;
      segmentMarker = marker;
    }
    segments.last.cues.add(cue);
  }

  return CueChapterPlan(
    chapters: <CueChapter>[
      for (final ({String? title, List<AudioCue> cues}) s in segments)
        ..._cutAuthoredSegment(s.cues, s.title),
    ],
    source: CueChapterPlanSource.audioStructure,
  );
}

/// The fallback rule: buckets of at most [kMaxFallbackChapterCues] cues and
/// [kMaxFallbackChapterMs] of audio, whichever is reached first. An empty list
/// gives one empty chapter (a body needs at least one document).
List<List<AudioCue>> splitCuesIntoFallbackChapters(List<AudioCue> cues) {
  if (cues.isEmpty) return <List<AudioCue>>[<AudioCue>[]];

  final List<List<AudioCue>> chapters = <List<AudioCue>>[];
  List<AudioCue> current = <AudioCue>[];
  int chapterStartMs = cues.first.startMs;

  for (final AudioCue cue in cues) {
    final bool tooManyCues = current.length >= kMaxFallbackChapterCues;
    final bool tooLong = (cue.endMs - chapterStartMs) > kMaxFallbackChapterMs;

    if (current.isNotEmpty && (tooManyCues || tooLong)) {
      chapters.add(current);
      current = <AudioCue>[];
      chapterStartMs = cue.startMs;
    }
    current.add(cue);
  }
  if (current.isNotEmpty) chapters.add(current);
  return chapters;
}

/// Markers inside the file (start before its known duration), sorted, one per
/// start time.
List<AudioChapterMarker> _usableMarkers(AudioFileChapterSource file) {
  final int? duration = file.durationMs;
  final List<AudioChapterMarker> sorted =
      file.markers
          .where(
            (AudioChapterMarker m) =>
                m.startMs >= 0 &&
                (duration == null || duration <= 0 || m.startMs < duration),
          )
          .toList()
        ..sort(
          (AudioChapterMarker a, AudioChapterMarker b) =>
              a.startMs.compareTo(b.startMs),
        );
  final List<AudioChapterMarker> out = <AudioChapterMarker>[];
  for (final AudioChapterMarker m in sorted) {
    if (out.isEmpty || out.last.startMs != m.startMs) out.add(m);
  }
  return out;
}

/// Index of the last marker starting at or before [ms]; cues before the first
/// marker belong to it.
int _markerAt(List<AudioChapterMarker> markers, int ms) {
  int found = 0;
  for (int i = 0; i < markers.length; i++) {
    if (markers[i].startMs <= ms) {
      found = i;
    } else {
      break;
    }
  }
  return found;
}

/// Per-file titles: the title tags when every file has one and they are all
/// different (sets that repeat the book title on every file say nothing about
/// the file), else the file-name stems. Unknown files give null.
List<String?> _fileTitles(List<AudioFileChapterSource> files) {
  final List<String?> tags = <String?>[
    for (final AudioFileChapterSource f in files) _clean(f.titleTag),
  ];
  final bool tagsUsable =
      tags.isNotEmpty &&
      tags.every((String? t) => t != null) &&
      tags.toSet().length == tags.length;
  if (tagsUsable) return tags;
  return <String?>[
    for (final AudioFileChapterSource f in files)
      _clean(p.basenameWithoutExtension(f.fileName)),
  ];
}

String? _clean(String? s) {
  final String? t = s?.replaceAll(RegExp(r'\s+'), ' ').trim();
  return (t == null || t.isEmpty) ? null : t;
}

/// Cuts an authored segment into equal parts when it exceeds the authored caps;
/// parts after a titled segment are titled "Title (k)".
List<CueChapter> _cutAuthoredSegment(List<AudioCue> cues, String? title) {
  final int spanMs = cues.last.endMs - cues.first.startMs;
  final int byCount =
      (cues.length + kMaxAuthoredChapterCues - 1) ~/ kMaxAuthoredChapterCues;
  final int byTime = spanMs <= 0
      ? 1
      : (spanMs + kMaxAuthoredChapterMs - 1) ~/ kMaxAuthoredChapterMs;
  final int parts = byCount > byTime ? byCount : byTime;
  if (parts <= 1) return <CueChapter>[CueChapter(cues: cues, title: title)];
  final int count = parts > cues.length ? cues.length : parts;
  return <CueChapter>[
    for (int k = 0; k < count; k++)
      CueChapter(
        cues: cues.sublist(
          cues.length * k ~/ count,
          cues.length * (k + 1) ~/ count,
        ),
        title: title == null ? null : '$title (${k + 1})',
      ),
  ];
}
