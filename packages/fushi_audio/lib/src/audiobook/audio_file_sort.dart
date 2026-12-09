import 'package:fushi_compute/fushi_compute.dart'
    show fullwidthAsciiToHalfwidth;

/// Splits into number / non-number runs. `unicode: true` makes `\d` match any
/// Unicode decimal digit (full-width `０-９` included), so full-width numbered
/// Japanese audiobook chapters land in numeric runs instead of code-unit order.
final RegExp _chunkPattern = RegExp(r'(\d+|\D+)', unicode: true);

/// Maps full-width digits `０-９` (U+FF10..U+FF19) to ASCII `0-9` so
/// `int.tryParse` can read them and zero-padding differences collapse. Only
/// the digit range is folded (the rest of the name keeps its width so
/// non-numeric runs still compare as written); the code-point shift itself is
/// the shared [fullwidthAsciiToHalfwidth].
String _normalizeDigits(String value) {
  final StringBuffer buffer = StringBuffer();
  for (final int unit in value.runes) {
    buffer.writeCharCode(
      unit >= 0xFF10 && unit <= 0xFF19 ? fullwidthAsciiToHalfwidth(unit) : unit,
    );
  }
  return buffer.toString();
}

/// Returns the file-name portion, stripping any `/` or `\` directory prefix.
/// Platform-independent (does not rely on `package:path` host style) so
/// Windows-style and POSIX-style paths both reduce to their last segment.
String _baseName(String value) {
  int cut = -1;
  for (int i = 0; i < value.length; i++) {
    final int unit = value.codeUnitAt(i);
    if (unit == 0x2F || unit == 0x5C) cut = i;
  }
  return cut < 0 ? value : value.substring(cut + 1);
}

/// Where a set of audio files handed to [orderAudiobookFiles] comes from; it
/// decides whether the directories in their paths mean anything.
enum AudioIntakeLayout {
  /// Files the user picked or dropped one by one. Their directories carry no
  /// order (mobile pickers hand back cache copies, a multi-select may span
  /// unrelated folders), so the set is ordered by file name.
  selection,

  /// Files taken from one folder tree: a download job's files, an extracted
  /// archive, a scanned library folder. A disc layout (`CD1/01.mp3`,
  /// `CD1/02.mp3`, `CD2/01.mp3`) is part of the order: directory first (each
  /// path segment in natural order, loose files of a parent before its
  /// sub-folders), then file name. Ordering such a tree by name alone would
  /// interleave the discs (`CD1/01`, `CD2/01`, `CD1/02`, ...).
  folderTree,
}

/// The play order the app gives a set of audio files it is about to take in
/// (picked, dropped, found next to a book, expanded from a folder, handed over
/// by a download): natural order by [compareAudioFilePath], directory first
/// for a [AudioIntakeLayout.folderTree].
///
/// This is the only place that turns an unordered selection into an order.
/// Position `i` of the result becomes `AudioCue.audioFileIndex == i` once the
/// list is stored, so every intake path and every "this is the order the files
/// will play in" preview goes through here, never through its own `sort`.
/// A list that is already stored on a book is authoritative and must NOT be
/// passed back through this (it would silently re-order an existing book).
///
/// Returns a new growable list; [paths] is not modified.
List<String> orderAudiobookFiles(
  Iterable<String> paths, {
  AudioIntakeLayout layout = AudioIntakeLayout.selection,
}) => List<String>.of(paths)
  ..sort(switch (layout) {
    AudioIntakeLayout.selection => compareAudioFilePath,
    AudioIntakeLayout.folderTree => _compareInFolderTree,
  });

