/// 一份远端进度（某台服务器上的某一章 / 某本有声书）此刻归哪个会话写。
///
/// 关书只等有限的时间就放手，推送可能还挂在路上；用户重开同一本后，旧会话迟到的写入会
/// 把进度退回旧位置。每个会话打开时 [take]，后来者接手后旧会话的 [isCurrent] 变 false，
/// 它没发出去的位置就作废；[serialized] 让同一份进度的写入按先后逐个发，新会话的位置
/// 不会先于旧会话挂住的那次落到服务器。
///
/// 纯内存、与设计系统无关。
library;

class RemoteProgressOwnership {
  RemoteProgressOwnership._(this._lane) : _generation = ++_lane.generation;

  /// 接手 [server]（共享的协议层实例）上 [key] 那份进度的写入。
  factory RemoteProgressOwnership.take(Object server, Object key) =>
      RemoteProgressOwnership._(
        (_lanes[server] ??= <Object, _ProgressLane>{})[key] ??= _ProgressLane(),
      );

  static final Expando<Map<Object, _ProgressLane>> _lanes =
      Expando<Map<Object, _ProgressLane>>('remote progress lanes');

  final _ProgressLane _lane;
  final int _generation;

  /// 还没有别的会话接手。
  bool get isCurrent => _lane.generation == _generation;

  /// 排在同一份进度此前所有写入（含旧会话挂住的）之后跑 [write]。
  Future<T> serialized<T>(Future<T> Function() write) {
    final Future<T> result = _lane.tail.then((_) => write());
    _lane.tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

class _ProgressLane {
  int generation = 0;
  Future<void> tail = Future<void>.value();
}
