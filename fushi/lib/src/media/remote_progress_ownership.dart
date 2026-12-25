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
  RemoteProgressOwnership._(this._lane)
    : _generation = _lane.generation,
      _seenConfirmations = _lane.confirmations;

  /// 接手 [server]（共享的协议层实例）上 [key] 那份进度的写入：此前的持有者全部作废。
  /// 只有阅读 / 播放会话打开时、和用户手动标已读 / 未读时调用。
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
  final int _seenConfirmations;

  /// 还没有别的会话接手。
  bool get isCurrent => _lane.generation == _generation;

  /// 排在同一份进度此前所有写入（含旧会话挂住的）之后跑 [write]。
  Future<T> serialized<T>(Future<T> Function() write) =>
      serializedAll(<RemoteProgressOwnership>[this], write);

  /// 一次写入管着好几份进度（整批标已读）：排在每一份此前的写入之后，做完之前每一份都占着。
  static Future<T> serializedAll<T>(
    Iterable<RemoteProgressOwnership> parts,
    Future<T> Function() write,
  ) {
    final List<_ProgressLane> lanes = <_ProgressLane>[
      for (final RemoteProgressOwnership part in parts) part._lane,
    ];
    final Future<T> result = Future.wait<void>(<Future<void>>[
      for (final _ProgressLane lane in lanes) lane.tail,
    ]).then((_) => write());
    final Future<void> done = result.then<void>((_) {}, onError: (Object _) {});
    for (final _ProgressLane lane in lanes) {
      lane.tail = done;
    }
    return result;
  }

  /// 此前排上的写入（含旧会话挂住的）都落定了。先等它再读服务器：读在写入落地之前，拿到的
  /// 就是自己马上要改掉的旧进度，会当成两侧分叉。只等、不占位：读挂住了不挡后面的写。
  Future<void> get settled => _lane.tail;

  /// 服务器答复收下了本机写的 [page]（或推送前核对时看到它本来就停在这一页）：两侧此刻
  /// 一致。
  ///
  /// 只有收到答复才记。没收到的（断网、超时、答复丢失）可能没送到，之后别的设备完全可能
  /// 真读到同一页；服务器的修改时刻也区分不了两者（时钟有偏差，容差内谁都可能写），所以
  /// 一律不作数，由对账去问用户。
  void confirmAgreed(int page) {
    _lane.confirmed = page;
    _lane.confirmations++;
    _lane.unanswered.clear();
    _lane.current = true;
  }

  /// 马上要把 [page] 发给服务器：收到答复（[confirmAgreed]）之前不知道送到没有。
  void sending(int page) {
    _lane.unanswered.add(page);
    _lane.current = true;
  }

  /// 发出去还没得到答复的页（还挂着的、答复丢了的）。服务器停在其中一页，可能是本机写的，
  /// 也可能是别的设备：证明不了，只能说明「本机停在一致的页」不等于「本机没动过」。应用重启
  /// 后由存着的那一份接上（[recallUnanswered]）。
  Set<int> get unansweredPages => Set<int>.unmodifiable(_lane.unanswered);

  /// 接上存着的 [pages]（上次运行时发出去、没得到答复的）。本次运行里已经发过或确认过的，
  /// 内存里的更新，不接。
  void recallUnanswered(Iterable<int> pages) {
    if (_lane.current) return;
    _lane.current = true;
    _lane.unanswered.addAll(pages);
  }

  /// 本句柄建立之后被服务器确认的最近一页，不论哪个会话写的（多半是旧会话挂住的推送
  /// 刚落地）；没有则 null。比调用方存着的旧基线新。
  int? get confirmedPage =>
      _lane.confirmations > _seenConfirmations ? _lane.confirmed : null;

  /// 关掉的会话把没报上去的收听时长留给接手的（或下次打开的）会话：时长是增量，和位置
  /// 不同，迟到也不会盖掉谁。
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

  int? confirmed;
  int confirmations = 0;
  final Set<int> unanswered = <int>{};

  /// [unanswered] 是本次运行的现状，不用再接存着的那一份。
  bool current = false;
  Duration unreported = Duration.zero;
  Future<void> tail = Future<void>.value();
}
