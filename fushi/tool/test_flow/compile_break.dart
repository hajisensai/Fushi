/// Whether code that several suites share does not compile.
///
/// A batch is compiled once for all its suites (ci/patches/flutter-sdk 0006).
/// When that fails flutter compiles every suite on its own, so that one broken
/// test file does not take the others with it. With the fault in `lib/` or in a
/// package each of them compiles the whole app for a minute and fails at the same line:
/// 2027-01-01 a run of 470 suites spent 46 minutes on sixteen machines, 389
/// machine minutes, to say one line 318 times.
///
/// So the first suite that fails at a line of the app or of a package ends the
/// job: it cannot become green. That is about when the batch's one compile for
/// all fails, and no compile of its own before the batches go out could say it
/// sooner. A file under `test/` may be one suite's own helper: two have to fail
/// there.
// tests-for-changes: fushi/test/tools/compile_break_test.dart
library;

import 'dart:convert';

/// A place that does not compile, and the suites it was found by.
class CompileBreak {
  const CompileBreak(this.place, this.message, this.suites);

  /// `<path>:<line>:<column>` as the compiler names it.
  final String place;

  /// What the compiler says of it.
  final String message;
  final List<String> suites;

  @override
  String toString() => '$place: Error: $message';
}

/// Follows the reporter streams of a job's batches, mixed as they come.
class CompileBreakWatch {
  CompileBreakWatch({this.suitesNeeded = 2});

  /// Of a file under `test/`.
  final int suitesNeeded;

  static final RegExp _tests = RegExp(r'(^|/)(test|integration_test)/');

  final Map<String, Set<String>> _suitesAt = <String, Set<String>>{};

  static final RegExp _suite = RegExp(
    r'Compilation failed for testPath=(.+?\.dart): ',
  );
  static final RegExp _error = RegExp(
    r'^(?:.*?: )?(\S+\.dart:\d+:\d+): Error: (.*)$',
    multiLine: true,
  );

  /// Feeds one line; the break once it is proven, and with every later line
  /// that says it again.
  CompileBreak? addLine(String line) {
    if (!line.startsWith('{') || !line.contains('Compilation failed for ')) {
      return null;
    }
    final Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      return null;
    }
    if (event is! Map<String, Object?> || event['type'] != 'error') return null;
    final String said = '${event['error']}';
    final String? suite = _suite.firstMatch(said)?[1];
    if (suite == null) return null;
    for (final RegExpMatch m in _error.allMatches(said)) {
      final String place = m[1]!;
      if (_same(suite, place.replaceFirst(RegExp(r':\d+:\d+$'), ''))) continue;
      final Set<String> at = _suitesAt[place] ??= <String>{};
      at.add(suite);
      if (at.length >= suitesNeeded || !_tests.hasMatch(place)) {
        return CompileBreak(place, m[2]!.trim(), at.toList());
      }
    }
    return null;
  }

  /// Whether [file], relative to the package or absolute, is [suite].
  static bool _same(String suite, String file) {
    final String s = suite.replaceAll(r'\', '/');
    final String f = file.replaceAll(r'\', '/').replaceFirst('file://', '');
    return s == f || s.endsWith('/$f');
  }
}
