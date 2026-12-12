/// 互联同步分章漫画的每章阅读进度（拍板台 design-ic-manga-chapter-progress，反馈 2bNEiehLgw）。
///
/// 经互联收下的章节式漫画（host 端是 Mihon / Aidoku 等分章条目）没有书级进度（`BookProgressShape`，
/// BUG-5352），进度只在 `manga_chapter_states`
/// （每章页码、页内偏移、已读时刻，`updatedAt` 同时是「继续阅读」选章的依据）。两端章 key 逐字相同
/// （client 的章表就是 host 页表端点给的章 key），所以按章做 last-write-wins，不需要三方基线：
///
/// - `GET  /api/library/manga-chapter-progress/<bookKey>` → host 这本书的全部章状态；
/// - `PUT  /api/library/manga-chapter-progress/<bookKey>` → client 把自己较新的章推上去，host 按章
///   LWW 合并后回合并后的全部章状态。
///
/// 已读 / 未读标记随行同步（标未读 = `readAt` 置空、`updatedAt` 刷新，后写者胜）；行从不单删
/// （只随整本书删），所以不需要墓碑。两台设备同时读同一章时以后写的为准，不弹冲突对话框（拍板代价
/// 里写明）。老 host 没有这条路由（不报能力位 [kMangaChapterProgressCapability]、端点 404），
/// client 静默跳过。
///
/// 判定只在 [MangaChapterRegister] 一处：host 合并 PUT 与 client 落地 host 那份用同一个函数，
/// 两端对「谁新」的结论不会漂开（否则同戳不同内容会来回推）。
///
/// **progress-only 记录（拍板台 pr4665-chain，外部 PR #4666，设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §7）**：在线源（Mihon / 网页漫画）章节式
/// 漫画的书架行，书键由「运行时 + 扩展包 + 源 + 作品」派生、章键是源内章节身份，两台设备从同一个源
/// 加进书架时逐字相同。host 书库里没有这部作品时，装了 [ProgressOnlyMangaChapterHost] 的 host 替
/// client 记下每章状态：同一条路由，`GET` 在 host 没有作品时回记录（都没有仍 404），`PUT` 体带
/// `createProgressOnly` 才新建记录，能力位 [kLiveLibraryProgressOnlyMangaChaptersCapability]。
library;

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        kLiveCreateProgressOnlyKey,
        kLiveProgressOnlyLimitReachedKey,
        parseLiveCreateProgressOnly;
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readJsonObjectBody;
import 'package:shelf/shelf.dart' as shelf;

/// 路由前缀；`<前缀>/<bookKey>`（bookKey 经 `Uri.encodeComponent`）。
///
/// 不挂在 `/api/library/books/` / `/api/library/manga/` 下：老 host 会把那两条前缀下的未知子路径
/// 当书名 / 页表请求处理；挂在新前缀上，老 host 落进 WebDAV 文件分支回 404。client 只在 GET 成功后
/// 才 PUT（老 host 的 WebDAV PUT 会真的落一个文件）。
const String kMangaChapterProgressPath = '/api/library/manga-chapter-progress';

/// `/api/capabilities` 顶层能力键；值 `{'v': kMangaChapterProgressWireVersion}`。
const String kMangaChapterProgressCapability = 'mangaChapterProgress';

/// wire 版本。
const int kMangaChapterProgressWireVersion = 1;

/// GET / PUT 体与回执里章状态表的键：`{"states": {chapterKey: {…}}}`。
const String kMangaChapterStatesKey = 'states';

/// `/api/capabilities` 的 `liveLibrary` 里声明 [ProgressOnlyMangaChapterHost] 的能力位：host 替
/// client 记住它书库里**没有**的在线源章节式漫画的每章状态。与书 / 有声书 / 视频的 `progressOnly`
/// 各自独立（只认 `progressOnly` 的 host 没有这条路由上的记录）。老 host 无此位 → client 不对本机的
/// 在线源漫画发章级请求（老 host 会把这条路径上的 PUT 当 WebDAV 写文件），并在同步报告里提示升级。
const String kLiveLibraryProgressOnlyMangaChaptersCapability =
    'progressOnlyMangaChapters';

