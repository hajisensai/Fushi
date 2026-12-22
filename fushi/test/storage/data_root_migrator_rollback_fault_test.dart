import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:path/path.dart' as p;

/// BUG-2071 / BUG-2072：数据根迁移失败时不丢数据的故障注入矩阵。
///
/// 不变式：迁移失败后，迁移前旧根的每个文件在旧根、或在异常里明确告诉用户的新位置，
/// 至少有一份逐字节完整的；目标位置原有的内容原样不动。
///
/// 计划形状 × 搬法 × 搬移阶段的第 k 步失败 × 回滚阶段的第 k 步失败，逐一跑完后逐文件核对。
enum _Shape {
  /// 自定义专属根：documents 整树一次改名。
  wholeTree,

  /// 共享 `Documents`：按白名单逐项搬，用户自己的文件留在原地。
  sharedDocuments,

  /// 回到默认位置：support 并进已有内容的平台目录。
  mergeSupport,
}

enum _Mode {
  /// 全部同盘改名。
  rename,

  /// 全部复制（跨盘）。
  copy,

  /// 一项改名、一项被拒后改走复制，交替出现。
  mixed,
}

/// 让 [step] 的第 [at] 次执行失败；[at] 为 null = 每次都失败。
class _Fault {
  const _Fault(this.step, this.at, {this.code = 2});
  final DataRootMigrationStep step;
  final int? at;
  final int code;

  @override
  String toString() => '${step.name}#${at ?? 'all'}';
}

/// 提交 / 续传改写失败不经过注入点，单独表示。
enum _LateFailure { none, rebase, commit }

const Set<String> _owned = <String>{
  'fushi_books',
  'audiobooks',
  'anime_downloads',
  'single.txt',
};

Uint8List _resume(String savePath) {
  final List<int> value = utf8.encode(savePath);
  return Uint8List.fromList(<int>[
    ...ascii.encode('d9:save_path${value.length}:'),
    ...value,
    ...ascii.encode('e'),
  ]);
}

class _World {
  _World(this.shape) {
    tmp = Directory.systemTemp.createTempSync('fushi_rollback_');
    oldDocs = Directory(p.join(tmp.path, 'old', 'documents'));
    oldSupport = Directory(p.join(tmp.path, 'old', 'support'));
    _write(oldDocs, 'fushi_books/B/a.html', utf8.encode('book-a'));
    _write(oldDocs, 'fushi_books/B/img/c.jpg', <int>[1, 2, 3, 4]);
    _write(oldDocs, 'audiobooks/a.mp3', List<int>.filled(4096, 7));
    _write(oldDocs, 'single.txt', utf8.encode('single'));
    final String content = p.join(oldDocs.path, 'anime_downloads', 'content');
    _write(oldDocs, 'anime_downloads/resume/aa.resume', _resume(content));
    _write(oldDocs, 'anime_downloads/resume/bb.resume', _resume(content));
    _write(oldSupport, 'fushi.db', List<int>.filled(2048, 5));
    _write(oldSupport, 'local_audio_1.db', <int>[9, 9, 9]);
    _write(oldSupport, 'sub/x.bin', <int>[8]);
    if (shape == _Shape.sharedDocuments) {
      _write(oldDocs, 'my_notes.txt', utf8.encode('user file'));
    }

    if (shape == _Shape.mergeSupport) {
      final Directory docs = Directory(p.join(tmp.path, 'default', 'data'));
      final Directory support = Directory(p.join(tmp.path, 'platform'));
      target = DataRootMigrationTarget.defaultLocation(
        pickedPath: docs.path,
        defaultDocumentsRoot: docs.path,
        platformSupportRoot: support.path,
      );
      _write(support, 'shared_preferences.json', utf8.encode('{"k":1}'));
      // 迁移前就在的同名空目录：可以让位，但失败后要还在。
      Directory(p.join(support.path, 'sub')).createSync(recursive: true);
      emptyBefore.add(p.join(support.path, 'sub'));
    } else {
      final String root = p.join(tmp.path, 'picked');
      target = DataRootMigrationTarget.customRoot(root);
      _write(Directory(root), 'mine.txt', utf8.encode('user picked dir'));
    }
    source = _snapshot(Directory(p.join(tmp.path, 'old')));
    targetBefore = <String, Uint8List>{
      for (final MapEntry<String, Uint8List> e in _snapshot(tmp).entries)
        if (!source.containsKey(e.key)) e.key: e.value,
    };
  }

