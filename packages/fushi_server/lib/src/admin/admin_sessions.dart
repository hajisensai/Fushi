/// WebUI 登录会话：浏览器 cookie 里放的是随机会话值，不是 `admin_token`（BUG-6489）。
///
/// cookie 不按端口隔离，同一台主机上别的服务都收得到它；泄出去的只该是一次登录，登出 /
/// 到期 / 换 token 就作废，而不是能换来整个管理面的长期凭据。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart' show FushiSyncServer;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';

/// 会话表落在 [file]，重启（改设置、远程更新）后不用重新登录。表里只记
/// `HMAC(admin_token, 会话值)`：文件进了备份也拿不出能用的 cookie；`admin_token` 一换，
/// 旧记录全对不上，旧会话随之失效。
///
/// 内存里的表说了算，写盘失败不影响登录和登出：盘写满时正要登录进来删东西。没写成的隔
/// [retryInterval] 再写，关机时（[dispose]）再试一次。
class AdminSessions {
  AdminSessions({
    required this.file,
    required String token,
    DateTime Function() now = DateTime.now,
    this.retryInterval = const Duration(minutes: 1),
    this.onSaveError,
  }) : _hmac = Hmac(sha256, utf8.encode(token)),
       _now = now;

  /// 登录后多久要重新登录。
  static const Duration lifetime = Duration(days: 30);

  final File file;
  final Duration retryInterval;

  /// 写不下去时报一次，写成之前不重复报。
  final void Function(Object error)? onSaveError;
  final Hmac _hmac;
  final DateTime Function() _now;

  /// 会话值的 HMAC → 到期时刻（毫秒）。
  final Map<String, int> _expiry = <String, int>{};
  final EntityWriteGate<String> _writes = EntityWriteGate<String>();

  /// 盘上的表还没跟上内存（上次没写成）。
  bool _behind = false;

  /// 其中有登出：盘上还留着已经作废的会话。
  bool _staleOnDisk = false;
  bool _disposed = false;
  Timer? _retry;

  /// 读回上次的会话。没有 / 读不出 = 都要重新登录。
  Future<void> load() async {
    _expiry.clear();
    try {
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      for (final MapEntry<Object?, Object?> e in decoded.entries) {
        if (e.value case final int expires) _expiry['${e.key}'] = expires;
      }
    } on FileSystemException {
      // 还没人登录过。
    } on FormatException {
      // 文件坏了：重新登录会重写它。
    }
  }

  /// 开一个会话，返回放进 cookie 的值。
  Future<String> open() async {
    final String value = FushiSyncServer.generateToken();
    final DateTime now = _now();
    _expiry
      ..removeWhere((String _, int t) => t <= now.millisecondsSinceEpoch)
      ..[_mac(value)] = now.add(lifetime).millisecondsSinceEpoch;
    await _save();
    return value;
  }

  bool accepts(String value) {
    final int? expires = _expiry[_mac(value)];
    return expires != null && expires > _now().millisecondsSinceEpoch;
  }

  Future<void> close(String value) async {
    if (_expiry.remove(_mac(value)) != null) await _save(revoked: true);
  }

  /// 关机：不再重试，没写成的最后写一次。
  Future<void> dispose() async {
    _disposed = true;
    _retry?.cancel();
    await _save(onlyIfBehind: true);
  }

  String _mac(String value) => '${_hmac.convert(utf8.encode(value))}';

  Future<void> _save({bool revoked = false, bool onlyIfBehind = false}) =>
      _writes.run('sessions', () async {
        if (onlyIfBehind && !_behind) return;
        // 排到了才记：排在前面那次写成的还是登出之前的表。
        if (revoked) _staleOnDisk = true;
        try {
          await writeTextFileAtomically(file, jsonEncode(_expiry));
          _behind = _staleOnDisk = false;
          _retry?.cancel();
          _retry = null;
        } on Object catch (e) {
          if (!_behind) onSaveError?.call(e);
          _behind = true;
          if (_staleOnDisk) await _deleteStale();
          if (!_disposed) _retry ??= Timer(retryInterval, _retrySave);
        }
      });

  void _retrySave() {
    _retry = null;
    unawaited(_save(onlyIfBehind: true));
  }

  /// 写不成新表就删旧表（删文件不需要空间）：重启后都要重新登录，好过让登出的会话复活。
  Future<void> _deleteStale() async {
    try {
      await file.delete();
      _staleOnDisk = false;
    } on PathNotFoundException {
      _staleOnDisk = false;
    } on FileSystemException {
      // 目录整个不可写：等重试。
    }
  }
}
