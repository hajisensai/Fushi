/// Kavita 漫画章进度「两侧一致的页」（同步基线）的存取，与唯一能登记它的入口
/// [KavitaMangaLedger]。EPUB 的那一份在 `kavita_book_binding_store.dart`，同一条规矩。
///
/// 把服务器的页写进本地却不记成一致的页，别的设备后来的进度就会被认错；所以 Kavita 侧写章
/// 进度只走 [KavitaMangaLedger.land]，每一项都得说清两侧一致没有（[KavitaMangaLanding]）。
/// `kavita_agreement_guard_test.dart` 守着不许绕过它。
library;

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_engine/media/metadata/credential_redaction.dart'
    show redactCredentialsInText;

import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 设备本地偏好：Kavita 漫画每章「上次成功同步」时刻（JSON 对象）。
///
/// 已登记进 `kKnownPreferenceKeys` 与 `SyncRepository.deviceLocalPrefKeys`
/// （同步时刻只对这台设备的本地进度有意义，漂到别的设备会让决策基线错位）。
const String kKavitaMangaSyncStatePref = 'kavita_manga_sync_state';

/// 设备本地偏好：Kavita 漫画每章发给服务器、没收到答复的页（JSON 对象：
/// `{"<书 uid>|<章 key>": [页, …]}`，与 [kKavitaMangaSyncStatePref] 同一套键）。
///
/// 收到答复或两侧再次一致就删掉那一项，平时是空的。没有这个键（旧数据）当空；旧版 app 不
/// 认识它、不会动它。只对这台设备发出去的推送有意义，不随备份 / 同步走。
const String kKavitaMangaUnansweredPagesPref = 'kavita_manga_unanswered_pages';

/// 一章的同步基线：上次成功同步的本地时刻 + 那时两侧一致的页（未知为 null）。
typedef KavitaMangaSyncStamp = ({int at, int? page});

/// 每章「上次成功同步」基线的存取。
abstract interface class KavitaMangaSyncStampStore {
  KavitaMangaSyncStamp? stampOf(String bookUid, String chapterKey);

  /// 一本书全部章的基线（chapterKey → 基线），一次读出（gap-mangamisc-3：
  /// 作品页对账 / 批量标记逐章 [stampOf] 时，偏好实现每章都要整份解码一次）。
  Map<String, KavitaMangaSyncStamp> stampsOfBook(String bookUid);

  /// 记一次成功同步。[page] 是这次同步后两侧一致的页；拉取后两侧仍不一致时传
  /// null，保留旧的页级基线。实现不得抛错（同步路径上的记账失败不能影响阅读）。
  Future<void> record(String bookUid, String chapterKey, int at, {int? page});

  /// 一次记多章（语义逐项同 [record]），偏好实现只读写一次。不得抛错。
  Future<void> recordAll(String bookUid, List<KavitaMangaSyncRecord> records);

  /// 发给服务器、没收到答复的页。
  Set<int> unansweredPages(String bookUid, String chapterKey);

  /// 马上要发 [page]。写不进去要抛错：没记下就不该发。
  Future<void> noteSending(String bookUid, String chapterKey, int page);

  /// 这几章收到了答复或又一致了。不得抛错。
  Future<void> clearUnanswered(String bookUid, Iterable<String> chapterKeys);
}

/// [KavitaMangaSyncStampStore.recordAll] 的一项。
typedef KavitaMangaSyncRecord = ({String chapterKey, int at, int? page});

Map<String, KavitaMangaSyncStamp> _stampsOfBook(
  Map<String, KavitaMangaSyncStamp> all,
  String bookUid,
) {
  final String prefix = '$bookUid|';
  return <String, KavitaMangaSyncStamp>{
    for (final MapEntry<String, KavitaMangaSyncStamp> e in all.entries)
      if (e.key.startsWith(prefix)) e.key.substring(prefix.length): e.value,
  };
}

/// 纯内存实现（测试 / 无偏好可用时）。
class InMemoryKavitaMangaSyncStampStore implements KavitaMangaSyncStampStore {
  final Map<String, KavitaMangaSyncStamp> stamps =
      <String, KavitaMangaSyncStamp>{};

