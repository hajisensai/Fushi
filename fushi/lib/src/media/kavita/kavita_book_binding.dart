/// 本地 EPUB 书与 Kavita 章节的绑定（无 schema 变更）。
///
/// 绑定以 JSON 存进既有列 `EpubBooks.sourceMetadata`。该列对普通导入的 EPUB 恒为
/// null（只有在线漫画描述符 / LNReader 在线书 / Mihon 状态会写它），所以复用它不
/// 会和其它写入方打架；书被删时绑定随行消失，不需要额外清理。
///
/// 描述符带类型标记 [kKavitaBookMarker]，读取方一律先认标记再认字段：别人的
/// 描述符（在线漫画 / LNReader）解析为 null，绝不会被误当成 Kavita 绑定。
///
/// 描述符里**不存** API key / JWT / 带 key 的 URL，只存 `serverConfigId`，运行时再
/// 去 `kavita_servers` 取凭据。
library;

import 'dart:convert';

import 'package:fushi_engine/media/kavita/kavita_models.dart';

/// `sourceMetadata.type` 的取值；永不改（已写进用户库）。
const String kKavitaBookMarker = 'fushi-kavita-book';

const int _kBindingVersion = 1;

class KavitaBookBinding {
  const KavitaBookBinding({
    required this.serverConfigId,
    required this.seriesId,
    required this.volumeId,
    required this.chapterId,
    required this.libraryId,
    this.format = KavitaFormat.epub,
    this.cachedOnly = true,
    this.lastPushedAt,
    this.lastPulledAt,
    this.lastPushedPage,
    this.bookScrollId,
    this.lastOpenedAt,
    this.agreedSection,
    this.audioBehind = false,
    this.unansweredPages = const <int>{},
  });

  final String serverConfigId;
  final int seriesId;
  final int volumeId;
  final int chapterId;
  final int libraryId;

  /// `KavitaFormat` 值（目前只会是 epub）。
  final int format;

  /// true = 「阅读」拉下来的缓存副本：受 `kKavitaCachedBookLimit` 上限约束、超出按
  /// 最近使用淘汰，也可在设置里一键清理；false = 用户显式「下载」的持久副本，
  /// 只有「移除下载」才删。
  final bool cachedOnly;

  /// 最近一次经 Kavita 页打开（或下载）这一章的本地时刻（epoch 毫秒）；缓存淘汰按它
  /// （与阅读位置的更新时刻取较新者）排最近使用。旧绑定没有这个字段 = null。
  final int? lastOpenedAt;

  /// 最近一次成功推给服务器的本地时刻（epoch 毫秒）；null = 从没推过。
  final int? lastPushedAt;

  /// 最近一次从服务器拉进度的本地时刻（epoch 毫秒）。
  final int? lastPulledAt;

  /// 最近一次两侧达成一致的页号（脊柱页）：推送成功、打开时采用服务器进度、或拉取时
  /// 两侧本就相同。既用来去重（原地踏步不重复上报），也是打开时判断「本地动过没有」
  /// 的页级基线（见 `resolveKavitaProgress` 的 `lastSyncedPage`）。JSON 键名沿用
  /// `lastPushedPage`。
  final int? lastPushedPage;

  /// 最近一次与服务器交换的 `bookScrollId`（尽力而为的章内锚点）。
  final String? bookScrollId;

  // ── 可选字段（旧数据没有就当空）──────────────────────────────────────
  //
  // 旧版 app 读到时不认识、照常打开，它下一次写绑定就把这几项丢掉：退回到没有这几项时的
  // 行为，基线不受影响。随整库备份走、恢复出来过时的，代价是多问一次；互联不传绑定。

  /// [lastPushedPage] 在阅读器里落在的章，与它相同时不记：「图片合并」把单图片章并进后一章，
  /// 本地存的是后一章，Kavita 仍按原章号记，两者是同一屏（见 [pageAt]）。
  final int? agreedSection;

  /// 采用了服务器停着的 [lastPushedPage]（或手动标了已读 / 未读），有声书还留在原来的章。
  /// 只管一件事：音频把正文带离那一页时，上传前先问。音频安置好、用户自己翻走、当场选定
  /// 才清；只是读到两侧同页不清。
  final bool audioBehind;

  /// 发给服务器、没收到答复的页：服务器停在其中一页，可能是本机写的。收到答复或再次一致时
  /// 清空。
  final Set<int> unansweredPages;

  /// 本地停在第 [section] 章时，按服务器的章号是哪一页。
  int pageAt(int section) =>
      section == agreedSection ? lastPushedPage ?? section : section;

