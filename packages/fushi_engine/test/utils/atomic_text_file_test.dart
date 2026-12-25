// tests-for-changes: packages/fushi_engine/lib/ocr/**
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// 目录里残留的临时文件（任何以 `.tmp` 结尾的）。
List<String> _leftoverTemporaries(Directory dir) => <String>[
  for (final FileSystemEntity entry in dir.listSync(recursive: true))
    if (entry is File && entry.path.endsWith('.tmp')) p.basename(entry.path),
];

/// rename 失败、随后连删都删不掉的临时文件（Windows 上杀软 / 索引器正拿着刚
/// 写完的文件时就是这样）。不碰磁盘。
class _StubbornTemporary implements File {
  _StubbornTemporary(this.path);

  @override
  final String path;

  bool deleteAttempted = false;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async => this;

  @override
  Future<File> rename(String newPath) async => throw FileSystemException(
    'rename denied',
    path,
    const OSError('Access is denied', 5),
  );

  @override
  bool existsSync() => true;

  @override
  void deleteSync({bool recursive = false}) {
    deleteAttempted = true;
    throw FileSystemException('delete denied', path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory temporary;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('atomic_text_file_');
  });

  tearDown(() {
    if (temporary.existsSync()) temporary.deleteSync(recursive: true);
  });

  test('目标不存在时建好父目录并写入，不留 .tmp', () async {
    final File target = File(p.join(temporary.path, 'a', 'b', 'out.json'));
    await writeTextFileAtomically(target, '{"v":1}');
    expect(target.readAsStringSync(), '{"v":1}');
    expect(_leftoverTemporaries(temporary), isEmpty);
  });

  test('目标已存在时 rename 直接覆盖', () async {
    final File target = File(p.join(temporary.path, 'out.json'))
      ..writeAsStringSync('old');
    await writeTextFileAtomically(target, 'new');
    expect(target.readAsStringSync(), 'new');
    expect(_leftoverTemporaries(temporary), isEmpty);
  });

  group('BUG-4801：临时文件每次写入一个唯一名', () {
    test('同一目标连着取两次、别的 isolate 再取一次：名字互不相同，都在目标旁边', () async {
      final File target = File(p.join(temporary.path, 'page.json'));
      final String first = temporaryFileForAtomicWrite(target).path;
      final String second = temporaryFileForAtomicWrite(target).path;
      // 序号是顶层变量，每个 isolate 各从 0 数起：跨 isolate 不重名靠的是标签。
      final String targetPath = target.path;
      final List<String> other = await runIsolateWithRoots<List<String>>(
        () => <String>[
          temporaryFileForAtomicWrite(File(targetPath)).path,
          temporaryFileForAtomicWrite(File(targetPath)).path,
        ],
      );
      final List<String> all = <String>[first, second, ...other];
      expect(all.toSet(), hasLength(all.length), reason: '$all');
      for (final String path in all) {
        expect(p.dirname(path), temporary.path, reason: '同目录才能原子 rename');
        expect(path, endsWith('.tmp'));
        expect(path, isNot('${target.path}.tmp'), reason: '不是 per-target 固定名');
      }
    });

    // 确定性地摆出「旧写者写到一半、新写者整个写完」的交错：固定名下新写者会
    // 截断旧写者的临时文件再把它 rename 走，旧写者接着往一个不存在的文件名写、
    // 或把半截内容 rename 成目标。
    test('一个写者写到一半时另一个写者整个写完：互不相扰，各自落下完整内容', () async {
      final File target = File(p.join(temporary.path, 'page.json'));
      final File slowTemporary = temporaryFileForAtomicWrite(target);
      final RandomAccessFile slow = slowTemporary.openSync(mode: FileMode.write)
        ..writeStringSync('{"writer":"old","half":');

      await writeTextFileAtomically(target, '{"writer":"new"}');
      expect(target.readAsStringSync(), '{"writer":"new"}');
      expect(slowTemporary.existsSync(), isTrue, reason: '新写者不能把旧写者的临时文件带走');

      slow
        ..writeStringSync('true}')
        ..closeSync();
      expect(
        slowTemporary.readAsStringSync(),
        '{"writer":"old","half":true}',
        reason: '新写者不能截断 / 覆盖旧写者的临时文件',
      );
      slowTemporary.renameSync(target.path);
      expect(target.readAsStringSync(), '{"writer":"old","half":true}');
      expect(_leftoverTemporaries(temporary), isEmpty);
    });

    test('写入失败：原错误照抛，本次的临时文件不留在盘上', () async {
      // 目标位置是个目录：写临时文件成功，rename 覆盖失败。
      final Directory blocked = Directory(p.join(temporary.path, 'page.json'))
        ..createSync();
      await expectLater(
        writeTextFileAtomically(File(blocked.path), 'x'),
        throwsA(isA<FileSystemException>()),
      );
      expect(_leftoverTemporaries(temporary), isEmpty);
    });

    test('rename 失败后临时文件也删不掉：抛出去的仍是 rename 的错误', () async {
      final File target = File(p.join(temporary.path, 'page.json'));
      final List<_StubbornTemporary> created = <_StubbornTemporary>[];
      await IOOverrides.runZoned(
        () => expectLater(
          writeTextFileAtomically(target, 'x'),
          throwsA(
            isA<FileSystemException>().having(
              (FileSystemException e) => e.message,
              'message',
              // Windows 上替换不经 File.rename（POSIX 语义的改名，BUG-5651）：
              // 替身没落盘，打开它改名就失败；要的是那次改名的错误，不是清理的。
              Platform.isWindows
                  ? startsWith('Cannot rename file to')
                  : 'rename denied',
            ),
          ),
        ),
        // 只替换临时文件：Windows 上替换目标前还要打开锁文件，那个得是真文件。
        createFile: (String path) {
          if (!path.endsWith('.tmp')) {
            return Zone.root.run(() => File(path));
          }
          final _StubbornTemporary file = _StubbornTemporary(path);
          created.add(file);
          return file;
        },
      );
      expect(created.single.deleteAttempted, isTrue, reason: '清理要试，只是不能顶掉原错误');
    });
  });

