// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

/// 偏好 `view_mode`（冻结名）的键、缺省值与编解码只在 [ReaderViewMode] 写一次：阅读器
/// 设置与阅读器 source 的回退读写都经 readPreference / writePreference。
void main() {
  test(
    'reads the frozen stored names and defaults unknown values to paged',
    () {
      final Map<String, String> prefs = <String, String>{};
      String read(String key, String defaultValue) =>
          prefs[key] ?? defaultValue;
      expect(ReaderViewMode.readPreference(read), ReaderViewMode.paginated);
      for (final ReaderViewMode mode in ReaderViewMode.values) {
        prefs['view_mode'] = mode.storedName;
        expect(ReaderViewMode.readPreference(read), mode);
      }
      prefs['view_mode'] = 'scroll';
      expect(ReaderViewMode.readPreference(read), ReaderViewMode.paginated);
    },
  );

  test('writes the frozen stored name under the frozen key', () async {
    final Map<String, String> prefs = <String, String>{};
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      await ReaderViewMode.writePreference(mode, (String key, String value) {
        prefs[key] = value;
        return Future<void>.value();
      });
      expect(prefs, <String, String>{'view_mode': mode.storedName});
    }
    expect(
      ReaderViewMode.values.map((ReaderViewMode m) => m.storedName).toList(),
      <String>['paginated', 'continuous', 'vn'],
    );
  });

  test('lib/ spells the view_mode preference key only in ReaderViewMode', () {
    final List<String> offenders = <String>[];
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String rel = e.path.replaceAll('\\', '/');
      if (rel == 'lib/src/reader/reader_view_mode.dart') continue;
      if (e.readAsStringSync().contains("'view_mode'")) offenders.add(rel);
    }
    expect(offenders, isEmpty);
  });
}
