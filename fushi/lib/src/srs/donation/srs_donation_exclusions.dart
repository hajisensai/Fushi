/// 捐赠排除名单（牌组 / 逐卡）的唯一写入口，以及「名单一变就删服务端旧内容」的待办。
///
/// 服务端上的内容文件是一整份密文，不能从里面挑出几张卡删掉，所以名单一变就整份删（`DELETE …/content`，幂等），
/// 下次捐赠按新名单重传。删除要联网：先把待办写进 `srs_donation_pending/<donorId>.purge`，再写名单，然后才去删；
/// 断网、服务端出错、app 被杀都不丢，下次启动 / 回到前台 / 查捐赠状态时补做（[flush]）。
///
/// 待办按复习库的 profileUid 记，不按当前激活的配置：改完名单就切了配置、或改的是远程复习那台主机的库，删的都是
/// 名单所属的那份捐赠。名单随复习库同步到别的设备时，由改名单的那台设备负责删，收到同步的设备不重复删。
///
/// 与设计系统无关。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_engine/srs/apkg/srs_donation_export.dart'
    show srsDonationIdentity;
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_collection.dart' show SrsCollection;
import 'package:fushi_engine/srs/srs_db_store.dart' show SrsDbStore;

import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_flow.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 一条待办：[token] 每次改名单都换新，删成了只划掉读到的那一条，期间又改过名单的留着再删一次。
typedef _Purge = ({String profileUid, String token});

class SrsDonationExclusions {
  SrsDonationExclusions({
    required SrsDonationClient Function() client,
    required Future<Directory> Function() Function() pendingRoot,
    this.onPurged,
    this.onPendingChanged,
  }) : _client = client,
       _pendingRoot = pendingRoot;

  final SrsDonationClient Function() _client;
  final Future<Directory> Function() Function() _pendingRoot;

  /// 服务端的旧内容删掉了：[status] 是删除后的状态。
  final Future<void> Function(String donorId, SrsDonationStatus status)?
  onPurged;

  /// 待办多了 / 少了（捐赠页的提示行据此重读）。
  final void Function()? onPendingChanged;

  static const String _suffix = '.purge';
  static final math.Random _random = math.Random.secure();

  /// 删除与上传排成一队：上传途中不会删掉刚按新名单传上去的那份。
  Future<void> _tail = Future<void>.value();

  Future<T> _exclusive<T>(Future<T> Function() body) {
    final Future<T> out = _tail.then((_) => body());
    _tail = out.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return out;
  }

  // ------------------------------------------------------------------ 改名单

  /// 逐卡排除 [cardIds]；撤销同样算改名单。
  Future<SrsBatchOutcome> excludeCards(
    SrsCollection store,
    Iterable<String> cardIds,
  ) async {
    final SrsBatchOutcome out = await _change(
      store.profileUid,
      () => srsBatchExcludeFromDonation(store, cardIds),
      changed: (SrsBatchOutcome o) => o.changed > 0,
    );
    final SrsBatchRevert? revert = out.revert;
    return SrsBatchOutcome(
      changed: out.changed,
      revert: revert == null
          ? null
          : (SrsCollection s) => _change(s.profileUid, () => revert(s)),
    );
  }

  /// 清掉逐卡排除 [cardIds]。
  Future<void> clearCards(SrsDbStore store, Set<String> cardIds) => _change(
    store.profileUid,
    () => store.clearDonationExclusions(cardIds),
    changed: (_) => cardIds.isNotEmpty,
  );

  /// 换掉排除的牌组：[write] 写偏好（[profileUid] 所挂的那个配置）。
  Future<void> changeDecks(String profileUid, Future<void> Function() write) =>
      _change(profileUid, write);

  Future<T> _change<T>(
    String profileUid,
    Future<T> Function() write, {
    bool Function(T result)? changed,
  }) async {
    final String donorId = srsDonationIdentity(profileUid).donorId;
    final Directory dir = await _pendingRoot()();
    final _Purge? before = _read(dir, donorId);
    // 先记待办再写名单：写完名单就被杀也不会漏删。记不下来就抛，名单不动。
    _mark(dir, donorId, profileUid);
    final T result = await write();
    if (changed == null || changed(result)) {
      // 写名单期间可能有一次补做已经把上面那条划掉了，换新 token 再记一次。
      _mark(dir, donorId, profileUid);
      unawaited(flush());
    } else if (before == null) {
      _delete(dir, donorId);
    }
    onPendingChanged?.call();
    return result;
  }