  /// 只读时刻（测试 / 诊断用）。
  int? lastSyncAt(String bookUid, String chapterKey) =>
      stampOf(bookUid, chapterKey)?.at;

  @override
  KavitaMangaSyncStamp? stampOf(String bookUid, String chapterKey) =>
      stamps[_stampKey(bookUid, chapterKey)];

  @override
  Map<String, KavitaMangaSyncStamp> stampsOfBook(String bookUid) =>
      _stampsOfBook(stamps, bookUid);

  @override
  Future<void> record(
    String bookUid,
    String chapterKey,
    int at, {
    int? page,
  }) async {
    final String key = _stampKey(bookUid, chapterKey);
    stamps[key] = (at: at, page: page ?? stamps[key]?.page);
  }

  @override
  Future<void> recordAll(
    String bookUid,
    List<KavitaMangaSyncRecord> records,
  ) async {
    for (final KavitaMangaSyncRecord r in records) {
      await record(bookUid, r.chapterKey, r.at, page: r.page);
    }
  }

  final Map<String, Set<int>> unanswered = <String, Set<int>>{};

  @override
  Set<int> unansweredPages(String bookUid, String chapterKey) =>
      unanswered[_stampKey(bookUid, chapterKey)] ?? const <int>{};

  @override
  Future<void> noteSending(String bookUid, String chapterKey, int page) async {
    (unanswered[_stampKey(bookUid, chapterKey)] ??= <int>{}).add(page);
  }

  @override
  Future<void> clearUnanswered(
    String bookUid,
    Iterable<String> chapterKeys,
  ) async {
    for (final String key in chapterKeys) {
      unanswered.remove(_stampKey(bookUid, key));
    }
  }
}

/// 落在 [kKavitaMangaSyncStatePref] 的实现：读写都经调用方给的偏好读写函数
/// （测试缝；生产传 `PreferencesRepository.getPref` / `setPref`）。
///
/// 条目数封顶 [maxEntries]，超出时丢最旧的时刻——丢掉只意味着那一章下次开时按
/// 「从没一致过」对账，两侧不同就问。刷新作品页会把读过的章都登记进来，所以留得比单靠
/// 阅读积累时宽。
class PrefKavitaMangaSyncStampStore implements KavitaMangaSyncStampStore {
  PrefKavitaMangaSyncStampStore({
    required String Function() read,
    required Future<void> Function(String value) write,
    required String Function() readUnanswered,
    required Future<void> Function(String value) writeUnanswered,
    this.maxEntries = 5000,
  }) : _read = read,
       _write = write,
       _readUnanswered = readUnanswered,
       _writeUnanswered = writeUnanswered;

  final String Function() _read;
  final Future<void> Function(String value) _write;

  /// 同上，读写 [kKavitaMangaUnansweredPagesPref]。
  final String Function() _readUnanswered;
  final Future<void> Function(String value) _writeUnanswered;
  final int maxEntries;

  Map<String, Set<int>> _loadUnanswered() {
    final String raw = _readUnanswered();
    if (raw.isEmpty) return <String, Set<int>>{};
    try {
      return switch (jsonDecode(raw)) {
        final Map<String, Object?> decoded => <String, Set<int>>{
          for (final MapEntry<String, Object?> e in decoded.entries)
            if (e.value case final List<Object?> pages)
              e.key: pages.whereType<int>().toSet(),
        },
        _ => <String, Set<int>>{},
      };
    } on FormatException {
      return <String, Set<int>>{};
    }
  }

  Future<void> _saveUnanswered(Map<String, Set<int>> all) => _writeUnanswered(
    all.isEmpty
        ? ''
        : jsonEncode(<String, Object?>{
            for (final MapEntry<String, Set<int>> e in all.entries)
              e.key: e.value.toList(),
          }),
  );

  @override
  Set<int> unansweredPages(String bookUid, String chapterKey) =>
      _loadUnanswered()[_stampKey(bookUid, chapterKey)] ?? const <int>{};

  @override
  Future<void> noteSending(String bookUid, String chapterKey, int page) async {
    final Map<String, Set<int>> all = _loadUnanswered();
    if ((all[_stampKey(bookUid, chapterKey)] ??= <int>{}).add(page)) {
      await _saveUnanswered(all);
    }
  }