/// 章状态 `PUT` 体里的可选键（字符串）：作品显示名。host 只在替 client 记 progress-only 记录时存它，
/// 给管理页显示（书键是摘要，人看不懂）；不参与任何判定。
const String kMangaChapterProgressTitleKey = 'title';

/// 一章的阅读状态（`manga_chapter_states` 一行去掉书身份）。
class RemoteMangaChapterState {
  const RemoteMangaChapterState({
    required this.lastPage,
    required this.lastFraction,
    required this.pageCount,
    required this.readAt,
    required this.updatedAtMs,
    this.viewedAt,
  });

  /// 0-based 页码。
  final int lastPage;

  /// webtoon 页内千分比（0..1000）；翻页 0；缺省 0。-1 = 「回到开头」（标未读）；v182 端发来
  /// 的 -1 是「无精确偏移」，这条通道只传章节式作品的章，两种读法开章都落页首，不区分。
  final int lastFraction;

  /// 该章总页数；未知 null。
  final int? pageCount;

  /// 读完时刻；null = 未读完（「标为未读」也是 null）。
  final int? readAt;

  /// 最后一次改动的时刻：LWW 的依据，也是「继续阅读」选章的依据，落地时逐字保留。
  final int updatedAtMs;

  /// 最后一次在阅读器里看这一章的时刻（v183 只增字段 `viewedAt`，`MangaChapterStates.viewedAt`）；
  /// null = 没看过，或对端是不带这一项的旧版。落地时与本端已有的取大，不参与 LWW 与同戳次序
  /// （阅读必同时刷新 [updatedAtMs]，变化总随行一起传）。
  final int? viewedAt;

  factory RemoteMangaChapterState.fromRow(MangaChapterStateRow row) =>
      RemoteMangaChapterState(
        lastPage: row.lastPage,
        lastFraction: row.lastFraction,
        pageCount: row.pageCount,
        readAt: row.readAt,
        updatedAtMs: row.updatedAt,
        viewedAt: row.viewedAt,
      );

  /// host 的 progress-only 章记录一行的 wire 形态。
  factory RemoteMangaChapterState.fromProgressOnlyRow(
    ProgressOnlyMangaChapterRow row,
  ) => RemoteMangaChapterState(
    lastPage: row.lastPage,
    lastFraction: row.lastFraction,
    pageCount: row.pageCount,
    readAt: row.readAt,
    updatedAtMs: row.updatedAt,
    viewedAt: row.viewedAt,
  );

  /// 落进 host `progress_only_manga_chapters` 的一行。
  ProgressOnlyMangaChapterRow toProgressOnlyRow({
    required String bookKey,
    required String chapterKey,
  }) => ProgressOnlyMangaChapterRow(
    bookKey: bookKey,
    chapterKey: chapterKey,
    lastPage: lastPage,
    lastFraction: lastFraction,
    pageCount: pageCount,
    readAt: readAt,
    updatedAt: updatedAtMs,
    viewedAt: viewedAt,
  );

  /// 落进本端 `manga_chapter_states` 的一行。
  MangaChapterStateRow toRow({
    required String bookUid,
    required String chapterKey,
  }) => MangaChapterStateRow(
    bookUid: bookUid,
    chapterKey: chapterKey,
    lastPage: lastPage,
    lastFraction: lastFraction,
    pageCount: pageCount,
    readAt: readAt,
    updatedAt: updatedAtMs,
    viewedAt: viewedAt,
  );

  /// 只换时间戳（[updatedAtMs] 与 [viewedAt]）的副本。
  RemoteMangaChapterState withStamps({
    required int updatedAtMs,
    int? viewedAt,
  }) => updatedAtMs == this.updatedAtMs && viewedAt == this.viewedAt
      ? this
      : RemoteMangaChapterState(
          lastPage: lastPage,
          lastFraction: lastFraction,
          pageCount: pageCount,
          readAt: readAt,
          updatedAtMs: updatedAtMs,
          viewedAt: viewedAt,
        );

