import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import 'reader_history_source_corpus.dart';

/// BUG-439 source guard: the shelf batch-delete must count only books whose
/// rows were actually removed, never optimistically `deleted++` and then claim
/// "已删除 N 本". Previously the SRT branch incremented unconditionally after
/// `repo.delete(uid)` regardless of whether any row was deleted, so deleting an
/// orphan/absent entry still inflated the toast count.
void main() {
  group('reader history batch delete honesty (BUG-439)', () {
    test(
      'SRT branch only counts genuine deletions, not optimistic success',
      () {
        final String source = readReaderHistorySource();

        final DartSource history = DartSource.files(readerHistoryFiles());
        final String confirm = history.bodyCode('_batchDeleteConfirm');
        expect(confirm, contains('_runBatchDelete('));
        final String body = history.bodyCode('_runBatchDelete');
        expect(confirm, isNot(contains('await repo.delete(uid')));
        expect(
          body.contains('deleteSrtShelfBook('),
          isTrue,
          reason: 'the SRT branch deletes via deleteSrtShelfBook (BUG-3101)',
        );
        expect(
          body.contains('await repo.delete(uid'),
          isFalse,
          reason: 'BUG-3101：不得在 deleteBook 之后再按 uid 删一次 srt 行',
        );
        // 不写死门控的字面形状：删除结果的类型会随需求扩展。BUG-439 的不变量是
        // **门控本身**——计数器只能由这次删除的返回值决定。
        // gap-novelmisc-7 起逐项执行收进 `runShelfBatchDeleteItems`（每项兜住异常），
        // 计数由每项回调的返回值决定：SRT 分支必须返回这次删除的真实结果。
        expect(
          RegExp(r'return removed(\.\w+)?( > 0)?;').hasMatch(body),
          isTrue,
          reason: 'only real deletions may be counted (BUG-439).',
        );
        expect(
          source.contains('if (await deleteOne(key)) done++;'),
          isTrue,
          reason: '逐项执行器只按回调返回值计数（BUG-439）',
        );
        // 这一条正向匹配就足以钉住 BUG-439：它的原始形态是**删掉门控**、`repo.delete`
        // 之后无条件 `deleted++`；门控一没，上面的正则就不匹配 → 红。（变异实测过。）
      },
    );
  });
}
