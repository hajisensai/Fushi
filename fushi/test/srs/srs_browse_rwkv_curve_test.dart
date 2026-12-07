// 浏览检查器「历史」页：按 RWKV 回忆率排队的卡画 RWKV 的回忆率曲线（上次作答 → 此刻之后 N 天，等分取样），
// 不是 FSRS 曲线；不按 RWKV 排队、没复习过、RWKV 画不了时回 null，由调用方照旧画 FSRS 曲线。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_inspector.dart';
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_collection.dart';
import 'package:fushi_srs/fushi_srs.dart';

class _Recall extends Fake implements SrsCollection {
  _Recall(this.answer);

  final List<double>? Function(List<int> atMs) answer;
  final List<(String, List<int>)> calls = <(String, List<int>)>[];

  @override
  Future<List<double>?> instantRecallAt(String cardId, List<int> atMs) async {
    calls.add((cardId, atMs));
    return answer(atMs);
  }
}

SrsBrowseRow _row({
  required SrsBrowseDue due,
  int? lastReviewAt,
  int? intervalDays = 12,
}) => SrsBrowseRow(
  cardId: 'c1',
  noteId: 'n1',
  sortText: '猫',
  deckName: 'Default',
  deckId: 'deck',
  noteTypeName: 'Fushi',
  templateName: 'Card 1',
  templateCount: 1,
  queue: SrsQueue.review,
  due: due,
  flag: 0,
  isSuspended: false,
  isBuried: false,
  hasPendingDecision: false,
  cardCount: 1,
  tags: const <String>[],
  reps: 6,
  lapses: 0,
  intervalDays: intervalDays,
  difficulty: 5,
  retention: 0.9,
  addedAt: 0,
  modifiedAt: 0,
  lastReviewAt: lastReviewAt,
  fieldPreview: const <String>[],
  fieldPreviewNames: const <String>[],
  imageRef: null,
  audioRef: null,
  sourceKey: null,
  sourceKind: null,
  sourceData: null,
);

const int _day = Duration.millisecondsPerDay;

void main() {
  test('RWKV 排队的卡：从上次作答到此刻之后 N 天等分取样，值是 RWKV 回忆率', () async {
    final _Recall store = _Recall(
      (List<int> at) => <double>[
        for (int i = 0; i < at.length; i++) 1 - i / 100,
      ],
    );
    final List<({int atMs, double r})>? curve = await srsBrowseRwkvCurve(
      store: store,
      row: _row(
        due: const SrsBrowseDueByRecall(dueNow: false),
        lastReviewAt: 10 * _day,
      ),
      nowMs: 20 * _day,
      futureDays: 10,
      samples: 4,
    );
    expect(store.calls.single.$1, 'c1');
    expect(store.calls.single.$2, <int>[
      10 * _day,
      15 * _day,
      20 * _day,
      25 * _day,
      30 * _day,
    ]);
    expect(curve!.map((({int atMs, double r}) p) => p.r), <double>[
      1,
      0.99,
      0.98,
      0.97,
      0.96,
    ]);
    expect(curve.first.atMs, 10 * _day);
    expect(curve.last.atMs, 30 * _day);
  });

  test('不按 RWKV 排队 / 没复习过 / RWKV 画不了：null，不问 RWKV 或照旧回落', () async {
    final _Recall store = _Recall((List<int> at) => null);
    expect(
      await srsBrowseRwkvCurve(
        store: store,
        row: _row(due: const SrsBrowseDueInDays(3), lastReviewAt: 0),
        nowMs: _day,
        futureDays: 7,
      ),
      isNull,
    );
    expect(
      await srsBrowseRwkvCurve(
        store: store,
        row: _row(due: const SrsBrowseDueByRecall(dueNow: true)),
        nowMs: _day,
        futureDays: 7,
      ),
      isNull,
    );
    expect(store.calls, isEmpty, reason: 'FSRS 卡 / 没复习过的卡不问 RWKV');
    expect(
      await srsBrowseRwkvCurve(
        store: store,
        row: _row(
          due: const SrsBrowseDueByRecall(dueNow: true),
          lastReviewAt: 0,
        ),
        nowMs: _day,
        futureDays: 7,
      ),
      isNull,
      reason: 'RWKV 打不了分：回落到 FSRS 曲线',
    );
  });

  test('曲线往后画几天：间隔 ×1.5（至少 7）；RWKV 卡没有间隔时按离上次作答的天数', () {
    expect(
      srsBrowseCurveFutureDays(
        row: _row(due: const SrsBrowseDueInDays(3), intervalDays: 20),
        nowMs: 0,
      ),
      30,
    );
    expect(
      srsBrowseCurveFutureDays(
        row: _row(due: const SrsBrowseDueInDays(3), intervalDays: 2),
        nowMs: 0,
      ),
      7,
    );
    expect(
      srsBrowseCurveFutureDays(
        row: _row(
          due: const SrsBrowseDueByRecall(dueNow: false),
          intervalDays: null,
          lastReviewAt: 10 * _day,
        ),
        nowMs: 50 * _day,
      ),
      60,
      reason: '40 days since the last answer',
    );
    expect(
      srsBrowseCurveFutureDays(
        row: _row(due: const SrsBrowseDueNone(), intervalDays: null),
        nowMs: _day,
      ),
      7,
    );
  });
}
