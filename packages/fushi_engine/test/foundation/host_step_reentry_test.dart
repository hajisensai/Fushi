import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/host_step_reentry.dart';

/// 宿主文件步骤重入判定（`support/host_step_reentry.dart`）自身既能判绿也能判红，对齐
/// 守卫两个方向都拦得住。
///
/// 被测对象是照 `host_steps.dart` 崩溃纪律写的玩具步骤：把 `<dataDir>/legacy.txt` 搬进
/// `<dataDir>/moved/legacy.txt`，库里记一条。
/// - 按纪律写（复制成暂存件 → 库事务 → 转正暂存件 → 删源，两步收尾各自幂等、互不依赖）：
///   三个注入点崩溃后重跑都与一次跑完相同 → 判定通过；
/// - 违反纪律（prepare 里先删源、内容只留在内存里，收尾才落盘）：库提交前崩溃就永久丢内容
///   → 判定必须失败；
/// - 删源依赖暂存件还在（只有本次真的转正了才删源）：转正后、删源前崩溃，重入时暂存件早已
///   转正、源永远留着 → 判定必须失败。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_host_reentry_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上后台 isolate 的句柄可能晚一步释放，残留无害。
    }
  });

  const HostStepReentryCase reentryCase = HostStepReentryCase(
    prepare: _layLegacyFile,
  );

  test('按崩溃纪律写的步骤：复制后 / 库提交后 / 删源前崩溃，重跑与一次跑完相同', () async {
    await expectHostStepCrashReentrant(
      side: HostStepSide.server,
      id: V183HostStepId.d2LayoutServer,
      reentryCase: reentryCase,
      assemble: (Directory dataDir) => <HostStep>[_ToyMove(dataDir)],
      workDir: tmp,
    );
  });

  test('先删源、收尾才落盘：判定失败', () async {
    await expectLater(
      expectHostStepCrashReentrant(
        side: HostStepSide.server,
        id: V183HostStepId.d2LayoutServer,
        reentryCase: reentryCase,
        assemble: (Directory dataDir) => <HostStep>[
          _ToyMove(dataDir, deleteSourceInPrepare: true),
        ],
        workDir: tmp,
      ),
      throwsA(isA<TestFailure>()),
    );
  });

  test('删源依赖暂存件还在：判定失败（转正后、删源前崩溃，源永远留着）', () async {
    await expectLater(
      expectHostStepCrashReentrant(
        side: HostStepSide.server,
        id: V183HostStepId.d2LayoutServer,
        reentryCase: reentryCase,
        assemble: (Directory dataDir) => <HostStep>[
          _ToyMove(dataDir, removeSourceOnlyAfterPromote: true),
        ],
        workDir: tmp,
      ),
      throwsA(isA<TestFailure>()),
    );
  });

  group('对齐守卫', () {
    List<HostStep> implemented(Directory dataDir) => <HostStep>[
      _ToyMove(dataDir),
    ];
    List<HostStep> pending(Directory _) => const <HostStep>[
      PendingHostStep(V183HostStepId.d2LayoutServer),
    ];

    test('实现了却没登记重入用例 → 报出该步骤', () {
      expect(
        unregisteredFileHostSteps(
          implemented,
          const <V183HostStepId, HostStepReentryCase>{},
        ),
        <V183HostStepId>{V183HostStepId.d2LayoutServer},
      );
      expect(
        staleHostStepCases(
          implemented,
          const <V183HostStepId, HostStepReentryCase>{
            V183HostStepId.d2LayoutServer: reentryCase,
          },
        ),
        isEmpty,
      );
    });

    test('登记了用例、清单里却还是 PendingHostStep → 报出该登记', () {
      expect(
        staleHostStepCases(pending, const <V183HostStepId, HostStepReentryCase>{
          V183HostStepId.d2LayoutServer: reentryCase,
        }),
        <V183HostStepId>{V183HostStepId.d2LayoutServer},
      );
      expect(
        unregisteredFileHostSteps(
          pending,
          const <V183HostStepId, HostStepReentryCase>{},
        ),
        isEmpty,
      );
    });
  });
}

void _layLegacyFile(Directory dataDir) =>
    File(p.join(dataDir.path, 'legacy.txt')).writeAsStringSync('payload');

/// 玩具宿主文件步骤：`legacy.txt` → `moved/legacy.txt`，库里记一条。
final class _ToyMove extends FileHostStep {
  _ToyMove(
    this.dataDir, {
    this.deleteSourceInPrepare = false,
    this.removeSourceOnlyAfterPromote = false,
  }) : super(V183HostStepId.d2LayoutServer);

  final Directory dataDir;

  /// 违反崩溃纪律：prepare 里读出内容后先删源，内容只留在内存里，收尾才落盘。
  final bool deleteSourceInPrepare;

  /// 违反收尾契约：删源以转正为前提（只有本实例这次真的把暂存件转正了才删源）。一次跑完
  /// 看不出问题；转正后、删源前崩溃，重入时暂存件已不在、转正什么都不做，源就永远留着。
  final bool removeSourceOnlyAfterPromote;

  String? _carried;
  bool _promotedNow = false;

  File get _source => File(p.join(dataDir.path, 'legacy.txt'));
  File get _staged => File(p.join(dataDir.path, 'moved', 'legacy.txt.staged'));
  File get _target => File(p.join(dataDir.path, 'moved', 'legacy.txt'));

  @override
  Future<void> prepare() async {
    if (!_source.existsSync()) return;
    if (deleteSourceInPrepare) {
      _carried = _source.readAsStringSync();
      _source.deleteSync();
      return;
    }
    _staged.parent.createSync(recursive: true);
    _source.copySync(_staged.path);
  }

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS toy_host_moves (name TEXT PRIMARY KEY)',
    );
    await db.customStatement(
      "INSERT OR IGNORE INTO toy_host_moves (name) VALUES ('legacy.txt')",
    );
    return const <String, Object?>{'moved': 1};
  }

  @override
  Future<void> promoteStaged() async {
    if (deleteSourceInPrepare) {
      _target.parent.createSync(recursive: true);
      if (!_target.existsSync()) _target.writeAsStringSync(_carried ?? '');
      return;
    }
    if (!_staged.existsSync()) return;
    _staged.renameSync(_target.path);
    _promotedNow = true;
  }

  @override
  Future<void> removeSource() async {
    if (removeSourceOnlyAfterPromote && !_promotedNow) return;
    if (_source.existsSync()) _source.deleteSync();
  }
}
