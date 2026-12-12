import 'package:fushi/src/media/manga/interconnect/interconnect_manga_source.dart';
import 'package:fushi/src/sync/interconnect_book_progress_sync.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/progress_only_eligibility.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';

/// 一本章节式漫画一次按章同步的结果（[InterconnectMangaChapterSync.syncOne] /
/// [InterconnectMangaChapterSync.syncProgressOnly]）。
///
/// [supported] 为 false = host 没有这条路由（老 host）或 host 上没有这本漫画（404；progress-only 则是
/// 「host 既没有作品也没有记录，且没建」），本次什么都没做。[pulled] = 落到本端的章数（host 较新）；
/// [pushed] = 推给 host 且 host 合并后停在本端那份上的章数。[limitReached] = 请 host 建 progress-only
/// 记录被拒：host 的记录数已到上限。
typedef MangaChapterSyncStep = ({
  bool supported,
  int pulled,
  int pushed,
  bool limitReached,
});

/// 互联同步分章漫画的每章阅读进度（拍板台 design-ic-manga-chapter-progress，反馈 2bNEiehLgw）。
///
/// 只管**章节式**互联漫画（host 端是 Mihon / Aidoku 等分章条目）：它们没有书级进度、不参与书进度
/// 同步（[InterconnectBookProgressSync.hostBookKeyOf]，BUG-5352），进度只在 `manga_chapter_states`。
/// 两端章 key 逐字相同，所以按章取 `updatedAt` 较新的一方：每章是一个不记三方基线的寄存器，次序在
/// 引擎 [MangaChapterRegister]，计划走寄存器内核的 [planRegisterMapLww]，与 host 合并 PUT 同一个
/// 次序（拍板：两台设备同时读同一章时后写者胜，不弹冲突）：
///
/// 1. `GET` host 这本书的章状态（404 = 老 host / host 上没这本 → 静默跳过）；
/// 2. host 较新的章按章比较后写入本端（事务内读-比较-写，与本机阅读器互不插队，`updatedAt` 逐字
///    保留：它也是「继续阅读」选章的依据）；
/// 3. 本端较新的章 `PUT` 给 host，host 合并后回全部章状态，再按同一规则落一遍（PUT 期间 host 上又被
///    改过的章在这里收下）。
///
/// 已读 / 未读标记是同一行的 `readAt`，随行同步；行从不单删，不需要墓碑。
///
/// 在线源章节式漫画（Mihon / 网页，[progressOnlyEligibleMangaChapters]）走 [syncProgressOnly]：同一条
/// 路由、同一套按章 LWW，host 书库里有同键作品就对它，没有就对 host 替配对设备记着的 progress-only
/// 章记录（拍板台 pr4665-chain，外部 PR #4666，设计稿 2026-11-28 §7）。
///
/// 全量 sweep（`SyncOrchestrator`）与退出书的单本同步（`syncExitedBookOnChannel`）共用这两个入口。
/// 一个实例一生只绑一台 host（[bind]），会话中途换了 host 时 live 读写抛
/// [InterconnectHostChangedException]。调用方须持有这本书的书锁。
class InterconnectMangaChapterSync {
  InterconnectMangaChapterSync({
    required FushiDatabase db,
    required InterconnectSyncBackend backend,
  }) : _db = db,
       _backend = backend;

  final FushiDatabase _db;
  final InterconnectSyncBackend _backend;

  Future<InterconnectHostPin>? _binding;

  /// 这本书在 host 上的 wire 键；null = 不是章节式互联漫画，不走章级同步。
  ///
  /// 单卷互联漫画不在这里：它唯一那章的进度就是它的书级进度（[BookProgressShape]，设计
  /// §3.9），随书级进度同步；host 端单卷书的书级进度同样由它那一章投影。
  static String? hostBookKeyOf(EpubBookRow book) {
    if (book.uid.isEmpty) return null;
    if (book.progressShape is! MangaChapteredProgress) return null;
    return InterconnectMangaCatalog.peerBookKeyOf(book.sourceMetadata);
  }

  /// 这本书是否走章级同步（[hostBookKeyOf] 非 null）。
  static bool syncsChapterProgress(EpubBookRow book) =>
      hostBookKeyOf(book) != null;

  /// 绑到会话此刻所连的 host（不发请求）。同一实例只绑一次；失败下次重试。
  Future<InterconnectHostPin> bind() =>
      _binding ??= _backend.liveHostScope().then(
        (InterconnectHostScope scope) => scope.pin,
        onError: (Object e, StackTrace st) {
          _binding = null;
          Error.throwWithStackTrace(e, st);
        },
      );

