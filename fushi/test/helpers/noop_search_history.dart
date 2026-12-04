import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/models/media_history_repository.dart';

export 'package:fushi/src/models/media_history_repository.dart'
    show MediaHistoryRepository;

/// 查词页测试替身用的 [MediaHistoryRepository]：查词时顺手写入的搜索历史在这里丢掉，其余
/// 一律转给替身真接着的那份仓库（[_inner] 用到时才取：没接仓库的替身照旧在读的那一刻抛，
/// 与以前一样）。
///
/// 替身覆写 `AppModel.mediaHistoryRepo`：
/// `MediaHistoryRepository get mediaHistoryRepo =>
///     NoopSearchHistoryRepository(() => super.mediaHistoryRepo);`
/// 以前覆写的是 `AppModel` 上那个只转发给仓库的 `addToSearchHistory`，转发删了以后覆写点
/// 落到仓库本身。
class NoopSearchHistoryRepository extends Fake
    implements MediaHistoryRepository {
  NoopSearchHistoryRepository(this._inner);

  final MediaHistoryRepository Function() _inner;

  @override
  Future<void> addToSearchHistory({
    required String historyKey,
    required String searchTerm,
  }) async {}

  @override
  int get maximumSearchHistoryItems => _inner().maximumSearchHistoryItems;

  @override
  int get maximumMediaHistoryItems => _inner().maximumMediaHistoryItems;

  @override
  String get stashKey => _inner().stashKey;

  @override
  List<MediaItem> get mediaItems => _inner().mediaItems;

  @override
  Future<void> loadFromDb() => _inner().loadFromDb();

  @override
  Future<void> addMediaItem(MediaItem item) => _inner().addMediaItem(item);

  @override
  Future<void> updateMediaItem(MediaItem item) =>
      _inner().updateMediaItem(item);

  @override
  Future<void> removeFromReadingList(String mediaIdentifier) =>
      _inner().removeFromReadingList(mediaIdentifier);

  @override
  Future<void> deleteMediaItemById(MediaItem item) =>
      _inner().deleteMediaItemById(item);

  @override
  List<MediaItem> getMediaTypeHistory({required String mediaTypeKey}) =>
      _inner().getMediaTypeHistory(mediaTypeKey: mediaTypeKey);

  @override
  List<MediaItem> getMediaSourceHistory({required String mediaSourceKey}) =>
      _inner().getMediaSourceHistory(mediaSourceKey: mediaSourceKey);

  @override
  Future<void> removeFromSearchHistory({
    required String historyKey,
    required String searchTerm,
  }) => _inner().removeFromSearchHistory(
    historyKey: historyKey,
    searchTerm: searchTerm,
  );

  @override
  Future<void> clearSearchHistory({required String historyKey}) =>
      _inner().clearSearchHistory(historyKey: historyKey);

  @override
  List<String> getSearchHistory({required String historyKey}) =>
      _inner().getSearchHistory(historyKey: historyKey);

  @override
  bool isTermInSearchHistory({
    required String historyKey,
    required String searchTerm,
  }) => _inner().isTermInSearchHistory(
    historyKey: historyKey,
    searchTerm: searchTerm,
  );

  @override
  void addToStashData({required List<String> terms}) =>
      _inner().addToStashData(terms: terms);

  @override
  Future<void> removeFromStashData({required String term}) =>
      _inner().removeFromStashData(term: term);

  @override
  void clearStash() => _inner().clearStash();

  @override
  List<String> getStash() => _inner().getStash();

  @override
  bool isTermInStash(String searchTerm) => _inner().isTermInStash(searchTerm);

  @override
  void addListener(VoidCallback listener) => _inner().addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _inner().removeListener(listener);
}
