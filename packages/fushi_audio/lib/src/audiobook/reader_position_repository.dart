import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'reader_position_model.dart';

/// 阅读位置持久化。键为书稳定身份（v82 起 = EpubBooks.uid；非 epub 域沿用其
/// 既有稳定键）。
class ReaderPositionRepository {
  const ReaderPositionRepository(this._db);

  final FushiDatabase _db;

  Future<ReaderPosition?> findByBookUid(String bookUid) async {
    final row = await _db.getReaderPosition(bookUid);
    if (row == null) return null;
    return _rowToModel(row);
  }

  /// 全部阅读位置按 bookUid 建表（书架列书一次取完，替代每本一查的 N+1）。
  Future<Map<String, ReaderPosition>> findAllByBookUid() async {
    final List<ReaderPositionRow> rows = await _db.getAllReaderPositions();
    return <String, ReaderPosition>{
      for (final ReaderPositionRow row in rows) row.bookUid: _rowToModel(row),
    };
  }

  /// 本机阅读器「此刻读到这里」的落库口（EPUB / PDF / 漫画书级位置 / Kavita 采用）。
  ///
  /// **位置没变就不写、`updatedAt` 原样**（BUG-5630）：阅读位置跨设备（互联实时
  /// 进度、云同步）按 `updatedAt` 新者胜，书架「最近阅读」也按它排；只开书不读就关、
  /// 或窗口就绪 / 重排后把原地不动的位置再报一遍，若照样换新戳，这台设备会盖掉别的
  /// 设备更远的进度、把书顶到最近阅读前面。「位置」= 落库后的 section、量化分数
  /// （`normCharOffset`）与精确锚（`charOffset`，漫画条漫里装页内千分比偏移）三列：
  /// - 三列全同 → 不写；
  /// - section 与分数同、只是补上了原来没有的精确锚（或反之失效成 -1）→ 写锚、
  ///   戳原样：同一位置多了 / 少了一项坐标，不是一次阅读（同步采用来的位置只有
  ///   分数，开书落在同处量出锚就是这种）；
  /// - 其余（换 section、分数变、两个已知锚不同）→ 真移动，照常写并换新戳。
  ///
  /// 返回这次是不是一次**移动**（换了新戳）。读-比较-写在一个事务里，与同步落地
  /// （`upsertReaderPositionIfUnchanged`）互斥。
  ///
  /// 要带自己的时间戳写入的路径（同步采用、互联 host 落地、重置进度、外部导入）
  /// 不走这里，直接用 [FushiDatabase.upsertReaderPosition]。
  Future<bool> save({
    required String bookUid,
    required int sectionIndex,
    required int normCharOffset,
    int? charOffset,
  }) => _db.transaction(() async {
    final ReaderPositionRow? existing = await _db.getReaderPosition(bookUid);
    // TODO-1292 / BUG（退出图1重进图2）：char_offset（精确锚）与 norm_char_offset（分数）
    // 是同一位置的两套坐标，恢复时精确锚优先（reader shell 在 initialCharOffset>=0 时走
    // restoreToCharOffset）。此前同 section 传 null（WebView 当帧算不出精确偏移：竖排/ruby
    // caret 失败、或有声书 cue 派生位置恒无精确偏移）一律 Value.absent 保留旧精确锚，却照常
    // 更新分数——于是滚动/播放推进了 norm_char_offset，精确锚仍停在上次能测到的旧位置。恢复
    // 优先精确锚 → 落到旧位置（图2），而不是退出时的当前位置（图1）。
    //
    // 不变量修正：精确锚绝不能比分数陈旧。同 section 无新精确锚时，仅当位置**未移动**
    // （norm_char_offset 不变，即当帧只是测不到、位置没变的瞬态）才保留旧锚；一旦分数变化
    // 说明位置真的推进了但没有对应的新精确锚 → 旧锚已陈旧，置 -1 失效，恢复回退到（始终最新的）
    // 分数。跨 section 照旧失效。（瞬态 reflow 归零由上游 stableProgressInvocation 的
    // _reanchorPending 门控与 _syncPositionFromWebViewProgress 的 transientZero 守卫拦在落库前，
    // 不会以「分数归零 + 无精确锚」的形式到达这里。）
    final Value<int> charOffsetValue;
    if (charOffset != null) {
      charOffsetValue = Value(charOffset);
    } else if (existing == null || existing.sectionIndex != sectionIndex) {
      charOffsetValue = const Value(-1);
    } else if (existing.normCharOffset != normCharOffset) {
      charOffsetValue = const Value(-1);
    } else {
      charOffsetValue = const Value.absent();
    }
    final bool samePlace =
        existing != null &&
        existing.sectionIndex == sectionIndex &&
        existing.normCharOffset == normCharOffset;
    if (samePlace) {
      final int nextCharOffset = charOffsetValue.present
          ? charOffsetValue.value
          : existing.charOffset;
      if (nextCharOffset == existing.charOffset) return false;
      if (nextCharOffset < 0 || existing.charOffset < 0) {
        await _db.upsertReaderPosition(
          ReaderPositionsCompanion(
            bookUid: Value(bookUid),
            sectionIndex: Value(sectionIndex),
            normCharOffset: Value(normCharOffset),
            charOffset: Value(nextCharOffset),
            updatedAt: Value(existing.updatedAt),
          ),
        );
        return false;
      }
    }
    await _db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: Value(bookUid),
        sectionIndex: Value(sectionIndex),
        normCharOffset: Value(normCharOffset),
        charOffset: charOffsetValue,
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    return true;
  });

  Future<void> delete(String bookUid) => _db.deleteReaderPosition(bookUid);

  static ReaderPosition _rowToModel(ReaderPositionRow r) {
    final pos = ReaderPosition();
    pos.id = r.id;
    pos.bookUid = r.bookUid;
    pos.sectionIndex = r.sectionIndex;
    pos.normCharOffset = r.normCharOffset;
    pos.charOffset = r.charOffset >= 0 ? r.charOffset : null;
    pos.updatedAt = r.updatedAt;
    return pos;
  }
}