  final _Shape shape;
  late final Directory tmp;
  late final Directory oldDocs;
  late final Directory oldSupport;
  late final DataRootMigrationTarget target;
  late final Map<String, Uint8List> source;
  late final Map<String, Uint8List> targetBefore;
  final List<String> emptyBefore = <String>[];

  static void _write(Directory root, String rel, List<int> bytes) {
    File(p.joinAll(<String>[root.path, ...rel.split('/')]))
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);
  }

  static Map<String, Uint8List> _snapshot(Directory root) =>
      <String, Uint8List>{
        for (final FileSystemEntity e in root.listSync(recursive: true))
          if (e is File) e.path: e.readAsBytesSync(),
      };

  /// 旧根里的文件搬过去之后的位置。
  String movedPath(String old) => p.isWithin(oldDocs.path, old)
      ? p.join(target.documentsRoot.path, p.relative(old, from: oldDocs.path))
      : p.join(target.supportRoot.path, p.relative(old, from: oldSupport.path));

  DataRootMigrationRequest request({
    Future<void> Function()? closeResources,
    required Future<void> Function() commit,
  }) => DataRootMigrationRequest(
    oldDocumentsRoot: oldDocs,
    oldSupportRoot: oldSupport,
    target: target,
    closeResources: closeResources,
    documentsTopLevelIncludeNames: shape == _Shape.sharedDocuments
        ? _owned
        : null,
    commitLocation: (DataRootMigrationTarget _) => commit(),
  );

  /// 逐文件核对不变式。
  void verify(
    DataRootMigrationException error, {
    required String reason,
    bool leftoverCopiesAllowed = false,
  }) {
    final Map<String, Uint8List> after = _snapshot(tmp);
    for (final MapEntry<String, Uint8List> e in source.entries) {
      final Uint8List? inOld = after[e.key];
      if (inOld != null) {
        expect(
          listEquals(inOld, e.value),
          isTrue,
          reason: '$reason：旧根里留下了残缺的 ${e.key}',
        );
        continue;
      }
      final String moved = movedPath(e.key);
      expect(
        after.containsKey(moved) && listEquals(after[moved], e.value),
        isTrue,
        reason: '$reason：${e.key} 两边都没有完整的一份',
      );
      expect(
        error.retainedPaths.any(
          (String r) => p.equals(r, moved) || p.isWithin(r, moved),
        ),
        isTrue,
        reason: '$reason：$moved 是唯一一份，却没有告诉用户',
      );
    }
    for (final MapEntry<String, Uint8List> e in targetBefore.entries) {
      expect(
        after[e.key] != null && listEquals(after[e.key], e.value),
        isTrue,
        reason: '$reason：目标位置原有的 ${e.key} 被动过',
      );
    }
    for (final String dir in emptyBefore) {
      expect(
        Directory(dir).existsSync(),
        isTrue,
        reason: '$reason：目标位置原有的空目录 $dir 没了',
      );
    }
    for (final String retained in error.retainedPaths) {
      expect(error.message, contains(retained), reason: reason);
      expect(error.message, isNot(contains('已回滚到旧根')), reason: reason);
    }
    if (error.retainedPaths.isEmpty && !leftoverCopiesAllowed) {
      expect(after.keys.toSet(), <String>{
        ...source.keys,
        ...targetBefore.keys,
      }, reason: '$reason：声称已回滚，目标位置却留下了半成品');
    }
  }

  void dispose() => tmp.deleteSync(recursive: true);
}

