import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';

/// 书「读完」标记的跨设备同步（BUG-5948）。
///
/// 书的读完标记是 `epub_books.completed_at`（漫画卷、PDF 也是 `epub_books` 行，同一列）。
/// 它此前纯本机：互联只同步阅读位置（`RemoteBookProgress`），云盘文件箱也不带它，于是桌面
/// 标了读完，手机只看到同步过去的位置（章首 ≈ 0%）。书架本来就让读完标记压过位置
/// （`classifyShelfReadStatus`），标记一到手机就显示「读完」。
///
/// 模型照抄视频的看完标记（`video_progress.completed_at` + `completed_stamp_at`）：每本书一对
/// （标记，戳），合并 = 「严格较新的戳胜」（`syncStampToLand`，毒戳纪律在里面），带戳的空标记
/// = 显式取消过，取消也能收敛。与阅读位置的寄存器（`RemoteBookProgress`）是两只独立的戳：
/// 标记读完不是一次阅读，读一页也不该改标记。
///
/// 载体是清单类种类（`BookFinishMarksManifestKind`，登记表 `SyncKindId.bookFinishMarks`）：
/// - 互联：`GET /api/library/book-finish-marks` 一次拿 host 全部书的标记与 host 库里有哪些书
///   （[BookFinishMarkManifest.heldKeys]），client 落地较新的，本机还有 host 没覆盖、且 host 库里
///   有这本书的标记（[bookFinishMarkManifestCovers]）才 `POST` 一次；host 用同一个
///   落地函数（[applyBookFinishMarkManifest]）并入，与本机出站同步同一把窄锁。老 host 没有这条
///   路由（404）→ 同步报告记一条「对端版本过旧」，这一项跳过。
/// - 云盘 / WebDAV 文件箱：各设备在清单命名空间里写自己的 `book-finish-marks-<deviceId>.json`，
///   读时把全部设备的逐份并入。
///
/// 书的跨端身份与标签清单、合集清单同一套（[CollectionBookIdentityIndex]：wire bookKey，互联
/// 漫画卷换成对端 bookKey）；本机没有的书跳过，书到了本机之后下一轮自然补上。
class BookFinishMarkManifest implements CanonicalJsonManifest {
  const BookFinishMarkManifest({
    this.version = currentVersion,
    this.marks = const <BookFinishMarkEntry>[],
    this.heldKeys,
  });

  static const int currentVersion = 1;
  static const String _label = 'book finish mark manifest';

  final int version;

  /// 按 [BookFinishMarkEntry.key] 排序、键唯一。
  final List<BookFinishMarkEntry> marks;

  /// 产出方库里**有**的全部书的 wire 书键（不论标没标过）；null = 产出方没说。只有 host 的
  /// GET 带它（[loadLocalBookFinishMarkManifest] 的 `withHeldBooks`）：client 据此判断一条
  /// 标记 host 落不落得了地——host 只在它库里的书上存标记，库里没有的书推过去永远落不了地，
  /// 不带这份清单时 [bookFinishMarkManifestCovers] 只能判「没覆盖」，每轮多 POST 一次。
  /// 文件箱文件与 client 的 POST 不带（文件箱没有「落不了地」的问题，带了只会让每次导入
  /// 都改写文件）。
  final Set<String>? heldKeys;

