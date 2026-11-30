/// 复习库的类型化变更事件：库自己发，写入方不用「记得通知」。
///
/// 以前界面靠各处写完手动递增一个无类型的修订号（app 的 `srsRevisionProvider` / `bumpSrsRevision`），分不清
/// 种类也分不清来源，于是又叠出「同步拉入的那一跳」（`SrsRevisionOrigin`）与「只给互联推送看的本机写入」
/// （`srsLocalWriteProvider`）两层补丁；漏调一处就是「列表不刷新」，多调一处就是「同步自己唤醒自己」。
///
/// 现在事件在唯一的写入口发出：`SrsDbStore` 的每条内核命令之后（独占区收尾时合成一条）对比内核的刷新键
/// （`SrsRefreshKeys`，内核按类别持有、写命令提交后推进），哪一类键变了就标哪一类。种类不是 Dart 猜的，是内核
/// 记的；来源按这段时间里本副本发过的改投影命令定。
library;

/// 这次变化是谁写的。
enum SrsChangeOrigin {
  /// 本副本对象发出的本机写入（编辑、作答、制卡、导入、还原……）：要推给别的设备。
  local,

  /// 同步一轮自己落的（收别的设备的段与收尾、退役、对账时的去重 / 自愈；内核目录里标了 `pulls` 的命令）：界面要
  /// 重读，但不为它再触发一轮推送——否则同步自己唤醒自己。
  pulled,

  /// 不是本副本对象的命令造成的：别的 isolate / 进程 / 副本对象写了同一个 profile、本机状态被整份重读
  /// （覆盖恢复、写失败后的重读）、或绑定变了。分不清细节，消费方按「可能全变了」处理。
  external,

  /// 远程复习会话（库在已配对的主机上）：写操作成功后在客户端合成，线上没有逐实体的变更清单。
  remote,
}

/// 一次变化（一个独占区、或独占区外的一条命令）。
final class SrsStoreChange {
  const SrsStoreChange({
    required this.origin,
    this.content = false,
    this.structure = false,
    this.stats = false,
    this.rwkv = false,
    this.binding = false,
    this.cards,
  });

  /// 一切都可能变了（[origin] 自己给）：远程会话的写入、重读、换库。
  const SrsStoreChange.everything(this.origin, {this.binding = false})
    : content = true,
      structure = true,
      stats = true,
      rwkv = true,
      cards = null;

  final SrsChangeOrigin origin;

  /// 内容变了（笔记 / 卡 / 笔记类型 / 牌组的定义与修改；评分只落日志时不变）。
  final bool content;

  /// 牌组树或界面状态变了（牌组的增删改、收起 / 排序位、配置）。
  final bool structure;

  /// 会改变统计结果的落库（复习日志、排程）：到期计数、今日已学也随它变。
  final bool stats;

  /// RWKV 分数表要整表重查（牌组 / 配置类事件、应用了一批对端事件）。
  final bool rwkv;

  /// 绑定变了（profile 换了集合 / 目录）：按「库换了」处理。
  final bool binding;

  /// 只碰了这些卡（本副本的写入、且回包说得清时）；null = 说不清，按全部处理。
  final Set<String>? cards;

  /// 要不要推给别的设备。
  bool get needsPush => origin == SrsChangeOrigin.local;

  @override
  String toString() =>
      'SrsStoreChange(${origin.name}'
      '${content ? ' content' : ''}${structure ? ' structure' : ''}'
      '${stats ? ' stats' : ''}${rwkv ? ' rwkv' : ''}'
      '${binding ? ' binding' : ''}'
      '${cards == null ? '' : ' cards=${cards!.length}'})';
}