  Map<String, Object?> toJson() => <String, Object?>{
    'lastPage': lastPage,
    'lastFraction': lastFraction,
    if (pageCount != null) 'pageCount': pageCount,
    if (readAt != null) 'readAt': readAt,
    'updatedAt': updatedAtMs,
    if (viewedAt != null) 'viewedAt': viewedAt,
  };

  /// 解析一章；缺 `updatedAt` 或字段类型不对 → [FormatException]（整份拒收，不猜）。
  static RemoteMangaChapterState fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('manga chapter state: expected an object');
    }
    int? intOf(String key) => switch (json[key]) {
      final int v => v,
      final num v when v == v.truncate() => v.toInt(),
      null => null,
      _ => throw FormatException('manga chapter state: bad "$key"'),
    };
    final int? updatedAt = intOf('updatedAt');
    if (updatedAt == null) {
      throw const FormatException('manga chapter state: missing "updatedAt"');
    }
    return RemoteMangaChapterState(
      lastPage: intOf('lastPage') ?? 0,
      lastFraction: intOf('lastFraction') ?? 0,
      pageCount: intOf('pageCount'),
      readAt: intOf('readAt'),
      updatedAtMs: updatedAt,
      viewedAt: intOf('viewedAt'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RemoteMangaChapterState &&
      other.lastPage == lastPage &&
      other.lastFraction == lastFraction &&
      other.pageCount == pageCount &&
      other.readAt == readAt &&
      other.updatedAtMs == updatedAtMs &&
      other.viewedAt == viewedAt;

  @override
  int get hashCode => Object.hash(
    lastPage,
    lastFraction,
    pageCount,
    readAt,
    updatedAtMs,
    viewedAt,
  );

  @override
  String toString() =>
      'RemoteMangaChapterState(page=$lastPage, fraction=$lastFraction, '
      'pages=$pageCount, readAt=$readAt, at=$updatedAtMs, viewedAt=$viewedAt)';
}

/// 章状态表 → `{"states": {…}}`。
Map<String, Object?> encodeMangaChapterStates(
  Map<String, RemoteMangaChapterState> states,
) => <String, Object?>{
  kMangaChapterStatesKey: <String, Object?>{
    for (final MapEntry<String, RemoteMangaChapterState> e in states.entries)
      e.key: e.value.toJson(),
  },
};

/// [encodeMangaChapterStates] 的逆；形态不对 → [FormatException]。空章 key 丢弃。
@remoteJsonParser
Map<String, RemoteMangaChapterState> decodeMangaChapterStates(Object? json) {
  if (json is! Map) {
    throw const FormatException('manga chapter states: expected an object');
  }
  final Object? states = json[kMangaChapterStatesKey];
  if (states is! Map) {
    throw const FormatException('manga chapter states: missing "states"');
  }
  return <String, RemoteMangaChapterState>{
    for (final MapEntry<dynamic, dynamic> e in states.entries)
      if (e.key is String && (e.key as String).isNotEmpty)
        e.key as String: RemoteMangaChapterState.fromJson(e.value),
  };
}

/// 章级漫画进度的寄存器次序（按章 LWW，不记三方基线）：时间戳较新者胜；同戳时的确定性
/// 次序是 已读 > 未读，再比页码、偏移、页数、读完时刻——两端用同一个次序，同戳不同内容时
/// 双方结论一致（只会朝一个方向收敛一次，不会来回推）。
///
/// host 合并 PUT、client 定计划（[planRegisterMapLww]）、client 落地
/// （[landMangaChapterStates]）都只用它（经 [registerLwwReplaces]），两端对「谁新」的结论
/// 不会漂开。时间戳纪律（BUG-3367 同一套）：两边的戳都按可信戳看——超出未来余量的毒戳
/// 按 0 比较，不会永远胜出；落地时写的是截过的戳，毒戳不会扩散，自愈。
final class MangaChapterRegister
    extends RegisterOrder<RemoteMangaChapterState> {
  const MangaChapterRegister();

  @override
  int stampOf(RemoteMangaChapterState v) => v.updatedAtMs;

  @override
  RemoteMangaChapterState withStamp(RemoteMangaChapterState v, int stamp) =>
      v.withStamps(updatedAtMs: stamp, viewedAt: v.viewedAt);

  @override
  bool samePosition(RemoteMangaChapterState a, RemoteMangaChapterState b) =>
      sameValue(a, b);

  /// 两份章状态除时间戳外相同（host 落地时会把超限的未来戳截短，戳不一定逐字相同）。
  @override
  bool sameValue(RemoteMangaChapterState a, RemoteMangaChapterState b) =>
      a.lastPage == b.lastPage &&
      a.lastFraction == b.lastFraction &&
      a.pageCount == b.pageCount &&
      a.readAt == b.readAt;

  @override
  int compareContent(RemoteMangaChapterState a, RemoteMangaChapterState b) {
    final List<int> x = _tieOrder(a);
    final List<int> y = _tieOrder(b);
    for (int i = 0; i < x.length; i++) {
      if (x[i] != y[i]) return x[i] > y[i] ? 1 : -1;
    }
    return 0;
  }

  static List<int> _tieOrder(RemoteMangaChapterState s) => <int>[
    s.readAt == null ? 0 : 1,
    s.lastPage,
    s.lastFraction,
    s.pageCount ?? -1,
    s.readAt ?? 0,
  ];
}

/// [MangaChapterRegister] 的唯一实例。
const MangaChapterRegister kMangaChapterRegister = MangaChapterRegister();

/// 落地前把 [s] 的戳截到 [capFutureSyncStamp]（与 [registerLwwReplaces] 的比较口径一致）。
/// 阅读时刻 [RemoteMangaChapterState.viewedAt] 同样截：它决定书在最近阅读里的次序，时钟走快的
/// 设备写下的毒戳不该把书永远钉在最前。[landMangaChapterStates]（host 合并 PUT 与 client 落地）
/// 写进库的每一行都经这里。
RemoteMangaChapterState cappedMangaChapterState(
  RemoteMangaChapterState s, {
  required int nowMs,
}) {
  final int? viewedAt = s.viewedAt;
  return registerWithCappedStamp(
    kMangaChapterRegister,
    s,
    nowMs: nowMs,
  ).withStamps(
    updatedAtMs: capFutureSyncStamp(s.updatedAtMs, nowMs: nowMs),
    viewedAt: viewedAt == null
        ? null
        : capFutureSyncStamp(viewedAt, nowMs: nowMs),
  );
}

/// 把 [incoming] 按章 LWW 合并进 [db] 里书 [bookUid] 的章状态（一个事务内读-比较-写，与本机阅读器
/// 的写入互不插队）。返回真正写下的章 key。host 合并 PUT 与 client 落地共用。
///
/// 经章状态仓落地（[MangaProgressStore.landWhere]）：写下的每一章都广播给开着的章会话，阅读器
/// 在那一章上没翻过就跟过去，关书 flush 不把它盖回去（BUG-5655 的章级等价物）。单章作品那一章
/// 是书级进度，不经这条通道写（返回空）。
Future<List<String>> landMangaChapterStates(
  FushiDatabase db, {
  required String bookUid,
  required Map<String, RemoteMangaChapterState> incoming,
  required int nowMs,
}) {
  if (bookUid.isEmpty || incoming.isEmpty) {
    return Future<List<String>>.value(const <String>[]);
  }
  return MangaProgressStore(db).landWhere(
    bookUid: bookUid,
    rows: <MangaChapterStateRow>[
      for (final MapEntry<String, RemoteMangaChapterState> e
          in incoming.entries)
        if (e.key.isNotEmpty)
          cappedMangaChapterState(
            e.value,
            nowMs: nowMs,
          ).toRow(bookUid: bookUid, chapterKey: e.key),
    ],
    replaces: (MangaChapterStateRow? existing, MangaChapterStateRow row) =>
        registerLwwReplaces(
          kMangaChapterRegister,
          current: existing == null
              ? null
              : RemoteMangaChapterState.fromRow(existing),
          incoming: RemoteMangaChapterState.fromRow(row),
          nowMs: nowMs,
        ),
  );
}

/// 本端书 [bookUid] 的全部章状态（wire 形态）。
Future<Map<String, RemoteMangaChapterState>> readMangaChapterStates(
  FushiDatabase db,
  String bookUid,
) async => <String, RemoteMangaChapterState>{
  for (final MapEntry<String, MangaChapterStateRow> e
      in (await db.getMangaChapterStates(bookUid)).entries)
    e.key: RemoteMangaChapterState.fromRow(e.value),
};

/// host 的 progress-only 章记录：作品 [bookKey] 记着的全部章状态（没有记录 = 空表）。
Future<Map<String, RemoteMangaChapterState>> readProgressOnlyMangaChapterStates(
  FushiDatabase db,
  String bookKey,
) async => <String, RemoteMangaChapterState>{
  for (final MapEntry<String, ProgressOnlyMangaChapterRow> e
      in (await db.getProgressOnlyMangaChapters(bookKey)).entries)
    e.key: RemoteMangaChapterState.fromProgressOnlyRow(e.value),
};

/// 把 [incoming] 按章 LWW 合并进 host 的 progress-only 章记录：与 [landMangaChapterStates] 同一个
/// 寄存器次序（[kMangaChapterRegister]）、同一个截戳（[cappedMangaChapterState]）。作品行不在时与写下的
/// 章同事务建（[createdAtMs]）；[title] 非空就记作显示名。返回真正写下的章 key。
Future<List<String>> landProgressOnlyMangaChapters(
  FushiDatabase db, {
  required String bookKey,
  required String title,
  required Map<String, RemoteMangaChapterState> incoming,
  required int nowMs,
  required int createdAtMs,
}) {
  if (bookKey.isEmpty) return Future<List<String>>.value(const <String>[]);
  return db.upsertProgressOnlyMangaChaptersWhere(
    bookKey: bookKey,
    title: title,
    createdAtMs: createdAtMs,
    rows: <ProgressOnlyMangaChapterRow>[
      for (final MapEntry<String, RemoteMangaChapterState> e
          in incoming.entries)
        if (e.key.isNotEmpty)
          cappedMangaChapterState(
            e.value,
            nowMs: nowMs,
          ).toProgressOnlyRow(bookKey: bookKey, chapterKey: e.key),
    ],
    replaces:
        (
          ProgressOnlyMangaChapterRow? existing,
          ProgressOnlyMangaChapterRow row,
        ) => registerLwwReplaces(
          kMangaChapterRegister,
          current: existing == null
              ? null
              : RemoteMangaChapterState.fromProgressOnlyRow(existing),
          incoming: RemoteMangaChapterState.fromProgressOnlyRow(row),
          nowMs: nowMs,
        ),
  );
}

/// 「按章供给 / 合并漫画阅读进度」的 host 能力（**可选**，[BookProgressBatchHost] 同一范式：server
/// 用 `is` 协商，不实现的 host 不报能力位、端点 404）。
abstract interface class MangaChapterProgressHost {
  /// host 书库里漫画 [bookKey] 的全部章状态（没读过任何一章 = 空表）。书不在库 / 不是漫画 → null
  /// （端点 404）。
  Future<Map<String, RemoteMangaChapterState>?> readMangaChapterProgress(
    String bookKey,
  );

  /// 把 [incoming] 按章 LWW（[MangaChapterRegister]）合并进漫画 [bookKey]，返回合并**之后**
  /// 这本书的全部章状态。书不在库 / 不是漫画 → null（端点 404）。
  Future<Map<String, RemoteMangaChapterState>?> mergeMangaChapterProgress(
    String bookKey,
    Map<String, RemoteMangaChapterState> incoming,
  );
}

/// client 一次章状态 `PUT` 的回包：host 合并后的全部章状态；[progressOnlyLimitReached] = 请 host 建
/// progress-only 记录被拒（记录数已到 `kProgressOnlyRecordLimit`，此时 [states] 为空表）。
typedef MangaChapterProgressPut = ({
  Map<String, RemoteMangaChapterState> states,
  bool progressOnlyLimitReached,
});

/// [ProgressOnlyMangaChapterHost.mergeMangaChapterProgressChecked] 的结论。
final class MangaChapterProgressMerge {
  const MangaChapterProgressMerge.merged(
    Map<String, RemoteMangaChapterState> this.states,
  ) : progressOnlyLimitReached = false;

  /// host 既没有这部作品、也没有它的记录，且没建（client 没要求 / 没有可写的章）：端点 404。
  const MangaChapterProgressMerge.missing()
    : states = null,
      progressOnlyLimitReached = false;

  /// client 要求建记录，但 host 的记录数已到上限：端点回 200 空表 + [kLiveProgressOnlyLimitReachedKey]。
  const MangaChapterProgressMerge.limitReached()
    : states = null,
      progressOnlyLimitReached = true;

  /// 合并之后这部作品（书库条目或记录）的全部章状态；null = 没写（见两个具名构造）。
  final Map<String, RemoteMangaChapterState>? states;

  final bool progressOnlyLimitReached;
}

/// 可选 host 能力：替配对 client 记住 host 书库里**没有**的在线源章节式漫画的每章状态（progress-only
/// 记录，设计稿 `docs/specs/2026-11-28-progress-only-books-design.md` §7）。
///
/// 契约与书 / 有声书 / 视频的 `ProgressOnlyHost` 相同：
/// - **只按请求建**：[mergeMangaChapterProgressChecked] 的 `createProgressOnly` 为真、且至少写下一章
///   才建；已有记录任何 client 都能更新（[MangaChapterProgressHost.mergeMangaChapterProgress] 即「不建」
///   的那一种），[MangaChapterProgressHost.readMangaChapterProgress] 在 host 没有作品时回记录。
/// - **上限**：一部作品算一条，与其它 progress-only 记录共用 `kProgressOnlyRecordLimit`。
/// - **收养**：host 书库收下同键作品，记录经章状态仓（`MangaProgressStore`）按章并进
///   `manga_chapter_states` 并删掉（触发点同书 / 有声书 / 视频，见 engine `LocalProgressOnlyHost`）。
/// - **与删除无关**、不过期；只有管理页删除或收养会让它消失。
///
/// 装配经库模块表的 `progressOnlyMangaChapters` 槽位给出（服务器不做类型探测）；能力位
/// [kLiveLibraryProgressOnlyMangaChaptersCapability]。
abstract interface class ProgressOnlyMangaChapterHost {
  /// 把 [incoming] 按章 LWW 合并进作品 [bookKey]：host 书库有这部作品就落进它的章状态；没有就落进
  /// 它的 progress-only 记录，记录也没有时只在 [createProgressOnly] 为真、未到上限且真写下了章时
  /// 新建（[title] 记作显示名）。
  Future<MangaChapterProgressMerge> mergeMangaChapterProgressChecked(
    String bookKey,
    Map<String, RemoteMangaChapterState> incoming, {
    required bool createProgressOnly,
    required String title,
  });
}

/// [MangaChapterProgressHost] 的互联模块：路由 [kMangaChapterProgressPath]、能力位
/// [kMangaChapterProgressCapability]。由 `FushiSyncServer` 按库服务是否实现该能力自动装配（它是库服务
/// 的一部分，跟书进度端点一样，不另设装配点）。
class MangaChapterProgressInterconnectModule extends InterconnectHostModule {
  MangaChapterProgressInterconnectModule(
    this.host, {
    required this.progressOnly,
  });

  /// null = 这台 host 的库服务不提供章级进度（能力位不出现、路由 404）。
  final MangaChapterProgressHost? host;

  /// 替 client 记 host 书库里没有的在线源漫画的章状态（[ProgressOnlyMangaChapterHost]）；null = 没装：
  /// `PUT` 的 `createProgressOnly` 不起作用（已有记录照常经 [host] 更新）。能力位由库模块表在
  /// `liveLibrary` 分组里声明，这里只分派 `PUT`。
  final ProgressOnlyMangaChapterHost? progressOnly;

  @override
  String get name => kMangaChapterProgressCapability;

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability(kMangaChapterProgressCapability, capability),
  ];

  /// 能力值；null = 本 host 此刻不提供（键不出现）。
  Future<Object?> capability() async => feature.isAvailable
      ? const <String, Object?>{'v': kMangaChapterProgressWireVersion}
      : null;

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    InterconnectRoute.on<InterconnectCaller, MangaChapterProgressHost>(
      const InterconnectPath.subtree(kMangaChapterProgressPath),
      feature: feature,
      gate: InterconnectGate.credential(),
      handler: handle,
    ),
  ];

  /// 「装没装」只在这里声明一遍：没装由端点表回 404，[handle] 收到的功能对象恒非空。
  late final InterconnectFeature<MangaChapterProgressHost> feature =
      InterconnectFeature<MangaChapterProgressHost>(
        kMangaChapterProgressCapability,
        () => host,
      );

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
    MangaChapterProgressHost h,
  ) async {
    if (!request.path.startsWith('$kMangaChapterProgressPath/')) {
      return shelf.Response.notFound('Not found');
    }
    // 路径已由服务器解码；bookKey 只用于查库，不参与任何文件路径。
    final String bookKey = request.path.substring(
      kMangaChapterProgressPath.length + 1,
    );
    if (bookKey.isEmpty) return shelf.Response.notFound('Not found');
    switch (request.method.toUpperCase()) {
      case 'GET':
        final Map<String, RemoteMangaChapterState>? states = await h
            .readMangaChapterProgress(bookKey);
        if (states == null) return shelf.Response.notFound('Book not found');
        return _json(encodeMangaChapterStates(states));
      case 'PUT':
        final Map<String, dynamic>? body = await readJsonObjectBody(
          request.raw,
        );
        if (body == null) return shelf.Response(400, body: 'Invalid JSON');
        final Map<String, RemoteMangaChapterState> incoming;
        final bool createProgressOnly;
        try {
          incoming = decodeMangaChapterStates(body);
          createProgressOnly = parseLiveCreateProgressOnly(
            body[kLiveCreateProgressOnlyKey],
          );
        } on FormatException catch (e) {
          return shelf.Response(400, body: e.message);
        }
        final ProgressOnlyMangaChapterHost? records = progressOnly;
        if (records == null) {
          final Map<String, RemoteMangaChapterState>? merged = await h
              .mergeMangaChapterProgress(bookKey, incoming);
          if (merged == null) return shelf.Response.notFound('Book not found');
          return _json(encodeMangaChapterStates(merged));
        }
        final Object? title = body[kMangaChapterProgressTitleKey];
        final MangaChapterProgressMerge outcome = await records
            .mergeMangaChapterProgressChecked(
              bookKey,
              incoming,
              createProgressOnly: createProgressOnly,
              title: title is String ? title.trim() : '',
            );
        if (outcome.progressOnlyLimitReached) {
          return _json(<String, Object?>{
            ...encodeMangaChapterStates(
              const <String, RemoteMangaChapterState>{},
            ),
            kLiveProgressOnlyLimitReachedKey: true,
          });
        }
        final Map<String, RemoteMangaChapterState>? merged = outcome.states;
        if (merged == null) return shelf.Response.notFound('Book not found');
        return _json(encodeMangaChapterStates(merged));
      default:
        return shelf.Response(405);
    }
  }

  static shelf.Response _json(Map<String, Object?> body) => shelf.Response.ok(
    jsonEncode(body),
    // 章 key / bookKey 含 CJK：charset 必带。
    headers: const <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
    },
  );
}
