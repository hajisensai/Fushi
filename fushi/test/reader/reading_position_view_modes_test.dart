import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show readerPositionSaveArgs;
import 'package:fushi/src/reader/reader_chapter_install.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/reader/reading_position_driver.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

import 'reading_position_test_host.dart';

/// 三种 view mode（`paginated` / `continuous` / `vn`）下阅读位置的**恢复**与**保存**
/// 行为测。跑的是页面同一份生产接线：效果执行器 [ReadingPositionDriver]（页面的
/// `_dispatchPosition` 就是它）、`onLoadStop` 之后的注入流水线 [runReaderChapterInstall]、
/// 生产的 [ReaderSettings.isContinuousMode]（页面把它喂给位置机的唯一模式判据）与生产
/// 的落库换算 [readerPositionSaveArgs]。
///
/// **边界**：InAppWebView 的平台回调（`onWebViewCreated` / `onLoadStop` / JS handler）
/// 本身在 widget 测试里起不来——要起整页阅读器得有真 EPUB、真开书链和一个会回调的
/// WebView 平台实现，这里不做。这一层只剩「回调 → 发哪个事件 / 调流水线」的一行转发，
/// 由 `reading_position_single_owner_guard_test.dart` 按源码钉住；JS 引擎里三种模式各自
/// 的滚动 / 分页几何不在 Dart 侧，真机复测交合并任务（见 PR）。
///
/// 每种模式都走完整的一生：开书按存档恢复 → 恢复在飞期间旧页面样本作废 → 恢复落定 →
/// 读到新位置落库（重复样本不重复落库）→ 改样式重载（同章重恢复）不回退 → 跨章导航
/// → 退出 flush。模式之间真正不同的只有两处，各自钉死：
/// - 连续模式退出读撞上重排瞬时归零时保留已知位置（TODO-718）；分页 / VN 的 0 是真
///   位置（翻回章首），照实写；
/// - 恢复重锚 / 缩放重锚只在连续模式跑（分页 / VN 有分页 snap 保护）；样式重锚三种
///   模式都跑。
void main() {
  for (final ReaderViewMode mode in ReaderViewMode.values) {
    group('view mode = ${mode.storedName}', () {
      late FushiDatabase db;
      late ReaderSettings settings;

      setUp(() async {
        db = FushiDatabase.forTesting(NativeDatabase.memory());
        settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setViewMode(mode);
      });

      tearDown(() => db.close());

      test(
        '恢复：开书按存档恢复，恢复在飞期间旧样本作废，落定后撤遮罩',
        () => fakeAsync((FakeAsync async) {
          final _Reader reader = _Reader(settings, async);
          reader.openAt(section: 3, progress: 0.4, charOffset: 1200);
          expect(reader.state.contentReady, isFalse, reason: '遮罩挂着');

          reader.engineAttached();
          expect(reader.state.restoreInFlight, isTrue);
          expect(
            reader.engineConfig,
            const ReaderRestoreAnchor(progress: 0.4, charOffset: 1200),
            reason: '新 WebView 按存档的精确锚恢复',
          );
          // 恢复在飞：视口还在程序化滚向锚点，样本不是阅读位置。
          reader.sample(progress: 0.0, charOffset: 0);
          expect(reader.state.committed!.charOffset, 1200);
          expect(reader.persisted, isEmpty, reason: '恢复在飞不落库');

          reader.restoreLands();
          expect(reader.state.contentReady, isTrue);
          expect(reader.state.everReady, isTrue);
          expect(reader.state.restoreInFlight, isFalse);
        }),
      );

      test(
        '保存：读到新位置落库，重复样本不重复落库，落库值走生产换算',
        () => fakeAsync((FakeAsync async) {
          final _Reader reader = _Reader(settings, async)..openAndRestore();
          reader.sample(progress: 0.55, charOffset: 1650);
          expect(reader.persisted, <({int normCharOffset, int? charOffset})>[
            (normCharOffset: 5500, charOffset: 1650),
          ]);
          // 同一位置的轮询样本（差值 < 0.001）不再写库。
          reader.sample(progress: 0.5504, charOffset: 1651);
          expect(reader.persisted, hasLength(1));
          reader.sample(progress: 0.7, charOffset: 2100);
          expect(reader.persisted.last, (
            normCharOffset: 7000,
            charOffset: 2100,
          ));
        }),
      );

      test(
        '改样式重载（同章重恢复）：按当前位置恢复，落库不回退',
        () => fakeAsync((FakeAsync async) {
          final _Reader reader = _Reader(settings, async)..openAndRestore();
          reader.sample(progress: 0.62, charOffset: 1860);
          final ({int normCharOffset, int? charOffset}) before =
              reader.persisted.last;

          reader.reloadWithCurrentSettings(
            snapshot: (progress: 0.62, charOffset: 1860),
          );
          expect(
            reader.engineConfig,
            const ReaderRestoreAnchor(progress: 0.62, charOffset: 1860),
          );
          // 重载在飞时退出：flush 写的仍是重载前的位置。
          expect(reader.flush(), before);

          reader.restoreLands();
          reader.sample(progress: 0.62, charOffset: 1860);
          expect(reader.persisted.last, before, reason: '重载不得把进度写回退');
        }),
      );

      test(
        '跨章导航：新章按目标恢复，落定后的样本落在新章',
        () => fakeAsync((FakeAsync async) {
          final _Reader reader = _Reader(settings, async)..openAndRestore();
          reader.navigate(
            section: 5,
            target: const ReaderRestoreAnchor(progress: 0.25, charOffset: 300),
          );
          expect(reader.state.section, 5);
          expect(reader.state.contentReady, isFalse);
          reader.engineReloadsDocument();
          expect(
            reader.engineConfig,
            const ReaderRestoreAnchor(progress: 0.25, charOffset: 300),
          );
          reader.restoreLands();
          reader.sample(progress: 0.3, charOffset: 360);
          expect(reader.persistedSections.last, 5);
          expect(reader.persisted.last, (
            normCharOffset: 3000,
            charOffset: 360,
          ));
        }),
      );

      test(
        '退出：实时读之后 flush 写的是可信位置（模式差异在章首 0 的取舍）',
        () => fakeAsync((FakeAsync async) {
          final _Reader reader = _Reader(settings, async)..openAndRestore();
          reader.sample(progress: 0.48, charOffset: 1440);

          // 退出那一刻实时读到 0：连续模式下这是重排瞬时归零，分页 / VN 下是真翻回了章首。
          reader.exitRead(progress: 0.0, charOffset: 0);
          final ({int normCharOffset, int? charOffset}) flushed = reader
              .flush();
          if (mode == ReaderViewMode.continuous) {
            expect(flushed, (
              normCharOffset: 4800,
              charOffset: 1440,
            ), reason: 'TODO-718：连续模式重排瞬时归零不得覆盖已知位置');
          } else {
            expect(flushed, (
              normCharOffset: 0,
              charOffset: 0,
            ), reason: '分页 / VN 没有瞬时归零，读到章首就是章首');
          }
        }),
      );

      test(
        '重锚门控：恢复 / 缩放重锚只在连续模式，样式重锚三种模式都跑',
        () => fakeAsync((FakeAsync async) {
          final _Reader reader = _Reader(settings, async)..openAndRestore();
          final bool continuous = mode == ReaderViewMode.continuous;
          expect(reader.mayReanchor(ReanchorKind.restore), continuous);
          expect(reader.mayReanchor(ReanchorKind.uiScale), continuous);
          expect(reader.mayReanchor(ReanchorKind.style), isTrue);
        }),
      );
    });
  }
}

