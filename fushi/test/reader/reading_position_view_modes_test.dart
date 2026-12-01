import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show readerPositionSaveArgs;
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

/// 三种 view mode（`paginated` / `continuous` / `vn`）下阅读位置的**恢复**与**保存**
/// 行为测，跑的是生产的 [ReadingPositionMachine]、生产的 [ReaderSettings.isContinuousMode]
/// （页面把它喂给位置机的唯一模式判据）与生产的落库换算 [readerPositionSaveArgs]。
///
/// 每种模式都走完整的一生：开书按存档恢复 → 恢复在飞期间旧页面样本作废 → 恢复落定 →
/// 读到新位置落库（重复样本不重复落库）→ 改样式重载（同章重恢复）不回退 → 跨章导航
/// → 退出 flush。模式之间真正不同的只有两处，各自钉死：
/// - 连续模式退出读撞上重排瞬时归零时保留已知位置（TODO-718）；分页 / VN 的 0 是真
///   位置（翻回章首），照实写；
/// - 恢复重锚 / 缩放重锚只在连续模式跑（分页 / VN 有分页 snap 保护）；样式重锚三种
///   模式都跑。
void main() {
  for (final String mode in <String>['paginated', 'continuous', 'vn']) {
    group('view mode = $mode', () {
      late FushiDatabase db;
      late ReaderSettings settings;

      setUp(() async {
        db = FushiDatabase.forTesting(NativeDatabase.memory());
        settings = ReaderSettings(db);
        await settings.refreshFromDb();
        await settings.setViewMode(mode);
      });

      tearDown(() => db.close());

      test('恢复：开书按存档恢复，恢复在飞期间旧样本作废，落定后撤遮罩', () {
        final _Reader reader = _Reader(settings);
        reader.openAt(section: 3, progress: 0.4, charOffset: 1200);
        expect(reader.machine.state.contentReady, isFalse, reason: '遮罩挂着');

        reader.engineAttached();
        expect(reader.machine.state.restoreInFlight, isTrue);
        expect(
          reader.engineConfig,
          const ReaderRestoreAnchor(progress: 0.4, charOffset: 1200),
          reason: '新 WebView 按存档的精确锚恢复',
        );
        // 恢复在飞：视口还在程序化滚向锚点，样本不是阅读位置。
        reader.sample(progress: 0.0, charOffset: 0);
        expect(reader.machine.state.committed!.charOffset, 1200);
        expect(reader.persisted, isEmpty, reason: '恢复在飞不落库');

        reader.restoreLands();
        expect(reader.machine.state.contentReady, isTrue);
        expect(reader.machine.state.everReady, isTrue);
        expect(reader.machine.state.restoreInFlight, isFalse);
      });

      test('保存：读到新位置落库，重复样本不重复落库，落库值走生产换算', () {
        final _Reader reader = _Reader(settings)..openAndRestore();
        reader.sample(progress: 0.55, charOffset: 1650);
        expect(reader.persisted, <({int normCharOffset, int? charOffset})>[
          (normCharOffset: 5500, charOffset: 1650),
        ]);
        // 同一位置的轮询样本（差值 < 0.001）不再写库。
        reader.sample(progress: 0.5504, charOffset: 1651);
        expect(reader.persisted, hasLength(1));
        reader.sample(progress: 0.7, charOffset: 2100);
        expect(reader.persisted.last, (normCharOffset: 7000, charOffset: 2100));
      });

      test('改样式重载（同章重恢复）：按当前位置恢复，落库不回退', () {
        final _Reader reader = _Reader(settings)..openAndRestore();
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
      });

      test('跨章导航：新章按目标恢复，落定后的样本落在新章', () {
        final _Reader reader = _Reader(settings)..openAndRestore();
        reader.navigate(
          section: 5,
          target: const ReaderRestoreAnchor(progress: 0.25, charOffset: 300),
        );
        expect(reader.machine.state.section, 5);
        expect(reader.machine.state.contentReady, isFalse);
        reader.engineReloadsDocument();
        expect(
          reader.engineConfig,
          const ReaderRestoreAnchor(progress: 0.25, charOffset: 300),
        );
        reader.restoreLands();
        reader.sample(progress: 0.3, charOffset: 360);
        expect(reader.persistedSections.last, 5);
        expect(reader.persisted.last, (normCharOffset: 3000, charOffset: 360));
      });

      test('退出：实时读之后 flush 写的是可信位置（模式差异在章首 0 的取舍）', () {
        final _Reader reader = _Reader(settings)..openAndRestore();
        reader.sample(progress: 0.48, charOffset: 1440);

        // 退出那一刻实时读到 0：连续模式下这是重排瞬时归零，分页 / VN 下是真翻回了章首。
        reader.exitRead(progress: 0.0, charOffset: 0);
        final ({int normCharOffset, int? charOffset}) flushed = reader.flush();
        if (mode == 'continuous') {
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
      });

      test('重锚门控：恢复 / 缩放重锚只在连续模式，样式重锚三种模式都跑', () {
        final _Reader reader = _Reader(settings)..openAndRestore();
        final bool continuous = mode == 'continuous';
        expect(reader.mayReanchor(ReanchorKind.restore), continuous);
        expect(reader.mayReanchor(ReanchorKind.uiScale), continuous);
        expect(reader.mayReanchor(ReanchorKind.style), isTrue);
      });
    });
  }
}

/// 位置机加上 WebView / DB 两个 I/O 边界的最小外壳：效果按页面
/// （`reader_fushi/navigation.part.dart` 的 `_dispatchPosition`）的方式执行，模式判据
/// 按页面的方式取（`_settings?.isContinuousMode == true`）。
class _Reader {
  _Reader(this.settings);

  final ReaderSettings settings;
  final ReadingPositionMachine machine = ReadingPositionMachine();
  final DateTime _now = DateTime.utc(2026, 12, 1);

  /// 引擎最近一次装文档时拿到的恢复目标（`ReaderEngineConfig.initial*`）。
  ReaderRestoreAnchor? engineConfig;

  /// 真正写进 `reader_positions` 的列值（按写入顺序）。
  final List<({int normCharOffset, int? charOffset})> persisted =
      <({int normCharOffset, int? charOffset})>[];
  final List<int> persistedSections = <int>[];

  bool get _continuous => settings.isContinuousMode;

  void _run(ReadingPositionEvent event) {
    for (final ReadingPositionEffect effect in machine.dispatch(event)) {
      if (effect is PersistScheduled) _persist(effect.anchor);
    }
  }

  void openAt({
    required int section,
    required double progress,
    required int charOffset,
  }) => _run(
    ResumePointChosen(
      section: section,
      progress: progress,
      charOffset: charOffset,
    ),
  );

  void engineAttached() {
    _run(EngineAttached(now: _now));
    engineConfig = machine.state.target;
  }

  void engineReloadsDocument() {
    _run(const DocumentRequested());
    engineConfig = machine.state.target;
    _run(const DocumentLoadEnded());
  }

  void restoreLands() =>
      _run(RestoreCompleted(reportedGeneration: machine.state.generation));

  void openAndRestore() {
    openAt(section: 3, progress: 0.4, charOffset: 1200);
    engineAttached();
    restoreLands();
  }

  void sample({required double progress, required int charOffset}) => _run(
    ViewportSampled(
      token: machine.state.sampleToken,
      progress: progress,
      charOffset: charOffset,
      cueOwnsPosition: false,
    ),
  );

  void exitRead({required double progress, required int charOffset}) => _run(
    ViewportSampled(
      token: machine.state.sampleToken,
      progress: progress,
      charOffset: charOffset,
      cueOwnsPosition: false,
      exitProbe: ExitProbe(continuousMode: _continuous, audioPlaying: false),
    ),
  );

  void navigate({required int section, required ReaderRestoreAnchor target}) =>
      _run(NavigationStarted(section: section, target: target, now: _now));

  /// `_reloadWithCurrentSettings`：采一份稳定快照作为同章恢复目标，重装文档。
  void reloadWithCurrentSettings({
    required ({double progress, int charOffset}) snapshot,
  }) {
    navigate(
      section: machine.state.section,
      target: ReaderRestoreAnchor(
        progress: snapshot.progress,
        charOffset: snapshot.charOffset,
      ),
    );
    engineReloadsDocument();
  }

  /// 退出 flush（`_flushPosition`）：只写位置机给的可信位置。
  ({int normCharOffset, int? charOffset}) flush() {
    final ReadingAnchor anchor = machine.state.flushAnchor!;
    _persist(anchor);
    return persisted.last;
  }

  bool mayReanchor(ReanchorKind kind) => machine.state.mayReanchor(
    kind,
    controllerAvailable: true,
    continuousMode: _continuous,
  );

  void _persist(ReadingAnchor anchor) {
    machine.dispatch(PersistIssued(anchor: anchor));
    persistedSections.add(anchor.section);
    persisted.add(
      readerPositionSaveArgs(
        progress: anchor.progress,
        charOffset: anchor.charOffset,
      ),
    );
  }
}
