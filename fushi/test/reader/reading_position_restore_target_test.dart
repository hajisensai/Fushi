import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show readerPositionSaveArgs;
import 'package:fushi_engine/epub/reading_position_machine.dart';

/// TODO-2603（BUG-1386 派生）：恢复目标的生命周期真行为测，跑的是生产的
/// [ReadingPositionMachine]。
///
/// 被守的行为是**一整条会丢用户进度的链**：
///
/// ```
/// 跨章翻进新章（恢复目标 = 章首 0.0/-1）
///   → 恢复落定 → 用户读到章中（实时进度 0.62 / char 1500）
///   → renderer 被 OOM 回收 → 换 key 重建 → 新 WebView 按恢复目标 restore
///   → 恢复完成 → 采样 → 防抖落库
/// ```
///
/// 修复前：恢复目标停在进章快照 `0.0 / -1`，重建 restore 回章首，随后把**章首**如实
/// 落库，覆盖掉 DB 里更靠后的真实进度（不可逆）。
/// 修复后：恢复落定之后每份可信样本同时更新恢复目标，重建 restore 回 0.62/1500，落库值
/// 与重建前逐字相同。落库那一步走生产的 [readerPositionSaveArgs]（`_persistPosition`
/// 用的同一个纯函数），断言的是**真正写进 DB 的那两个值**。
void main() {
  group('恢复目标生命周期：恢复在飞 = 导航目标，恢复落定 = 当前进度', () {
    test('恢复在飞时，旧页面的实时样本不得覆盖尚未消费的导航目标', () {
      final _Reader reader = _Reader();
      reader.beginNavigation(
        chapter: 3,
        target: const ReaderRestoreAnchor(progress: 0.4, charOffset: 900),
      );
      // 旧页面还在屏上，采到的是上一章的位置。
      reader.sample(progress: 0.97, charOffset: 4200);
      expect(
        reader.machine.state.target,
        const ReaderRestoreAnchor(progress: 0.4, charOffset: 900),
        reason: '恢复尚未落定 = 目标还没被消费，样本属于旧页面，绝不能顶掉目标',
      );
    });

    test('恢复落定后，实时进度接管恢复目标；一次性字段（句尾锚 / fragment）清空', () {
      final _Reader reader = _Reader();
      reader.beginNavigation(
        chapter: 3,
        target: const ReaderRestoreAnchor(
          progress: 0,
          charOffset: 800,
          charOffsetEnd: 830,
          fragment: 'sec3',
        ),
      );
      reader.restoreLands();
      reader.sample(progress: 0.62, charOffset: 1500);
      final ReaderRestoreAnchor next = reader.machine.state.target;
      expect(next.progress, 0.62);
      expect(next.charOffset, 1500);
      expect(
        next.isChapterStart,
        isFalse,
        reason: '恢复目标必须跟着用户读到的位置走，否则重建就是回退到章首',
      );
      expect(
        next.charOffsetEnd,
        -1,
        reason: '收藏句整句对齐只对发起它的那次导航有效，不得带进下一次 WebView 创建',
      );
      expect(
        next.fragment,
        isNull,
        reason: '内链 fragment 同理，一次性；否则重建会跳回内链锚点而不是当前位置',
      );
    });
  });

  group('重建不丢进度（TODO-2603 前置 ①）', () {
    test('读到章中 → renderer 死 → 重建恢复：落库位置 = 重建前位置，不是章首', () {
      final _Reader reader = _Reader();
      reader.beginNavigation(
        chapter: 3,
        target: ReaderRestoreAnchor.chapterStart,
      );
      reader.restoreLands();
      expect(reader.restoredTo, ReaderRestoreAnchor.chapterStart);

      reader.sample(progress: 0.31, charOffset: 740);
      reader.sample(progress: 0.62, charOffset: 1500);
      final ({int normCharOffset, int? charOffset}) beforeCrash =
          reader.lastPersisted!;
      expect(beforeCrash.normCharOffset, 6200);
      expect(beforeCrash.charOffset, 1500);

      reader.rendererGoneAndRebuild();

      expect(
        reader.restoredTo.isChapterStart,
        isFalse,
        reason: '重建 restore 必须回到用户读到的位置，回章首就是丢进度',
      );
      expect(reader.restoredTo.charOffset, 1500);
      expect(
        reader.lastPersisted,
        beforeCrash,
        reason:
            '重建后落库的位置必须与重建前逐字相同——'
            '这一条红 = 重建把 DB 里更靠后的真实进度覆盖回退了',
      );
    });

    test('崩溃发生在恢复尚未落定时：落库仍是导航目标，不被旧页面样本污染', () {
      final _Reader reader = _Reader();
      reader.beginNavigation(
        chapter: 3,
        target: ReaderRestoreAnchor.chapterStart,
      );
      reader.restoreLands();
      reader.sample(progress: 0.62, charOffset: 1500);

      // 用户点了目录跳到第 7 章 25% 处，恢复还没落定就死了。
      reader.beginNavigation(
        chapter: 7,
        target: const ReaderRestoreAnchor(progress: 0.25, charOffset: 610),
      );
      reader.sample(progress: 0.97, charOffset: 4200);
      reader.rendererGoneAndRebuild();

      expect(
        reader.restoredTo.charOffset,
        610,
        reason: '恢复在飞期间恢复目标仍是导航目标，重建后接着去目标章位置',
      );
      expect(reader.lastPersisted!.charOffset, 610);
    });
  });
}

