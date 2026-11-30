// native/fushi_fsrs（fsrs-rs C ABI）的真实 FFI 调用测试。
//
// 库定位：环境变量 FUSHI_FSRS_LIB，缺省用本仓 native/fushi_fsrs/prebuilt/<平台>/ 下
// 构建脚本的产物。原生库是硬依赖（native/crates.json 的主机测试库）：加载失败本文件直接判红，不 skip。
@TestOn('vm')
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_srs/src/algorithm.dart';
import 'package:fushi_srs/src/ffi/ffi_fsrs_engine.dart';
import 'package:fushi_srs/src/ffi/fushi_fsrs_library.dart';
import 'package:fushi_srs/src/fsrs_engine.dart';
import 'package:test/test.dart';

/// 本仓构建脚本的默认产物路径（相对 packages/fushi_srs）。
String _defaultPrebuiltPath() {
  final String sep = Platform.pathSeparator;
  final String root = '..$sep..${sep}native${sep}fushi_fsrs${sep}prebuilt';
  if (Platform.isWindows) return '$root${sep}windows-x64${sep}fushi_fsrs.dll';
  if (Platform.isMacOS) return '$root${sep}macos${sep}libfushi_fsrs.dylib';
  return '$root${sep}linux-x64${sep}libfushi_fsrs.so';
}

String _libraryPath() {
  final String? env = Platform.environment[kFushiFsrsLibEnv];
  if (env != null && env.isNotEmpty) return env;
  return File(_defaultPrebuiltPath()).absolute.path;
}

/// 确定性的合成复习数据：每张卡一串评分，间隔随评分增长，含当天内（小数天）复习。
/// 返回值是优化器要的训练集：每张卡到第 k 次评分为止的历史前缀（k ≥ 2）。
SrsFsrsTrainingSet _syntheticItems({required int cards, int seed = 7}) {
  final Random rng = Random(seed);
  final SrsFsrsTrainingSetBuilder items = SrsFsrsTrainingSetBuilder();
  for (int c = 0; c < cards; c++) {
    final List<SrsFsrsReview> history = <SrsFsrsReview>[];
    double interval = 1;
    final int reviews = 3 + rng.nextInt(7);
    for (int i = 0; i < reviews; i++) {
      final double delta;
      if (i == 0) {
        delta = 0;
      } else if (rng.nextDouble() < 0.15) {
        delta = 0.01 + rng.nextDouble() * 0.5; // 当天内复习
      } else {
        delta = (interval * (0.8 + rng.nextDouble() * 0.6)).roundToDouble();
      }
      final double recall = exp(-delta / (interval * 3 + 1));
      final int rating;
      if (rng.nextDouble() > recall * 0.95 + 0.05) {
        rating = 1;
        interval = max(1, interval * 0.3);
      } else {
        rating = 2 + rng.nextInt(3);
        interval = interval * (rating == 2 ? 1.3 : (rating == 3 ? 2.5 : 3.5));
      }
      history.add(SrsFsrsReview(rating: rating, deltaDays: delta));
    }
    final int card = items.addCard(history);
    for (int k = 2; k <= history.length; k++) {
      items.addItem(card, k);
    }
  }
  return items.build();
}

/// 在后台 isolate 里跑一次优化（跨 isolate 共享原生取消 / 进度通道）。
Future<List<double>> _computeInIsolate({
  required String libraryPath,
  required SrsAlgorithm algorithm,
  required SrsFsrsTrainingSet items,
  required int cancelAddress,
  required int progressAddress,
}) {
  return Isolate.run<List<double>>(() {
    final FfiFsrsEngine engine = FfiFsrsEngine.create(libraryPath: libraryPath);
    final NativeSrsOptimizerControl control =
        NativeSrsOptimizerControl.fromAddress(
          cancelAddress: cancelAddress,
          progressAddress: progressAddress,
        );
    return engine.computeParameters(
      algorithm: algorithm,
      items: items,
      control: control,
    );
  });
}

