import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/media_history_repository.dart';

export 'package:fushi/src/models/media_history_repository.dart'
    show MediaHistoryRepository;

/// 查词页测试替身用的 [MediaHistoryRepository]：替身不接库，查词时顺手写入的搜索历史
/// 在它们那里是空操作。其余成员一律没实现（[Fake]），用到就抛——替身不该碰别的历史。
///
/// 替身覆写 `AppModel.mediaHistoryRepo` 返回它（以前覆写的是 `AppModel` 上那个只转发给
/// 仓库的 `addToSearchHistory`，转发删了以后覆写点落到仓库本身）。
class NoopSearchHistoryRepository extends Fake
    implements MediaHistoryRepository {
  @override
  Future<void> addToSearchHistory({
    required String historyKey,
    required String searchTerm,
  }) async {}
}
