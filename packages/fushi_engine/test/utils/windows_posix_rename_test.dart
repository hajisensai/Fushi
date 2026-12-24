// Windows 专属：`renameReplacingWithPosixSemantics` 的契约（BUG-5651）。经典替换
// （`File.rename` / `MoveFileEx`）在目标还有任何打开着的句柄时「拒绝访问」，连
// `existsSync` / `stat` 在内核里那一下短暂打开都算；POSIX 语义下带
// `FILE_SHARE_DELETE` 的句柄不再挡替换，不带的（`dart:io` 打开着读）照样挡；按文件
// ID 打开着的（杀软扫描，BUG-6407）也不挡。
@TestOn('windows')
library;

import 'dart:io';

import 'package:fushi_engine/platform/windows_posix_rename.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

import '../support/windows_file_opened_by_id.dart';

/// [directory] 里的全部文件名，排好序。
List<String> _names(Directory directory) => <String>[
  for (final FileSystemEntity entry in directory.listSync())
    p.basename(entry.path),
]..sort();

void main() {
  late Directory temporary;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('windows_posix_rename_');
  });

  tearDown(() {
    if (temporary.existsSync()) temporary.deleteSync(recursive: true);
  });

  test('替换已存在的目标：走的是 POSIX 语义（系统临时目录在 NTFS 上，不退回经典替换）', () {
    final File target = File(p.join(temporary.path, 'page.json'))
      ..writeAsStringSync('old');
    final File source = File(p.join(temporary.path, 'page.json.1.tmp'))
      ..writeAsStringSync('new');

    expect(renameReplacingWithPosixSemantics(source.path, target.path), isTrue);
    expect(target.readAsStringSync(), 'new');
    expect(source.existsSync(), isFalse);
  });

  test('目标不存在：直接改名过去', () {
    final File target = File(p.join(temporary.path, 'fresh.json'));
    final File source = File(p.join(temporary.path, 'fresh.json.1.tmp'))
      ..writeAsStringSync('new');

    expect(renameReplacingWithPosixSemantics(source.path, target.path), isTrue);
    expect(target.readAsStringSync(), 'new');
  });

  test('源不存在：抛 PathNotFoundException', () {
    expect(
      () => renameReplacingWithPosixSemantics(
        p.join(temporary.path, 'missing.tmp'),
        p.join(temporary.path, 'page.json'),
      ),
      throwsA(isA<PathNotFoundException>()),
    );
  });

  test('别的 isolate 循环 existsSync / statSync 目标时，替换全部成功', () async {
    final String targetPath = p.join(temporary.path, 'page.json');
    final String stopPath = p.join(temporary.path, 'stop');
    File(targetPath).writeAsStringSync('x' * 50000);
    final Future<int> prober = runIsolateWithRoots<int>(() {
      int probes = 0;
      while (!File(stopPath).existsSync()) {
        File(targetPath).existsSync();
        File(targetPath).statSync();
        probes += 1;
      }
      return probes;
    });

    try {
      // 经典替换在这种并发下约 5% 失败（BUG-5651 实测），1500 次里必然撞上。
      // 这里只测关闭源句柄后的替换与探测竞争。强制刷盘会把宿主磁盘延迟
      // 乘以 1500，且不增加重命名与目标句柄重叠的机会。
      final List<int> bytes = ('y' * 50000).codeUnits;
      for (int i = 0; i < 1500; i++) {
        final File source = File('$targetPath.$i.tmp')..writeAsBytesSync(bytes);
        expect(
          renameReplacingWithPosixSemantics(source.path, targetPath),
          isTrue,
        );
      }
    } finally {
      File(stopPath).writeAsStringSync('');
    }
    expect(await prober, greaterThan(0));
    expect(File(targetPath).readAsStringSync(), 'y' * 50000);
  });

  test(
    '目标被 dart:io 打开着读（不带 FILE_SHARE_DELETE）：抛 PathAccessException，源原样留着',
    () {
      final File target = File(p.join(temporary.path, 'page.json'))
        ..writeAsStringSync('old');
      final File source = File(p.join(temporary.path, 'page.json.1.tmp'))
        ..writeAsStringSync('new');
      final RandomAccessFile reader = target.openSync();
      try {
        expect(
          () => renameReplacingWithPosixSemantics(source.path, target.path),
          throwsA(isA<PathAccessException>()),
        );
      } finally {
        reader.closeSync();
      }
      expect(source.readAsStringSync(), 'new');
      expect(target.readAsStringSync(), 'old');
    },
  );

  // 杀软的内核驱动扫刚写完的文件时留着这样的句柄（BUG-6407）；这里由本进程确定地
  // 造出来，不靠撞。
  group('目标正被别人按文件 ID 打开着', () {
    test('替换照样成功：开着的人继续读旧内容，目录里不留多余的名字', () {
      final File target = File(p.join(temporary.path, 'page.json'))
        ..writeAsStringSync('old');
      final File source = File(p.join(temporary.path, 'page.json.1.tmp'))
        ..writeAsStringSync('new');
      final FileOpenedById holder = FileOpenedById(target.path);
      try {
        expect(
          renameReplacingWithPosixSemantics(source.path, target.path),
          isTrue,
        );
        expect(target.readAsStringSync(), 'new');
        expect(holder.readAsString(), 'old');
        expect(_names(temporary), <String>['page.json']);
      } finally {
        holder.close();
      }
      expect(_names(temporary), <String>['page.json']);
    });

    test('目标只读：照常抛 PathAccessException，源与目标原样，不留多余的名字', () {
      final File target = File(p.join(temporary.path, 'page.json'))
        ..writeAsStringSync('old');
      final File source = File(p.join(temporary.path, 'page.json.1.tmp'))
        ..writeAsStringSync('new');
      Process.runSync('attrib', <String>['+R', target.path]);
      final FileOpenedById holder = FileOpenedById(target.path);
      try {
        expect(
          () => renameReplacingWithPosixSemantics(source.path, target.path),
          throwsA(isA<PathAccessException>()),
        );
        expect(_names(temporary), <String>['page.json', 'page.json.1.tmp']);
        expect(target.readAsStringSync(), 'old');
      } finally {
        holder.close();
        Process.runSync('attrib', <String>['-R', target.path]);
      }
    });
  });

  test('替换失败的消息带上原始 NTSTATUS、失败的步骤和开着目标的进程', () {
    final File target = File(p.join(temporary.path, 'page.json'))
      ..writeAsStringSync('old');
    final File source = File(p.join(temporary.path, 'page.json.1.tmp'))
      ..writeAsStringSync('new');
    final RandomAccessFile reader = target.openSync();
    try {
      expect(
        () => renameReplacingWithPosixSemantics(source.path, target.path),
        throwsA(
          isA<PathAccessException>().having(
            (PathAccessException e) => e.osError!.message,
            'osError.message',
            allOf(
              contains('NtSetInformationFile returned 0xc0000043'),
              contains('target open by pids [$pid]'),
            ),
          ),
        ),
      );
    } finally {
      reader.closeSync();
    }
  });

  test('NT 路径超过 UNICODE_STRING 能装的长度：抛 FileSystemException，不截断', () {
    final String tooLong = p.join(temporary.path, 'a' * 33000);
    expect(
      () => renameReplacingWithPosixSemantics(
        tooLong,
        p.join(temporary.path, 'page.json'),
      ),
      throwsA(
        isA<FileSystemException>().having(
          (FileSystemException e) => e.message,
          'message',
          contains('path is too long'),
        ),
      ),
    );
  });

  test('超过 MAX_PATH 的路径也能替换', () {
    final Directory deep = Directory(
      p.join(temporary.path, 'a' * 100, 'b' * 100, 'c' * 100),
    )..createSync(recursive: true);
    final File target = File(p.join(deep.path, 'page.json'))
      ..writeAsStringSync('old');
    final File source = File(p.join(deep.path, 'page.json.1.tmp'))
      ..writeAsStringSync('new');

    expect(renameReplacingWithPosixSemantics(source.path, target.path), isTrue);
    expect(target.readAsStringSync(), 'new');
  });
}
