/// What each suite of a test batch looked at on the file system, recorded by
/// the operating system's own calls (suite_reads.c, switched on by
/// suite_reads.sh): the half of a suite's inputs its imports do not show.
///
/// A batch's records come back inside its event stream as one
/// `{"type":"fushiReads","data":"<base64 of gzip>"}` line (worker_run.sh on a
/// node, [SuiteReadsRecorder] here), as its coverage does. Where nothing can
/// be recorded there is no such line and nothing of the batch is remembered.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The event type a batch's records come under.
const String kSuiteReadsEvent = 'fushiReads';

/// Where the recorder's entry sits in a checkout.
const String kSuiteReadsScript = 'fushi/tool/test_flow/suite_reads.sh';

/// How a path was looked at (suite_reads.c lists them).
enum SuiteLook {
  /// Opened: its content counts.
  read('R'),

  /// Asked about without being opened: size and times, so its content.
  asked('A'),

  /// A directory asked about: that it is there.
  directory('S'),

  /// Asked about and not there.
  missing('N'),

  /// A directory listed: the names in it.
  listed('D'),

  /// A directory moved elsewhere: everything in it.
  whole('M'),

  /// Made by the suite: nothing was there before.
  made('W'),

  /// Seen there before the suite made something at that path or above it
  /// (suite_reads.sh `collect` tells by the order of the log): what it saw
  /// first was not its own.
  found('F');

  const SuiteLook(this.code);
  final String code;

  static SuiteLook? of(String code) {
    for (final SuiteLook l in values) {
      if (l.code == code) return l;
    }
    return null;
  }
}

/// One process tree's record.
class SuiteReads {
  SuiteReads();

  /// The suites it is of, as absolute paths where they ran; empty for a `dart test`, which
  /// runs every suite of its batch in one process.
  final Set<String> suites = <String>{};

  /// By kind of look, the paths, relative to the checkout (`.` for itself).
  final Map<SuiteLook, Set<String>> looks = <SuiteLook, Set<String>>{};

  /// The arguments of every git that worked on the checkout.
  final Set<String> git = <String>{};

  /// What could not be followed: with one of these the record is not whole.
  final Set<String> lost = <String>{};

  /// Captured bundle manifest files from the checkout where the batch ran:
  /// `<package>/AssetManifest.bin` or `<package>/FontManifest.json` -> raw
  /// bytes (null when absent, unreadable, or conflicting across records).
  final Map<String, Uint8List?> bundleFiles = <String, Uint8List?>{};

  Set<String> of(SuiteLook look) => looks[look] ?? const <String>{};

  void addAll(SuiteReads o) {
    suites.addAll(o.suites);
    for (final MapEntry<String, Uint8List?> e in o.bundleFiles.entries) {
      if (!bundleFiles.containsKey(e.key)) {
        bundleFiles[e.key] = e.value;
      } else if (!_sameBytes(bundleFiles[e.key], e.value)) {
        bundleFiles[e.key] = null;
      }
    }
    for (final MapEntry<SuiteLook, Set<String>> e in o.looks.entries) {
      (looks[e.key] ??= <String>{}).addAll(e.value);
    }
    git.addAll(o.git);
    lost.addAll(o.lost);
  }
}