  /// 严格解码：结构非法 / 版本过新抛 [FormatException]（调用方把这份当损坏跳过）。
  /// 戳不为正的条目没有意义，丢弃；同一个键出现多次取较新的戳。
  @remoteJsonParser
  factory BookFinishMarkManifest.fromJson(Object? json) {
    final Map<String, dynamic> map = requireManifestObject(json, _label);
    final int version = requireManifestVersion(
      map,
      currentVersion: currentVersion,
      label: _label,
    );
    final Object? books = map['books'];
    if (books != null && books is! List) {
      throw const FormatException('$_label: "books" is not a list');
    }
    return BookFinishMarkManifest(
      version: version,
      marks: _normalized(<BookFinishMarkEntry>[
        for (final Object? e in requireManifestList(map, 'marks', _label))
          BookFinishMarkEntry.fromJson(e),
      ]),
      heldKeys: books == null
          ? null
          : <String>{
              for (final Object? k in books as List<Object?>)
                if (k is String && k.isNotEmpty)
                  k
                else
                  throw const FormatException('$_label: bad "books" entry'),
            },
    );
  }

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'marks': <Map<String, dynamic>>[
      for (final BookFinishMarkEntry e in marks) e.toJson(),
    ],
    if (heldKeys != null) 'books': heldKeys!.toList()..sort(),
  };

  @override
  Map<String, dynamic> contentJson() => toJson();

  @override
  String canonicalJson() => canonicalManifestJson(this);

  /// 去掉戳不为正的条目、同键取较新的戳（[compareSyncStamps] 的全序，与顺序无关），按键排序。
  static List<BookFinishMarkEntry> _normalized(
    Iterable<BookFinishMarkEntry> entries, {
    int? nowMs,
  }) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final Map<String, BookFinishMarkEntry> byKey =
        <String, BookFinishMarkEntry>{};
    for (final BookFinishMarkEntry e in entries) {
      if (e.key.isEmpty || e.markedAtMs <= 0) continue;
      final BookFinishMarkEntry? held = byKey[e.key];
      if (held == null ||
          compareSyncStamps(e.markedAtMs, held.markedAtMs, nowMs: now) > 0) {
        byKey[e.key] = e;
      }
    }
    final List<String> keys = byKey.keys.toList()..sort();
    return List<BookFinishMarkEntry>.unmodifiable(<BookFinishMarkEntry>[
      for (final String k in keys) byKey[k]!,
    ]);
  }
}

/// 一本书的读完标记：wire 书键 [key] + 标记时刻 [completedAtMs]（null = 未读完 / 显式取消）
/// + 它的戳 [markedAtMs]（> 0）。
class BookFinishMarkEntry {
  const BookFinishMarkEntry({
    required this.key,
    required this.completedAtMs,
    required this.markedAtMs,
  });

  final String key;
  final int? completedAtMs;
  final int markedAtMs;

  @remoteJsonParser
  factory BookFinishMarkEntry.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('book finish mark: not a JSON object');
    }
    final Object? key = json['key'];
    if (key is! String) {
      throw const FormatException('book finish mark: bad key');
    }
    int? intOf(String field) => switch (json[field]) {
      final int v => v,
      final num v when v == v.truncate() => v.toInt(),
      null => null,
      _ => throw FormatException('book finish mark: bad "$field"'),
    };
    final int? markedAt = intOf('markedAt');
    if (markedAt == null) {
      throw const FormatException('book finish mark: missing "markedAt"');
    }
    final int? completedAt = intOf('completedAt');
    return BookFinishMarkEntry(
      key: key,
      completedAtMs: completedAt != null && completedAt > 0
          ? completedAt
          : null,
      markedAtMs: markedAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'key': key,
    if (completedAtMs != null) 'completedAt': completedAtMs,
    'markedAt': markedAtMs,
  };

  @override
  bool operator ==(Object other) =>
      other is BookFinishMarkEntry &&
      other.key == key &&
      other.completedAtMs == completedAtMs &&
      other.markedAtMs == markedAtMs;

  @override
  int get hashCode => Object.hash(key, completedAtMs, markedAtMs);

  @override
  String toString() =>
      'BookFinishMarkEntry($key, completedAt=$completedAtMs, '
      'markedAt=$markedAtMs)';
}