  // ------------------------------------------------------------------ 补做

  /// 做完全部待办；返回是否一条都不剩。不抛：没删成的留着下次再做。
  Future<bool> flush() => _exclusive(() async {
    bool done = true;
    bool touched = false;
    try {
      final Directory dir = await _pendingRoot()();
      if (!dir.existsSync()) return true;
      for (final FileSystemEntity e in dir.listSync()) {
        final String name = e.uri.pathSegments.last;
        if (e is! File || !name.endsWith(_suffix)) continue;
        final String donorId = name.substring(0, name.length - _suffix.length);
        final _Purge? purge = _read(dir, donorId);
        if (purge == null) continue;
        if (await _purge(donorId, purge.profileUid)) {
          _settle(dir, donorId, purge.token);
          touched = true;
        }
        if (_read(dir, donorId) != null) done = false;
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsDonationExclusions.flush', e, stack);
      done = false;
    }
    if (touched) onPendingChanged?.call();
    return done;
  });

  Future<bool> _purge(String donorId, String profileUid) async {
    final SrsDonationStatus status;
    try {
      status = await deleteSrsDonationContent(
        client: _client(),
        donorId: donorId,
        donorKey: srsDonationIdentity(profileUid).donorKey,
        pendingRoot: _pendingRoot(),
      );
    } on SrsDonationHttpException catch (e, stack) {
      ErrorLogService.instance.log('SrsDonationExclusions.purge', e, stack);
      // 这个 donorId 被另一把 key 认领了：服务端上的不是本机这份捐赠，再试也删不了。
      return e.statusCode == HttpStatus.forbidden;
    }
    await onPurged?.call(donorId, status);
    return true;
  }

  /// [donorId] 那份捐赠还有没有没删掉的旧内容。
  Future<bool> isPending(String donorId) async =>
      _read(await _pendingRoot()(), donorId) != null;

  /// 在队里跑一次捐赠上传：传成了，服务端上的旧内容已随 `.revlog` 重传删掉，划掉开始时的待办；上传期间又改过名单的
  /// 那条留着，由 [flush] 再删一次。
  Future<T> supersede<T>(String profileUid, Future<T> Function() upload) async {
    final T out = await _exclusive(() async {
      final Directory dir = await _pendingRoot()();
      final String donorId = srsDonationIdentity(profileUid).donorId;
      final String? token = _read(dir, donorId)?.token;
      final T result = await upload();
      if (token != null) _settle(dir, donorId, token);
      return result;
    });
    onPendingChanged?.call();
    unawaited(flush());
    return out;
  }

  // ------------------------------------------------------------------ 待办文件

  static File _file(Directory dir, String donorId) =>
      File('${dir.path}${Platform.pathSeparator}$donorId$_suffix');

  static void _mark(Directory dir, String donorId, String profileUid) {
    dir.createSync(recursive: true);
    final String token =
        '${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(1 << 32)}';
    final File tmp = File('${_file(dir, donorId).path}.tmp');
    tmp
      ..writeAsStringSync(
        jsonEncode(<String, String>{'profileUid': profileUid, 'token': token}),
        flush: true,
      )
      ..renameSync(_file(dir, donorId).path);
  }

  /// 读不出的待办说不清是哪份捐赠，删掉并记日志。
  static _Purge? _read(Directory dir, String donorId) {
    final File f = _file(dir, donorId);
    if (!f.existsSync()) return null;
    try {
      final Object? json = jsonDecode(f.readAsStringSync());
      if (json is Map &&
          json['profileUid'] is String &&
          json['token'] is String) {
        return (
          profileUid: json['profileUid'] as String,
          token: json['token'] as String,
        );
      }
      throw const FormatException('Malformed purge marker');
    } on FormatException catch (e, stack) {
      ErrorLogService.instance.log('SrsDonationExclusions.read', e, stack);
      f.deleteSync();
      return null;
    }
  }

  static void _settle(Directory dir, String donorId, String token) {
    if (_read(dir, donorId)?.token == token) _delete(dir, donorId);
  }

  static void _delete(Directory dir, String donorId) {
    final File f = _file(dir, donorId);
    if (f.existsSync()) f.deleteSync();
  }
}
