// 浏览页的到期显示（到期列 / 检查器「下次复习」= srsBrowseDueText，手机行状态标签 = srsBrowseCardStatus +
// srsBrowseCardStatusTone）按 SrsBrowseRow.due 穷举：按 RWKV 回忆率排队的复习卡只有 RWKV 此刻会出时才算
// 今天到期，否则显示「复习中（RWKV）」。以前三处都把「没有到期天数」读成今天到期，整个 RWKV 牌组在浏览里
// 显示成今天到期，复习页却一张不出。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_card_tile.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_dialogs.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_srs/fushi_srs.dart';

SrsBrowseRow _row({
  required SrsQueue? queue,
  required SrsBrowseDue due,
  bool suspended = false,
}) => SrsBrowseRow(
  cardId: 'c',
  noteId: 'n',
  sortText: '猫',
  deckName: 'Default',
  deckId: 'deck',
  noteTypeName: 'Fushi',
  templateName: 'Card 1',
  templateCount: 1,
  queue: queue,
  due: due,
  flag: 0,
  isSuspended: suspended,
  isBuried: false,
  hasPendingDecision: false,
  cardCount: 1,
  tags: const <String>[],
  reps: 6,
  lapses: 0,
  intervalDays: 12,
  difficulty: null,
  retention: null,
  addedAt: 0,
  modifiedAt: 0,
  lastReviewAt: null,
  fieldPreview: const <String>[],
  fieldPreviewNames: const <String>[],
  imageRef: null,
  audioRef: null,
  sourceKey: null,
  sourceKind: null,
  sourceData: null,
);

void main() {
  test('RWKV 回忆率排队、此刻不出：不是今天到期，显示复习中（RWKV）、中性色', () {
    final SrsBrowseRow r = _row(
      queue: SrsQueue.review,
      due: const SrsBrowseDueByRecall(dueNow: false),
    );
    expect(srsBrowseDueText(r), t.srs_status_review_by_recall);
    expect(srsBrowseCardStatus(r), t.srs_status_review_by_recall);
    expect(srsBrowseCardStatusTone(r), FushiTagTone.neutral);
  });

  test('RWKV 回忆率排队、此刻会出：今天到期、成功色', () {
    final SrsBrowseRow r = _row(
      queue: SrsQueue.review,
      due: const SrsBrowseDueByRecall(dueNow: true),
    );
    expect(srsBrowseDueText(r), t.srs_browse_due_today);
    expect(srsBrowseCardStatus(r), t.srs_status_due);
    expect(srsBrowseCardStatusTone(r), FushiTagTone.success);
  });

  test('按到期日：逾期 / 今天是今天到期，以后是 N 天后', () {
    for (final int days in <int>[-3, 0]) {
      final SrsBrowseRow r = _row(
        queue: SrsQueue.review,
        due: SrsBrowseDueInDays(days),
      );
      expect(srsBrowseDueText(r), t.srs_browse_due_today);
      expect(srsBrowseCardStatus(r), t.srs_status_due);
      expect(srsBrowseCardStatusTone(r), FushiTagTone.success);
    }
    final SrsBrowseRow later = _row(
      queue: SrsQueue.review,
      due: const SrsBrowseDueInDays(12),
    );
    expect(srsBrowseDueText(later), t.srs_status_review_in(n: 12));
    expect(srsBrowseCardStatus(later), t.srs_status_review_in(n: 12));
    expect(srsBrowseCardStatusTone(later), FushiTagTone.neutral);
  });

  test('没有到期：新卡显示新卡；卡已不在的行不显示今天到期', () {
    final SrsBrowseRow fresh = _row(
      queue: SrsQueue.newCard,
      due: const SrsBrowseDueNone(),
    );
    expect(srsBrowseDueText(fresh), t.srs_status_new);
    expect(srsBrowseCardStatus(fresh), t.srs_status_new);
    final SrsBrowseRow gone = _row(queue: null, due: const SrsBrowseDueNone());
    expect(srsBrowseDueText(gone), '—');
    expect(srsBrowseCardStatus(gone), '—');
    expect(srsBrowseCardStatusTone(gone), FushiTagTone.neutral);
  });

  test('暂停优先于到期状态', () {
    final SrsBrowseRow r = _row(
      queue: SrsQueue.review,
      due: const SrsBrowseDueByRecall(dueNow: true),
      suspended: true,
    );
    expect(srsBrowseCardStatus(r), t.srs_status_suspended);
    expect(srsBrowseCardStatusTone(r), FushiTagTone.neutral);
  });
}