/// 跑一次并核对。返回本次所有指定的故障是否都真的触发了（没触发 = k 已越过末尾）。
Future<bool> _run({
  required _Shape shape,
  required _Mode mode,
  _LateFailure late = _LateFailure.none,
  _Fault? move,
  List<_Fault> rollback = const <_Fault>[],
  int passes = 1,
}) async {
  final String reason =
      '${shape.name}/${mode.name} late=${late.name} move=$move '
      'rollback=$rollback passes=$passes';
  final _World world = _World(shape);
  final Map<DataRootMigrationStep, int> counts = <DataRootMigrationStep, int>{};
  final Set<_Fault> fired = <_Fault>{};
  final List<_Fault> faults = <_Fault>[?move, ...rollback];
  DataRootMigrator.debugForceCopyFallback = mode == _Mode.copy;
  DataRootMigrator.debugRollbackPasses = passes;
  DataRootMigrator
      .debugFaultInjector = (DataRootMigrationStep step, String path) {
    final int n = counts[step] = (counts[step] ?? 0) + 1;
    for (final _Fault f in faults) {
      if (f.step == step && (f.at == null || f.at == n)) {
        fired.add(f);
        throw FileSystemException(
          'injected',
          path,
          OSError('injected', f.code),
        );
      }
    }
    if (mode == _Mode.mixed &&
        step == DataRootMigrationStep.moveRename &&
        n.isEven) {
      throw FileSystemException('injected', path, const OSError('EPERM', 1));
    }
  };
  try {
    if (late == _LateFailure.rebase) {
      // 临时文件的名字被目录占着：aa / bb 里至少一个写不进去，走真实的改写失败路径。
      Directory(
        p.join(
          world.oldDocs.path,
          'anime_downloads',
          'resume',
          'bb.resume.rebase-tmp',
        ),
      ).createSync();
    }
    try {
      await const DataRootMigrator().migrate(
        world.request(
          commit: () async {
            if (late == _LateFailure.commit) throw StateError('commit failed');
          },
        ),
      );
    } on DataRootMigrationException catch (e) {
      world.verify(
        e,
        reason: reason,
        leftoverCopiesAllowed: rollback.any(
          (_Fault f) => f.step == DataRootMigrationStep.discardCopy,
        ),
      );
      return fired.length == faults.length;
    }
    expect(
      move != null && fired.isEmpty && late == _LateFailure.none,
      isTrue,
      reason: '$reason：本该失败却成功了',
    );
    return false;
  } finally {
    _reset();
    world.dispose();
  }
}

void _reset() {
  DataRootMigrator.debugForceCopyFallback = false;
  DataRootMigrator.debugFaultInjector = null;
  DataRootMigrator.debugRollbackPasses = 1;
}

const _Fault _allRenamesBack = _Fault(
  DataRootMigrationStep.restoreRename,
  null,
);
const _Fault _allCopiesBack = _Fault(DataRootMigrationStep.restoreCopy, null);

