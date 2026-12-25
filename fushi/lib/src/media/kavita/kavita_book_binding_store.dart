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
    show
        AdoptedProgressWrite,
        DecidedAgainst,
        LocalProgressWrite,
        ReaderCharAnchor,
        ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/kavita/kavita_book_binding.dart';

/// 「采用 Kavita 服务器进度」的那一次写入（开书对账与后台对账共用，裁决只此一份）。
///
/// 时间戳用服务器的 `lastModifiedUtc`（那次进度真实发生的时刻），不是本机现在：用「现在」
/// 会把这本书顶到「最近阅读」最前，并在互联同步（按 updatedAt 后写者赢）里压过另一台设备
/// 在这之后真实读过的进度。服务器时刻不晚于本地行（或服务器没给时刻）时取本地行 +1——只让
/// 新行严格新于旧行。决定是对着 [decidedAgainst]（决策时读到的本地行）做的：写入时它若已被
/// 别的写者改写，放弃（比较后写入）。Kavita 只有页码：章内分数与精确锚都归零。
AdoptedProgressWrite _serverProgressWrite({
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

  // ── 两侧一致的唯一登记处 ──────────────────────────────────────────────
  //
  // 「把服务器的页写进本地」与「记成一致的页」分开写，漏掉后一半就会把别的设备后来的
  // 进度认错。所以落库的那几条路都收在这里、顺带记基线，外面拿不到单独的一半。先落库
  // 再记、同一个事务：断在中间，「有声书还没跟过来」就丢了。

  /// 采用服务器停着的 [page]：写成本地位置并记成一致的页。决定是对着 [decidedAgainst] 做
  /// 的，写入时本地已被别的写者改写就作废，返回 false。
  ///
  /// [section] 是这一页在阅读器里落在的章（被并进后一章的单图片章没有自己的页），缺省同
  /// [page]。[audioBehind] = 有声书还没跟过来（或还没核对过），见
  /// [KavitaBookBinding.audioBehind]。
  Future<bool> adoptServerPage(
    EpubBookRow row, {
    required int page,
    int? section,
    required bool audioBehind,
    required DateTime? serverAt,
    required ReaderPositionRow? decidedAgainst,
  }) async => (await ReaderProgressStore(_db).commit(
    _serverProgressWrite(
      bookUid: row.uid,
      page: section ?? page,
      serverAt: serverAt,
      decidedAgainst: decidedAgainst,
    ),
    alongside: () => _recordSync(
      row.bookKey,
      pulled: true,
      page: page,
      section: section,
      audioBehind: audioBehind,
    ),
  )).written;

  /// 服务器刚被用户在 Fushi 里标成已读 / 未读：本地位置落到对应的 [page]，记成一致的页。
  /// 有声书还在原来的章，下次开书一起带过去。
  Future<void> landServerMark(
    EpubBookRow row, {
    required int page,
    required bool read,
  }) async {
    if (row.uid.isNotEmpty) {
      // 标未读且本来没位置 = 已经是未读，不凭空造一行。
      await ReaderProgressStore(_db).commit(
        LocalProgressWrite(
          bookUid: row.uid,
          sectionIndex: page,
          normCharOffset: 0,
          charAnchor: ReaderCharAnchor.none,
          onlyIfPresent: !read,
          atMs: _nowMs(),
        ),
      );
    }
    await _recordSync(row.bookKey, pulled: true, page: page, audioBehind: true);
  }

  /// 读到两侧都停在 [page]（[KavitaSyncAction.inSync]），或服务器答复收下了本机推的它
  /// （[pushed]）：本地已经在这一页，只记账。[section] 同 [adoptServerPage]；[audioBehind]
  /// 缺省 = 不动，读到两侧同页说明不了有声书在哪。
  Future<void> confirmAgreed(
    String bookKey,
    int page, {
    int? section,
    bool? audioBehind,
    bool pushed = false,
    String? bookScrollId,
  }) => _recordSync(
    bookKey,
    pushed: pushed,
    pulled: !pushed,
    page: page,
    section: section,
    audioBehind: audioBehind,
    bookScrollId: bookScrollId,
  );

  /// 有声书安置好了、用户自己从采用的那一章翻走了，或当场选定了：音频再带正文走不用问。
  Future<void> settleAudio(String bookKey) =>
      update(bookKey, (KavitaBookBinding b) => b.copyWith(audioBehind: false));

  /// 一致的 [page] 现在显示在第 [section] 章（「图片合并」开关过）。一致的页已经换了就不记。
  Future<void> noteAgreedSection(
    String bookKey, {
    required int page,
    required int section,
  }) => update(
    bookKey,
    (KavitaBookBinding b) => b.lastPushedPage == page
        ? b.copyWith(agreedSection: () => section == page ? null : section)
        : b,
  );

  /// 马上要把 [page] 发给服务器（[KavitaBookBinding.unansweredPages]）。
  Future<void> noteSending(String bookKey, int page) => update(
    bookKey,
    (KavitaBookBinding b) =>
        b.copyWith(unansweredPages: <int>{...b.unansweredPages, page}),
  );

  /// 记一次进度交换（推 / 拉）后的绑定戳。
  ///
  /// [page] 是这次交换后两侧一致的页号（推出去的页 / 采用的服务器页 / 拉取时两侧
  /// 相同的页）。
  Future<void> _recordSync(
    String bookKey, {
    bool pushed = false,
    bool pulled = false,
    required int page,
    int? section,
    bool? audioBehind,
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
        agreedSection: () => section == page ? null : section,
        audioBehind: audioBehind,
        unansweredPages: const <int>{},
      ),
    );
  }

  /// 读-改-写绑定放在一个事务里：进度同步（[_recordSync]）与固定 / 记使用并发时，
  /// 互不覆盖对方刚写的字段（否则它可能把刚固定的书写回缓存副本）。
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
