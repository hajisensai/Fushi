/// 字体目录（`font_catalog` / `font_targets` 与各用途旧列表）的写入队列，全进程一条。
library;

/// 一次变更 = 「读最新目录 → 改 → 写穿并刷新消费端」整段排队。字体库页、控制通道、
/// 引导页的后台下载、浏览器扩展、字体同步都写同一份目录；各排各的队时，谁的整份写回都
/// 可能建立在别人提交之前的快照上，把别人刚写的行抹掉。
abstract final class FontCatalogWriteQueue {
  /// 在飞的尾巴；空闲时为 null。不留一个已完成的 Future 给下一次去接：它的回调调度归出生
  /// 的 zone 管，跨 zone（widget 测试的 fake-async）接上去新任务起不了跑。
  static Future<void>? _tail;

  static Future<T> run<T>(Future<T> Function() body) {
    final Future<void>? before = _tail;
    final Future<T> result = before == null
        ? Future<T>.sync(body)
        : before.then((_) => body());
    // 链本身只负责排队；失败照样经 result 抛给调用方。
    late final Future<void> tail;
    tail = result.then<void>((T _) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_tail, tail)) _tail = null;
    });
    _tail = tail;
    return result;
  }
}