void main() {
  tearDown(_reset);

  for (final _Shape shape in _Shape.values) {
    for (final _Mode mode in _Mode.values) {
      test('${shape.name} × ${mode.name}：每一步失败都不丢数据', () async {
        final List<String> problems = <String>[];
        int runs = 0;
        Future<bool> run({
          _LateFailure late = _LateFailure.none,
          _Fault? move,
          List<_Fault> rollback = const <_Fault>[],
          int passes = 1,
        }) async {
          runs++;
          try {
            return await _run(
              shape: shape,
              mode: mode,
              late: late,
              move: move,
              rollback: rollback,
              passes: passes,
            );
          } on TestFailure catch (e) {
            problems.add('${e.message}');
            return true;
          }
        }

        // 搬移的第 k 步失败；回滚正常 / 整批改名搬不回 / 完全搬不回。
        for (final DataRootMigrationStep step in <DataRootMigrationStep>[
          DataRootMigrationStep.moveRename,
          DataRootMigrationStep.moveCopy,
        ]) {
          for (int k = 1; k < 50; k++) {
            final _Fault move = _Fault(step, k);
            if (!await run(move: move)) break;
            await run(move: move, rollback: <_Fault>[_allRenamesBack]);
            await run(
              move: move,
              rollback: <_Fault>[_allRenamesBack, _allCopiesBack],
              passes: 2,
            );
          }
        }
        // 续传改写 / 提交失败；回滚的第 k 步再失败，回滚跑一遍与两遍。
        for (final _LateFailure late in <_LateFailure>[
          _LateFailure.rebase,
          _LateFailure.commit,
        ]) {
          for (final int passes in <int>[1, 2]) {
            await run(late: late, passes: passes);
            await run(
              late: late,
              rollback: <_Fault>[_allRenamesBack, _allCopiesBack],
              passes: passes,
            );
            await run(
              late: late,
              rollback: const <_Fault>[
                _Fault(DataRootMigrationStep.discardCopy, null),
              ],
              passes: passes,
            );
            for (int k = 1; k < 50; k++) {
              if (!await run(
                late: late,
                rollback: <_Fault>[
                  _Fault(DataRootMigrationStep.restoreRename, k),
                ],
                passes: passes,
              )) {
                break;
              }
            }
            for (int k = 1; k < 50; k++) {
              if (!await run(
                late: late,
                rollback: <_Fault>[
                  _allRenamesBack,
                  _Fault(DataRootMigrationStep.restoreCopy, k),
                ],
                passes: passes,
              )) {
                break;
              }
            }
          }
        }
        expect(
          problems,
          isEmpty,
          reason: '$runs 种故障里 ${problems.length} 种破坏了不变式',
        );
        expect(runs, greaterThan(12), reason: '矩阵没有真的展开');
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
  }

  // 校验通过之后、搬移之前，目标位置冒出同名内容（别的进程写的）。
  for (final _Mode mode in _Mode.values) {
    for (final _Shape shape in _Shape.values) {
      test('${shape.name} × ${mode.name}：目标位置原有的同名内容不被覆盖、不被删', () async {
        for (final String rel in <String>[
          'documents/fushi_books/B/a.html',
          'documents/single.txt',
          'support/fushi.db',
          'support/sub/theirs.bin',
        ]) {
          final _World world = _World(shape);
          DataRootMigrator.debugForceCopyFallback = mode == _Mode.copy;
          int renames = 0;
          DataRootMigrator.debugFaultInjector =
              (DataRootMigrationStep step, String path) {
                if (mode == _Mode.mixed &&
                    step == DataRootMigrationStep.moveRename &&
                    (++renames).isEven) {
                  throw FileSystemException(
                    'injected',
                    path,
                    const OSError('EPERM', 1),
                  );
                }
              };
          final List<String> parts = rel.split('/');
          final File theirs = File(
            p.joinAll(<String>[
              if (parts.first == 'documents')
                world.target.documentsRoot.path
              else
                world.target.supportRoot.path,
              ...parts.skip(1),
            ]),
          );
          DataRootMigrationException? error;
          try {
            await const DataRootMigrator().migrate(
              world.request(
                closeResources: () async {
                  theirs
                    ..createSync(recursive: true)
                    ..writeAsStringSync('theirs');
                },
                commit: () async {},
              ),
            );
          } on DataRootMigrationException catch (e) {
            error = e;
          }
          expect(error, isNotNull, reason: rel);
          expect(theirs.existsSync(), isTrue, reason: rel);
          expect(theirs.readAsStringSync(), 'theirs', reason: rel);
          theirs.deleteSync();
          world.verify(error!, reason: rel);
          world.dispose();
        }
      });
    }
  }

  test('搬走之后旧位置又被写了新内容：不删新内容，搬不回的留在新位置并告诉用户', () async {
    final _World world = _World(_Shape.wholeTree);
    addTearDown(world.dispose);
    final File late = File(p.join(world.oldDocs.path, 'late.log'));
    final File conflict = File(
      p.join(world.oldDocs.path, 'fushi_books', 'B', 'a.html'),
    );
    DataRootMigrationException? error;
    try {
      await const DataRootMigrator().migrate(
        world.request(
          commit: () async {
            late
              ..createSync(recursive: true)
              ..writeAsStringSync('late');
            conflict
              ..createSync(recursive: true)
              ..writeAsStringSync('rewritten');
            throw StateError('commit failed');
          },
        ),
      );
    } on DataRootMigrationException catch (e) {
      error = e;
    }
    expect(error, isNotNull);
    expect(late.readAsStringSync(), 'late');
    expect(conflict.readAsStringSync(), 'rewritten');
    expect(
      File(world.movedPath(conflict.path)).readAsStringSync(),
      'book-a',
      reason: '原来那份搬不回去，必须留在新位置',
    );
    expect(error!.retainedPaths, <String>[world.target.documentsRoot.path]);
    // 不冲突的照样搬回。
    expect(
      File(p.join(world.oldDocs.path, 'audiobooks', 'a.mp3')).existsSync(),
      isTrue,
    );
    expect(
      File(
        p.join(world.oldDocs.path, 'fushi_books', 'B', 'img', 'c.jpg'),
      ).existsSync(),
      isTrue,
    );
  });

  test('搬回时有文件正被占用（真句柄）：其余照常搬回，被占用的那个不丢', () async {
    for (final _Shape shape in _Shape.values) {
      final _World world = _World(shape);
      late final RandomAccessFile handle;
      DataRootMigrationException? error;
      try {
        await const DataRootMigrator().migrate(
          world.request(
            commit: () async {
              handle = await File(
                p.join(
                  world.target.documentsRoot.path,
                  'fushi_books',
                  'B',
                  'a.html',
                ),
              ).open();
              throw StateError('commit failed');
            },
          ),
        );
      } on DataRootMigrationException catch (e) {
        error = e;
      } finally {
        await handle.close();
      }
      // 占用中的文件不让改名、也不让删时，会留一份多余的副本在新位置。
      world.verify(error!, reason: shape.name, leftoverCopiesAllowed: true);
      expect(
        File(
          p.join(world.oldDocs.path, 'fushi_books', 'B', 'a.html'),
        ).readAsStringSync(),
        'book-a',
      );
      world.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('改名报错但其实已经生效：照样算搬走了，失败后搬得回来', () async {
    final _World world = _World(_Shape.sharedDocuments);
    addTearDown(world.dispose);
    DataRootMigrator.debugFaultInjector =
        (DataRootMigrationStep step, String path) {
          if (step == DataRootMigrationStep.moveRename &&
              p.basename(path) == 'fushi_books') {
            Directory(path).renameSync(world.movedPath(path));
            throw FileSystemException(
              'timed out',
              path,
              const OSError('ETIMEDOUT', 60),
            );
          }
        };
    DataRootMigrationException? error;
    try {
      await const DataRootMigrator().migrate(
        world.request(commit: () async => throw StateError('commit failed')),
      );
    } on DataRootMigrationException catch (e) {
      error = e;
    }
    world.verify(error!, reason: '改名超时但已生效');
    expect(error.retainedPaths, isEmpty);
  });

  test('回滚后换个时机重试迁移：能正常完成', () async {
    for (final _Shape shape in _Shape.values) {
      final _World world = _World(shape);
      await expectLater(
        const DataRootMigrator().migrate(
          world.request(commit: () async => throw StateError('commit failed')),
        ),
        throwsA(isA<DataRootMigrationException>()),
      );
      await const DataRootMigrator().migrate(
        world.request(commit: () async {}),
      );
      for (final String old in world.source.keys) {
        if (p.basename(old) == 'my_notes.txt') continue;
        expect(File(world.movedPath(old)).existsSync(), isTrue, reason: old);
      }
      world.dispose();
    }
  });
}