  /// [agreedSection] 传函数：null 也是一个值（两者同章）。
  KavitaBookBinding copyWith({
    bool? cachedOnly,
    int? lastPushedAt,
    int? lastPulledAt,
    int? lastPushedPage,
    String? bookScrollId,
    int? lastOpenedAt,
    int? Function()? agreedSection,
    bool? audioBehind,
    Set<int>? unansweredPages,
  }) => KavitaBookBinding(
    serverConfigId: serverConfigId,
    seriesId: seriesId,
    volumeId: volumeId,
    chapterId: chapterId,
    libraryId: libraryId,
    format: format,
    cachedOnly: cachedOnly ?? this.cachedOnly,
    lastPushedAt: lastPushedAt ?? this.lastPushedAt,
    lastPulledAt: lastPulledAt ?? this.lastPulledAt,
    lastPushedPage: lastPushedPage ?? this.lastPushedPage,
    bookScrollId: bookScrollId ?? this.bookScrollId,
    lastOpenedAt: lastOpenedAt ?? this.lastOpenedAt,
    agreedSection: agreedSection == null ? this.agreedSection : agreedSection(),
    audioBehind: audioBehind ?? this.audioBehind,
    unansweredPages: unansweredPages ?? this.unansweredPages,
  );

  /// 是否指向同一台服务器上的同一章。
  bool sameChapterAs(String serverConfigId, int chapterId) =>
      this.serverConfigId == serverConfigId && this.chapterId == chapterId;

  String encode() => jsonEncode(<String, Object?>{
    'type': kKavitaBookMarker,
    'version': _kBindingVersion,
    'serverConfigId': serverConfigId,
    'seriesId': seriesId,
    'volumeId': volumeId,
    'chapterId': chapterId,
    'libraryId': libraryId,
    'format': format,
    'cachedOnly': cachedOnly,
    if (lastPushedAt != null) 'lastPushedAt': lastPushedAt,
    if (lastPulledAt != null) 'lastPulledAt': lastPulledAt,
    if (lastPushedPage != null) 'lastPushedPage': lastPushedPage,
    if (bookScrollId != null) 'bookScrollId': bookScrollId,
    if (lastOpenedAt != null) 'lastOpenedAt': lastOpenedAt,
    if (agreedSection != null) 'agreedSection': agreedSection,
    if (audioBehind) 'audioBehind': true,
    if (unansweredPages.isNotEmpty) 'unansweredPages': unansweredPages.toList(),
  });

  /// 解析 `sourceMetadata`；不是 Kavita 绑定 / 字段缺失 / 非 JSON 一律 null。
  static KavitaBookBinding? tryParse(String? sourceMetadata) {
    if (sourceMetadata == null || !sourceMetadata.contains(kKavitaBookMarker)) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(sourceMetadata);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?> ||
        decoded['type'] != kKavitaBookMarker) {
      return null;
    }
    final Object? serverId = decoded['serverConfigId'];
    final Object? chapterId = decoded['chapterId'];
    final Object? seriesId = decoded['seriesId'];
    if (serverId is! String || serverId.isEmpty) return null;
    if (chapterId is! int || seriesId is! int) return null;
    int intOr(Object? v, int fallback) => v is int ? v : fallback;
    return KavitaBookBinding(
      serverConfigId: serverId,
      seriesId: seriesId,
      volumeId: intOr(decoded['volumeId'], 0),
      chapterId: chapterId,
      libraryId: intOr(decoded['libraryId'], 0),
      format: intOr(decoded['format'], KavitaFormat.epub),
      cachedOnly: decoded['cachedOnly'] is bool
          ? decoded['cachedOnly']! as bool
          : true,
      lastPushedAt: decoded['lastPushedAt'] is int
          ? decoded['lastPushedAt']! as int
          : null,
      lastPulledAt: decoded['lastPulledAt'] is int
          ? decoded['lastPulledAt']! as int
          : null,
      lastPushedPage: decoded['lastPushedPage'] is int
          ? decoded['lastPushedPage']! as int
          : null,
      bookScrollId: decoded['bookScrollId'] is String
          ? decoded['bookScrollId']! as String
          : null,
      lastOpenedAt: decoded['lastOpenedAt'] is int
          ? decoded['lastOpenedAt']! as int
          : null,
      agreedSection: decoded['agreedSection'] is int
          ? decoded['agreedSection']! as int
          : null,
      audioBehind: decoded['audioBehind'] == true,
      unansweredPages: switch (decoded['unansweredPages']) {
        final List<Object?> pages => pages.whereType<int>().toSet(),
        _ => const <int>{},
      },
    );
  }
}

/// `sourceMetadata` 是否 Kavita 绑定（廉价判定，供过滤用）。
bool isKavitaBookMetadata(String? sourceMetadata) =>
    KavitaBookBinding.tryParse(sourceMetadata) != null;
