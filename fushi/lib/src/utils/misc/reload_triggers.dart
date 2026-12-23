import 'dart:async';

/// 「重算一遍」的触发流：订阅时先发一次，之后 [sources] 任一来一个事件就发一次；全部
/// 来源都结束时结束。
///
/// 手动 [StreamController] 而不是 `async*`：取消订阅必须能立刻收敛（BUG-834）。
Stream<void> reloadTriggers(List<Stream<Object?>> sources) {
  late final StreamController<void> out;
  final List<StreamSubscription<Object?>> subscriptions =
      <StreamSubscription<Object?>>[];
  int open = sources.length;
  out = StreamController<void>(
    onListen: () {
      out.add(null);
      for (final Stream<Object?> source in sources) {
        subscriptions.add(
          source.listen(
            (_) => out.add(null),
            onDone: () {
              if (--open == 0) unawaited(out.close());
            },
          ),
        );
      }
    },
    onCancel: () async {
      for (final StreamSubscription<Object?> subscription in subscriptions) {
        await subscription.cancel();
      }
    },
  );
  return out.stream;
}
