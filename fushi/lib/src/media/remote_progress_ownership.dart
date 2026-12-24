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
  RemoteProgressOwnership._(this._lane) : _generation = _lane.generation;

  /// 接手 [server]（共享的协议层实例）上 [key] 那份进度的写入：此前的持有者全部作废。
  /// 只有阅读 / 播放会话打开时调用。
  factory RemoteProgressOwnership.take(Object server, Object key) {
    final _ProgressLane lane = _laneOf(server, key);
    lane.generation++;
    return RemoteProgressOwnership._(lane);
  }

  /// 不接手，只跟着现有的写入排队：正在读的会话不受影响，之后有会话打开时本句柄作废。
  /// 给会话之外的一次性推送（删本地副本前保住进度）用。
  factory RemoteProgressOwnership.join(Object server, Object key) =>
      RemoteProgressOwnership._(_laneOf(server, key));

  static _ProgressLane _laneOf(Object server, Object key) =>
      (_lanes[server] ??= <Object, _ProgressLane>{})[key] ??= _ProgressLane();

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

  /// 本机最近一次写出去的页（含还不知道成没成的）。服务器正停在这一页 = 那条记录是本机
  /// 自己写的，不是别的设备推进的。
  int? get lastWrittenPage => _lane.lastWrittenPage;
  set lastWrittenPage(int? page) => _lane.lastWrittenPage = page;

  /// 被接手的会话把没报上去的收听时长留给接手的会话：时长是增量，和位置不同，迟到也
  /// 不会盖掉谁。
  void leaveUnreported(Duration listened) => _lane.unreported += listened;

  /// 取走留下的时长（取走即清零，只会报一次）。
  Duration takeUnreported() {
    final Duration left = _lane.unreported;
    _lane.unreported = Duration.zero;
    return left;
  }
}

class _ProgressLane {
  int generation = 0;
  int? lastWrittenPage;
  Duration unreported = Duration.zero;
  Future<void> tail = Future<void>.value();
}
