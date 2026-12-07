/// 限时远程调试（拍板台 Q-VhIhw-1v）：线上数据形状与分页的唯一实现。
///
/// 一台设备的用户在设置里手动打开「远程调试」窗口（默认关，[kRemoteDebugWindowChoices]
/// 里选时长，到点强制关），窗口开着时它的错误日志 / 诊断环对**已配对设备**只读可见：
///
/// - 本机是互联 host：已配对设备经 `GET /api/debug/status`、`GET /api/debug/logs` 拉
///   （[InterconnectRemoteDebugOps]，门 = 已配对设备专属凭据 + 窗口开着）。
/// - 本机是互联 client：它把新日志推给所连 host（`POST /api/debug/inbox`），host 收进
///   内存收件箱（[RemoteDebugInbox]），在 host 上看。互联请求只能 client → host，
///   client 这一侧没有端口可拉，所以 client 的日志只能由它自己推。
///
/// 两条路共用同一种记录（[RemoteDebugLogRecord]）与同一种分页（[pageRemoteDebugLog]）。
/// 只读：没有任何写本机状态的远程端点（写操作以后再议，见拍板原文）。
library;

import 'dart:math';

import 'package:fushi_engine/sync/remote_json.dart' show remoteJsonParser;

/// 互联端点的路由根。
const String kRemoteDebugRoot = '/api/debug';

/// 能力位键（`/api/capabilities`）。
const String kRemoteDebugCapability = 'remoteDebug';

/// 一页最多几条（拉与推同一个上限）。
const int kRemoteDebugPageMax = 500;

/// 一页默认几条。
const int kRemoteDebugPageDefault = 200;

/// 一条记录的正文 / 栈最多保留的字符数（超出截尾、标省略）：一条失控的长异常不该
/// 把一页撑到请求体上限。
const int kRemoteDebugMessageMaxChars = 4000;
const int kRemoteDebugStackMaxChars = 8000;

/// 推送请求体上限：[kRemoteDebugPageMax] 条 × 单条上限（约 12 K 字符）的量级。
const int kRemoteDebugInboxBodyMaxBytes = 8 * 1024 * 1024;

/// 用户能选的窗口时长（设置页与 CLI 同一组）。
const List<Duration> kRemoteDebugWindowChoices = <Duration>[
  Duration(hours: 1),
  Duration(hours: 2),
  Duration(hours: 4),
  Duration(hours: 8),
];

/// 窗口时长的上下限：调用方给的任何时长都夹到这里（[RemoteDebugWindow.open]）。
const Duration kRemoteDebugMinWindow = Duration(minutes: 5);
const Duration kRemoteDebugMaxWindow = Duration(hours: 24);

/// 一条记录的种类（wire 值即枚举名）。
enum RemoteDebugLogKind {
  /// 可恢复错误（错误日志页里的那些）。
  error,

  /// 致命错误。
  fatal,

  /// 诊断 / 取证（不计入用户可见错误）。
  diagnostic;

  static RemoteDebugLogKind? fromWire(Object? value) {
    for (final RemoteDebugLogKind k in values) {
      if (k.name == value) return k;
    }
    return null;
  }
}

/// 一条日志记录。[seq] 在产生它的那一侧单调递增（进程内），是分页游标。
final class RemoteDebugLogRecord {
  RemoteDebugLogRecord({
    required this.seq,
    required this.at,
    required this.kind,
    required this.source,
    required String message,
    String? stack,
  }) : message = _clip(message, kRemoteDebugMessageMaxChars),
       stack = stack == null || stack.isEmpty
           ? null
           : _clip(stack, kRemoteDebugStackMaxChars);

  final int seq;
  final DateTime at;
  final RemoteDebugLogKind kind;
  final String source;
  final String message;
  final String? stack;

  /// 换一个游标（收件箱按自己的序号重编，见 [RemoteDebugInbox]）。
  RemoteDebugLogRecord withSeq(int value) => RemoteDebugLogRecord(
    seq: value,
    at: at,
    kind: kind,
    source: source,
    message: message,
    stack: stack,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'seq': seq,
    'at': at.toUtc().toIso8601String(),
    'kind': kind.name,
    'source': source,
    'message': message,
    if (stack != null) 'stack': stack,
  };

  /// 坏形状回 null（对端的数据不可信，一条坏记录不拖垮整页）。
  @remoteJsonParser
  static RemoteDebugLogRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? seq = json['seq'];
    final DateTime? at = DateTime.tryParse('${json['at']}');
    final RemoteDebugLogKind? kind = RemoteDebugLogKind.fromWire(json['kind']);
    final Object? source = json['source'];
    final Object? message = json['message'];
    final Object? stack = json['stack'];
    if (seq is! int || at == null || kind == null) return null;
    if (source is! String || message is! String) return null;
    return RemoteDebugLogRecord(
      seq: seq,
      at: at,
      kind: kind,
      source: source,
      message: message,
      stack: stack is String ? stack : null,
    );
  }

  /// 人读的一行（CLI / 复制用）。
  String format() {
    final StringBuffer b = StringBuffer(
      '[${at.toLocal().toIso8601String()}] ${kind.name.toUpperCase()} '
      '$source\n$message',
    );
    if (stack != null) b.write('\n$stack');
    return b.toString();
  }

  static String _clip(String text, int max) =>
      text.length <= max ? text : '${text.substring(0, max)}…';
}

