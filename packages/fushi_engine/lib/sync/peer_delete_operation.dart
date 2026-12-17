import 'dart:async';

/// 仅实际支持逐项删除回执的本地库声明能力。旧 host 不发此头。
abstract interface class PeerDeletionReceiptHost {}

/// 删除方为同一条墓碑固定操作 ID 和首次派发前的 host 时钟读数。
/// 后者只与 host 自己的本机入库时刻比较，绝不用 client 墙钟。
final class PeerDeleteOperation {
  const PeerDeleteOperation(this.id, this.cutoff);

  final String id;
  final int cutoff;
  static const String header = 'x-fushi-delete-operation';
  static const String clockHeader = 'x-fushi-delete-receipt-clock';
  String get wire => '$id:$cutoff';

  static final Object _zone = Object();
  static PeerDeleteOperation? get current =>
      Zone.current[_zone] as PeerDeleteOperation?;

  Future<T> bind<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: <Object?, Object?>{_zone: this});

  /// 现有 DELETE 的可选扩展。直删、老 client 都没有头，保持原行为。
  static Future<void> receive(String? value, Future<void> Function() delete) {
    if (value == null) return delete();
    final RegExpMatch? match = RegExp(
      r'^([a-f0-9]{40}):([1-9][0-9]{0,15})$',
    ).firstMatch(value);
    if (match == null) throw const FormatException('Invalid delete operation');
    return PeerDeleteOperation(match[1]!, int.parse(match[2]!)).bind(delete);
  }
}
