import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fushi_server/src/backup/server_restore_swap.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 还原时换数据目录的搬移记录：不管断在哪一步，收尾之后都与动手之前逐项相同；分不清是谁的东西
/// 一份都不删。
void main() {
  late Directory tmp;
  late String data;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_restore_swap_');
    data = p.join(tmp.path, 'data');
  });
  tearDown(() => tmp.delete(recursive: true));

  String at(String rel) => p.joinAll(<String>[data, ...rel.split('/')]);
  void write(String path, String text) => File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  /// 整棵树的样子：相对路径 → 内容 / 链接目标 / 目录。
  Map<String, String> tree(String root) => <String, String>{
    for (final FileSystemEntity e in Directory(
      root,
    ).listSync(recursive: true, followLinks: false))
      p.relative(e.path, from: root): switch (e) {
        Link() => 'link ${e.targetSync()}',
        File() => 'file ${e.readAsStringSync()}',
        _ => 'dir',
      },
  };

  void seed() {
    write(at('support/fushi.db'), 'old db');
    write(at('support/inbox/a.zip'), 'device copy');
    write(at('documents/books/b.txt'), 'book');
    write(at('documents/dict/d.bin'), 'old dict');
    write(at('state.json'), 'old state');
    final String outside = p.join(tmp.path, 'outside');
    write(p.join(outside, 'keep.txt'), 'not ours');
    Link(at('linked')).createSync(outside);
  }

  /// 与真还原同形的一串搬移：收件箱先搬进暂存、旧的挪走、新的换进来。
  List<(String, String)> plan(ServerRestoreSwap swap) {
    write(p.join(swap.stagedData, 'support', 'fushi.db'), 'new db');
    write(p.join(swap.stagedData, 'documents', 'dict', 'd.bin'), 'new dict');
    String staged(String rel) =>
        p.joinAll(<String>[swap.stagedData, ...rel.split('/')]);
    String previous(String rel) =>
        p.joinAll(<String>[swap.previousPath, ...rel.split('/')]);
    return <(String, String)>[
      (at('support/inbox'), staged('support/inbox')),
      (at('support'), previous('support')),
      (at('state.json'), previous('state.json')),
      (at('linked'), previous('linked')),
      (at('documents/dict'), previous('documents/dict')),
      (staged('documents/dict'), at('documents/dict')),
      (staged('support'), at('support')),
    ];
  }

  test('断在任意一步之后：收尾回到动手之前，链接指向的东西不动', () async {
    for (int stop = 0; stop <= 7; stop++) {
      seed();
      final Map<String, String> before = tree(tmp.path);
      final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
      for (final (String from, String to) in plan(swap).take(stop)) {
        await swap.move(from, to);
      }
      expect(await recoverInterruptedServerRestore(data), isTrue);
      expect(tree(tmp.path), before, reason: '断在第 $stop 步之后');
      expect(await recoverInterruptedServerRestore(data), isFalse);
      Directory(data).deleteSync(recursive: true);
    }
  });

  test('记录落了、搬移还没做 / 最后一行只写了一半：照样回到原样', () async {
    seed();
    final Map<String, String> before = tree(tmp.path);
    for (final String tail in <String>[
      '${jsonEncode(<String, String>{'from': '../documents', 'to': '../pre-restore/s1/documents'})}\n',
      '{"from":"../documents","to":"../pre-re',
    ]) {
      final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
      await swap.move(at('support'), p.join(swap.previousPath, 'support'));
      File(
        p.join(swap.stagingPath, 'journal.jsonl'),
      ).writeAsStringSync(tail, mode: FileMode.append);
      expect(await recoverInterruptedServerRestore(data), isTrue);
      expect(tree(tmp.path), before);
    }
  });

  test('已经提交：不撤回，只清暂存', () async {
    seed();
    final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
    for (final (String from, String to) in plan(swap)) {
      await swap.move(from, to);
    }
    swap.commit();
    expect(await recoverInterruptedServerRestore(data), isFalse);
    expect(File(at('support/fushi.db')).readAsStringSync(), 'new db');
    expect(File(at('support/inbox/a.zip')).readAsStringSync(), 'device copy');
    expect(
      File(at('pre-restore/s1/support/fushi.db')).readAsStringSync(),
      'old db',
    );
    expect(Directory(swap.stagingPath).existsSync(), isFalse);
  });

  /// 让 [other] 判为真的位置像在另一个卷上：两边之间改不了名。
  void otherVolume(bool Function(String path) other) {
    debugBeforeServerRestoreRename = (String from, String to) {
      if (other(from) != other(to)) {
        throw FileSystemException(
          'Rename failed',
          from,
          OSError('', Platform.isWindows ? 17 : 18),
        );
      }
    };
    addTearDown(() => debugBeforeServerRestoreRename = null);
  }

  /// 跨卷搬移（拷贝 → 移开原件 → 副本就位）与撤回它（副本作废 → 原件放回 → 删副本）断在各处留下的
  /// 样子。`part` / `trash` 是实现里的中间名；写到一半 / 删到一半用「只剩一半」表示。
  const String part = '.fushi-restore-part';
  const String trash = '.fushi-restore-trash';
  void half(String path) => write(p.join(path, 'half.txt'), 'partial');
  void whole(String path) {
    write(p.join(path, 'a.txt'), 'a');
    write(p.join(path, 'sub', 'b.txt'), 'b');
  }

  final Map<String, void Function(String from, String to)> cuts =
      <String, void Function(String from, String to)>{
        '还没开始': (String f, String t) => whole(f),
        '拷到一半': (String f, String t) {
          whole(f);
          half('$t$part');
        },
        '拷完、原件已移开': (String f, String t) {
          whole('$f$trash');
          whole('$t$part');
        },
        '副本就位': (String f, String t) {
          whole('$f$trash');
          whole(t);
        },
        '同卷搬完': (String f, String t) => whole(t),
        '撤回时副本已作废': (String f, String t) {
          whole('$f$trash');
          whole('$t$part');
        },
        '撤回完、副本删到一半': (String f, String t) {
          whole(f);
          half('$t$part');
        },
      };
  for (final MapEntry<String, void Function(String, String)> cut
      in cuts.entries) {
    test('跨卷搬移断在「${cut.key}」：收尾只剩原位那一份完整的', () async {
      final String from = at('documents/dict');
      whole(from);
      final Map<String, String> before = tree(data);
      final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
      final String to = p.join(swap.previousPath, 'documents', 'dict');
      await swap.move(from, to);
      Directory(to).deleteSync(recursive: true);
      cut.value(from, to);
      expect(await recoverInterruptedServerRestore(data), isTrue);
      expect(tree(data), before);
    });
  }

  test('跨卷搬移：内容、链接、权限、修改时间都带过去；原件留到提交之后才删', () async {
    final String from = at('documents/dict');
    whole(from);
    Link(p.join(from, 'l')).createSync('a.txt');
    if (!Platform.isWindows) {
      Process.runSync('chmod', <String>['600', p.join(from, 'a.txt')]);
    }
    final DateTime old = DateTime(2020, 5, 6, 7, 8, 10);
    File(p.join(from, 'a.txt')).setLastModifiedSync(old);
    final Map<String, String> before = tree(from);
    final int mode = File(p.join(from, 'a.txt')).statSync().mode;
    otherVolume((String path) => p.isWithin(at('documents'), path));

    final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
    final String to = p.join(swap.previousPath, 'documents', 'dict');
    await swap.move(from, to);
    expect(tree(to), before);
    expect(tree('$from$trash'), before);
    swap.commit();
    await swap.cleanUp();

    expect(tree(to), before);
    expect(File(p.join(to, 'a.txt')).statSync().mode, mode);
    expect(File(p.join(to, 'a.txt')).lastModifiedSync(), old);
    expect(Directory(p.dirname(from)).listSync(), isEmpty);
  });

  group('跨卷搬走的原件删不掉', () {
    /// 里面有一个不可写的子目录：改名改得了，删不掉。
    Future<(ServerRestoreSwap, String, String)> moved() async {
      final String from = at('documents/dict');
      whole(from);
      otherVolume((String path) => p.isWithin(at('documents'), path));
      final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
      final String to = p.join(swap.previousPath, 'documents', 'dict');
      Process.runSync('chmod', <String>['555', p.join(from, 'sub')]);
      addTearDown(() => Process.runSync('chmod', <String>['-R', 'u+w', data]));
      await swap.move(from, to);
      Process.runSync('chmod', <String>['755', p.join(to, 'sub')]);
      return (swap, from, to);
    }

    test('撤回照样走得完，原件一个不少', () async {
      final (ServerRestoreSwap swap, String from, _) = await moved();
      await swap.rollback();
      expect(File(p.join(from, 'a.txt')).readAsStringSync(), 'a');
      expect(File(p.join(from, 'sub', 'b.txt')).readAsStringSync(), 'b');
      expect(await recoverInterruptedServerRestore(data), isFalse);
    });

    test('提交之后：还原算成功，下一次还原也不受影响', () async {
      final (ServerRestoreSwap swap, _, String to) = await moved();
      swap.commit();
      await swap.cleanUp();
      expect(File(p.join(to, 'sub', 'b.txt')).readAsStringSync(), 'b');
      expect(await recoverInterruptedServerRestore(data), isFalse);
      await ServerRestoreSwap.begin(data, 's2').rollback();
    });
  }, testOn: '!windows');

  test('试挪挂载点：普通目录挪得回来，不留痕迹；试到一半被杀也放回去', () async {
    seed();
    final Map<String, String> before = tree(tmp.path);
    final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
    expect(await swap.isMountPoint(at('documents')), isFalse);
    expect(await swap.isMountPoint(at('documents/books')), isFalse);
    await swap.rollback();
    expect(tree(tmp.path), before);

    final ServerRestoreSwap cut = ServerRestoreSwap.begin(data, 's1');
    await cut.move(at('documents'), at('.fushi-restore-probe/documents'));
    expect(await recoverInterruptedServerRestore(data), isTrue);
    expect(tree(tmp.path), before);
  });

  test('中断之后原位又被别的程序建了东西：报错，两边都留着；移走之后接着收尾', () async {
    seed();
    final Map<String, String> before = tree(tmp.path);
    final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's1');
    await swap.move(at('support'), p.join(swap.previousPath, 'support'));
    write(at('support/fushi.db'), 'fresh db of another program');
    await expectLater(
      recoverInterruptedServerRestore(data),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      File(at('support/fushi.db')).readAsStringSync(),
      'fresh db of another program',
    );
    expect(
      File(at('pre-restore/s1/support/fushi.db')).readAsStringSync(),
      'old db',
    );
    Directory(at('support')).deleteSync(recursive: true);
    expect(await recoverInterruptedServerRestore(data), isTrue);
    expect(tree(tmp.path), before);
  });

  test('暂存位置上是别人的目录：不删、不收尾，开始时拒绝；空目录照用', () async {
    write(at('restore-staging/mine.txt'), 'user file');
    expect(await recoverInterruptedServerRestore(data), isFalse);
    expect(
      () => ServerRestoreSwap.begin(data, 's1'),
      throwsA(isA<FileSystemException>()),
    );
    expect(File(at('restore-staging/mine.txt')).existsSync(), isTrue);
    File(at('restore-staging/mine.txt')).deleteSync();
    await ServerRestoreSwap.begin(data, 's1').rollback();
    expect(Directory(at('restore-staging')).existsSync(), isFalse);
  });

  test('有记录却认不出（更新版本写的）：报错，不当成没事', () async {
    write(at('restore-staging/journal.jsonl'), '{"format":"fushi_v9"}\n{}\n');
    await expectLater(
      recoverInterruptedServerRestore(data),
      throwsA(isA<FileSystemException>()),
    );
    expect(File(at('restore-staging/journal.jsonl')).existsSync(), isTrue);
  });

  test('头只写了一半就断电：当没开始过', () async {
    write(at('restore-staging/journal.jsonl'), '{"form');
    expect(await recoverInterruptedServerRestore(data), isFalse);
    await ServerRestoreSwap.begin(data, 's1').rollback();
    expect(Directory(at('restore-staging')).existsSync(), isFalse);
  });

  test('随机的搬移串，断在随机处、收尾自己再断几次：总能回到原样', () async {
    final Random random = Random(5750);
    // n3 以后的几项在另一个卷上。
    otherVolume((String path) {
      final String top = p.split(p.relative(path, from: data)).first;
      return RegExp(r'^n[345]$').hasMatch(top);
    });
    for (int round = 0; round < 60; round++) {
      final List<String> names = <String>[
        for (int i = 0; i < 6; i++) 'n$i/${random.nextInt(3)}',
      ];
      for (final String name in names) {
        write(at('$name/f.txt'), '$round $name');
      }
      final Map<String, String> before = tree(data);
      final ServerRestoreSwap swap = ServerRestoreSwap.begin(data, 's$round');
      for (final String name in names) {
        if (random.nextBool()) write(p.join(swap.stagedData, name), 'new');
      }
      final List<(String, String)> done = <(String, String)>[];
      for (final String name in names..shuffle(random)) {
        if (random.nextInt(4) == 0) break;
        final String previous = p.join(swap.previousPath, name);
        await swap.move(at(name), previous);
        done.add((at(name), previous));
        final String staged = p.join(swap.stagedData, name);
        if (File(staged).existsSync()) {
          await swap.move(staged, at(name));
          done.add((staged, at(name)));
        }
      }
      // 上一次收尾撤到一半停下（原位有别的东西，报错），处理掉之后接着撤。
      final List<String> vacant = <String>[
        for (final (String from, String _) in done)
          if (FileSystemEntity.typeSync(from) == FileSystemEntityType.notFound)
            from,
      ]..shuffle(random);
      for (final String blocked in vacant.take(3)) {
        // 上一轮已经撤到它了。
        if (FileSystemEntity.typeSync(blocked) !=
            FileSystemEntityType.notFound) {
          continue;
        }
        write(blocked, 'foreign');
        await expectLater(
          recoverInterruptedServerRestore(data),
          throwsA(isA<FileSystemException>()),
        );
        File(blocked).deleteSync();
      }
      // 或者撤完一条、还没来得及截掉那一行就被杀。
      if (vacant.isEmpty && done.isNotEmpty) {
        final (String from, String to) = done.last;
        final Directory original = Directory('$from$trash');
        if (original.existsSync()) {
          Directory(to).renameSync('$to$part');
          original.renameSync(from);
        } else {
          Directory(to).renameSync(from);
        }
      }
      expect(await recoverInterruptedServerRestore(data), isTrue);
      expect(tree(data), before, reason: 'round $round');
      Directory(data).deleteSync(recursive: true);
    }
  });
}