void main() {
  test('点名的库加载不了 => 抛 FushiFsrsUnavailableError，带库名与那条路径', () {
    final String bogus =
        '${Directory.systemTemp.path}'
        '${Platform.pathSeparator}no_such_dir_fushi_fsrs'
        '${Platform.pathSeparator}${FushiFsrs.defaultLibraryName()}';
    final Matcher missing = throwsA(
      isA<FushiFsrsUnavailableError>()
          .having(
            (FushiFsrsUnavailableError e) => e.message,
            'message',
            contains(FushiFsrs.defaultLibraryName()),
          )
          .having(
            (FushiFsrsUnavailableError e) => e.attempts,
            'attempts',
            <String>['$bogus: not found'],
          )
          .having(
            (FushiFsrsUnavailableError e) => '$e',
            'toString',
            allOf(contains(bogus), contains(kFushiFsrsLibEnv)),
          ),
    );
    expect(() => FushiFsrs.load(libraryPath: bogus), missing);
    expect(() => FfiFsrsEngine.create(libraryPath: bogus), missing);
    // 不测「默认规则全落空」：main() 声明下面那组测试时已把真库加载进本进程，
    // Windows 上裸名 LoadLibrary 会直接命中已加载的模块，结论与库在不在磁盘无关。
    // 指向一个存在但不是动态库的文件：点名的就是它，打不开同样报错，不换别的副本。
    final File notALib = File(
      '${Directory.systemTemp.createTempSync('fushi_fsrs_bad').path}'
      '${Platform.pathSeparator}${FushiFsrs.defaultLibraryName()}',
    )..writeAsStringSync('not a library');
    addTearDown(() => notALib.parent.deleteSync(recursive: true));
    expect(
      () => FushiFsrs.load(libraryPath: notALib.path),
      throwsA(
        isA<FushiFsrsUnavailableError>().having(
          (FushiFsrsUnavailableError e) => e.attempts.single,
          'attempt',
          startsWith('${notALib.path}: cannot open'),
        ),
      ),
    );
  });

  test('candidate order: explicit, env, exe dir, bin/../lib, bare name', () {
    final String sep = Platform.pathSeparator;
    final String exe = '${sep}opt${sep}fushi${sep}bin${sep}fushi_server';
    final List<String> candidates = FushiFsrs.libraryCandidates(
      libraryPath: '${sep}explicit$sep${FushiFsrs.defaultLibraryName()}',
      environment: <String, String>{kFushiFsrsLibEnv: '${sep}from_env'},
      executablePath: exe,
    );
    final String name = FushiFsrs.defaultLibraryName();
    expect(candidates, hasLength(5));
    expect(candidates[0], endsWith('explicit$sep$name'));
    expect(candidates[1], '${sep}from_env');
    expect(candidates[2], endsWith('bin$sep$name'));
    expect(candidates[3], endsWith('lib$sep$name'));
    expect(candidates[4], name);
  });

  test(
    'test hosts find the repository prebuilt; shipped executables do not',
    () {
      final String sep = Platform.pathSeparator;
      final String name = FushiFsrs.defaultLibraryName();
      final String platformDir = Platform.isWindows
          ? 'windows-x64'
          : Platform.isMacOS
          ? 'macos'
          : 'linux-x64';
      final Directory repo = Directory.systemTemp.createTempSync(
        'fushi_fsrs_repo',
      );
      addTearDown(() => repo.deleteSync(recursive: true));
      final File lib = File(
        '${repo.path}${sep}native${sep}fushi_fsrs${sep}prebuilt'
        '$sep$platformDir$sep$name',
      )..createSync(recursive: true);
      final Directory cwd = Directory('${repo.path}${sep}fushi${sep}test')
        ..createSync(recursive: true);

      final List<String> asTest = FushiFsrs.libraryCandidates(
        environment: const <String, String>{},
        executablePath: '${sep}sdk${sep}bin${sep}dart',
        currentDirectory: cwd.path,
      );
      expect(asTest[asTest.length - 2], lib.path);
      expect(asTest.last, name);

      // 嵌在主 checkout 里的 worktree（根上是 `.git` 文件）自己缺库：不得越过它的
      // 仓库根去拿主 checkout 的库（原生库是硬依赖，缺了要失败）。
      final Directory worktree = Directory(
        '${repo.path}$sep.claude${sep}worktrees${sep}wt',
      )..createSync(recursive: true);
      File('${worktree.path}$sep.git').writeAsStringSync('gitdir: x');
      final Directory wtCwd = Directory('${worktree.path}${sep}fushi${sep}test')
        ..createSync(recursive: true);
      final List<String> inWorktree = FushiFsrs.libraryCandidates(
        environment: const <String, String>{},
        executablePath: '${sep}sdk${sep}bin${sep}dart',
        currentDirectory: wtCwd.path,
      );
      expect(inWorktree, isNot(contains(lib.path)));

      final List<String> asApp = FushiFsrs.libraryCandidates(
        environment: const <String, String>{},
        executablePath: '${sep}opt${sep}fushi${sep}bin${sep}fushi_server',
        currentDirectory: cwd.path,
      );
      expect(asApp, isNot(contains(lib.path)));
      expect(FushiFsrs.isTestHost(r'C:\sdk\bin\flutter_tester.exe'), isTrue);
      expect(FushiFsrs.isTestHost(r'C:\app\fushi.exe'), isFalse);
    },
  );

  // 带 ID 审计的库（prebuilt/<平台>/id_audit/）：只有调试构建（断言开着）去找，发布 / profile 构建的候选里永远
  // 没有它——它不随包，发布构建就算跑在一个摆着这份库的仓库里也不加载。
  group('the id_audit variant is a debug-build-only candidate', () {
    final String sep = Platform.pathSeparator;
    final String name = FushiFsrs.defaultLibraryName();
    final String platformDir = Platform.isWindows
        ? 'windows-x64'
        : Platform.isMacOS
        ? 'macos'
        : 'linux-x64';
    late Directory repo;
    late File plain;
    late File audited;
    late Directory cwd;

    String prebuiltIn(Directory root) =>
        '${root.path}${sep}native${sep}fushi_fsrs${sep}prebuilt$sep$platformDir';

    setUp(() {
      repo = Directory.systemTemp.createTempSync('fushi_fsrs_audit_repo');
      addTearDown(() => repo.deleteSync(recursive: true));
      File('${repo.path}$sep.git').writeAsStringSync('gitdir: x');
      plain = File('${prebuiltIn(repo)}$sep$name')..createSync(recursive: true);
      audited = File('${prebuiltIn(repo)}$sep$kFushiFsrsIdAuditDir$sep$name')
        ..createSync(recursive: true);
      cwd = Directory('${repo.path}${sep}fushi${sep}test')
        ..createSync(recursive: true);
    });

    test('this test process is a debug build', () {
      expect(FushiFsrs.isDebugBuild, isTrue);
    });

    test('test hosts: the variant comes before the plain prebuilt', () {
      final List<String> c = FushiFsrs.libraryCandidates(
        environment: const <String, String>{},
        executablePath: '${sep}sdk${sep}bin${sep}dart',
        currentDirectory: cwd.path,
        debugBuild: true,
      );
      expect(c.first, audited.path);
      expect(c.indexOf(plain.path), greaterThan(0));
      expect(FushiFsrs.isIdAuditVariantPath(c.first), isTrue);
      expect(FushiFsrs.isIdAuditVariantPath(plain.path), isFalse);
      expect(FushiFsrs.isIdAuditVariantPath(name), isFalse);
      expect(FushiFsrs.isIdAuditVariantPath(null), isFalse);
    });

    test('an explicit path and FUSHI_FSRS_LIB still win', () {
      final List<String> c = FushiFsrs.libraryCandidates(
        libraryPath: '${sep}explicit$sep$name',
        environment: <String, String>{kFushiFsrsLibEnv: '${sep}from_env'},
        executablePath: '${sep}sdk${sep}bin${sep}dart',
        currentDirectory: cwd.path,
        debugBuild: true,
      );
      expect(c[0], endsWith('explicit$sep$name'));
      expect(c[1], '${sep}from_env');
      expect(c[2], audited.path);
    });

    test('a debug app finds it from its build tree, not from the cwd', () {
      for (final String exe in <String>[
        // flutter run -d windows / linux / macos 的产物位置。
        'fushi${sep}build${sep}windows${sep}x64${sep}runner${sep}Debug'
            '${sep}fushi.exe',
        'fushi${sep}build${sep}linux${sep}x64${sep}debug${sep}bundle'
            '${sep}fushi',
        'fushi${sep}build${sep}macos${sep}Build${sep}Products${sep}Debug'
            '${sep}Fushi.app${sep}Contents${sep}MacOS${sep}Fushi',
      ]) {
        final String exePath = '${repo.path}$sep$exe';
        Directory(File(exePath).parent.path).createSync(recursive: true);
        final List<String> c = FushiFsrs.libraryCandidates(
          environment: const <String, String>{},
          executablePath: exePath,
          currentDirectory: Directory.systemTemp.path,
          debugBuild: true,
        );
        expect(c.first, audited.path, reason: exe);
        // 普通 prebuilt 仍然只有测试宿主才从仓库里拿；调试 app 的普通库是随包那份。
        expect(c, isNot(contains(plain.path)), reason: exe);
        expect(c[1], '${File(exePath).parent.path}$sep$name', reason: exe);
      }
    });

    test('release / profile builds never look for it', () {
      final String exePath =
          '${repo.path}${sep}fushi${sep}build${sep}windows${sep}x64'
          '${sep}runner${sep}Release${sep}fushi.exe';
      Directory(File(exePath).parent.path).createSync(recursive: true);
      for (final String exe in <String>[
        exePath,
        '${sep}sdk${sep}bin${sep}dart',
      ]) {
        final List<String> c = FushiFsrs.libraryCandidates(
          environment: const <String, String>{},
          executablePath: exe,
          currentDirectory: cwd.path,
          debugBuild: false,
        );
        expect(c, isNot(contains(audited.path)), reason: exe);
        expect(c.where(FushiFsrs.isIdAuditVariantPath), isEmpty, reason: exe);
      }
    });

    test('FUSHI_FSRS_ID_AUDIT=0 turns it off; other values do not', () {
      List<String> candidates(Map<String, String> env) =>
          FushiFsrs.libraryCandidates(
            environment: env,
            executablePath: '${sep}sdk${sep}bin${sep}dart',
            currentDirectory: cwd.path,
            debugBuild: true,
          );
      expect(
        candidates(const <String, String>{kFushiFsrsIdAuditEnv: '0'}),
        isNot(contains(audited.path)),
      );
      expect(
        candidates(const <String, String>{kFushiFsrsIdAuditEnv: '1'}).first,
        audited.path,
      );
    });

    test('no variant on disk: the candidates are the ones from before', () {
      audited.deleteSync();
      final List<String> c = FushiFsrs.libraryCandidates(
        environment: const <String, String>{},
        executablePath: '${sep}sdk${sep}bin${sep}dart',
        currentDirectory: cwd.path,
        debugBuild: true,
      );
      expect(c.where(FushiFsrs.isIdAuditVariantPath), isEmpty);
      expect(c[c.length - 2], plain.path);
    });

    test('the search stops at the repository root', () {
      // 嵌在主 checkout 里的 worktree 自己没有这份库：不越过它的根去拿主 checkout 那份（别的源码编的）。
      final Directory worktree = Directory('${repo.path}$sep.worktrees${sep}wt')
        ..createSync(recursive: true);
      File('${worktree.path}$sep.git').writeAsStringSync('gitdir: x');
      final Directory wtCwd = Directory('${worktree.path}${sep}fushi${sep}test')
        ..createSync(recursive: true);
      final List<String> c = FushiFsrs.libraryCandidates(
        environment: const <String, String>{},
        executablePath: '${sep}sdk${sep}bin${sep}dart',
        currentDirectory: wtCwd.path,
        debugBuild: true,
      );
      expect(c, isNot(contains(audited.path)));
    });
  });

  final String libraryPath = _libraryPath();
  final FfiFsrsEngine engine = FfiFsrsEngine.create(libraryPath: libraryPath);

  group('FfiFsrsEngine (real native library)', () {
    final FfiFsrsEngine e = engine;

    test('fsrsRev is the pinned fsrs-rs revision', () {
      expect(e.fsrsRev, matches(RegExp(r'^[0-9a-f]{40}$')));
    });

    test(
      'knows its own fsrs-rs revision and the superseded pre-release pin',
      () {
        expect(e.isKnownFsrsRev(e.fsrsRev), isTrue);
        // FSRS-7 发版前钉的 git rev：升级后它产出的参数组仍要照常自动优化。
        expect(
          e.isKnownFsrsRev('0a5737406a0c5c7a5259b144738cbe4a0b649d76'),
          isTrue,
        );
        expect(e.isKnownFsrsRev('0' * 40), isFalse);
      },
    );

    test('defaults have 21 (FSRS-6) / 34 (FSRS-7) parameters', () {
      final List<double> six = e.defaultParams(SrsAlgorithm.fsrs6);
      final List<double> seven = e.defaultParams(SrsAlgorithm.fsrs7);
      expect(six, hasLength(SrsAlgorithm.fsrs6.paramCount));
      expect(six, hasLength(21));
      expect(seven, hasLength(SrsAlgorithm.fsrs7.paramCount));
      expect(seven, hasLength(34));
      expect(
        <double>[...six, ...seven].every((double v) => v.isFinite),
        isTrue,
      );
    });

    test('validate accepts defaults and rejects a wrong count', () {
      for (final SrsAlgorithm a in SrsAlgorithm.values) {
        expect(e.validateParams(a, e.defaultParams(a)), isNull);
      }
      expect(
        e.validateParams(SrsAlgorithm.fsrs7, <double>[1, 2]),
        contains('invalid parameter count'),
      );
      // FSRS-6 的 21 个参数不能当 FSRS-7 用，反之亦然。
      expect(
        e.validateParams(
          SrsAlgorithm.fsrs7,
          e.defaultParams(SrsAlgorithm.fsrs6),
        ),
        isNotNull,
      );
      expect(
        e.validateParams(
          SrsAlgorithm.fsrs6,
          e.defaultParams(SrsAlgorithm.fsrs7),
        ),
        isNotNull,
      );
      // NaN 进不了 JSON，也按不合法报。
      final List<double> nan = e.defaultParams(SrsAlgorithm.fsrs6)
        ..[0] = double.nan;
      expect(e.validateParams(SrsAlgorithm.fsrs6, nan), isNotNull);
    });

    test('wrong parameter count in a call throws SrsFsrsException', () {
      expect(
        () => e.retrievability(
          algorithm: SrsAlgorithm.fsrs6,
          params: <double>[1, 2, 3],
          memory: const SrsMemory(stability: 5, difficulty: 5),
          elapsedDays: 1,
        ),
        throwsA(isA<SrsFsrsException>()),
      );
    });

    test('retrievability decays with elapsed time', () {
      const SrsMemory m = SrsMemory(stability: 10, difficulty: 5);
      double r(double t) => e.retrievability(
        algorithm: SrsAlgorithm.fsrs6,
        params: const <double>[],
        memory: m,
        elapsedDays: t,
      );
      expect(r(0), closeTo(1, 1e-6));
      expect(r(10), closeTo(0.9, 0.02));
      expect(r(30), lessThan(r(10)));
    });

    for (final SrsAlgorithm a in SrsAlgorithm.values) {
      test('computeParameters on synthetic data (${a.wire})', () {
        final NativeSrsOptimizerControl control = NativeSrsOptimizerControl();
        addTearDown(control.dispose);
        final List<double> params = e.computeParameters(
          algorithm: a,
          items: _syntheticItems(cards: 400),
          control: control,
        );
        expect(params, hasLength(a.paramCount));
        expect(params.every((double v) => v.isFinite), isTrue);
        expect(e.validateParams(a, params), isNull);
        final (int done, int total) = control.progress;
        expect(total, greaterThan(0));
        expect(done, lessThanOrEqualTo(total));
        expect(control.cancelled, isFalse);
      }, timeout: const Timeout(Duration(minutes: 5)));

      test('computeParameters is cancellable from another isolate '
          '(${a.wire})', () async {
        // 「运行中途取消」只有取消落在优化还没跑完时才测得到东西，而同一份输入要跑多久取决于机器
        // （BUG-5622：固定 6000 张卡，macOS worker 上优化在进度被读到之前就跑完）。这里不假设机器多快：
        // 只在读到的进度证明「按已观察到的最快速率也至少还要跑 [marginMs]」时才取消；这份输入等不到那样的
        // 时刻（优化自己跑完了）就把输入翻两番重来。断言没变：中途取消 → 抛 isCancelled。
        //
        // 速率的上界：原生 watcher 每 [tickMs] 写一次进度（native/fushi_fsrs/src/lib.rs 的 spawn_watcher，
        // 线程 sleep 只会更长），所以两次读到不同的已完成数之间，原生侧至少过了一个周期。
        const int tickMs = 50;
        const int marginMs = 1000;
        const int maxCards = 6000 * 256;
        bool cancelledMidRun = false;
        for (int cards = 6000; !cancelledMidRun; cards *= 4) {
          expect(
            cards,
            lessThanOrEqualTo(maxCards),
            reason:
                'never saw the optimizer mid-run with ${marginMs}ms left, '
                'even on ${cards ~/ 4} cards',
          );
          final NativeSrsOptimizerControl control = NativeSrsOptimizerControl();
          final Future<List<double>> run = _computeInIsolate(
            libraryPath: libraryPath,
            algorithm: a,
            items: _syntheticItems(cards: cards, seed: 11),
            cancelAddress: control.cancelAddress,
            progressAddress: control.progressAddress,
          );
          bool finished = false;
          final Future<void> watch = run.then(
            (_) => finished = true,
            onError: (Object _) => finished = true,
          );
          int? seen;
          while (!finished) {
            final (int done, int total) = control.progress;
            if (total > 0) {
              final int? before = seen;
              if (before != null && done > before) {
                final int leftMs = (total - done) * tickMs ~/ (done - before);
                if (leftMs >= marginMs) {
                  control.cancel();
                  cancelledMidRun = true;
                  break;
                }
              }
              seen = done;
            }
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          if (cancelledMidRun) {
            expect(control.cancelled, isTrue);
            await expectLater(
              run,
              throwsA(
                isA<SrsFsrsException>().having(
                  (SrsFsrsException x) => x.isCancelled,
                  'isCancelled',
                  isTrue,
                ),
              ),
            );
          } else {
            // 没取消：这一轮必须是正常跑完的（别的失败在这里直接红，不当成「跑得太快」）。
            expect(await run, isNotEmpty);
          }
          await watch;
          control.dispose();
        }
      }, timeout: const Timeout(Duration(minutes: 10)));
    }

    test('an already-cancelled control throws before running', () {
      final NativeSrsOptimizerControl control = NativeSrsOptimizerControl()
        ..cancel();
      addTearDown(control.dispose);
      expect(
        () => e.computeParameters(
          algorithm: SrsAlgorithm.fsrs6,
          items: _syntheticItems(cards: 10),
          control: control,
        ),
        throwsA(isA<SrsFsrsException>()),
      );
    });

    test('computeParameters with no data reports an error', () {
      expect(
        () => e.computeParameters(
          algorithm: SrsAlgorithm.fsrs7,
          items: SrsFsrsTrainingSetBuilder().build(),
        ),
        throwsA(isA<SrsFsrsException>()),
      );
    });

    test('evaluateTimeSeries / evaluate return finite metrics', () {
      final SrsFsrsTrainingSet items = _syntheticItems(cards: 300);
      for (final SrsAlgorithm a in SrsAlgorithm.values) {
        final SrsEvaluation tss = e.evaluateTimeSeries(
          algorithm: a,
          items: items,
        );
        expect(tss.logLoss.isFinite, isTrue, reason: '$a');
        expect(tss.logLoss, greaterThan(0));
        expect(tss.rmseBins.isFinite, isTrue);
        final SrsEvaluation inSample = e.evaluate(
          algorithm: a,
          params: const <double>[],
          items: items,
        );
        expect(inSample.logLoss, greaterThan(0));
        expect(inSample.rmseBins.isFinite, isTrue);
      }
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('zstdDecompress decodes a frame and rejects garbage', () {
      // python: zstandard.ZstdCompressor(level=3).compress(b'Fushi SRS zstd ' * 20)
      final Uint8List frame = Uint8List.fromList(const <int>[
        0x28, 0xb5, 0x2f, 0xfd, 0x60, 0x2c, 0x00, 0xb5, 0x00, 0x00, 0x78, //
        0x46, 0x75, 0x73, 0x68, 0x69, 0x20, 0x53, 0x52, 0x53, 0x20, 0x7a,
        0x73, 0x74, 0x64, 0x20, 0x01, 0x00, 0x1a, 0xa2, 0xce, 0x3a,
      ]);
      final Uint8List? out = FfiFsrsEngine.zstdDecompress(
        frame,
        library: e.library,
      );
      expect(out, isNotNull);
      expect(String.fromCharCodes(out!), 'Fushi SRS zstd ' * 20);
      expect(
        FfiFsrsEngine.zstdDecompress(
          Uint8List.fromList(const <int>[0x28, 0xb5, 0x2f, 0xfd, 0xff]),
          library: e.library,
        ),
        isNull,
      );
      expect(
        FfiFsrsEngine.zstdDecompress(Uint8List(0), library: e.library),
        isNull,
      );
    });
  });

  group('retrievabilityBatch', () {
    final FfiFsrsEngine e = engine;

    for (final SrsAlgorithm a in SrsAlgorithm.values) {
      test('retrievabilityBatch equals per-card calls (${a.wire})', () {
        final List<double> params = e.defaultParams(a);
        final List<SrsMemory> memories = <SrsMemory>[
          for (int i = 0; i < 300; i++)
            SrsMemory(
              stability: 0.3 + (i % 70) * 2.9,
              difficulty: 1 + (i % 10) * 0.9,
              stabilityFast: i.isEven ? null : 0.2 + (i % 13) * 0.7,
            ),
        ];
        final List<double> elapsed = <double>[
          for (int i = 0; i < 300; i++) (i % 47) * 0.37,
        ];
        final List<double> batch = e.retrievabilityBatch(
          algorithm: a,
          params: params,
          memories: memories,
          elapsedDays: elapsed,
        );
        expect(batch, hasLength(300));
        for (int i = 0; i < 300; i++) {
          expect(
            batch[i],
            e.retrievability(
              algorithm: a,
              params: params,
              memory: memories[i],
              elapsedDays: elapsed[i],
            ),
            reason: 'card $i',
          );
        }
      });
    }

    test('retrievabilityBatch: empty input and bad params', () {
      expect(
        e.retrievabilityBatch(
          algorithm: SrsAlgorithm.fsrs7,
          params: const <double>[],
          memories: const <SrsMemory>[],
          elapsedDays: const <double>[],
        ),
        isEmpty,
      );
      expect(
        () => e.retrievabilityBatch(
          algorithm: SrsAlgorithm.fsrs7,
          params: const <double>[1, 2],
          memories: const <SrsMemory>[SrsMemory(stability: 1, difficulty: 5)],
          elapsedDays: const <double>[1],
        ),
        throwsA(isA<SrsFsrsException>()),
      );
    });
  });
}