/// 页面的位置接线（生产 [ReadingPositionDriver] + [runReaderChapterInstall]）加一个
/// 记录型宿主。WebView 一侧只模拟「引擎拿到的恢复目标」与「引擎回执」两件事；落库
/// 一侧记下宿主被要求写的锚，按生产换算 [readerPositionSaveArgs] 转成列值。
class _Reader {
  _Reader(this.settings, this._async) {
    host.driver = driver;
  }

  final ReaderSettings settings;
  final FakeAsync _async;
  final RecordingPositionHost host = RecordingPositionHost();
  late final ReadingPositionDriver driver = ReadingPositionDriver(
    host,
    clock: () => DateTime.utc(2026, 12, 1).add(_async.elapsed),
  );

  ReadingPositionState get state => driver.state;

  DateTime get _now => DateTime.utc(2026, 12, 1).add(_async.elapsed);

  /// 引擎最近一次装文档时拿到的恢复目标（`ReaderEngineConfig.initial*`）。
  ReaderRestoreAnchor? engineConfig;

  /// 装载流水线里记下的旁路注入失败（这些不得变成恢复失败）。
  final List<String> sideStepFailures = <String>[];

  /// 真正写进 `reader_positions` 的列值（按写入顺序）。
  List<({int normCharOffset, int? charOffset})> get persisted => host.written
      .map(
        (ReadingAnchor a) => readerPositionSaveArgs(
          progress: a.progress,
          charOffset: a.charOffset,
        ),
      )
      .toList();