  @override
  Future<void> clearUnanswered(
    String bookUid,
    Iterable<String> chapterKeys,
  ) async {
    try {
      final Map<String, Set<int>> all = _loadUnanswered();
      final int before = all.length;
      for (final String key in chapterKeys) {
        all.remove(_stampKey(bookUid, key));
      }
      if (all.length != before) await _saveUnanswered(all);
    } on Object catch (e, stack) {
      // 没清掉：下次开章多问一次。
      ErrorLogService.instance.log(
        'KavitaMangaSync.clearUnanswered',
        redactCredentialsInText('$e'),
        stack,
      );
    }
  }

  Map<String, KavitaMangaSyncStamp> _load() {
    try {
      final Object? decoded = jsonDecode(_read());
      if (decoded is! Map<String, Object?>) {
        return <String, KavitaMangaSyncStamp>{};
      }
      final Map<String, KavitaMangaSyncStamp> out =
          <String, KavitaMangaSyncStamp>{};
      for (final MapEntry<String, Object?> e in decoded.entries) {
        final Object? value = e.value;
        if (value is Map<String, Object?> && value['at'] is int) {
          out[e.key] = (
            at: value['at']! as int,
            page: value['page'] is int ? value['page']! as int : null,
          );
        }
      }
      return out;
    } on Object {
      return <String, KavitaMangaSyncStamp>{};
    }
  }

  /// 只读时刻（测试 / 诊断用）。
  int? lastSyncAt(String bookUid, String chapterKey) =>
      stampOf(bookUid, chapterKey)?.at;

  @override
  KavitaMangaSyncStamp? stampOf(String bookUid, String chapterKey) =>
      _load()[_stampKey(bookUid, chapterKey)];

  @override
  Map<String, KavitaMangaSyncStamp> stampsOfBook(String bookUid) =>
      _stampsOfBook(_load(), bookUid);

  @override
  Future<void> record(String bookUid, String chapterKey, int at, {int? page}) =>
      recordAll(bookUid, <KavitaMangaSyncRecord>[
        (chapterKey: chapterKey, at: at, page: page),
      ]);

  @override
  Future<void> recordAll(
    String bookUid,
    List<KavitaMangaSyncRecord> records,
  ) async {
    if (records.isEmpty) return;
    try {
      final Map<String, KavitaMangaSyncStamp> stamps = _load();
      for (final KavitaMangaSyncRecord r in records) {
        final String key = _stampKey(bookUid, r.chapterKey);
        stamps[key] = (at: r.at, page: r.page ?? stamps[key]?.page);
      }
      if (stamps.length > maxEntries) {
        final List<MapEntry<String, KavitaMangaSyncStamp>> sorted =
            stamps.entries.toList()..sort(
              (
                MapEntry<String, KavitaMangaSyncStamp> a,
                MapEntry<String, KavitaMangaSyncStamp> b,
              ) => a.value.at.compareTo(b.value.at),
            );
        for (final MapEntry<String, KavitaMangaSyncStamp> e in sorted.take(
          stamps.length - maxEntries,
        )) {
          stamps.remove(e.key);
        }
      }
      await _write(
        jsonEncode(<String, Object?>{
          for (final MapEntry<String, KavitaMangaSyncStamp> e in stamps.entries)
            e.key: <String, Object?>{
              'at': e.value.at,
              if (e.value.page != null) 'page': e.value.page,
            },
        }),
      );
    } on Object catch (e, stack) {
      // 记账失败：下次开章按「从没同步过」比较，不影响阅读。
      ErrorLogService.instance.log(
        'KavitaMangaSync.recordStamp',
        redactCredentialsInText('$e'),
        stack,
      );
    }
  }
}

String _stampKey(String bookUid, String chapterKey) => '$bookUid|$chapterKey';

/// 要写进本地的一章状态，连同它与服务器的关系。
final class KavitaMangaLanding {
  /// 服务器停在（或刚被标到）[page]，本地也写成这一页：记成一致的页。
  const KavitaMangaLanding.agreed({
    required this.chapterKey,
    required this.page,
    required this.pageCount,
    this.readAt,
    this.clearRead = false,
  }) : agreedPage = page,
       fallbackPage = null;