/// 一页日志。
///
/// - [epoch]：产生这些记录的那一次运行（进程）的随机标识。游标只在同一个 epoch 里有意义：
///   对端重启后序号从头来，客户端带着旧 epoch 来问时从头给（[pageRemoteDebugLog]）。
/// - [next]：下一次请求的 `after`。
/// - [dropped]：`(after, next]` 之间已经被环挤掉、拿不到的条数（> 0 时界面标「中间丢了 N 条」）。
/// - [more]：本页因 limit 截断，紧接着再拉一次还有。
final class RemoteDebugLogPage {
  const RemoteDebugLogPage({
    required this.epoch,
    required this.records,
    required this.next,
    required this.dropped,
    required this.more,
  });

  final String epoch;
  final List<RemoteDebugLogRecord> records;
  final int next;
  final int dropped;
  final bool more;

  Map<String, Object?> toJson() => <String, Object?>{
    'epoch': epoch,
    'next': next,
    'dropped': dropped,
    'more': more,
    'records': <Object?>[
      for (final RemoteDebugLogRecord r in records) r.toJson(),
    ],
  };

  @remoteJsonParser
  static RemoteDebugLogPage? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? epoch = json['epoch'];
    final Object? next = json['next'];
    final Object? records = json['records'];
    if (epoch is! String || next is! int || records is! List) return null;
    final Object? dropped = json['dropped'];
    return RemoteDebugLogPage(
      epoch: epoch,
      next: next,
      dropped: dropped is int && dropped > 0 ? dropped : 0,
      more: json['more'] == true,
      records: <RemoteDebugLogRecord>[
        for (final Object? r in records) ?RemoteDebugLogRecord.fromJson(r),
      ],
    );
  }
}

/// 一次运行的随机标识（[RemoteDebugLogPage.epoch]）。
String newRemoteDebugEpoch([Random? random]) {
  final Random r = random ?? Random.secure();
  return List<String>.generate(
    8,
    (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// 把 [limit] 夹到 `[1, kRemoteDebugPageMax]`；null = 默认页大小。
int clampRemoteDebugLimit(int? limit) =>
    (limit ?? kRemoteDebugPageDefault).clamp(1, kRemoteDebugPageMax);

/// **分页的唯一实现**（本机拉、收件箱读、推送取批都经它）。
///
/// [retained] 是此刻还留在环里的记录（任意顺序），[latestSeq] 是这一侧发出过的最大序号
/// （含已被挤掉的）。[clientEpoch] 与 [epoch] 不同（对端重启过 / 第一次问）时 [after]
/// 作废、从头给。
RemoteDebugLogPage pageRemoteDebugLog(
  Iterable<RemoteDebugLogRecord> retained, {
  required String epoch,
  required int latestSeq,
  required int after,
  String? clientEpoch,
  int? limit,
}) {
  final int from = clientEpoch == epoch ? max(0, after) : 0;
  final int cap = clampRemoteDebugLimit(limit);
  final List<RemoteDebugLogRecord> candidates =
      retained.where((RemoteDebugLogRecord r) => r.seq > from).toList()..sort(
        (RemoteDebugLogRecord a, RemoteDebugLogRecord b) =>
            a.seq.compareTo(b.seq),
      );
  final List<RemoteDebugLogRecord> taken = candidates.length > cap
      ? candidates.sublist(0, cap)
      : candidates;
  final int next = taken.isEmpty ? max(from, latestSeq) : taken.last.seq;
  return RemoteDebugLogPage(
    epoch: epoch,
    records: List<RemoteDebugLogRecord>.unmodifiable(taken),
    next: next,
    dropped: max(0, next - from - taken.length),
    more: candidates.length > taken.length,
  );
}

/// 一台设备此刻的只读状态（`GET /api/debug/status`、推送批次里的 `status`）。
///
/// 字段由各宿主填（版本、平台、系统、运行时长、错误计数……），这里只规定窗口相关的
/// 两个键由谁写：[kRemoteDebugExpiresAtKey] / [kRemoteDebugEpochKey] 一律由引擎从窗口与
/// 日志源取，宿主填了也会被覆盖。
const String kRemoteDebugExpiresAtKey = 'expiresAt';
const String kRemoteDebugEpochKey = 'epoch';
