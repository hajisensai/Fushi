// 每条用例扫一组故障，正常几秒；本机满载时磁盘会停顿几十秒，默认的 30 秒会误报。
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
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
enum DataRootPlanShape {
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
  const _Fault(this.step, this.at);
  final DataRootMigrationStep step;
  final int? at;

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
  /// [platformFixed]：两边的 support 根里都放上平台固定项（BUG-6372 / BUG-6373）。它们不归
  /// [source]，所以核对时按「不许动的原有内容」算，搬走、覆盖、删掉都会红。
  _World(this.shape, {bool platformFixed = false}) {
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
    if (shape == DataRootPlanShape.sharedDocuments) {
      _write(oldDocs, 'my_notes.txt', utf8.encode('user file'));
    }

    if (shape == DataRootPlanShape.mergeSupport) {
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
    if (platformFixed) {
      for (final Directory support in <Directory>[
        oldSupport,
        if (shape == DataRootPlanShape.mergeSupport) target.supportRoot,
      ]) {
        for (final String rel in const <String>[
          'browser_extension_crx.key',
          'fushi-browser-extension/manifest.json',
          'logs/error_log.txt',
          'shortcut_icon_0123456789abcdef.ico',
          'flutter_secure_storage.dat',
        ]) {
          _write(support, rel, utf8.encode('${support.path} $rel'));
        }
      }
    }
    targetBefore = <String, Uint8List>{
      for (final MapEntry<String, Uint8List> e in _snapshot(tmp).entries)
        if (!source.containsKey(e.key)) e.key: e.value,
    };
  }

  final DataRootPlanShape shape;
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
    Future<void> Function(List<String> paths)? onKept,
  }) => DataRootMigrationRequest(
    onKeptInOldLocation: onKept,
    oldDocumentsRoot: oldDocs,
    oldSupportRoot: oldSupport,
    target: target,
    closeResources: closeResources,
    documentsTopLevelIncludeNames: shape == DataRootPlanShape.sharedDocuments
        ? _owned
        : null,
    commitLocation: (DataRootMigrationTarget _) => commit(),
  );

  /// 逐文件核对不变式。
  void verify(DataRootMigrationException error, {required String reason}) {
    final Map<String, Uint8List> after = _snapshot(tmp);
    bool retained(String path) => error.retained.any(
      (DataRootRetainedMove r) =>
          p.equals(r.from, path) || p.isWithin(r.from, path),
    );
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
      expect(retained(moved), isTrue, reason: '$reason：$moved 是唯一一份，却没有告诉用户');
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
    // 目标位置上多出来的每个文件，要么是唯一一份、要么是删不掉的副本，都得说出来。
    expect(
      <String>{
        for (final String path in after.keys)
          if (!source.containsKey(path) &&
              !targetBefore.containsKey(path) &&
              !retained(path))
            path,
      }.difference(error.leftoverPaths.toSet()),
      isEmpty,
      reason: '$reason：目标位置留下了没告诉用户的副本',
    );
    for (final String leftover in error.leftoverPaths) {
      expect(
        FileSystemEntity.typeSync(leftover),
        isNot(FileSystemEntityType.notFound),
        reason: '$reason：$leftover 已经不在，却说没删掉',
      );
    }
    for (final DataRootRetainedMove r in error.retained) {
      expect(error.toString(), contains(r.from), reason: reason);
      expect(error.toString(), contains(r.to), reason: reason);
    }
    expect(
      error.message.contains('已回滚到旧根') ||
          error is DataRootNameCollisionException,
      error.retained.isEmpty && error.leftoverPaths.isEmpty,
      reason: reason,
    );
  }

  void dispose() => tmp.deleteSync(recursive: true);
}

/// 跑一次并核对。返回本次所有指定的故障是否都真的触发了（没触发 = k 已越过末尾）。
Future<bool> _run({
  required DataRootPlanShape shape,
  required _Mode mode,
  _LateFailure late = _LateFailure.none,
  _Fault? move,
  List<_Fault> rollback = const <_Fault>[],
  int passes = 1,
}) async {
  final String reason =
      '${shape.name}/${mode.name} late=${late.name} move=$move '
      'rollback=$rollback passes=$passes';
  final _World world = _World(shape, platformFixed: true);
  final Map<DataRootMigrationStep, int> counts = <DataRootMigrationStep, int>{};
  final Set<_Fault> fired = <_Fault>{};
  final List<_Fault> faults = <_Fault>[?move, ...rollback];
  final DataRootMigrator migrator = DataRootMigrator(
    testHooks: DataRootMigratorTestHooks(
      forceCopyFallback: mode == _Mode.copy,
      rollbackPasses: passes,
      onStep: (DataRootMigrationStep step, String path) {
        final int n = counts[step] = (counts[step] ?? 0) + 1;
        for (final _Fault f in faults) {
          if (f.step == step && (f.at == null || f.at == n)) {
            fired.add(f);
            throw FileSystemException(
              'injected',
              path,
              const OSError('injected', 2),
            );
          }
        }
        if (mode == _Mode.mixed &&
            step == DataRootMigrationStep.moveRename &&
            n.isEven) {
          throw FileSystemException(
            'injected',
            path,
            const OSError('EPERM', 1),
          );
        }
      },
    ),
  );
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
      await migrator.migrate(
        world.request(
          commit: () async {
            if (late == _LateFailure.commit) throw StateError('commit failed');
          },
        ),
      );
    } on DataRootMigrationException catch (e) {
      world.verify(e, reason: reason);
      return fired.length == faults.length;
    }
    expect(
      move != null && fired.isEmpty && late == _LateFailure.none,
      isTrue,
      reason: '$reason：本该失败却成功了',
    );
    return false;
  } finally {
    world.dispose();
  }
}