  /// 本地停在 [page]，服务器不在这一页（没标成，或只补已读标记、保留本机的页）：不记一致。
  /// [knownServerPage] 是服务器最近已知的页，从没有过基线时拿它当基线——用户亲手标的可以
  /// 覆盖它，别的页不行。
  const KavitaMangaLanding.localOnly({
    required this.chapterKey,
    required this.page,
    required this.pageCount,
    this.readAt,
    this.clearRead = false,
    int? knownServerPage,
  }) : agreedPage = null,
       fallbackPage = knownServerPage;

  final String chapterKey;
  final int page;
  final int? pageCount;
  final int? readAt;
  final bool clearRead;
  final int? agreedPage;
  final int? fallbackPage;
}

/// 一本 Kavita 漫画的进度落库 + 同步基线。
class KavitaMangaLedger {
  KavitaMangaLedger({
    required FushiDatabase db,
    required KavitaMangaSyncStampStore stamps,
    required this.bookUid,
    int Function()? nowMs,
  }) : _db = db,
       _stamps = stamps,
       nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final FushiDatabase _db;
  final KavitaMangaSyncStampStore _stamps;
  final String bookUid;
  final int Function() nowMs;

  Future<MangaChapterStateRow?> local(String chapterKey) =>
      _db.getMangaChapterState(bookUid: bookUid, chapterKey: chapterKey);

  int? agreedPage(String chapterKey) =>
      _stamps.stampOf(bookUid, chapterKey)?.page;

  /// 整本的基线，一次读出。
  Map<String, KavitaMangaSyncStamp> stamps() => _stamps.stampsOfBook(bookUid);

  /// 写章进度（一个事务、同一个戳）并登记基线。书已删返回 false，什么都不记。先落库再记，
  /// 理由同 `KavitaBookBindingStore`。
  ///
  /// [inSync] 是这次顺带读到两侧本来就同页的章（章 key → 页）：本地不用写，只记账。
  Future<bool> land(
    List<KavitaMangaLanding> landings, {
    Map<String, int> inSync = const <String, int>{},
  }) async {
    final MangaChapterWriteResult result = await MangaProgressStore(_db)
        .adoptChapters(
          bookUid: bookUid,
          writes: <MangaChapterStateWrite>[
            for (final KavitaMangaLanding l in landings)
              (
                chapterKey: l.chapterKey,
                lastPage: l.page,
                pageCount: l.pageCount,
                readAt: l.readAt,
                clearRead: l.clearRead,
              ),
          ],
        );
    if (result is MangaBookGone) return false;
    final Map<String, int> pages = <String, int>{
      ...inSync,
      for (final KavitaMangaLanding l in landings) l.chapterKey: ?l.agreedPage,
    };
    if (landings.any((KavitaMangaLanding l) => l.fallbackPage != null)) {
      final Map<String, KavitaMangaSyncStamp> known = stamps();
      for (final KavitaMangaLanding l in landings) {
        if (l.fallbackPage case final int page
            when known[l.chapterKey]?.page == null) {
          pages[l.chapterKey] = page;
        }
      }
    }
    await _record(pages);
    // 只拿来当基线的页（[KavitaMangaLanding.fallbackPage]）不是答复，不清。
    await _stamps.clearUnanswered(bookUid, <String>[
      ...inSync.keys,
      for (final KavitaMangaLanding l in landings)
        if (l.agreedPage != null) l.chapterKey,
    ]);
    return true;
  }

  /// 读到两侧都停在 [page]，或服务器答复收下了本机推的它。
  Future<void> confirmAgreed(String chapterKey, int page) async {
    await _record(<String, int>{chapterKey: page});
    await _stamps.clearUnanswered(bookUid, <String>[chapterKey]);
  }

  Set<int> unansweredPages(String chapterKey) =>
      _stamps.unansweredPages(bookUid, chapterKey);

  Future<void> noteSending(String chapterKey, int page) =>
      _stamps.noteSending(bookUid, chapterKey, page);

  Future<void> _record(Map<String, int> pages) async {
    if (pages.isEmpty) return;
    final int now = nowMs();
    await _stamps.recordAll(bookUid, <KavitaMangaSyncRecord>[
      for (final MapEntry<String, int> e in pages.entries)
        (chapterKey: e.key, at: now, page: e.value),
    ]);
  }
}
