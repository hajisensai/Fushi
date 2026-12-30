import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late FileSetCommit commit;
  late File a;
  late File b;
  late File outside;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('file_set_');
    a = File(p.join(tmp.path, 'job', 'a.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('a1');
    b = File(p.join(tmp.path, 'job', 'b.json'));
    outside = File(p.join(tmp.path, 'video', 'ep.srt'))
      ..createSync(recursive: true)
      ..writeAsStringSync('s1');
    commit = FileSetCommit(
      File(p.join(tmp.path, 'job', 'commit.json')),
      files: <String>[a.path, b.path, outside.path],
      copies: FileSetCopies(
        directory: () async => Directory(p.join(tmp.path, 'copies')),
        name: RegExp(r'^copy-[a-z0-9]+\.srt$'),
      ),
    );
  });
  tearDown(() {
    FileSetCommit.maxJournalBytes = 256 * 1024 * 1024;
    FileSetCommit.debugBeforeReplace = null;
    tmp.deleteSync(recursive: true);
  });

  List<FileSetChange> next() => <FileSetChange>[
    FileSetChange.text(a.path, 'a2'),
    FileSetChange.text(b.path, 'b2'),
    FileSetChange.text(outside.path, 's2'),
  ];
  List<String?> now() => <String?>[
    for (final File f in <File>[a, b, outside])
      f.existsSync() ? f.readAsStringSync() : null,
  ];

  /// 换到第 [step] 份之前断电。
  Future<void> cut(int step, List<FileSetChange> changes) async {
    int seen = 0;
    FileSetCommit.debugBeforeReplace = (String _) {
      if (seen++ == step) throw StateError('power cut');
    };
    await expectLater(commit.commit(changes), throwsStateError);
    FileSetCommit.debugBeforeReplace = null;
  }

  test('一起换掉，日志不留', () async {
    await commit.commit(next());
    expect(now(), <String>['a2', 'b2', 's2']);
    expect(commit.journal.existsSync(), isFalse);
    await commit.commit(<FileSetChange>[
      FileSetChange.text(a.path, 'a3'),
      FileSetChange(b.path, null),
    ]);
    expect(now(), <String?>['a3', null, 's2']);
  });

  for (int step = 0; step < 3; step++) {
    test('换第 $step 份之前断电：再打开时接着做完', () async {
      await cut(step, next());
      expect(now(), isNot(<String>['a2', 'b2', 's2']));
      await commit.settle();
      expect(now(), <String>['a2', 'b2', 's2']);
      expect(commit.journal.existsSync(), isFalse);
      await commit.settle();
      expect(now(), <String>['a2', 'b2', 's2']);
    });
  }

  test('断电之后用户改过 / 删掉的那一份不盖，其余照做', () async {
    await cut(1, next());
    outside.writeAsStringSync('mine');
    await commit.settle();
    expect(now(), <String>['a2', 'b2', 'mine']);

    outside.writeAsStringSync('s1');
    await cut(0, <FileSetChange>[
      FileSetChange.text(a.path, 'a3'),
      FileSetChange.text(outside.path, 's3'),
    ]);
    outside.deleteSync();
    await commit.settle();
    expect(now(), <String?>['a3', 'b2', null]);
  });

  test('断电之后盘没接上：先欠着，接上再补；期间别的提交不把欠的弄丢', () async {
    await cut(1, next());
    final Directory drive = Directory(p.join(tmp.path, 'video'));
    final Directory away = drive.renameSync(p.join(tmp.path, 'away'));
    await commit.settle();
    expect(commit.journal.existsSync(), isTrue);
    await commit.commit(<FileSetChange>[FileSetChange.text(a.path, 'a3')]);
    away.renameSync(drive.path);
    await commit.settle();
    expect(now(), <String>['a3', 'b2', 's2']);
    expect(commit.journal.existsSync(), isFalse);
  });

  test('写到一半失败：已经换掉的放回，异常照抛，日志不留', () async {
    int seen = 0;
    FileSetCommit.debugBeforeReplace = (String path) {
      if (seen++ == 2) throw FileSystemException('disk full', path);
    };
    await expectLater(
      commit.commit(next()),
      throwsA(isA<FileSystemException>()),
    );
    expect(now(), <String?>['a1', null, 's1']);
    expect(commit.journal.existsSync(), isFalse);
  });

  test('归属对不上、或换到一半被别人改掉：一份都不写', () async {
    await expectLater(
      commit.commit(<FileSetChange>[
        FileSetChange.text(a.path, 'a2'),
        FileSetChange.text(outside.path, 's2', expected: (_) => false),
      ]),
      throwsA(isA<FileSetConflict>()),
    );
    expect(now(), <String?>['a1', null, 's1']);

    FileSetCommit.debugBeforeReplace = (String path) {
      if (path == outside.path) outside.writeAsStringSync('mine');
    };
    await expectLater(commit.commit(next()), throwsA(isA<FileSetConflict>()));
    expect(now(), <String?>['a1', null, 'mine']);
  });

  test('数据目录整个搬走之后，日志里同目录的文件还对得上', () async {
    await cut(1, <FileSetChange>[
      FileSetChange.text(a.path, 'a2'),
      FileSetChange.text(b.path, 'b2'),
    ]);
    final Directory moved = Directory(
      p.join(tmp.path, 'job'),
    ).renameSync(p.join(tmp.path, 'moved'));
    await FileSetCommit(
      File(p.join(moved.path, 'commit.json')),
      files: <String>[
        p.join(moved.path, 'a.json'),
        p.join(moved.path, 'b.json'),
      ],
    ).settle();
    expect(File(p.join(moved.path, 'b.json')).readAsStringSync(), 'b2');
  });

  test('读不懂的日志：不照它做，也不挡后面的提交', () async {
    commit.journal.writeAsStringSync('{"version": 99}');
    await commit.settle();
    expect(commit.journal.existsSync(), isFalse);
    await commit.commit(next());
    expect(now(), <String>['a2', 'b2', 's2']);
  });

  group('日志不是自己写的', () {
    late File victim;
    setUp(() {
      victim = File(p.join(tmp.path, 'home', 'victim'))
        ..createSync(recursive: true)
        ..writeAsStringSync('mine');
      Directory(p.join(tmp.path, 'copies')).createSync();
    });

    String b64(String text) => base64Encode(utf8.encode(text));
    Map<String, Object?> entry(String path, String? before, String? after) =>
        <String, Object?>{
          'path': path,
          if (before != null) 'before': b64(before),
          if (after != null) 'after': b64(after),
        };
    void plant(List<Object?> files) => commit.journal.writeAsStringSync(
      jsonEncode(<String, Object?>{'version': 1, 'files': files}),
    );

    /// 整份作废：连名单里的那一条也不做。
    Future<void> expectRefused(List<Object?> files) async {
      plant(<Object?>[entry('a.json', 'a1', 'planted'), ...files]);
      await commit.settle();
      expect(now(), <String?>['a1', null, 's1']);
      expect(victim.readAsStringSync(), 'mine');
      expect(File(p.join(tmp.path, 'home', 'new')).existsSync(), isFalse);
      expect(commit.journal.existsSync(), isFalse);
    }

    test('绝对路径、.. 相对路径、经名单内目录绕出去：覆盖 / 新建 / 删除都不做', () async {
      final String created = p.join(tmp.path, 'home', 'new');
      for (final String Function(String) spell in <String Function(String)>[
        (String path) => path,
        (String path) => p.relative(path, from: commit.journal.parent.path),
        (String path) =>
            p.join(tmp.path, 'copies', '..', p.relative(path, from: tmp.path)),
      ]) {
        await expectRefused(<Object?>[entry(spell(victim.path), 'mine', 'x')]);
        await expectRefused(<Object?>[entry(spell(victim.path), 'mine', null)]);
        await expectRefused(<Object?>[entry(spell(created), null, 'x')]);
      }
    });

    test('同一份文件记两次、条数过多、整份过大、内容不是字符串', () async {
      await expectRefused(<Object?>[entry('./a.json', 'a1', 'x')]);
      await expectRefused(<Object?>[
        for (int i = 0; i < 40; i++) entry('b.json', null, 'x'),
      ]);
      await expectRefused(<Object?>[
        <String, Object?>{'path': 'b.json', 'after': 7},
      ]);
      FileSetCommit.maxJournalBytes = 64;
      await expectRefused(const <Object?>[]);
    });

    test('拷贝：只认那个目录里名字对的、只许就地换', () async {
      final File copy = File(p.join(tmp.path, 'copies', 'copy-1.srt'))
        ..writeAsStringSync('c1');
      await expectRefused(<Object?>[entry(copy.path, 'c1', null)]);
      await expectRefused(<Object?>[
        entry(p.join(tmp.path, 'copies', 'copy-2.srt'), null, 'x'),
      ]);
      for (final String other in <String>[
        p.join('copies', 'mine.srt'),
        p.join('copies', 'deep', 'copy-1.srt'),
        p.join('home', 'copy-1.srt'),
      ]) {
        final File f = File(p.join(tmp.path, other))
          ..createSync(recursive: true)
          ..writeAsStringSync('u');
        await expectRefused(<Object?>[entry(f.path, 'u', 'x')]);
        expect(f.readAsStringSync(), 'u');
      }
      expect(copy.readAsStringSync(), 'c1');
      plant(<Object?>[entry(copy.path, 'c1', 'c2')]);
      await commit.settle();
      expect(copy.readAsStringSync(), 'c2');
    });

    test('名单里的路径成了指向别处的链接：不顺着它写', () async {
      try {
        Link(b.path).createSync(victim.path);
      } on FileSystemException {
        markTestSkipped('这台机器不能建符号链接');
        return;
      }
      plant(<Object?>[entry('b.json', 'mine', 'x')]);
      await commit.settle();
      expect(victim.readAsStringSync(), 'mine');
      expect(FileSystemEntity.isLinkSync(b.path), isTrue);
    });

    test('提交时也按同一份名单核对；太大的在动手之前就拒绝', () async {
      await expectLater(
        commit.commit(<FileSetChange>[
          FileSetChange.text(a.path, 'a2'),
          FileSetChange.text(victim.path, 'x'),
        ]),
        throwsArgumentError,
      );
      FileSetCommit.maxJournalBytes = 64;
      await expectLater(
        commit.commit(next()),
        throwsA(isA<FileSystemException>()),
      );
      expect(now(), <String?>['a1', null, 's1']);
      expect(victim.readAsStringSync(), 'mine');
    });
  });
}