  // 原生改名是同步调用，网络盘上会阻塞很久：异步入口只许在后台 isolate 里调，不卡
  // 调用方的事件循环（BUG-5651 返修）；同步版只给本来就在后台 isolate 里同步干活的调用方（BUG-6481）。
  test('Windows 的原生改名只在后台 isolate 里调；同步版只有本来就同步跑在后台的代码能用', () {
    final String source = File(
      'lib/utils/misc/atomic_text_file.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    const String callee = 'renameReplacingWithPosixSemantics(';
    final int syncStart = source.indexOf('void replaceFileAtomicallySync(');
    expect(syncStart, isNonNegative);
    final int syncEnd = source.indexOf('\n}\n', syncStart);
    final List<int> calls = <int>[
      for (final Match m in callee.allMatches(source)) m.start,
    ];
    final List<int> offIsolate = <int>[
      for (final int call in calls)
        if (call < syncStart || call > syncEnd) call,
    ];
    expect(calls, hasLength(2));
    expect(offIsolate, hasLength(1));
    final int run = source.lastIndexOf(
      'runIsolateWithRoots<bool>(',
      offIsolate.single,
    );
    expect(run, isNonNegative);
    expect(source.substring(run, offIsolate.single), isNot(contains(';')));

    final List<String> users = <String>[
      for (final String root in <String>['lib', '../../fushi/lib'])
        for (final File f in Directory(
          root,
        ).listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart') &&
              f.readAsStringSync().contains('replaceFileAtomicallySync('))
            p.basename(f.path),
    ]..sort();
    expect(users, <String>[
      'atomic_text_file.dart',
      // 本来就在后台 isolate 里同步算插图表，替换在缓存目录自己的排他锁里做（BUG-6866）。
      'epub_image_index_cache.dart',
      'native_zip.dart',
      'restore.part.dart',
    ], reason: '同步版会卡住所在 isolate：别处用 replaceFileAtomically');
  });

  // Windows 上同一目标的替换靠锁文件上的一个字节互斥（BUG-4801）：这个字节得在
  // 各 isolate / 各进程里算出同一个，不同目标各算各的。
  test('替换锁的字节偏移：同一目标处处相同（含另一个 isolate），不同目标不同', () async {
    final String path = p.join(temporary.path, 'page.json');
    final int here = replaceLockOffsetForTarget(File(path));
    expect(replaceLockOffsetForTarget(File(path)), here);
    expect(
      await runIsolateWithRoots<int>(
        () => replaceLockOffsetForTarget(File(path)),
      ),
      here,
    );
    expect(
      replaceLockOffsetForTarget(
        File(p.join(temporary.path, '.', 'page.json')),
      ),
      here,
      reason: '同一文件的不同写法落在同一个字节上',
    );
    expect(
      replaceLockOffsetForTarget(File(p.join(temporary.path, 'other.json'))),
      isNot(here),
    );
    expect(here, inInclusiveRange(0, 0xffffffff));
  });

  // 行为断言测不到「崩溃时刻目标是否存在」，只能钉源码：先 delete 再 rename 会
  // 开出一个目标完全不存在的窗口。漫画 OCR 的逐页缓存与整卷中间产物都走这个
  // helper，不得各自再手写一份。
  test('源码守卫：helper 与它的调用方都不先 delete 再 rename', () {
    final String helper = File(
      'lib/utils/misc/atomic_text_file.dart',
    ).readAsStringSync();
    expect(helper, isNot(contains('.delete(')));
    expect(helper, isNot(contains('target.deleteSync(')));
    // 临时文件名只能来自 temporaryFileForAtomicWrite（BUG-4801）。
    expect(helper, isNot(contains(r"${target.path}.tmp'")));

    // 漫画 OCR 落盘的文本（逐页缓存、整卷中间产物、大模型裁图缓存、模型指纹记忆化）都经
    // helper 写：这几个写者点名必须调用它。
    // 整卷产物先编成字节，走字节版。
    for (final (String writer, String call) in <(String, String)>[
      ('lib/ocr/manga_ocr_page_cache_store.dart', 'writeTextFileAtomically('),
      ('lib/ocr/manga_ocr_volume_runner.dart', 'writeBytesAtomically('),
      ('lib/ocr/manga_ai_ocr_refiner.dart', 'writeTextFileAtomically('),
      ('lib/ocr/manga_ocr_model_fingerprint.dart', 'writeTextFileAtomically('),
    ]) {
      expect(File(writer).readAsStringSync(), contains(call), reason: writer);
    }
    // 整个 OCR 目录里不许再手写临时文件名（`<目标>.tmp` 之类）：固定名会让并发写者互相
    // 截断（BUG-4801），手写的 rename 也绕过 Windows 上的替换互斥与 POSIX 语义（BUG-5651）。
    for (final File f in Directory(
      'lib/ocr',
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final String source = f.readAsStringSync();
      expect(source, isNot(contains(".tmp'")), reason: f.path);
      expect(source, isNot(contains('.tmp"')), reason: f.path);
    }
  });
}
