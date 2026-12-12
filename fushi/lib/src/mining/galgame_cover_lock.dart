/// 游戏封面的每游戏互斥（换封面 ↔ 存储页删生成的封面）。
///
/// 游戏封面固定落在 `game_covers/<galgames.id>.<ext>`：换封面是「先把新图写到这个路径，再
/// 写指针与来源」两步。存储页删一张生成的封面是「清指针 → 受管文件账本回收文件」。两边
/// 不互斥时，删除可能落在换封面的两步之间：旧来源还是生成物、指针还指着同一路径，清掉
/// 指针后回收器把刚写好的新图删了，随后新指针指向一个不存在的文件。两边都只经
/// [GalgameCoverLock.run] 进入，同一个游戏串行，不同游戏互不阻塞（自动补封面是并发跑的）。
library;

import 'dart:async';

/// 见库文档。
abstract final class GalgameCoverLock {
  /// gameId → 当前排在最后的那一段的完成信号。
  static final Map<String, Future<void>> _tails = <String, Future<void>>{};

  /// 在 [gameId] 这把锁里跑 [body]：等前面排着的跑完再开始，[body] 抛错也会放锁。
  static Future<T> run<T>(String gameId, Future<T> Function() body) async {
    final Future<void> previous = _tails[gameId] ?? Future<void>.value();
    final Completer<void> done = Completer<void>();
    _tails[gameId] = done.future;
    try {
      await previous;
      return await body();
    } finally {
      done.complete();
      // 没人在后面排队了就把这一格收掉，长期运行不攒键。
      if (identical(_tails[gameId], done.future)) _tails.remove(gameId);
    }
  }
}
