import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/scratch_root.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/scratch_root_sweep.dart';

/// 启动清扫（D5）：已死进程的会话整个回收，旧版本留在共享临时目录里的固定名残留删掉，
/// 别的东西一概不动。会话判活 / 残留判定的细节在 fushi_core
/// `scratch_root_test.dart`；这里钉的是两半合在一起、在后台 isolate 里跑的那一次。
void main() {
  late Directory tmp;
  late Directory scratch;
  late Directory legacy;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('scratch_sweep_test_');
    scratch = Directory(p.join(tmp.path, kScratchRootDirectoryName))
      ..createSync();
    legacy = Directory(p.join(tmp.path, 'shared_temp'))..createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String path) => File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(<int>[1, 2, 3]);

  test('回收已死会话 + 删旧残留；在用的会话、登记区域、别人的东西原样', () async {
    final String sessions = p.join(scratch.path, kScratchSessionsDirectoryName);
    write(p.join(sessions, 'p999999971', 'manga_copy', 'vol.cbz'));
    write(p.join(sessions, 'p999999971.lock'));
    write(p.join(sessions, kUnclaimedScratchSessionName, 'x'));
    // 专属临时根下登记的固定名缓存是现役的。
    write(p.join(scratch.path, 'fushi_word_audio', 'a.mp3'));
    // 旧版本直接建在共享临时目录里的：目录、文件各一个，加一个退役名。
    write(p.join(legacy.path, 'fushi_word_audio', 'a.mp3'));
    write(p.join(legacy.path, 'fushi_source_scan', 's1', 'f'));
    write(p.join(legacy.path, 'someone_else', 'f'));

    final ScratchRootSweepResult result = await sweepScratchRoot(
      scratchRoot: scratch,
      legacyRoots: <Directory>[legacy],
      legacyNames: legacySharedTempEntryNames(),
    );

    expect(result.failed, isEmpty);
    expect(
      result.deleted.map((String path) => p.basename(path)).toSet(),
      <String>{'p999999971', 'fushi_word_audio', 'fushi_source_scan'},
    );
    expect(Directory(p.join(sessions, 'p999999971')).existsSync(), isFalse);
    expect(File(p.join(sessions, 'p999999971.lock')).existsSync(), isFalse);
    expect(
      File(p.join(sessions, kUnclaimedScratchSessionName, 'x')).existsSync(),
      isTrue,
    );
    expect(
      File(p.join(scratch.path, 'fushi_word_audio', 'a.mp3')).existsSync(),
      isTrue,
    );
    expect(
      Directory(p.join(legacy.path, 'fushi_word_audio')).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(legacy.path, 'fushi_source_scan')).existsSync(),
      isFalse,
    );
    expect(File(p.join(legacy.path, 'someone_else', 'f')).existsSync(), isTrue);
  });

  test('退役名与登记表里的名字都在清扫清单里', () {
    final Set<String> names = legacySharedTempEntryNames();
    expect(names, containsAll(kRetiredSharedTempNames));
    expect(names, contains('fushi_word_audio'));
  });
}
