import 'dart:io';

import 'package:fushi/src/media/manga/mihon/mihon_sidecar_temp_dir.dart';
import 'package:fushi_core/scratch_root.dart'
    show ProcessDirectoryLock, tryLockProcessDirectory;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../helpers/source_guard.dart';

/// BUG-5046：桌面 Mihon sidecar 的 `java.io.tmpdir` 由宿主持有。修前 JVM 用系统临时
/// 目录：NanoHTTPD 每个请求体一个删不掉的 `NanoHTTPD-*` 文件、强杀后的
/// `mextensionserver*` 扩展 jar 目录，都永不回收（本机实测 5 周 504 个 / 40 MB）。
void main() {
  late Directory data;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('mihon-sidecar-tmp-');
  });
  tearDown(() async {
    if (data.existsSync()) await data.delete(recursive: true);
  });

  Directory root() => MihonSidecarTempDir.rootOf(data);

  /// [path] 这个目录此刻被锁着（试锁拿不到、目录又还在）；拿得到就随手放掉。
  bool lockedHere(String path) {
    final ProcessDirectoryLock? probe = tryLockProcessDirectory(path);
    if (probe != null) {
      probe.release();
      return false;
    }
    return Directory(path).existsSync();
  }

  test('每个 JVM 一个数据目录下的独占目录，锁着出现，释放后删干净', () async {
    final MihonSidecarTempDir tmp = await MihonSidecarTempDir.create(data);
    expect(p.isWithin(root().path, tmp.directory.path), isTrue);
    expect(tmp.directory.existsSync(), isTrue);
    expect(lockedHere(tmp.lockedPath), isTrue);
    // 交给 JVM 的是锁住目录里的工作子目录，它本身没人锁着（BUG-6007：Windows 上 JVM 在
    // 锁住的目录里直接改名 / 移入文件会撞锁句柄报共享冲突）。
    expect(p.dirname(tmp.directory.path), tmp.lockedPath);
    expect(lockedHere(tmp.directory.path), isFalse);
    // 没有锁文件、没有认领中的临时名：根下只有这一个目录。
    expect(root().listSync().map((FileSystemEntity e) => e.path), <String>[
      tmp.lockedPath,
    ]);
    File(
      p.join(tmp.directory.path, 'NanoHTTPD-1'),
    ).writeAsBytesSync(<int>[1, 2, 3]);
    Directory(
      p.join(tmp.directory.path, 'mextensionserver42'),
    ).createSync(recursive: true);

    await tmp.release();

    expect(root().listSync(), isEmpty);
  });

  test('持有者已不在的旧目录、认领中途留下的临时名、旧布局的锁文件在下一次起 JVM 时清掉', () async {
    final Directory stale = Directory(p.join(root().path, 'jvm-1-1-1'))
      ..createSync(recursive: true);
    File(p.join(stale.path, 'NanoHTTPD-9')).writeAsBytesSync(<int>[0]);
    File(p.join(root().path, 'jvm-1-1-1.lock')).writeAsStringSync('');
    final Directory claim = Directory(
      p.join(root().path, 'jvm-2-2-2.abc.claim'),
    )..createSync();
    File(p.join(claim.path, 'extension.jar')).writeAsBytesSync(<int>[0]);
    File(p.join(root().path, 'jvm-3-3-3.lock')).writeAsStringSync('');
    // 不是本类建的东西不碰。
    final File foreign = File(p.join(root().path, 'keep.txt'))
      ..writeAsStringSync('x');

    final MihonSidecarTempDir tmp = await MihonSidecarTempDir.create(data);
    addTearDown(tmp.release);

    expect(stale.existsSync(), isFalse);
    expect(File(p.join(root().path, 'jvm-1-1-1.lock')).existsSync(), isFalse);
    expect(claim.existsSync(), isFalse);
    expect(File(p.join(root().path, 'jvm-3-3-3.lock')).existsSync(), isFalse);
    expect(foreign.existsSync(), isTrue);
    expect(tmp.directory.existsSync(), isTrue);
  });

  test('本进程另一个还活着的 JVM 目录不会被清扫', () async {
    final MihonSidecarTempDir first = await MihonSidecarTempDir.create(data);
    final MihonSidecarTempDir second = await MihonSidecarTempDir.create(data);
    addTearDown(second.release);

    expect(first.directory.existsSync(), isTrue);
    expect(second.directory.existsSync(), isTrue);
    await first.release();
    expect(Directory(first.lockedPath).existsSync(), isFalse);
    expect(second.directory.existsSync(), isTrue);
  });

  test('别人锁着的目录不清扫，判据不看任何锁文件名（锁按打开的文件对象记，全平台）', () async {
    final Directory live = Directory(p.join(root().path, 'jvm-7-7-7'))
      ..createSync(recursive: true);
    File(p.join(live.path, 'NanoHTTPD-1')).writeAsBytesSync(<int>[1]);
    final ProcessDirectoryLock holder = tryLockProcessDirectory(live.path)!;
    try {
      await MihonSidecarTempDir.sweepStale(root());
      expect(live.existsSync(), isTrue);
      expect(File(p.join(live.path, 'NanoHTTPD-1')).existsSync(), isTrue);
    } finally {
      holder.release();
    }
    await MihonSidecarTempDir.sweepStale(root());
    expect(live.existsSync(), isFalse);
  });

  // 复审发现（同类）：以前「目录旁的锁文件不在 = 孤儿」，第三方删掉锁文件（POSIX unlink
  // 不受锁阻拦）后下一次清扫会删掉正在跑的 JVM 的目录。
  // 按平台拆成两条带 `testOn:` 的用例，不在用例体里判平台：dist_test 的排布器
  // （tool/test_flow/dist_plan.dart）见到用例体里的平台判断就把整个文件只排到那个平台上。
  test('第三方删活目录（Windows）：删不掉；清扫从不删还锁着的目录', () async {
    final MihonSidecarTempDir tmp = await MihonSidecarTempDir.create(data);
    addTearDown(tmp.release);
    File(p.join(tmp.directory.path, 'NanoHTTPD-1')).writeAsBytesSync(<int>[1]);
    final Directory locked = Directory(tmp.lockedPath);
    expect(
      () => locked.deleteSync(recursive: true),
      throwsA(isA<FileSystemException>()),
      reason: '锁着的目录不共享删除',
    );
    expect(locked.existsSync(), isTrue);
    await MihonSidecarTempDir.sweepStale(root());
    expect(locked.existsSync(), isTrue);
    expect(lockedHere(tmp.lockedPath), isTrue);
  }, testOn: 'windows');

  test('第三方删活目录（POSIX）：删掉的是目录本身，清扫没有可误删的东西', () async {
    final MihonSidecarTempDir tmp = await MihonSidecarTempDir.create(data);
    addTearDown(tmp.release);
    File(p.join(tmp.directory.path, 'NanoHTTPD-1')).writeAsBytesSync(<int>[1]);
    // 连同 JVM 的在途文件一起没了，不存在「只剩目录、锁没了」的中间态。
    Directory(tmp.lockedPath).deleteSync(recursive: true);
    expect(Directory(tmp.lockedPath).existsSync(), isFalse);
    await MihonSidecarTempDir.sweepStale(root());
    expect(root().listSync(), isEmpty);
  }, testOn: '!windows');

  test('桌面 runtime 把 JVM 临时目录交给 MihonSidecarTempDir，并在进程退出时释放', () {
    final String source = maskComments(
      File(
        'lib/src/media/manga/mihon/desktop_mihon_runtime.dart',
      ).readAsStringSync(),
    );
    // 临时目录建在这个 runtime 自己的数据目录下（构造时注入的那个字段）。
    expect(source, contains('final Directory runtimeDirectory;'));
    expect(
      source,
      matches(RegExp(r'MihonSidecarTempDir\.create\(\s*runtimeDirectory\b')),
    );
    expect(source, contains(r"'-Djava.io.tmpdir=${tempDir.directory.path}'"));
    // 释放挂在 JVM 进程的 exitCode 上：按调用结构判（`process.exitCode.then(...)`
    // 的实参里是 `=> tempDir.release()`），与换行 / 尾逗号 / 赋给哪个变量无关。
    const String exitHook = 'process.exitCode.then(';
    final List<EnclosingCall> exitHooks = <EnclosingCall>[
      for (final Match m in exitHook.allMatches(source))
        enclosingCall(source, m.start + exitHook.length),
    ];
    expect(
      exitHooks.any(
        (EnclosingCall call) =>
            call.name == 'process.exitCode.then' &&
            RegExp(
              r'^\(\s*\(int _\)\s*=>\s*tempDir\.release\(\)\s*,?\s*\)$',
            ).hasMatch(call.text.substring(call.name.length)),
      ),
      isTrue,
      reason: '临时目录必须在 JVM 进程退出（process.exitCode）后释放',
    );
  });
}
