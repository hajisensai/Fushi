import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('scratch_root_test_'));
  tearDown(() {
    debugScratchRootOverride = null;
    tmp.deleteSync(recursive: true);
  });

  group('专属临时根相对系统临时目录的位置', () {
    test('桌面是独占子目录；Linux 上带用户名（/tmp 多用户共享）', () {
      expect(
        scratchRootDirectoryNameFor(
          isDesktop: true,
          isLinux: false,
          environment: const <String, String>{'USER': 'alice'},
        ),
        kScratchRootDirectoryName,
      );
      expect(
        scratchRootDirectoryNameFor(
          isDesktop: true,
          isLinux: true,
          environment: const <String, String>{'USER': 'alice'},
        ),
        '$kScratchRootDirectoryName-alice',
      );
      expect(
        scratchRootDirectoryNameFor(
          isDesktop: true,
          isLinux: true,
          environment: const <String, String>{'LOGNAME': 'a/b c'},
        ),
        '$kScratchRootDirectoryName-a_b_c',
        reason: '用户名里的路径分隔符 / 空白不能进目录名',
      );
      expect(
        scratchRootDirectoryNameFor(
          isDesktop: true,
          isLinux: true,
          environment: const <String, String>{},
        ),
        kScratchRootDirectoryName,
      );
    });

    test('移动端就是系统临时目录本身（已经在沙盒里、由系统托管）', () {
      expect(
        scratchRootDirectoryNameFor(
          isDesktop: false,
          isLinux: false,
          environment: const <String, String>{'USER': 'alice'},
        ),
        isNull,
      );
    });
  });

  test('scratchRootDirectory 保证存在，被清掉之后再取会重建', () {
    debugScratchRootOverride = Directory(p.join(tmp.path, 'scratch'));
    final Directory root = scratchRootDirectory();
    expect(root.existsSync(), isTrue);
    root.deleteSync(recursive: true);
    expect(scratchRootDirectory().existsSync(), isTrue);
  });

  test('一次性工作目录建在专属临时根下', () async {
    debugScratchRootOverride = Directory(p.join(tmp.path, 'scratch'));
    final Directory a = await createScratchTemp('job_');
    final Directory b = createScratchTempSync('job_');
    for (final Directory d in <Directory>[a, b]) {
      expect(p.isWithin(p.join(tmp.path, 'scratch'), d.path), isTrue);
      expect(p.basename(d.path), startsWith('job_'));
      expect(d.existsSync(), isTrue);
    }
    expect(a.path, isNot(b.path));
  });

  test('没有覆盖、没有测试根时，本机（桌面）的专属临时根是系统临时目录的子目录', () {
    if (fushiTestRootPath() != null) return;
    final Directory root = scratchRootDirectory();
    expect(p.isWithin(Directory.systemTemp.path, root.path), isTrue);
    expect(p.basename(root.path), startsWith(kScratchRootDirectoryName));
  }, testOn: 'windows || linux || mac-os');

  group('旧共享临时目录里的残留', () {
    test('只认名字在清单里、且带 fushi / hibiki 字样的直接子目录', () {
      final Directory legacy = Directory(p.join(tmp.path, 'legacy'))
        ..createSync();
      final Directory scratch = Directory(
        p.join(legacy.path, kScratchRootDirectoryName),
      )..createSync();
      for (final String name in <String>[
        'fushi_word_audio',
        'hibiki_old',
        'import_staging',
        'fushi_unlisted',
      ]) {
        Directory(p.join(legacy.path, name)).createSync();
      }
      File(p.join(legacy.path, 'fushi_a_file'))
        ..createSync()
        ..writeAsStringSync('x');
      // 专属临时根里的同名目录是现役的。
      Directory(p.join(scratch.path, 'fushi_word_audio')).createSync();

      final List<Directory> found = legacySharedTempLeftovers(
        legacyRoots: <Directory>[legacy, legacy],
        names: <String>[
          'fushi_word_audio',
          'hibiki_old',
          'import_staging',
          'fushi_a_file',
          'fushi_missing',
          kScratchRootDirectoryName,
        ],
        scratchRoot: scratch,
      );
      expect(
        <String>{for (final Directory d in found) p.basename(d.path)},
        <String>{'fushi_word_audio', 'hibiki_old'},
      );
      expect(found.length, 2, reason: '同一个根给两遍不重复列');
      expect(
        found.every((Directory d) => p.equals(d.parent.path, legacy.path)),
        isTrue,
      );
    });

    test('专属临时根就是那个目录时（移动端 / 测试根）什么都不算残留', () {
      Directory(p.join(tmp.path, 'fushi_word_audio')).createSync();
      expect(
        legacySharedTempLeftovers(
          legacyRoots: <Directory>[tmp],
          names: <String>['fushi_word_audio'],
          scratchRoot: tmp,
        ),
        isEmpty,
      );
    });
  });
}