const _Fault _allRenamesBack = _Fault(
  DataRootMigrationStep.restoreRename,
  null,
);
const _Fault _allCopiesBack = _Fault(DataRootMigrationStep.restoreCopy, null);

const _Fault _allDiscards = _Fault(DataRootMigrationStep.discardCopy, null);

/// 收集一组故障的结果：跑完整组再一起报，不在第一个上停下。
class _Sweep {
  _Sweep(this.shape, this.mode);
  final DataRootPlanShape shape;
  final _Mode mode;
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

  void finish() => expect(
    problems,
    isEmpty,
    reason: '$runs 种故障里 ${problems.length} 种破坏了不变式',
  );
}

/// 落盘、校验、清旧位置、链接与进程消失。
void main() => dataRootMigrationFailureTests();

/// 故障矩阵按计划形状各扫一遍（搬法 × 第 k 步失败），每种形状半分钟上下，各放一个测试文件。
void dataRootRollbackFaultSweep(DataRootPlanShape shape) {
  for (final _Mode mode in _Mode.values) {
    final String name = '${shape.name} × ${mode.name}';
    // 搬移的第 k 步失败；回滚正常 / 整批改名搬不回 / 完全搬不回 / 副本删不掉。
    for (final DataRootMigrationStep step in <DataRootMigrationStep>[
      if (mode != _Mode.copy) DataRootMigrationStep.moveRename,
      if (mode != _Mode.rename) DataRootMigrationStep.moveCopy,
      if (mode != _Mode.rename) DataRootMigrationStep.moveFlush,
    ]) {
      test('$name：第 k 次 ${step.name} 失败不丢数据', () async {
        final _Sweep sweep = _Sweep(shape, mode);
        int k = 1;
        while (await sweep.run(move: _Fault(step, k))) {
          final _Fault move = _Fault(step, k++);
          await sweep.run(move: move, rollback: <_Fault>[_allRenamesBack]);
          await sweep.run(
            move: move,
            rollback: <_Fault>[_allRenamesBack, _allCopiesBack],
            passes: 2,
          );
          await sweep.run(move: move, rollback: <_Fault>[_allDiscards]);
        }
        expect(k, greaterThan(1), reason: '一次都没注入成功');
        sweep.finish();
      });
    }
    // 续传改写 / 提交失败；回滚的第 k 步再失败，回滚跑一遍与两遍。
    for (final _LateFailure late in <_LateFailure>[
      _LateFailure.rebase,
      _LateFailure.commit,
    ]) {
      for (final int passes in <int>[1, 2]) {
        test('$name：${late.name} 失败后回滚也出错，不丢数据（回滚 $passes 遍）', () async {
          final _Sweep sweep = _Sweep(shape, mode);
          for (final List<_Fault> rollback in <List<_Fault>>[
            <_Fault>[],
            <_Fault>[_allRenamesBack, _allCopiesBack],
            <_Fault>[_allDiscards],
          ]) {
            await sweep.run(late: late, rollback: rollback, passes: passes);
          }
          for (final (DataRootMigrationStep step, List<_Fault> also)
              in <(DataRootMigrationStep, List<_Fault>)>[
                (DataRootMigrationStep.restoreRename, <_Fault>[]),
                (DataRootMigrationStep.restoreCopy, <_Fault>[_allRenamesBack]),
                (DataRootMigrationStep.restoreFlush, <_Fault>[_allRenamesBack]),
                (DataRootMigrationStep.discardCopy, <_Fault>[]),
              ]) {
            int k = 1;
            while (await sweep.run(
              late: late,
              rollback: <_Fault>[...also, _Fault(step, k)],
              passes: passes,
            )) {
              k++;
            }
          }
          sweep.finish();
        });
      }
    }
  }
}