/// 本机的读完标记清单：写过标记（戳 > 0，含显式取消过的）的书，键换成 wire 书键。
/// host 的 GET 与 client 的推送 / 文件箱本端文件用同一份；host 的 GET 另带
/// [withHeldBooks]（库里全部书的 wire 书键，[BookFinishMarkManifest.heldKeys]）。
Future<BookFinishMarkManifest> loadLocalBookFinishMarkManifest(
  FushiDatabase db, {
  bool withHeldBooks = false,
}) async {
  final Map<String, ({int? completedAtMs, int stampAt})> marks = await db
      .getEpubBookFinishMarks();
  if (marks.isEmpty && !withHeldBooks) return const BookFinishMarkManifest();
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db, withGames: false);
  return BookFinishMarkManifest(
    heldKeys: withHeldBooks
        ? <String>{
            for (final EpubBookRow b in await db.getAllEpubBooks())
              if (b.bookKey.isNotEmpty)
                identities.wireKey(MediaKind.epub.dbValue, b.bookKey),
          }
        : null,
    marks: BookFinishMarkManifest._normalized(<BookFinishMarkEntry>[
      for (final MapEntry<String, ({int? completedAtMs, int stampAt})> e
          in marks.entries)
        BookFinishMarkEntry(
          key: identities.wireKey(MediaKind.epub.dbValue, e.key),
          completedAtMs: e.value.completedAtMs,
          markedAtMs: e.value.stampAt,
        ),
    ]),
  );
}

/// 把 [remote] 的标记逐书并进本机（[FushiDatabase.landEpubBookCompleted]：对端戳严格较新才
/// 写，取消同样落地），返回实际落地的书数。host 并入 client 的 POST、client 落地 host 那份
/// 与文件箱上别的设备的文件、都走这一个函数。本机没有的书跳过。不报给追番。
Future<int> applyBookFinishMarkManifest(
  FushiDatabase db,
  BookFinishMarkManifest remote, {
  int? nowMs,
}) async {
  if (remote.marks.isEmpty) return 0;
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final CollectionBookIdentityIndex identities =
      await CollectionBookIdentityIndex.load(db, withGames: false);
  final Map<String, int> storedStamps = <String, int>{
    for (final EpubBookRow b in await db.getAllEpubBooks())
      b.bookKey: b.completedStampAt,
  };
  // 已经一致的标记（稳态下是全部）对着刚读的一份就筛掉，不逐本开事务；剩下的一次提交，
  // 落地裁决仍由 [FushiDatabase.landEpubBookCompleted] 对着库里现值再做一遍。
  final List<({String bookKey, BookFinishMarkEntry mark})> pending =
      <({String bookKey, BookFinishMarkEntry mark})>[];
  for (final BookFinishMarkEntry e in remote.marks) {
    final String bookKey = identities.localBookKey(e.key) ?? e.key;
    final int? stored = storedStamps[bookKey];
    if (stored == null ||
        syncStampToLand(e.markedAtMs, stored, nowMs: now) == null) {
      continue;
    }
    pending.add((bookKey: bookKey, mark: e));
  }
  if (pending.isEmpty) return 0;
  return db.transaction(() async {
    int changed = 0;
    for (final ({String bookKey, BookFinishMarkEntry mark}) p in pending) {
      if (await db.landEpubBookCompleted(
        p.bookKey,
        completedAtMs: p.mark.completedAtMs,
        stampAt: p.mark.markedAtMs,
        nowMs: now,
      )) {
        changed++;
      }
    }
    return changed;
  });
}

/// [remote] 是否已包含 [local] 的全部**能落地的**标记知识：本机每一条，对端要么库里没有这本
/// 书（[BookFinishMarkManifest.heldKeys] 不含它——host 只在它库里的书上存标记，推过去也落不
/// 了地），要么有同键、戳不比它旧的一条（[syncStampCovers]，与落地同一口径：对端存着毒戳时
/// 判「没覆盖」，推过去让它自愈）。true ⇒ client 不必 POST。
///
/// 对端没说库里有哪些书（[BookFinishMarkManifest.heldKeys] 为 null）时，没有条目的书只能判
/// 「没覆盖」：对端可能有这本书、只是从没标过。
bool bookFinishMarkManifestCovers(
  BookFinishMarkManifest remote,
  BookFinishMarkManifest local, {
  int? nowMs,
}) {
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final Map<String, int> remoteStamps = <String, int>{
    for (final BookFinishMarkEntry e in remote.marks) e.key: e.markedAtMs,
  };
  final Set<String>? held = remote.heldKeys;
  for (final BookFinishMarkEntry e in local.marks) {
    if (held != null && !held.contains(e.key)) continue;
    if (!syncStampCovers(remoteStamps[e.key], e.markedAtMs, nowMs: now)) {
      return false;
    }
  }
  return true;
}
