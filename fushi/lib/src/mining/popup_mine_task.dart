import 'dart:async';

/// 一笔制卡的生命周期。独立于 Widget、WebView 和串行队列的寿命。
/// Zone 只传递请求，不改写字段或持久化格式。队列登记的回调继承登记时的 Zone。
final class PopupMineTask {
  PopupMineTask({required bool Function() isCurrent, required this.onAccepted})
    : isCurrent = _guardOrigin(isCurrent);

  // 热槽的 entry 可能仍在栈顶，但原生 WebView 已经换了文档。
  static bool Function() _guardOrigin(bool Function() current) {
    final document = _bridge?.isCurrent;
    return document == null ? current : () => current() && document();
  }

  final bool Function() isCurrent;
  final void Function() onAccepted;
  bool _accepted = false;
  bool _suppressed = false;
  bool _finished = false;

  static final Object _key = Object();
  static PopupMineTask? get _current {
    final Object? task = Zone.current[_key];
    return task is PopupMineTask ? task : null;
  }

  /// 必须等到宿主持有全部输入，且所有需要用户参与的步骤都已完成。
  static void accept() => _current?._accept();

  static void suppressAcceptance() {
    _current?._suppressed = true;
  }

  static bool Function() captureOrigin() => _current?.isCurrent ?? _always;
  static bool _always() => true;

  void _accept() {
    if (_accepted || _suppressed || _finished) return;
    _accepted = true;
    _bridge?.onOwned();
    if (isCurrent()) onAccepted();
  }

  /// 将返回给调用方的真实结果保留到任务结束。即使结果到达时已无弹窗，
  /// 仍由最初的调用链等待、处理错误和释放资源。
  Future<T> run<T>(Future<T> Function() job) => runZoned(() async {
    try {
      return await job();
    } finally {
      _finished = true;
    }
  }, zoneValues: <Object, Object>{_key: this});

  static final Object _bridgeKey = Object();
  static _MineBridge? get _bridge {
    final Object? bridge = Zone.current[_bridgeKey];
    return bridge is _MineBridge ? bridge : null;
  }

  /// 媒体清单在桥入口冻结。宿主选择在已接管输入后、消费外字之前等待一次。
  /// 延迟启动避免取消请求时留下无人等待的失败 Future。
  static Future<void> mediaReady() {
    final _MineBridge? bridge = _bridge;
    if (bridge == null) return Future<void>.value();
    return bridge.ready ??= Future<void>.sync(bridge.write).catchError((
      Object error,
      StackTrace stack,
    ) {
      bridge.ready = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  static Future<T> withBridge<T>({
    required Future<void> Function() write,
    required void Function() onOwned,
    bool Function()? isCurrent,
    required Future<T> Function() dispatch,
  }) => runZoned(
    dispatch,
    zoneValues: <Object, Object>{
      _bridgeKey: _MineBridge(write, onOwned, isCurrent),
    },
  );
}

final class _MineBridge {
  _MineBridge(this.write, this.onOwned, this.isCurrent);
  final bool Function()? isCurrent;
  final Future<void> Function() write;
  final void Function() onOwned;
  Future<void>? ready;
}
