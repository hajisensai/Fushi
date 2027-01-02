/// A slow test file split into parts that can run on different machines.
///
/// The tests stay in the file they were in, in a function that takes an enum
/// saying which of them; its `main` is the first part. Every other part is a
/// file beside it that imports it and calls that function with another value:
///
/// ```dart
/// import 'x_test.dart' show XPart, xTests;
/// void main() => xTests(XPart.second);
/// ```
///
/// test/tools/suite_parts_guard_test.dart checks that no part is left out.
library;

final RegExp _ownerImport = RegExp(
  r'''^import\s+['"]((?:[\w.]+/)*[\w.]+_test\.dart)['"]''',
  multiLine: true,
);

/// What [source], a test file, imports of other test files, relative to it: the
/// one whose tests it runs part of, if it is a part.
List<String> suiteOwnersIn(String source) => <String>[
  for (final RegExpMatch m in _ownerImport.allMatches(source)) m[1]!,
];

/// The text of the suite at [path] with that of the one it is a part of: what it
/// starts is written there.
String suiteSourceWithOwner(String path, String Function(String path) read) {
  final String source = read(path);
  final String dir = path.substring(0, path.lastIndexOf('/') + 1);
  return <String>[
    source,
    for (final String owner in suiteOwnersIn(source)) read('$dir$owner'),
  ].join('\n');
}

/// A suite of more than this is split, or its tests made faster. The slowest
/// file of a shard is the least the shard can take, on however many machines.
const int kSuiteSplitMs = 90000;

final RegExp _testSite = RegExp(
  r'^\s*(?:(?:return|=>|\}\) =>) )?(?:test|testWidgets)\(',
  multiLine: true,
);

/// Of [timings], the suites that take over [kSuiteSplitMs] and have more than
/// one test to put elsewhere, with their time. [read] is null for what is no
/// longer there. One test alone cannot be split: only what it does can change.
Map<String, int> suitesToSplit(
  Map<String, int> timings,
  String? Function(String path) read,
) => <String, int>{
  for (final MapEntry<String, int> e in timings.entries)
    if (e.value > kSuiteSplitMs)
      if (read(e.key) case final String source
          when _testSite.allMatches(source).length > 1 ||
              suiteOwnersIn(source).isNotEmpty)
        e.key: e.value,
};