/// 矩阵之外的：落盘、校验、清旧位置、链接与进程消失。建链接的只有这里，单独成函数，扫故障矩阵
/// 的测试文件就不必派给走得通目录链接的节点（dist_plan.dart 的 DistEntryScan 按声明认）。
void dataRootMigrationFailureTests() {
  // BUG-6404：提交之后就会删源，断电时系统缓存里没写下去的内容就没了。
  for (final DataRootPlanShape shape in DataRootPlanShape.values) {
    test('${shape.name}：提交之前每个复制出的文件都已落盘', () async {
      final _World world = _World(shape);
      addTearDown(world.dispose);
      final Set<String> copied = <String>{};
      final Set<String> flushed = <String>{};
      Set<String>? flushedAtCommit;
      await DataRootMigrator(
        testHooks: DataRootMigratorTestHooks(
          forceCopyFallback: true,
          onStep: (DataRootMigrationStep step, String path) {
            if (step == DataRootMigrationStep.moveCopy) copied.add(path);
            if (step == DataRootMigrationStep.moveFlush) {
              expect(File(path).existsSync(), isTrue);
              flushed.add(path);
            }
          },
        ),
      ).migrate(
        world.request(
          commit: () async {
            flushedAtCommit = <String>{...flushed};
            for (final String source in copied) {
              expect(File(source).existsSync(), isTrue, reason: '提交前不删源');
            }
          },
        ),
      );
      expect(copied, isNotEmpty);
      expect(
        flushedAtCommit!.map(p.basename).toList()..sort(),
        copied.map(p.basename).toList()..sort(),
      );
    });
  }

  // 校验通过之后、搬移之前，目标位置冒出同名内容（别的进程写的）。
  for (final _Mode mode in _Mode.values) {
    for (final DataRootPlanShape shape in DataRootPlanShape.values) {
      test('${shape.name} × ${mode.name}：目标位置原有的同名内容不被覆盖、不被删', () async {
        for (final String rel in <String>[
          'documents/fushi_books/B/a.html',
          'documents/single.txt',
          'support/fushi.db',
          'support/sub/theirs.bin',
        ]) {
          final _World world = _World(shape);
          int renames = 0;
          final DataRootMigrator migrator = DataRootMigrator(
            testHooks: DataRootMigratorTestHooks(
              forceCopyFallback: mode == _Mode.copy,
              onStep: (DataRootMigrationStep step, String path) {
                if (mode == _Mode.mixed &&
                    step == DataRootMigrationStep.moveRename &&
                    (++renames).isEven) {
                  throw FileSystemException(
                    'injected',
                    path,
                    const OSError('EPERM', 1),
                  );
                }
              },
            ),
          );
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
            await migrator.migrate(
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
    final _World world = _World(DataRootPlanShape.wholeTree);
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
    expect(error!.retained, <DataRootRetainedMove>[
      (from: world.movedPath(conflict.path), to: conflict.path),
    ]);
    expect(error.retainedRoots, <DataRootRetainedMove>[
      (from: world.target.documentsRoot.path, to: world.oldDocs.path),
    ]);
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

  for (final DataRootPlanShape shape in DataRootPlanShape.values) {
    test('${shape.name}：搬回时有文件正被占用（真句柄），其余照常搬回，被占用的那个不丢', () async {
      final _World world = _World(shape);
      RandomAccessFile? handle;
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
        await handle?.close();
      }
      // 占用中的文件不让改名、也不让删时，会留一份多余的副本在新位置，必须报出来。
      world.verify(error!, reason: shape.name);
      expect(
        File(
          p.join(world.oldDocs.path, 'fushi_books', 'B', 'a.html'),
        ).readAsStringSync(),
        'book-a',
      );
      world.dispose();
    });
  }

  test('改名报错但其实已经生效：照样算搬走了，失败后搬得回来', () async {
    final _World world = _World(DataRootPlanShape.sharedDocuments);
    addTearDown(world.dispose);
    final DataRootMigrator migrator = DataRootMigrator(
      testHooks: DataRootMigratorTestHooks(
        onStep: (DataRootMigrationStep step, String path) {
          if (step == DataRootMigrationStep.moveRename &&
              p.basename(path) == 'fushi_books') {
            Directory(path).renameSync(world.movedPath(path));
            throw FileSystemException(
              'timed out',
              path,
              const OSError('ETIMEDOUT', 60),
            );
          }
        },
      ),
    );
    DataRootMigrationException? error;
    try {
      await migrator.migrate(
        world.request(commit: () async => throw StateError('commit failed')),
      );
    } on DataRootMigrationException catch (e) {
      error = e;
    }
    world.verify(error!, reason: '改名超时但已生效');
    expect(error.retained, isEmpty);
  });

  test('回滚后换个时机重试迁移：能正常完成', () async {
    for (final DataRootPlanShape shape in DataRootPlanShape.values) {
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

  group('复制期间别的程序动了新位置', () {
    for (final DataRootPlanShape shape in DataRootPlanShape.values) {
      test('${shape.name}：它放进来的文件、它改过的副本都不删', () async {
        final _World world = _World(shape);
        addTearDown(world.dispose);
        final String docs = world.target.documentsRoot.path;
        final File foreign = File(p.join(docs, 'fushi_books', 'B', 'theirs'));
        final File foreignTop = File(p.join(docs, 'theirs.txt'));
        final File edited = File(p.join(docs, 'single.txt'));
        DataRootMigrationException? error;
        try {
          await const DataRootMigrator(
            testHooks: DataRootMigratorTestHooks(forceCopyFallback: true),
          ).migrate(
            world.request(
              commit: () async {
                foreign.writeAsStringSync('theirs');
                foreignTop.writeAsStringSync('theirs');
                edited.writeAsStringSync('edited by them');
                throw StateError('commit failed');
              },
            ),
          );
        } on DataRootMigrationException catch (e) {
          error = e;
        }
        expect(foreign.existsSync(), isTrue);
        expect(foreignTop.existsSync(), isTrue);
        expect(edited.existsSync(), isTrue);
        expect(edited.readAsStringSync(), 'edited by them');
        for (final File f in <File>[foreign, foreignTop, edited]) {
          f.deleteSync();
        }
        world.verify(error!, reason: shape.name);
      });
    }
  });

  group('迁移成功后清旧位置', () {
    for (final DataRootPlanShape shape in DataRootPlanShape.values) {
      for (final _Mode mode in <_Mode>[_Mode.rename, _Mode.copy]) {
        test('${shape.name} × ${mode.name}：搬走之后写进旧位置的内容保留并回报', () async {
          final _World world = _World(shape);
          addTearDown(world.dispose);
          final List<File> late = <File>[
            File(p.join(world.oldDocs.path, 'fushi_books', 'late.txt')),
            File(p.join(world.oldSupport.path, 'sub', 'late.bin')),
          ];
          final File modified = File(
            p.join(world.oldDocs.path, 'fushi_books', 'B', 'a.html'),
          );
          final File appLog = File(
            p.join(world.oldSupport.path, 'logs', 'error_log.txt'),
          );
          final List<String> kept = <String>[];
          await DataRootMigrator(
            testHooks: DataRootMigratorTestHooks(
              forceCopyFallback: mode == _Mode.copy,
            ),
          ).migrate(
            world.request(
              onKept: (List<String> paths) async => kept.addAll(paths),
              commit: () async {
                for (final File f in <File>[...late, appLog]) {
                  f
                    ..createSync(recursive: true)
                    ..writeAsStringSync('late');
                }
                modified
                  ..createSync(recursive: true)
                  ..writeAsStringSync('modified after the move');
              },
            ),
          );
          final Set<String> expected = <String>{
            for (final File f in late) f.path,
            modified.path,
          };
          // 平台固定目录里 app 自己刚写的日志：留着，但不拿它打扰用户。
          expect(appLog.existsSync(), isTrue);
          for (final String path in expected) {
            expect(File(path).existsSync(), isTrue, reason: path);
          }
          expect(kept.toSet(), expected);
          expect(modified.readAsStringSync(), 'modified after the move');
          // 其余的都搬走了，旧位置不留。
          for (final String old in world.source.keys) {
            if (p.basename(old) == 'my_notes.txt') {
              expect(File(old).existsSync(), isTrue);
              continue;
            }
            expect(File(world.movedPath(old)).existsSync(), isTrue);
            expect(File(old).existsSync(), expected.contains(old));
          }
        });

        test('${shape.name} × ${mode.name}：没有新内容时旧位置清干净、不回报', () async {
          final _World world = _World(shape);
          addTearDown(world.dispose);
          bool reported = false;
          await DataRootMigrator(
            testHooks: DataRootMigratorTestHooks(
              forceCopyFallback: mode == _Mode.copy,
            ),
          ).migrate(
            world.request(
              onKept: (List<String> _) async => reported = true,
              commit: () async {},
            ),
          );
          expect(reported, isFalse);
          expect(world.oldSupport.existsSync(), isFalse);
          expect(
            world.oldDocs.existsSync(),
            shape == DataRootPlanShape.sharedDocuments,
          );
        });
      }
    }
  });

  group('跨盘复制遇到链接', () {
    void link(String path, String target) {
      Directory(p.dirname(path)).createSync(recursive: true);
      Link(path).createSync(target);
    }

    for (final DataRootPlanShape shape in DataRootPlanShape.values) {
      test('${shape.name}：在新位置建出同样的链接，指向搬走内容的改指新位置', () async {
        final _World world = _World(shape);
        addTearDown(world.dispose);
        final Directory outside = Directory(p.join(world.tmp.path, 'outside'))
          ..createSync();
        File(p.join(outside.path, 'x.txt')).writeAsStringSync('outside');
        final String books = p.join(world.oldDocs.path, 'fushi_books');
        link(p.join(books, 'to_outside'), outside.path);
        link(p.join(books, 'aa_to_inside'), p.join(books, 'B'));
        link(p.join(world.oldDocs.path, 'audiobooks', 'rel'), 'a.mp3');
        // 相对路径指到搬走的内容之外：照抄会在新位置指到别处。
        link(
          p.join(world.oldDocs.path, 'audiobooks', 'rel_out'),
          p.relative(
            outside.path,
            from: p.join(world.oldDocs.path, 'audiobooks'),
          ),
        );
        link(p.join(world.oldSupport.path, 'top_link'), outside.path);

        await const DataRootMigrator(
          testHooks: DataRootMigratorTestHooks(forceCopyFallback: true),
        ).migrate(world.request(commit: () async {}));

        final String newBooks = p.join(
          world.target.documentsRoot.path,
          'fushi_books',
        );
        String read(List<String> parts) =>
            File(p.joinAll(parts)).readAsStringSync();
        expect(read(<String>[newBooks, 'to_outside', 'x.txt']), 'outside');
        expect(
          read(<String>[
            world.target.documentsRoot.path,
            'audiobooks',
            'rel_out',
            'x.txt',
          ]),
          'outside',
        );
        expect(read(<String>[newBooks, 'aa_to_inside', 'a.html']), 'book-a');
        expect(
          FileSystemEntity.isLinkSync(p.join(newBooks, 'aa_to_inside')),
          isTrue,
        );
        expect(
          Link(
            p.join(world.target.documentsRoot.path, 'audiobooks', 'rel'),
          ).targetSync(),
          'a.mp3',
        );
        expect(
          read(<String>[world.target.supportRoot.path, 'top_link', 'x.txt']),
          'outside',
        );
        expect(File(p.join(outside.path, 'x.txt')).existsSync(), isTrue);
        expect(Directory(books).existsSync(), isFalse);
      });

      test('${shape.name}：目标建不了链接 → 一个字节都没搬就拒绝，说清是哪一条', () async {
        final _World world = _World(shape);
        addTearDown(world.dispose);
        final String bad = p.join(world.oldSupport.path, 'sub', 'lnk');
        link(bad, world.tmp.path);
        final List<DataRootMigrationStep> steps = <DataRootMigrationStep>[];
        DataRootMigrationException? error;
        try {
          await DataRootMigrator(
            testHooks: DataRootMigratorTestHooks(
              forceCopyFallback: true,
              onStep: (DataRootMigrationStep step, String path) {
                steps.add(step);
                if (step == DataRootMigrationStep.createLink) {
                  throw FileSystemException(
                    'no symlink privilege',
                    path,
                    const OSError('A required privilege is not held', 1314),
                  );
                }
              },
            ),
          ).migrate(world.request(commit: () async {}));
        } on DataRootMigrationException catch (e) {
          error = e;
        }
        expect(error, isNotNull);
        expect(error!.message, contains(bad));
        expect(steps, isNot(contains(DataRootMigrationStep.moveCopy)));
        expect(Link(bad).existsSync(), isTrue);
        Link(bad).deleteSync();
        world.verify(error, reason: shape.name);
      });

      test('${shape.name}：建好链接之后提交失败 → 链接也清掉，指向的内容不动', () async {
        final _World world = _World(shape);
        addTearDown(world.dispose);
        final Directory outside = Directory(p.join(world.tmp.path, 'outside'))
          ..createSync();
        final File x = File(p.join(outside.path, 'x.txt'))
          ..writeAsStringSync('outside');
        final String old = p.join(world.oldDocs.path, 'fushi_books', 'lnk');
        link(old, outside.path);
        await expectLater(
          const DataRootMigrator(
            testHooks: DataRootMigratorTestHooks(forceCopyFallback: true),
          ).migrate(
            world.request(commit: () async => throw StateError('commit')),
          ),
          throwsA(
            isA<DataRootMigrationException>().having(
              (DataRootMigrationException e) => e.leftoverPaths,
              'leftoverPaths',
              isEmpty,
            ),
          ),
        );
        expect(Link(old).existsSync(), isTrue);
        expect(x.readAsStringSync(), 'outside');
        expect(world.target.documentsRoot.existsSync(), isFalse);
      });
    }
  });

  test('目标位置的空目录删不掉（只读）：说清是哪个目录，不说成文件被占用', () async {
    final _World world = _World(DataRootPlanShape.mergeSupport);
    addTearDown(world.dispose);
    DataRootMigrationException? error;
    try {
      await DataRootMigrator(
        testHooks: DataRootMigratorTestHooks(
          onStep: (DataRootMigrationStep step, String path) {
            if (step == DataRootMigrationStep.clearEmptyDirectory) {
              // Windows 对只读目录报的就是 5（ERROR_ACCESS_DENIED）。
              throw FileSystemException(
                'Deletion failed',
                path,
                const OSError('Access is denied', 5),
              );
            }
          },
        ),
      ).migrate(world.request(commit: () async {}));
    } on DataRootMigrationException catch (e) {
      error = e;
    }
    expect(error!.message, contains(world.emptyBefore.single));
    expect(error.message, contains('只读'));
    expect(error.message, isNot(contains('被占用')));
    world.verify(error, reason: '只读空目录');
  });

  group('BUG-6371：每一步之后进程消失（断电/强杀），只靠磁盘账本启动恢复', () {
    for (final DataRootPlanShape shape in DataRootPlanShape.values) {
      for (final _Mode mode in <_Mode>[_Mode.rename, _Mode.copy]) {
        test('${shape.name} × ${mode.name}：第 k 次账本落盘后强杀，启动恢复完整且不建空库', () async {
          int k = 1;
          while (true) {
            final _World world = _World(shape, platformFixed: true);
            final File journal = File(
              p.join(world.tmp.path, 'platform_fixed', 'data_root_move.json'),
            );
            bool prefCommitted = false;
            int seen = 0;
            String? crashedEvent;
            try {
              await DataRootMigrator(
                testHooks: DataRootMigratorTestHooks(
                  forceCopyFallback: mode == _Mode.copy,
                  crashAfterJournalWrite: (String event) {
                    seen++;
                    if (seen == k) {
                      crashedEvent = event;
                      return true;
                    }
                    return false;
                  },
                ),
              ).migrate(
                DataRootMigrationRequest(
                  oldDocumentsRoot: world.oldDocs,
                  oldSupportRoot: world.oldSupport,
                  target: world.target,
                  journalFile: journal,
                  documentsTopLevelIncludeNames:
                      shape == DataRootPlanShape.sharedDocuments
                      ? _owned
                      : null,
                  commitLocation: (DataRootMigrationTarget _) async {
                    prefCommitted = true;
                  },
                ),
              );
              // k 已超过本次迁移的全部账本落盘次数。
              expect(journal.existsSync(), isFalse);
              world.dispose();
              break;
            } catch (e) {
              expect(
                isSimulatedPowerLossForTesting(e),
                isTrue,
                reason: '${shape.name}/${mode.name} k=$k: $e',
              );
            }
            expect(
              journal.existsSync(),
              isTrue,
              reason: 'k=$k ($crashedEvent)',
            );

            // 模拟新进程启动：在 AppPaths.resolve() 与开库之前只靠磁盘账本恢复。
            final DataRootMoveRecoveryReport? report =
                await DataRootMigrator.recoverFromJournal(
                  journalFile: journal,
                  isTargetCommitted: (_) async => prefCommitted,
                );
            expect(report, isNotNull, reason: 'k=$k ($crashedEvent)');
            expect(
              journal.existsSync(),
              isFalse,
              reason: 'k=$k ($crashedEvent) 恢复完成后应清理账本',
            );
            final Map<String, Uint8List> after = _World._snapshot(world.tmp);
            final String reason =
                '${shape.name}/${mode.name} k=$k ($crashedEvent) committed=$prefCommitted';
            if (prefCommitted) {
              expect(
                report!.outcome,
                DataRootMoveRecoveryOutcome.completed,
                reason: reason,
              );
              for (final MapEntry<String, Uint8List> e
                  in world.source.entries) {
                if (p.basename(e.key) == 'my_notes.txt') {
                  expect(
                    listEquals(after[e.key], e.value),
                    isTrue,
                    reason: reason,
                  );
                  continue;
                }
                final String moved = world.movedPath(e.key);
                if (e.key.endsWith('.resume')) {
                  expect(after.containsKey(moved), isTrue, reason: reason);
                } else {
                  expect(
                    listEquals(after[moved], e.value),
                    isTrue,
                    reason: reason,
                  );
                }
                expect(after.containsKey(e.key), isFalse, reason: reason);
              }
            } else {
              expect(
                report!.outcome,
                DataRootMoveRecoveryOutcome.rolledBack,
                reason: reason,
              );
              for (final MapEntry<String, Uint8List> e
                  in world.source.entries) {
                expect(
                  listEquals(after[e.key], e.value),
                  isTrue,
                  reason: '$reason：${e.key} 未逐字节恢复',
                );
                if (p.basename(e.key) != 'my_notes.txt') {
                  expect(
                    after.containsKey(world.movedPath(e.key)),
                    isFalse,
                    reason: '$reason：${world.movedPath(e.key)} 不应残留',
                  );
                }
              }
            }
            for (final MapEntry<String, Uint8List> e
                in world.targetBefore.entries) {
              expect(
                listEquals(after[e.key], e.value),
                isTrue,
                reason: '$reason：目标原有文件 ${e.key} 被动过',
              );
            }
            world.dispose();
            k++;
          }
          expect(k, greaterThan(3), reason: '应覆盖多个崩溃点');
        });
      }
    }

    test('账本末尾被断电截断半行时仍能安全恢复，头行损坏则拒绝启动且保留账本', () async {
      final _World world = _World(DataRootPlanShape.wholeTree);
      addTearDown(world.dispose);
      final File journal = File(p.join(world.tmp.path, 'data_root_move.json'));
      try {
        await DataRootMigrator(
          testHooks: DataRootMigratorTestHooks(
            crashAfterJournalWrite: (String event) => event == 'unit',
          ),
        ).migrate(
          DataRootMigrationRequest(
            oldDocumentsRoot: world.oldDocs,
            oldSupportRoot: world.oldSupport,
            target: world.target,
            journalFile: journal,
            documentsTopLevelIncludeNames: null,
            commitLocation: (DataRootMigrationTarget _) async {},
          ),
        );
      } catch (e) {
        expect(isSimulatedPowerLossForTesting(e), isTrue);
      }
      // 末尾追加半截损坏行（模拟写入中途断电）。
      await journal.writeAsString('{"t":"unit","p":0', mode: FileMode.append);
      final DataRootMoveRecoveryReport? report =
          await DataRootMigrator.recoverFromJournal(
            journalFile: journal,
            isTargetCommitted: (_) async => false,
          );
      expect(report?.outcome, DataRootMoveRecoveryOutcome.rolledBack);
      expect(journal.existsSync(), isFalse);
      for (final MapEntry<String, Uint8List> e in world.source.entries) {
        expect(listEquals(File(e.key).readAsBytesSync(), e.value), isTrue);
      }

      // 头行损坏：抛 DataRootMigrationRecoveryException，保留账本，绝不动数据。
      await journal.writeAsString('{broken-header');
      await expectLater(
        () => DataRootMigrator.recoverFromJournal(
          journalFile: journal,
          isTargetCommitted: (_) async => false,
        ),
        throwsA(
          isA<DataRootMigrationRecoveryException>().having(
            (DataRootMigrationRecoveryException e) => e.toString(),
            'toString',
            contains(journal.path),
          ),
        ),
      );
      expect(journal.existsSync(), isTrue);
    });

    /// 跑一次迁移，在 [event] 那条账本落盘后「断电」，返回留下的账本。
    Future<File> crashAt(
      _World world,
      String event, {
      bool copy = false,
    }) async {
      final File journal = File(p.join(world.tmp.path, 'data_root_move.json'));
      try {
        await DataRootMigrator(
          testHooks: DataRootMigratorTestHooks(
            forceCopyFallback: copy,
            crashAfterJournalWrite: (String e) => e == event,
          ),
        ).migrate(
          DataRootMigrationRequest(
            oldDocumentsRoot: world.oldDocs,
            oldSupportRoot: world.oldSupport,
            target: world.target,
            journalFile: journal,
            documentsTopLevelIncludeNames: null,
            commitLocation: (DataRootMigrationTarget _) async {},
          ),
        );
        fail('应在 $event 断电');
      } catch (e) {
        expect(isSimulatedPowerLossForTesting(e), isTrue, reason: '$e');
      }
      return journal;
    }

    test('末行截在多字节字符的每一个字节上都能恢复；坏字节在中间行仍算损坏', () async {
      final List<int> line = utf8.encode('{"t":"unit","p":0,"u":1,"src":"D:/書');
      for (int cut = 1; cut <= 3; cut++) {
        final _World world = _World(DataRootPlanShape.wholeTree);
        final File journal = await crashAt(world, 'unit');
        await journal.writeAsBytes(
          line.sublist(0, line.length - cut),
          mode: FileMode.append,
        );
        final DataRootMoveRecoveryReport? report =
            await DataRootMigrator.recoverFromJournal(
              journalFile: journal,
              isTargetCommitted: (_) async => false,
            );
        expect(
          report?.outcome,
          DataRootMoveRecoveryOutcome.rolledBack,
          reason: 'cut=$cut',
        );
        for (final MapEntry<String, Uint8List> e in world.source.entries) {
          expect(listEquals(File(e.key).readAsBytesSync(), e.value), isTrue);
        }
        world.dispose();
      }

      final _World world = _World(DataRootPlanShape.wholeTree);
      addTearDown(world.dispose);
      final File journal = await crashAt(world, 'unit');
      await journal.writeAsBytes(<int>[
        ...line.sublist(0, line.length - 1),
        ...utf8.encode('\n{"t":"phase","phase":"rebasing"}\n'),
      ], mode: FileMode.append);
      await expectLater(
        DataRootMigrator.recoverFromJournal(
          journalFile: journal,
          isTargetCommitted: (_) async => false,
        ),
        throwsA(isA<DataRootMigrationRecoveryException>()),
      );
      expect(journal.existsSync(), isTrue);
    });

    test('同一份账本并发恢复只跑一次，两边拿到同一个结果；跑完后再调重新读账本', () async {
      final _World world = _World(DataRootPlanShape.wholeTree);
      addTearDown(world.dispose);
      final File journal = await crashAt(world, 'phase:committing', copy: true);
      final Completer<bool> gate = Completer<bool>();
      int asked = 0;
      Future<DataRootMoveRecoveryReport?> recover() =>
          DataRootMigrator.recoverFromJournal(
            journalFile: File(journal.path),
            isTargetCommitted: (_) {
              asked++;
              return gate.future;
            },
          );
      final Future<DataRootMoveRecoveryReport?> first = recover();
      while (asked == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final Future<DataRootMoveRecoveryReport?> second = recover();
      gate.complete(false);
      expect(identical(await first, await second), isTrue);
      expect((await first)!.outcome, DataRootMoveRecoveryOutcome.rolledBack);
      expect(asked, 1);
      expect(await recover(), isNull);
    });

    test('复制完成不单独占一行（不单独刷盘），提交前全部落盘：新位置被别的程序改过的副本不删', () async {
      final _World world = _World(DataRootPlanShape.wholeTree);
      addTearDown(world.dispose);
      final File journal = await crashAt(world, 'phase:committing', copy: true);
      final List<Map<String, Object?>> records = <Map<String, Object?>>[
        for (final String l in journal.readAsLinesSync())
          jsonDecode(l) as Map<String, Object?>,
      ];
      expect(
        records.where((Map<String, Object?> r) => r['t'] == 'copied_done'),
        isEmpty,
      );
      final int files = records
          .where(
            (Map<String, Object?> r) => r['kind'] == 'file' && r['src'] != null,
          )
          .length;
      expect(files, greaterThan(1));
      expect(
        records.expand(
          (Map<String, Object?> r) =>
              r['done'] as List<Object?>? ?? const <Object?>[],
        ),
        hasLength(files),
      );

      final File edited = File(
        world.movedPath(
          p.join(world.oldDocs.path, 'fushi_books', 'B', 'a.html'),
        ),
      )..writeAsStringSync('edited by someone else');
      await DataRootMigrator.recoverFromJournal(
        journalFile: journal,
        isTargetCommitted: (_) async => false,
      );
      expect(edited.readAsStringSync(), 'edited by someone else');
      for (final MapEntry<String, Uint8List> e in world.source.entries) {
        expect(listEquals(File(e.key).readAsBytesSync(), e.value), isTrue);
      }
    });

    test('恢复时旧位置被新文件占住：抛恢复失败异常、写明数据位置并保留账本，不建空库', () async {
      final _World world = _World(DataRootPlanShape.wholeTree);
      addTearDown(world.dispose);
      final File journal = File(p.join(world.tmp.path, 'data_root_move.json'));
      try {
        await DataRootMigrator(
          testHooks: DataRootMigratorTestHooks(
            crashAfterJournalWrite: (String event) =>
                event == 'phase:committing',
          ),
        ).migrate(
          DataRootMigrationRequest(
            oldDocumentsRoot: world.oldDocs,
            oldSupportRoot: world.oldSupport,
            target: world.target,
            journalFile: journal,
            documentsTopLevelIncludeNames: null,
            commitLocation: (DataRootMigrationTarget _) async {},
          ),
        );
      } catch (e) {
        expect(isSimulatedPowerLossForTesting(e), isTrue);
      }
      // 在旧位置放一个内容不同的同名文件，阻挡自动回滚。
      final File blocker =
          File(p.join(world.oldDocs.path, 'fushi_books', 'B', 'a.html'))
            ..createSync(recursive: true)
            ..writeAsStringSync('new-conflicting-content');

      DataRootMigrationRecoveryException? failure;
      try {
        await DataRootMigrator.recoverFromJournal(
          journalFile: journal,
          isTargetCommitted: (_) async => false,
        );
      } on DataRootMigrationRecoveryException catch (e) {
        failure = e;
      }
      expect(failure, isNotNull);
      expect(failure!.retained, isNotEmpty);
      expect(
        failure.toString(),
        contains(world.movedPath(blocker.path)),
        reason: '必须明确写出唯一一份数据的位置',
      );
      expect(journal.existsSync(), isTrue);
      expect(blocker.readAsStringSync(), 'new-conflicting-content');
      expect(File(world.movedPath(blocker.path)).readAsStringSync(), 'book-a');
    });

    test('崩在 committing 窗口且 prefs 已提交时，启动恢复补完清理而不回滚', () async {
      final _World world = _World(DataRootPlanShape.wholeTree);
      addTearDown(world.dispose);
      final File journal = File(p.join(world.tmp.path, 'data_root_move.json'));
      try {
        await DataRootMigrator(
          testHooks: DataRootMigratorTestHooks(
            forceCopyFallback: true,
            crashAfterJournalWrite: (String event) =>
                event == 'phase:committing',
          ),
        ).migrate(
          DataRootMigrationRequest(
            oldDocumentsRoot: world.oldDocs,
            oldSupportRoot: world.oldSupport,
            target: world.target,
            journalFile: journal,
            documentsTopLevelIncludeNames: null,
            commitLocation: (DataRootMigrationTarget _) async {},
          ),
        );
      } catch (e) {
        expect(isSimulatedPowerLossForTesting(e), isTrue);
      }
      final DataRootMoveRecoveryReport? report =
          await DataRootMigrator.recoverFromJournal(
            journalFile: journal,
            // 模拟 commitLocation 刚写完 prefs、还没来得及写 committed 标记就断电。
            isTargetCommitted: (_) async => true,
          );
      expect(report?.outcome, DataRootMoveRecoveryOutcome.completed);
      expect(journal.existsSync(), isFalse);
      for (final MapEntry<String, Uint8List> e in world.source.entries) {
        expect(File(e.key).existsSync(), isFalse, reason: '旧根应已清理: ${e.key}');
        final String moved = world.movedPath(e.key);
        expect(File(moved).existsSync(), isTrue, reason: '新根应完整: $moved');
        if (!e.key.endsWith('.resume')) {
          expect(listEquals(File(moved).readAsBytesSync(), e.value), isTrue);
        }
      }
    });
  });
}
