/// 本地书上的 Kavita 绑定读写（[KavitaBookBinding] 存在 `EpubBooks.sourceMetadata`）与「采用
/// 服务器进度」的那一次写入。
///
/// 只碰库，不碰书架删书原语 / AppModel：进度同步会话（`kavita_epub_sync.dart`，阅读器
/// 开书时建）只需要读绑定、记同步戳、采用服务器进度，经这里就不必把 `KavitaBookService`
/// （删书要走 `ReaderFushiSource` 与 AppModel）拉进阅读器的 import 闭包
/// （`import_cycle_guard_test`）。`KavitaBookService` 的固定 / 记使用 / 导入后写绑定 / 后台
/// 对账同样经这里。
library;

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio_core.dart'
    show AdoptedProgressWrite, DecidedAgainst, ReaderCharAnchor;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/kavita/kavita_book_binding.dart';

/// 「采用 Kavita 服务器进度」的那一次写入（开书对账与后台对账共用，裁决只此一份）。
///
/// 时间戳用服务器的 `lastModifiedUtc`（那次进度真实发生的时刻），不是本机现在：用「现在」
/// 会把这本书顶到「最近阅读」最前，并在互联同步（按 updatedAt 后写者赢）里压过另一台设备
/// 在这之后真实读过的进度。服务器时刻不晚于本地行（或服务器没给时刻）时取本地行 +1——只让
/// 新行严格新于旧行。决定是对着 [decidedAgainst]（决策时读到的本地行）做的：写入时它若已被
/// 别的写者改写，放弃（比较后写入）。Kavita 只有页码：章内分数与精确锚都归零。
AdoptedProgressWrite kavitaServerProgressWrite({
  required String bookUid,
  required int page,
  required DateTime? serverAt,
  required ReaderPositionRow? decidedAgainst,
}) => AdoptedProgressWrite(
  bookUid: bookUid,
  sectionIndex: page,
  normCharOffset: 0,
  charAnchor: ReaderCharAnchor.none,
  sourceStamp: serverAt?.millisecondsSinceEpoch ?? 0,
  raiseAboveLocal: true,
  guard: DecidedAgainst(decidedAgainst?.updatedAt ?? 0),
);

class KavitaBookBindingStore {
  KavitaBookBindingStore({required FushiDatabase db, int Function()? nowMs})
    : _db = db,
      _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final FushiDatabase _db;
  final int Function() _nowMs;

  /// 读某本书的绑定；不是 Kavita 书返回 null。
  Future<KavitaBookBinding?> bindingFor(String bookKey) async {
    final EpubBookRow? row = await _db.getEpubBook(bookKey);
    return KavitaBookBinding.tryParse(row?.sourceMetadata);
  }

  /// 记一次进度交换（推 / 拉）后的绑定戳。
  ///
  /// [page] 是这次交换后两侧一致的页号（推出去的页 / 采用的服务器页 / 拉取时两侧
  /// 相同的页），推与拉都记；拉取后两侧仍不一致时传 null，保留旧基线。
  Future<void> recordSync(
    String bookKey, {
    bool pushed = false,
    bool pulled = false,
    int? page,
    String? bookScrollId,
  }) async {
    final int now = _nowMs();
    await update(
      bookKey,
      (KavitaBookBinding b) => b.copyWith(
        lastPushedAt: pushed ? now : null,
        lastPulledAt: pulled ? now : null,
        lastPushedPage: page,
        bookScrollId: bookScrollId,
      ),
    );
  }

  /// 读-改-写绑定放在一个事务里：进度同步（[recordSync]）与固定 / 记使用并发时，
  /// 互不覆盖对方刚写的字段（否则 recordSync 可能把刚固定的书写回缓存副本）。
  /// 书没绑定时返回 false。
  Future<bool> update(
    String bookKey,
    KavitaBookBinding Function(KavitaBookBinding current) change,
  ) => _db.transaction(() async {
    final KavitaBookBinding? current = await bindingFor(bookKey);
    if (current == null) return false;
    await write(bookKey, change(current));
    return true;
  });

  /// 整条覆盖写绑定（新导入的书第一次写）。
  Future<void> write(String bookKey, KavitaBookBinding binding) async {
    await (_db.update(_db.epubBooks)..where((t) => t.bookKey.equals(bookKey)))
        .write(EpubBooksCompanion(sourceMetadata: Value(binding.encode())));
  }
}