/// [AudioIntakeLayout.folderTree] order: the directory segments compared one by
/// one in natural order (a shorter directory, i.e. the parent, first), then
/// [compareAudioFilePath] within one directory.
int _compareInFolderTree(String a, String b) {
  final List<String> aDirs = _dirSegments(a);
  final List<String> bDirs = _dirSegments(b);
  final int n = aDirs.length < bDirs.length ? aDirs.length : bDirs.length;
  for (int i = 0; i < n; i++) {
    final int c = _compareNormalized(aDirs[i], bDirs[i]);
    if (c != 0) return c;
  }
  final int byDepth = aDirs.length.compareTo(bDirs.length);
  return byDepth != 0 ? byDepth : compareAudioFilePath(a, b);
}

List<String> _dirSegments(String path) {
  final List<String> segments = path.replaceAll(r'\', '/').split('/');
  return segments.sublist(0, segments.length - 1);
}

/// The order to store a relocated set of audio files in, for a book whose
/// stored list is [registered] (BUG-5843).
///
/// Relocating means "the same files moved", so every file keeps its position:
/// a picked file whose base name (case-insensitive) matches registered slot
/// `i` goes to slot `i`. Same-named registered slots (for example `CD1/01.mp3`
/// and `CD2/01.mp3`) take same-named picked files in [orderAudiobookFiles]
/// order. Slots no picked file matches by name take the remaining picked files
/// in name order. A stored list is never re-sorted by name, so a book whose
/// order was not name order keeps it through a relocation.
///
/// When [registered] is empty or the counts differ there are no positions to
/// keep and the result is [orderAudiobookFiles] of [picked]; callers refuse or
/// ask before writing a different count.
///
/// Depends only on the set of [picked] paths, so running it on its own output
/// returns the same list (a preview and the write agree).
List<String> alignRelocatedAudioPaths({
  required List<String> registered,
  required List<String> picked,
}) {
  final List<String> byNameOrder = orderAudiobookFiles(picked);
  if (registered.isEmpty || registered.length != picked.length) {
    return byNameOrder;
  }
  final Map<String, List<String>> pickedByName = <String, List<String>>{};
  for (final String path in byNameOrder) {
    (pickedByName[_relocateKey(path)] ??= <String>[]).add(path);
  }
  final List<String?> slots = List<String?>.filled(registered.length, null);
  final List<int> unmatched = <int>[];
  for (int i = 0; i < registered.length; i++) {
    final List<String>? sameName = pickedByName[_relocateKey(registered[i])];
    if (sameName != null && sameName.isNotEmpty) {
      slots[i] = sameName.removeAt(0);
    } else {
      unmatched.add(i);
    }
  }
  final List<String> leftovers = orderAudiobookFiles(<String>[
    for (final List<String> rest in pickedByName.values) ...rest,
  ]);
  for (int k = 0; k < unmatched.length; k++) {
    slots[unmatched[k]] = leftovers[k];
  }
  return <String>[for (final String? path in slots) path!];
}

String _relocateKey(String path) => _baseName(path).toLowerCase();

/// Natural-sort comparator for audiobook file paths. Compares by file name
/// first (so directory prefixes from multi-select across folders don't reorder
/// files), then falls back to the full path for ties.
///
/// Intake code orders files with [orderAudiobookFiles], not with this directly.
int compareAudioFilePath(String a, String b) {
  final int byName = _compareNormalized(_baseName(a), _baseName(b));
  if (byName != 0) return byName;
  return _compareNormalized(a, b);
}

int _compareNormalized(String a, String b) {
  final List<String> ac = _chunks(_normalizeDigits(a));
  final List<String> bc = _chunks(_normalizeDigits(b));
  final int len = ac.length < bc.length ? ac.length : bc.length;
  for (int i = 0; i < len; i++) {
    final int? an = int.tryParse(ac[i]);
    final int? bn = int.tryParse(bc[i]);
    if (an != null && bn != null) {
      if (an != bn) return an.compareTo(bn);
      continue;
    }
    final int cmp = ac[i].compareTo(bc[i]);
    if (cmp != 0) return cmp;
  }
  return ac.length.compareTo(bc.length);
}

List<String> _chunks(String value) =>
    _chunkPattern.allMatches(value).map((m) => m[0]!).toList();
