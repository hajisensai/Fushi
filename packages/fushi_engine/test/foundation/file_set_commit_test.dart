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
    commit = FileSetCommit(File(p.join(tmp.path, 'job', 'commit.json')));
    a = File(p.join(tmp.path, 'job', 'a.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('a1');
    b = File(p.join(tmp.path, 'job', 'b.json'));
    outside = File(p.join(tmp.path, 'video', 'ep.srt'))
      ..createSync(recursive: true)
      ..writeAsStringSync('s1');
  });
  tearDown(() {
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
    await FileSetCommit(File(p.join(moved.path, 'commit.json'))).settle();
    expect(File(p.join(moved.path, 'b.json')).readAsStringSync(), 'b2');
  });

  test('读不懂的日志：不照它做，也不挡后面的提交', () async {
    commit.journal.writeAsStringSync('{"version": 99}');
    await commit.settle();
    expect(commit.journal.existsSync(), isFalse);
    await commit.commit(next());
    expect(now(), <String>['a2', 'b2', 's2']);
  });
}
