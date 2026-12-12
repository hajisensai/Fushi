// A list of test paths handed over in a file (or stdin) instead of on the
// command line.
//
// Why: on Windows `dart` / `flutter` in Git Bash and PowerShell are the SDK's
// dart.bat / flutter.bat, and cmd.exe stops at 8191 characters per command
// line ("The command line is too long", before the tool even starts). The
// merge batch of `tests_for_changes.dart --scope-guards` is ~580 paths
// (~30 000 characters, 2026-12-06), so `dist_test.dart $(...)` could not run
// at all; split in halves it still could not. A list in a file has no such
// limit; what runs each batch below (sched_local_runner.dart, worker_run.sh)
// already splits its own command lines.

import 'dart:io';

/// Option naming the list: `--files-from=<file>`, or `--files-from=-` for
/// stdin.
const String kFilesFromOption = '--files-from=';

/// The paths of a list file: one per line, LF or CRLF; blank lines and lines
/// starting with `#` are skipped, surrounding whitespace trimmed, `\` turned
/// into `/`. [source] names the list in errors.
///
/// Throws [FormatException] for a line that starts with `-` (an option has no
/// place in a list of paths) and for a list without a single path -- an empty
/// list (a failed or mistyped producer) must not turn into "no paths given",
/// which runs the whole test/ directory.
List<String> parsePathList(String text, {required String source}) {
  final List<String> paths = <String>[];
  final List<String> lines = text.split('\n');
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i].trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('-')) {
      throw FormatException(
        '$source:${i + 1}: `$line` is an option, not a path; '
        'options go on the command line',
      );
    }
    paths.add(line.replaceAll(r'\', '/'));
  }
  if (paths.isEmpty) {
    throw FormatException(
      '$source lists no path (an empty list would run all of test/); '
      'check what produced it',
    );
  }
  return paths;
}

/// Reads the list `--files-from=` names: [value] is a file path, or `-` for
/// stdin. Throws [FormatException] when the file cannot be read or lists no
/// path (see [parsePathList]).
List<String> readPathListOption(
  String value, {
  String Function()? readStdin,
  String Function(String path)? readFile,
}) {
  if (value.isEmpty) {
    throw const FormatException(
      '--files-from= takes a file (one path per line) or - for stdin',
    );
  }
  if (value == '-') {
    return parsePathList(
      (readStdin ?? _readAllStdin)(),
      source: '--files-from=- (stdin)',
    );
  }
  final String text;
  try {
    text = (readFile ?? (String p) => File(p).readAsStringSync())(value);
  } on FileSystemException catch (e) {
    throw FormatException(
      '--files-from=$value: cannot read it (${e.osError?.message ?? e.message})',
    );
  }
  return parsePathList(text, source: '--files-from=$value');
}

String _readAllStdin() {
  final StringBuffer out = StringBuffer();
  String? line;
  while ((line = stdin.readLineSync()) != null) {
    out.writeln(line);
  }
  return out.toString();
}
