/// 删除用户本机原件的共用原语：删的范围、以及**删除失败必须逐条回传**。
///
/// 失败回传是这条链路里最要紧的契约：最常见的真实失败是「这个文件正在播放」，
/// Windows 上句柄被占用 `File.delete()` 直接 errno 32。以前这类失败只走
/// `debugPrint`（release 里被剥掉）、返回值被调用方全部丢弃，用户看到「删除成功」，
/// 回头发现盘上一个文件没少。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi-core-del-');
  });
  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('clearReadOnly：只读文件（光盘拷来的）删得掉；默认不动属性、如实报失败', () async {
    Future<File> readOnly(String name) async {
      final File f = File(p.join(tmp.path, name))..writeAsStringSync('x');
      await Process.run('attrib', <String>['+R', f.path]);
      return f;
    }

    final File kept = await readOnly('kept.m2ts');
    final File gone = await readOnly('gone.m2ts');
    final LocalFileDeleteReport refused = await deleteLocalFiles(<String>[
      kept.path,
    ]);
    expect(refused.failures.single.path, kept.path);
    expect(kept.existsSync(), isTrue);

    final LocalFileDeleteReport report = await deleteLocalFiles(<String>[
      gone.path,
    ], clearReadOnly: true);
    expect(report.failures, isEmpty);
    expect(report.removed, <String>[gone.path]);
    expect(gone.existsSync(), isFalse);

    // 句柄占着删不掉：只读属性放回去。
    final RandomAccessFile holder = kept.openSync();
    final LocalFileDeleteReport held = await deleteLocalFiles(<String>[
      kept.path,
    ], clearReadOnly: true);
    holder.closeSync();
    expect(held.failures, hasLength(1));
    final ProcessResult attributes = await Process.run('attrib', <String>[
      kept.path,
    ]);
    expect('${attributes.stdout}'.split(kept.path).first, contains('R'));
    await Process.run('attrib', <String>['-R', kept.path]);
  }, skip: Platform.isWindows ? false : '只读属性挡删除是 Windows 的行为');

  test('删文件、跳目录、跳不存在的路径', () async {
    final File a = File(p.join(tmp.path, 'a.mp3'))..writeAsStringSync('a');
    final Directory d = Directory(p.join(tmp.path, 'dir'))..createSync();
    final String missing = p.join(tmp.path, 'nope.mp3');

    final LocalFileDeleteReport report = await deleteLocalFiles(<String>[
      a.path,
      d.path,
      missing,
    ]);

    expect(report.removed, <String>[a.path]);
    expect(report.failures, isEmpty, reason: '本来就不存在的路径不是失败');
    expect(a.existsSync(), isFalse);
    expect(d.existsSync(), isTrue, reason: '目录绝不删，更不递归删');
  });

  test('文件被占用（Windows 句柄）→ 记进 failures，不抛、不中断后续', () async {
    final File held = File(p.join(tmp.path, 'held.mp3'))
      ..writeAsStringSync('held');
    final File other = File(p.join(tmp.path, 'other.mp3'))
      ..writeAsStringSync('other');
    // 真正握住句柄：Windows 上这会让 delete 抛 errno 32，正是用户「正在播放这一
    // 本」时的形态。
    final RandomAccessFile handle = await held.open(mode: FileMode.append);
    try {
      final LocalFileDeleteReport report = await deleteLocalFiles(<String>[
        held.path,
        other.path,
      ]);
      expect(
        report.failures.map((LocalFileDeleteFailure f) => f.path),
        <String>[held.path],
      );
      expect(report.failures.single.error, isNotNull);
      expect(held.existsSync(), isTrue);
      expect(report.removed, <String>[other.path], reason: '一个文件失败不能翻转其它文件的结果');
      expect(other.existsSync(), isFalse);
    } finally {
      await handle.close();
    }
  }, skip: !Platform.isWindows ? 'POSIX 允许删除仍被打开的文件' : null);

  test('merge 把两次删除的结果并起来（一条记录可能挂两份原件）', () {
    const LocalFileDeleteReport a = LocalFileDeleteReport(
      removed: <String>['/a'],
    );
    const LocalFileDeleteReport b = LocalFileDeleteReport(
      removed: <String>['/b'],
      failures: <LocalFileDeleteFailure>[LocalFileDeleteFailure('/c', 'boom')],
    );
    final LocalFileDeleteReport merged = a.merge(b);
    expect(merged.removed, <String>['/a', '/b']);
    expect(merged.failures, hasLength(1));
    expect(const LocalFileDeleteReport().isEmpty, isTrue);
  });

  group('platformPathKey', () {
    test('绝对化 + 规范化：相对路径按 cwd 展开、冗余段消掉', () {
      expect(platformPathKey('a/../b.mkv'), platformPathKey('b.mkv'));
      expect(p.isAbsolute(platformPathKey('b.mkv')), isTrue);
    });

    test('Windows 折大小写，大小写敏感平台不折', () {
      final String lower = platformPathKey(p.join(tmp.path, 'case.mkv'));
      final String upper = platformPathKey(p.join(tmp.path, 'CASE.mkv'));
      if (Platform.isWindows) {
        expect(lower, upper);
        expect(isSamePathIdentity(r'D:\a\b.mkv', r'd:\A\B.MKV'), isTrue);
      } else {
        expect(lower, isNot(upper));
      }
    });
  });

  group('resolveRealPathIdentity', () {
    test('符号链接指向同一文件或目录时解析到相同的真实物理键', () async {
      final File target = File(p.join(tmp.path, 'real.mkv'))
        ..writeAsStringSync('x');
      final Directory realDir = Directory(p.join(tmp.path, 'real_disc'))
        ..createSync();
      final Link fileLink = Link(p.join(tmp.path, 'link.mkv'))
        ..createSync(target.path);
      final Link dirLink = Link(p.join(tmp.path, 'link_disc'))
        ..createSync(realDir.path);

      final ResolvedPathIdentity realFileId = await resolveRealPathIdentity(
        target.path,
      );
      final ResolvedPathIdentity linkFileId = await resolveRealPathIdentity(
        fileLink.path,
      );
      expect(realFileId.kind, PathIdentityKind.resolved);
      expect(linkFileId, realFileId);

      final ResolvedPathIdentity realDirId = await resolveRealPathIdentity(
        realDir.path,
      );
      final ResolvedPathIdentity linkDirId = await resolveRealPathIdentity(
        dirLink.path,
      );
      expect(realDirId.kind, PathIdentityKind.resolved);
      expect(linkDirId, realDirId);
    });

    test('父目录存在但目标本身不存在时返回 missing', () async {
      final ResolvedPathIdentity id = await resolveRealPathIdentity(
        p.join(tmp.path, 'already-deleted.mkv'),
      );
      expect(id.kind, PathIdentityKind.missing);
      expect(id.key, isNull);
    });

    test('父目录也不在：Windows 本地固定盘上往上找得到就是 missing，POSIX 保守', () async {
      final ResolvedPathIdentity id = await resolveRealPathIdentity(
        p.join(tmp.path, 'no_such_dir', 'deeper', 'file.mkv'),
      );
      expect(
        id.kind,
        Platform.isWindows
            ? PathIdentityKind.missing
            : PathIdentityKind.unresolvable,
      );
      expect(id.key, isNull);
    });

    test('整个盘符 / 网络共享不在、祖先是断开的目录链接：unresolvable', () async {
      final Directory target = Directory(p.join(tmp.path, 'volume'))
        ..createSync();
      final Link mount = Link(p.join(tmp.path, 'mount'))
        ..createSync(target.path);
      target.deleteSync();
      for (final String bad in <String>[
        p.join(mount.path, 'a.mkv'),
        p.join(mount.path, 'dir', 'a.mkv'),
        if (Platform.isWindows) ...<String>[
          '${_freeDriveLetter()}:\\Movies\\a.mkv',
          r'\\localhost\fushi-no-such-share\Movies\a.mkv',
        ],
      ]) {
        final ResolvedPathIdentity id = await resolveRealPathIdentity(bad);
        expect(id.kind, PathIdentityKind.unresolvable, reason: bad);
      }
    });

    test('断链、空串与相对路径返回 unresolvable', () async {
      final Link broken = Link(p.join(tmp.path, 'broken.mkv'))
        ..createSync(p.join(tmp.path, 'gone.mkv'));
      for (final String bad in <String>[broken.path, '', 'relative/path.mkv']) {
        final ResolvedPathIdentity id = await resolveRealPathIdentity(bad);
        expect(id.kind, PathIdentityKind.unresolvable, reason: bad);
        expect(id.key, isNull);
      }
    });
  });
}

String _freeDriveLetter() => 'ZYXWVUTSRQPONMLKJIHG'
    .split('')
    .firstWhere((String letter) => !Directory('$letter:\\').existsSync());