/// 位置机加上 WebView / DB 两个 I/O 边界的最小外壳：效果按页面
/// （`reader_fushi/navigation.part.dart` 的 `_dispatchPosition`）的方式执行。
class _Reader {
  final ReadingPositionMachine machine = ReadingPositionMachine();
  final DateTime _now = DateTime.utc(2026, 12, 1);

  /// 新 WebView 实际被 restore 到哪儿（= 引擎装文档那一刻的恢复目标）。
  ReaderRestoreAnchor restoredTo = ReaderRestoreAnchor.chapterStart;

  /// 最后一次真正写进 `reader_positions` 的两个列值。
  ({int normCharOffset, int? charOffset})? lastPersisted;

  void _run(ReadingPositionEvent event) {
    for (final ReadingPositionEffect effect in machine.dispatch(event)) {
      if (effect is PersistScheduled) _persist(effect.anchor);
    }
  }

  void beginNavigation({
    required int chapter,
    required ReaderRestoreAnchor target,
  }) => _run(NavigationStarted(section: chapter, target: target, now: _now));

  void restoreLands() {
    restoredTo = machine.state.target;
    _run(RestoreCompleted(reportedGeneration: machine.state.generation));
  }

  void sample({required double progress, required int charOffset}) => _run(
    ViewportSampled(
      token: machine.state.sampleToken,
      progress: progress,
      charOffset: charOffset,
      cueOwnsPosition: false,
    ),
  );

  /// renderer 死亡处置（`_webViewDeathGuard.flushBeforeRebuild`）：先落盘可信位置，
  /// 再告诉位置机引擎丢失 → 换 key 重建（引擎重新挂上）→ 按恢复目标 restore →
  /// 恢复完成后采到的就是 WebView 当前真实位置。
  void rendererGoneAndRebuild() {
    final ReadingAnchor? flush = machine.state.flushAnchor;
    if (flush != null) _persist(flush);
    _run(const EngineLost());
    _run(EngineAttached(now: _now));
    restoreLands();
    sample(progress: restoredTo.progress, charOffset: restoredTo.charOffset);
  }

  void _persist(ReadingAnchor anchor) {
    machine.dispatch(PersistIssued(anchor: anchor));
    lastPersisted = readerPositionSaveArgs(
      progress: anchor.progress,
      charOffset: anchor.charOffset,
    );
  }
}