  List<int> get persistedSections =>
      host.written.map((ReadingAnchor a) => a.section).toList();

  bool get _continuous => settings.isContinuousMode;

  void openAt({
    required int section,
    required double progress,
    required int charOffset,
  }) => driver.dispatch(
    ResumePointChosen(
      section: section,
      progress: progress,
      charOffset: charOffset,
    ),
  );

  /// `onWebViewCreated` → [EngineAttached]；`onLoadStop` → [DocumentLoadEnded] + 装载流水线
  /// （引擎按位置机的目标恢复；装好之后高亮注入抛错——那不是恢复失败）。
  void engineAttached() {
    driver.dispatch(EngineAttached(now: _now));
    _documentLoaded();
  }

  /// `_loadChapterDirectly`：[DocumentRequested] → 新文档 `onLoadStop`。
  void engineReloadsDocument() {
    driver.dispatch(const DocumentRequested());
    _documentLoaded();
  }

  void _documentLoaded() {
    driver.dispatch(const DocumentLoadEnded());
    final int generation = state.generation;
    runReaderChapterInstall(
      position: driver,
      generation: generation,
      isCurrent: () => state.generation == generation,
      installEngine: () async {
        engineConfig = state.target;
        return ReaderEngineInstallOutcome.installed;
      },
      revealDocument: () async =>
          fail('the engine installed; it removes the cloak itself'),
      sideSteps: <ReaderChapterSideStep>[
        ReaderChapterSideStep(
          'restoreFragmentConsumed',
          () => driver.dispatch(const RestoreFragmentConsumed()),
        ),
        ReaderChapterSideStep(
          'highlights',
          () => throw Exception('HighlightBridge.inject failed'),
        ),
      ],
      logFailure: (String step, Object e, StackTrace s) =>
          sideStepFailures.add(step),
    );
    _async.flushMicrotasks();
    expect(sideStepFailures.last, 'highlights');
    expect(host.failed, isEmpty, reason: '旁路注入失败不是恢复失败');
    expect(state.restoreInFlight, isTrue, reason: '恢复由引擎回执落定');
  }

  /// 引擎回执 `onRestoreComplete`。
  void restoreLands() =>
      driver.dispatch(RestoreCompleted(reportedGeneration: state.generation));

  void openAndRestore() {
    openAt(section: 3, progress: 0.4, charOffset: 1200);
    engineAttached();
    restoreLands();
  }

  /// 一次视口采样，随后读者停留一会儿（防抖落库到点）。
  void sample({required double progress, required int charOffset}) {
    driver.dispatch(
      ViewportSampled(
        token: state.sampleToken,
        progress: progress,
        charOffset: charOffset,
        cueOwnsPosition: false,
      ),
    );
    _async.elapse(const Duration(seconds: 1));
  }

  void exitRead({required double progress, required int charOffset}) =>
      driver.dispatch(
        ViewportSampled(
          token: state.sampleToken,
          progress: progress,
          charOffset: charOffset,
          cueOwnsPosition: false,
          exitProbe: ExitProbe(
            continuousMode: _continuous,
            audioPlaying: false,
          ),
        ),
      );

  void navigate({required int section, required ReaderRestoreAnchor target}) =>
      driver.dispatch(
        NavigationStarted(section: section, target: target, now: _now),
      );

  /// `_reloadWithCurrentSettings`：采一份稳定快照作为同章恢复目标，重装文档。
  void reloadWithCurrentSettings({
    required ({double progress, int charOffset}) snapshot,
  }) {
    navigate(
      section: state.section,
      target: ReaderRestoreAnchor(
        progress: snapshot.progress,
        charOffset: snapshot.charOffset,
      ),
    );
    engineReloadsDocument();
  }

  /// 退出 flush（页面 `_flushPosition` = [ReadingPositionDriver.flush]）。
  ({int normCharOffset, int? charOffset}) flush() {
    driver.flush();
    _async.flushMicrotasks();
    return persisted.last;
  }

  bool mayReanchor(ReanchorKind kind) => state.mayReanchor(
    kind,
    controllerAvailable: true,
    continuousMode: _continuous,
  );
}