bool _sameBytes(Uint8List? a, Uint8List? b) {
  if (a == null || b == null) return false;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// [lines] without the record lines, and what those carried. A record line
/// that cannot be read carries nothing: its suites are then of no record.
({List<String> lines, List<SuiteReads> reads}) splitSuiteReads(
  List<String> lines,
) {
  final List<String> rest = <String>[];
  final List<SuiteReads> reads = <SuiteReads>[];
  for (final String line in lines) {
    if (!line.startsWith('{"type":"$kSuiteReadsEvent"')) {
      rest.add(line);
      continue;
    }
    try {
      final Object? data = (jsonDecode(line) as Map<String, Object?>)['data'];
      reads.addAll(
        parseSuiteReads(utf8.decode(gzip.decode(base64.decode('$data')))),
      );
    } on Object {
      // Cut off on the way.
    }
  }
  return (lines: rest, reads: reads);
}

/// The logs of suite_reads.sh `collect`'s text.
List<SuiteReads> parseSuiteReads(String text) {
  final Map<int, String> paths = <int, String>{};
  final Map<String, Uint8List?> bundles = <String, Uint8List?>{};
  final List<SuiteReads> out = <SuiteReads>[];
  for (final String line in const LineSplitter().convert(text)) {
    final int tab = line.indexOf('\t');
    if (tab < 0) throw FormatException('no such record line: $line');
    final String op = line.substring(0, tab);
    final String rest = line.substring(tab + 1);
    switch (op) {
      case 'P':
        final int at = rest.indexOf('\t');
        paths[int.parse(rest.substring(0, at))] = rest.substring(at + 1);
      case 'B':
        final int first = rest.indexOf('\t');
        final int second = first < 0 ? -1 : rest.indexOf('\t', first + 1);
        if (first < 0 || second < 0) {
          throw FormatException('bad bundle line: $line');
        }
        final String key =
            '${rest.substring(0, first)}/${rest.substring(first + 1, second)}';
        final String encoded = rest.substring(second + 1);
        if (encoded == '-') {
          bundles[key] = null;
        } else {
          try {
            bundles[key] = Uint8List.fromList(base64.decode(encoded));
          } on FormatException {
            bundles[key] = null;
          }
        }
      case 'L':
        out.add(SuiteReads());
      case 'T':
        out.last.suites.add(Uri.parse(rest).path);
      case 'G':
        out.last.git.add(rest);
      case '!':
        out.last.lost.add(rest);
      default:
        final SuiteLook? look = SuiteLook.of(op);
        if (look == null) throw FormatException('no such look: $op');
        final Set<String> into = out.last.looks[look] ??= <String>{};
        for (final String range in rest.trim().split(' ')) {
          final List<String> ends = range.split('-');
          final int from = int.parse(ends.first);
          final int to = int.parse(ends.last);
          for (int i = from; i <= to; i++) {
            into.add(paths[i]!);
          }
        }
    }
  }
  if (bundles.isNotEmpty) {
    for (final SuiteReads r in out) {
      r.bundleFiles.addAll(bundles);
    }
  }
  return out;
}

/// Records one batch's processes on this machine.
class SuiteReadsRecorder {
  SuiteReadsRecorder._(
    this._dir,
    this._root,
    this.environment, {
    required bool dart,
  }) : _dart = dart;

  /// How often the batch's runner was started so far ([started]).
  int _runs = 0;

  final Directory _dir;
  final String _root;
  final bool _dart;

  /// What the batch's processes have to be started with.
  final Map<String, String> environment;

  /// A recorder for a batch in the checkout [root] run by `dart test`
  /// ([dart]) or `flutter test`, or null where there can be none.
  static Future<SuiteReadsRecorder?> begin(
    String root, {
    required bool dart,
  }) async {
    if (!Platform.isLinux || !File('$root/$kSuiteReadsScript').existsSync()) {
      return null;
    }
    final Directory dir = Directory.systemTemp.createTempSync('suite_reads_');
    try {
      final ProcessResult r = await Process.run('bash', <String>[
        '$root/$kSuiteReadsScript',
        'begin',
        dir.path,
        root,
        dart ? 'dart' : 'flutter',
      ]);
      final Map<String, String> env = <String, String>{
        for (final String l in const LineSplitter().convert('${r.stdout}'))
          if (l.contains('='))
            l.substring(0, l.indexOf('=')): l.substring(l.indexOf('=') + 1),
      };
      if (r.exitCode == 0 && env.isNotEmpty) {
        return SuiteReadsRecorder._(dir, root, env, dart: dart);
      }
    } on ProcessException {
      // No bash: nothing is recorded.
    }
    dir.deleteSync(recursive: true);
    return null;
  }

  /// The runner was started once more. Each `dart test` leaves one record, of
  /// whatever suites it was given: one that is missing shows in the number only.
  void started() => _runs++;

  /// What was recorded, as event-stream lines; the recorder is done with.
  Future<List<String>> finish() async {
    try {
      final ProcessResult r = await Process.run('bash', <String>[
        '$_root/$kSuiteReadsScript',
        'collect',
        _dir.path,
        _root,
        if (_dart) '$_runs',
      ]);
      return r.exitCode == 0
          ? const LineSplitter().convert('${r.stdout}')
          : const <String>[];
    } on ProcessException {
      return const <String>[];
    } finally {
      try {
        _dir.deleteSync(recursive: true);
      } on FileSystemException {
        // The temp directory's own cleaner has it.
      }
    }
  }
}
