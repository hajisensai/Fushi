import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi/src/lookup/browser_extension_copy.dart';
import 'package:path/path.dart' as p;

/// BUG-6330：磁盘副本更新要么整份换新、要么原样保留。旧实现先整目录删掉再逐个写，
/// 失败或中断就留下半个扩展。
void main() {
  late Directory dest;

  setUp(() {
    final Directory root = Directory.systemTemp.createTempSync('fushi_ext_');
    addTearDown(() => root.deleteSync(recursive: true));
    dest = Directory(p.join(root.path, 'ext'));
  });

  void seed(Map<String, String> files) {
    for (final MapEntry<String, String> e in files.entries) {
      File(p.join(dest.path, e.key))
        ..createSync(recursive: true)
        ..writeAsStringSync(e.value);
    }
  }

  Map<String, String> snapshot() => <String, String>{
    for (final File f in dest.listSync(recursive: true).whereType<File>())
      p.posix.joinAll(p.split(p.relative(f.path, from: dest.path))): f
          .readAsStringSync(),
  };

  Future<void> install(Map<String, String> files) =>
      replaceBrowserExtensionCopy(dest, <String, List<int>>{
        for (final MapEntry<String, String> e in files.entries)
          e.key: utf8.encode(e.value),
      }, commitFile: 'defaults.js');

  const Map<String, String> next = <String, String>{
    'a.js': 'a2',
    'defaults.js': 'build2',
    'lib/new.js': 'n2',
    'z.js': 'z2',
  };

  test(
    'fresh install and update both end up exactly equal to the bundle',
    () async {
      await install(next);
      expect(snapshot(), next);

      dest.deleteSync(recursive: true);
      seed(<String, String>{
        'a.js': 'a1',
        'defaults.js': 'build1',
        'gone/old.js': 'o1',
        'z.js': 'z2',
      });
      await install(next);
      expect(snapshot(), next);
      expect(Directory(p.join(dest.path, 'gone')).existsSync(), isFalse);
      expect(browserExtensionCopyInterrupted(dest), isFalse);
    },
  );

  test(
    'a file that cannot be replaced leaves the old copy untouched',
    () async {
      seed(<String, String>{
        'a.js': 'a1',
        'defaults.js': 'build1',
        // z.js 的位置被一个非空目录占着：任何平台上文件都换不上去。
        'z.js/blocker': 'x',
      });
      final Map<String, String> before = snapshot();
      await expectLater(install(next), throwsA(isA<FileSystemException>()));
      expect(snapshot(), before, reason: '已换上的 a.js / lib/new.js 必须还原');
      expect(browserExtensionCopyInterrupted(dest), isFalse);
    },
  );

  test('a failed fresh install leaves no directory behind', () async {
    await expectLater(
      install(<String, String>{'a': '1', 'a/b.js': '2', 'defaults.js': 'b'}),
      throwsA(isA<FileSystemException>()),
    );
    expect(dest.existsSync(), isFalse);
  });

  test(
    'an interrupted update stays marked until a later one completes',
    () async {
      seed(<String, String>{
        'a.js': 'a2',
        'defaults.js': 'build1',
        'z.js/blocker': 'x',
        '$kBrowserExtensionStagingDirName/new/a.js': 'half',
      });
      expect(browserExtensionCopyInterrupted(dest), isTrue);
      await expectLater(install(next), throwsA(isA<FileSystemException>()));
      expect(
        browserExtensionCopyInterrupted(dest),
        isTrue,
        reason: '目录里仍是新旧混着的文件',
      );

      Directory(p.join(dest.path, 'z.js')).deleteSync(recursive: true);
      await install(next);
      expect(snapshot(), next);
      expect(browserExtensionCopyInterrupted(dest), isFalse);
    },
  );
}
