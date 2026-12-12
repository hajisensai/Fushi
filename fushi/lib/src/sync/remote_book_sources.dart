import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteBookInfo;

/// 书架上多个远端书来源**并存**时的合并与归属（拍板台 pr4581-remote-sources）。
///
/// 互联对端与云盘备份同时可用时两边的书一起列，每本远端书记住**产出它的那个来源**
/// （来源身份 `remoteLibrarySourceId`）：下载 / 删除 / 隐藏 / 取封面 / 补拉有声书都
/// 按条目找回它自己的来源，不再有「书架当前只有一个来源」这个假设。
///
/// 同一本书出现在多个来源时只留优先级最高的那一条——优先级就是 [listings] 的顺序
/// （互联 > 云盘：互联能续传、带有声书 / 进度，云盘只能整本下载）。「同一本」的判据
/// 与本端去重（`dedupeRemoteBooks`）同一口径：书名派生键 `keyOf(title)`，或 host 显式
/// 下发的 bookKey；再加上下载身份 [RemoteBookInfo.downloadId]，保证合并结果里每个
/// 下载身份只归一个来源（归属表按它索引）。
class RemoteBookSourceListing {
  const RemoteBookSourceListing({required this.sourceId, required this.books});

  /// 来源身份（`RemoteLibrarySource.remoteLibrarySourceId`）。
  final String sourceId;
  final List<RemoteBookInfo> books;
}

/// [mergeRemoteBookListings] 的结果：合并后的清单 + 每条的归属来源。
class MergedRemoteBooks {
  const MergedRemoteBooks({required this.books, required this.owners});

  /// 按来源优先级、来源内原顺序排列；同一本书只出现一次。
  final List<RemoteBookInfo> books;

  /// [RemoteBookInfo.downloadId] → 产出它的来源身份。
  final Map<String, String> owners;
}

/// 一本远端书的「同一本」判据键：书名派生键，加上 host 下发的 bookKey（有就算）。
Set<String> remoteBookIdentityKeys(
  RemoteBookInfo book,
  String Function(String title) keyOf,
) => <String>{
  'title:${keyOf(book.title)}',
  if (book.bookKey != null && book.bookKey!.isNotEmpty) 'key:${book.bookKey}',
};

/// 把各来源的清单按 [listings] 的顺序（= 来源优先级）合并：同一本书只留第一个来源
/// 的那一条。纯函数。
MergedRemoteBooks mergeRemoteBookListings(
  List<RemoteBookSourceListing> listings, {
  required String Function(String title) keyOf,
}) {
  final List<RemoteBookInfo> books = <RemoteBookInfo>[];
  final Map<String, String> owners = <String, String>{};
  // 前面的来源已认领的身份键；同一来源内部不互相去重（那是来源自己的清单语义）。
  final Set<String> claimed = <String>{};
  for (final RemoteBookSourceListing listing in listings) {
    final Set<String> claimedHere = <String>{};
    for (final RemoteBookInfo book in listing.books) {
      final Set<String> keys = remoteBookIdentityKeys(book, keyOf);
      if (keys.any(claimed.contains) || owners.containsKey(book.downloadId)) {
        continue;
      }
      claimedHere.addAll(keys);
      owners[book.downloadId] = listing.sourceId;
      books.add(book);
    }
    claimed.addAll(claimedHere);
  }
  return MergedRemoteBooks(books: books, owners: owners);
}