  /// 对一本章节式互联漫画跑一次按章 LWW 同步。[book] 不走章级同步时抛 [ArgumentError]（调用方漏了
  /// [syncsChapterProgress] 过滤）。
  Future<MangaChapterSyncStep> syncOne(EpubBookRow book, {int? nowMs}) async {
    final String? hostKey = hostBookKeyOf(book);
    if (hostKey == null) {
      throw ArgumentError.value(
        book.bookKey,
        'book',
        'is not a chaptered interconnect manga',
      );
    }
    final InterconnectHostPin pin = await bind();
    final Map<String, RemoteMangaChapterState>? remote = await _backend
        .getLiveMangaChapterProgress(hostKey, pin: pin);
    if (remote == null) return _skipped;
    return _syncAgainst(
      book,
      hostKey: hostKey,
      pin: pin,
      remote: remote,
      local: await readMangaChapterStates(_db, book.uid),
      createProgressOnly: false,
      nowMs: nowMs,
    );
  }

  /// 对一本在线源章节式漫画（[progressOnlyEligibleMangaChapters]）跑一次按章 LWW 同步：host 书库里
  /// 有同键作品就对它，没有就对 host 替配对设备记着的 progress-only 章记录。wire 键是这一行自己的
  /// `bookKey`（身份派生，跨设备一致）。
  ///
  /// `GET` 404 = host 既没有作品也没有记录：本机没有章状态就到此为止；有就问 [hostKeepsRecords]（host
  /// 是否报了 `liveLibrary.progressOnlyMangaChapters`——它是 host 有这条路由且会建记录的唯一证明，老
  /// host 会把 PUT 当 WebDAV 写文件），是才把 host 那边当空、把本机的章推上去并请它建记录。
  /// [book] 不合格时抛 [ArgumentError]（调用方漏了过滤）。
  Future<MangaChapterSyncStep> syncProgressOnly(
    EpubBookRow book, {
    required Future<bool> Function() hostKeepsRecords,
    int? nowMs,
  }) async {
    if (!progressOnlyEligibleMangaChapters(book)) {
      throw ArgumentError.value(
        book.bookKey,
        'book',
        'is not an online-source manga eligible for progress-only chapters',
      );
    }
    final InterconnectHostPin pin = await bind();
    final Map<String, RemoteMangaChapterState> local =
        await readMangaChapterStates(_db, book.uid);
    Map<String, RemoteMangaChapterState>? remote = await _backend
        .getLiveMangaChapterProgress(book.bookKey, pin: pin);
    if (remote == null) {
      if (local.isEmpty || !await hostKeepsRecords()) return _skipped;
      remote = const <String, RemoteMangaChapterState>{};
    }
    return _syncAgainst(
      book,
      hostKey: book.bookKey,
      pin: pin,
      remote: remote,
      local: local,
      createProgressOnly: true,
      nowMs: nowMs,
    );
  }

  static const MangaChapterSyncStep _skipped = (
    supported: false,
    pulled: 0,
    pushed: 0,
    limitReached: false,
  );

  Future<MangaChapterSyncStep> _syncAgainst(
    EpubBookRow book, {
    required String hostKey,
    required InterconnectHostPin pin,
    required Map<String, RemoteMangaChapterState> remote,
    required Map<String, RemoteMangaChapterState> local,
    required bool createProgressOnly,
    int? nowMs,
  }) async {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final RegisterMapLwwPlan<RemoteMangaChapterState> plan = planRegisterMapLww(
      kMangaChapterRegister,
      local: local,
      remote: remote,
      nowMs: now,
    );
    int pulled = (await landMangaChapterStates(
      _db,
      bookUid: book.uid,
      incoming: plan.pull,
      nowMs: now,
    )).length;
    int pushed = 0;
    if (plan.push.isNotEmpty) {
      final MangaChapterProgressPut? put = await _backend
          .putLiveMangaChapterProgress(
            hostKey,
            plan.push,
            pin: pin,
            createProgressOnly: createProgressOnly,
            title: createProgressOnly ? book.title : '',
          );
      if (put == null) {
        // GET 之后这本书在 host 上被删了（或记录被管理页删掉、又没请求建）：本端已落的照留，推送作罢。
        return (
          supported: false,
          pulled: pulled,
          pushed: 0,
          limitReached: false,
        );
      }
      if (put.progressOnlyLimitReached) {
        return (supported: true, pulled: pulled, pushed: 0, limitReached: true);
      }
      final Map<String, RemoteMangaChapterState> merged = put.states;
      for (final MapEntry<String, RemoteMangaChapterState> e
          in plan.push.entries) {
        final RemoteMangaChapterState? landed = merged[e.key];
        if (landed != null &&
            kMangaChapterRegister.sameValue(landed, e.value)) {
          pushed++;
        }
      }
      // host 合并后的那份按同一规则再落一遍：PUT 期间 host 上被改得更新的章在这里收下；本端推上去的
      // 章 host 停在同一份上，比较后不写。
      pulled += (await landMangaChapterStates(
        _db,
        bookUid: book.uid,
        incoming: merged,
        nowMs: now,
      )).length;
    }
    return (
      supported: true,
      pulled: pulled,
      pushed: pushed,
      limitReached: false,
    );
  }
}
