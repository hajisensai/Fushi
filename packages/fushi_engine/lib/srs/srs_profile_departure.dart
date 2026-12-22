/// 删 Profile 之后给同步对端的「离开通知」（反馈 qnvdPQBWoF / BUG-3809 现象 3 的同步语义）。
///
/// 删 Profile 只清本机的复习数据（`srs_profile_cleanup.dart`：远端已同步的集合不动），别的设备的数据一行都不会被
/// 删。但以前对端什么都不知道：那台设备的说明文件还留在集合目录里，对端的设备列表里它一直是「成员」，用户也无从
/// 得知另一台设备已经把这份复习库删了。与互联的删除传播同一个取舍（`sync/deletion_propagation.dart`：绝不静默替
/// 对端删，对端得到提醒、由那边的用户决定），这里补上「提醒」这一半：
///
/// - **离开的一方**：删除做完后把一条 [SrsProfileDeparture] 记进本机的发件箱（[SrsDepartureLedger]，设备本地的
///   一个小文件——被删 profile 在 srs.db 里的行已经没了，这条记录也不能随偏好同步到别的设备）。之后任何一轮复习
///   同步在某个位置上跑成功，就在那个位置上投递（[srsWriteLeaveNotice]）：本机确实是那个集合目录的成员
///   （`v4/devices/<设备>` 在）且目录里还有别的设备时，在集合目录放 `left-<设备>.json`，并删掉本机的说明文件
///   （别的设备不再把它算成成员）；设备目录里的段不动——别的设备可能还没收完。每个位置只查一次，
///   [kSrsDepartureRetention] 之后记录作废。
/// - **留下的一方**：每轮同步成功后读自己集合目录里的通知（[srsReadLeaveNotices]），没确认过、且发生在本机加入
///   这个集合之后的，交给界面提醒一次；用户确认后记进 [SrsDepartureLedger] 的已读集合。
///
/// 通知与并入提示（`srs_profile_link.dart` 的 [kSrsJoinHintPrefix]）同一档信任：没有签名，伪造它最多让对端多看到
/// 一次提醒；它不触发任何删除。放在集合目录这一级、不在 `v4/` 里：同步一轮只读 `v4/` / `v3/` / `v2/`，旧版本列
/// 目录时只认文件夹与并入提示，都不会把它当成别的东西。
///
/// 只读写 [SyncAssetStore]，与后端无关（互联 / 云盘 / 文件夹同一份格式）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show scratchSessionDirectory;
import 'package:fushi_engine/srs/srs_profile_link.dart'
    show kSrsLocationJsonMaxBytes, kSrsProfileInfoName;
import 'package:fushi_engine/srs/sync2/srs_location_store.dart'
    show srsNamespaceOfDir;
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart' show kSrs4Root;
import 'package:fushi_engine/sync/sync_asset_store.dart';

/// 离开通知的文件名前缀（`fushi-srs/<集合目录>/left-<设备>.json`）。
const String kSrsLeaveNoticePrefix = 'left-';

/// 通知里人读文本（设备名 / profile 名）的长度上限（字符）。
const int kSrsLeaveNoticeTextMax = 64;

/// 发件箱里一条离开记录最多留多久：这段时间里跑过同步的位置都已经查过，之后作废。
const Duration kSrsDepartureRetention = Duration(days: 30);

/// 同一个位置上两次读通知之间的最小间隔（读要列两层目录；自动推送每次本机写入都跑一轮）。
const Duration kSrsLeaveNoticeReadInterval = Duration(minutes: 15);

/// 已读集合最多记多少条（旧的先丢：丢掉的最多让一条很久以前的通知再提醒一次）。
const int kSrsDepartureSeenMax = 512;

final RegExp _kDeviceText = RegExp(r'^[0-9A-Za-z-]{1,64}$');
final RegExp _kDirText = RegExp(r'^[0-9A-Za-z._-]{1,128}$');

String _clip(Object? raw) {
  if (raw is! String) return '';
  final StringBuffer out = StringBuffer();
  int n = 0;
  for (final int rune in raw.trim().runes) {
    if (rune < 0x20 || rune == 0x7f) continue;
    out.writeCharCode(rune);
    if (++n >= kSrsLeaveNoticeTextMax) break;
  }
  return out.toString();
}

/// 一台设备删掉了它那份 profile（连同本机的复习数据），离开了集合目录 [dir]。
class SrsProfileDeparture {
  const SrsProfileDeparture({
    required this.dir,
    required this.device,
    required this.deviceName,
    required this.profileName,
    required this.at,
  });

  /// 集合的位置目录名（`fushi-srs/<它>/`）。
  final String dir;

  /// 离开的那台设备在这个集合里的设备 ID（`v4/devices/<它>`）。
  final String device;

  /// 设备人读名（昵称或型号）；没有为空串。
  final String deviceName;

  /// 被删的 profile 的名字；没有（存量无主数据清扫）为空串。
  final String profileName;

  /// 删除时刻（离开那台设备的墙钟，毫秒）。
  final int at;

  /// 这条通知的身份（已读集合按它记）。
  String get key => '$dir/$device/$at';

  /// 通知的展示顺序（唯一一处）：按离开时刻从早到晚，同一时刻按 [key]（同一集合目录里即按设备）
  /// 排，跨机器 / 跨次读取顺序确定。只是排列展示，不是在两份记录里挑胜者。
  static int byTime(SrsProfileDeparture a, SrsProfileDeparture b) {
    final int byAt = a.at.compareTo(b.at);
    return byAt != 0 ? byAt : a.key.compareTo(b.key);
  }

  bool get _wellFormed =>
      _kDirText.hasMatch(dir) &&
      dir != '.' &&
      dir != '..' &&
      _kDeviceText.hasMatch(device) &&
      at > 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'dir': dir,
    'device': device,
    'deviceName': deviceName,
    'profile': profileName,
    'at': at,
  };

  /// 解析一条通知 / 发件箱记录；形状不对为 null。[dir] 给了就以它为准（位置上读来的通知：目录以实际所在的
  /// 目录为准，不信内容里写的）。
  static SrsProfileDeparture? tryParse(Object? json, {String? dir}) {
    if (json is! Map) return null;
    final Object? device = json['device'];
    final Object? at = json['at'];
    final Object? d = dir ?? json['dir'];
    if (device is! String || at is! int || d is! String) return null;
    final SrsProfileDeparture out = SrsProfileDeparture(
      dir: d,
      device: device,
      deviceName: _clip(json['deviceName']),
      profileName: _clip(json['profile']),
      at: at,
    );
    return out._wellFormed ? out : null;
  }

  @override
  String toString() => 'SrsProfileDeparture($key)';
}

Future<AssetEntry?> _folderNamed(
  SyncAssetStore store,
  String parentId,
  String name,
) async {
  for (final AssetEntry e in await store.listChildren(parentId)) {
    if (e.isFolder && e.name == name) return e;
  }
  return null;
}

/// 在 [store] 这个位置上投递 [departure]：本机设备确实是集合目录的成员（`v4/devices/<设备>` 在）且目录里还有别的
/// 设备时，放下离开通知、删掉本机的说明文件，返回 true；否则什么都不写（不凭空建目录），返回 false。
/// 同名通知已在就先删（Google Drive 允许同名多文件）。设备目录里的段不动。
Future<bool> srsWriteLeaveNotice(
  SyncAssetStore store,
  SrsProfileDeparture departure,
) async {
  final String ns = await store.ensureNamespace(
    srsNamespaceOfDir(departure.dir),
  );
  final AssetEntry? dir = await _folderNamed(store, ns, departure.dir);
  if (dir == null) return false;
  final AssetEntry? root = await _folderNamed(store, dir.id, kSrs4Root);
  if (root == null) return false;
  final AssetEntry? devices = await _folderNamed(store, root.id, 'devices');
  if (devices == null) return false;
  AssetEntry? own;
  bool others = false;
  for (final AssetEntry e in await store.listChildren(devices.id)) {
    if (!e.isFolder) continue;
    if (e.name == departure.device) {
      own = e;
    } else {
      others = true;
    }
  }
  if (own == null || !others) return false;
  final String name = '$kSrsLeaveNoticePrefix${departure.device}.json';
  final AssetEntry? old = await store.findAsset(dir.id, name);
  if (old != null) await store.deleteAsset(old.id);
  await store.putJsonAsset(dir.id, name, departure.toJson());
  final AssetEntry? info = await store.findAsset(own.id, kSrsProfileInfoName);
  if (info != null) await store.deleteAsset(info.id);
  return true;
}

/// 读 [store] 这个位置上集合目录 [dir] 里的全部离开通知（按时刻、设备排）。外来数据：过大、半截、形状不对、
/// 文件名与内容里的设备对不上的都当没有。
Future<List<SrsProfileDeparture>> srsReadLeaveNotices(
  SyncAssetStore store,
  String dir, {
  Directory? tempDir,
}) async {
  final String ns = await store.ensureNamespace(srsNamespaceOfDir(dir));
  final AssetEntry? folder = await _folderNamed(store, ns, dir);
  if (folder == null) return const <SrsProfileDeparture>[];
  final List<SrsProfileDeparture> out = <SrsProfileDeparture>[];
  for (final AssetEntry e in await store.listChildren(folder.id)) {
    if (e.isFolder ||
        !e.name.startsWith(kSrsLeaveNoticePrefix) ||
        !e.name.endsWith('.json')) {
      continue;
    }
    final SrsProfileDeparture? d = await _readNotice(store, e, dir, tempDir);
    if (d != null && e.name == '$kSrsLeaveNoticePrefix${d.device}.json') {
      out.add(d);
    }
  }
  out.sort(SrsProfileDeparture.byTime);
  return out;
}

Future<SrsProfileDeparture?> _readNotice(
  SyncAssetStore store,
  AssetEntry a,
  String dir,
  Directory? tempDir,
) async {
  final int? size = a.sizeBytes;
  if (size != null && size > kSrsLocationJsonMaxBytes) return null;
  final Directory tmp = await (tempDir ?? scratchSessionDirectory()).createTemp(
    'fushi_srs_leave_notice_',
  );
  try {
    final File f = File('${tmp.path}${Platform.pathSeparator}notice');
    await store.getAsset(a.id, f);
    if (await f.length() > kSrsLocationJsonMaxBytes) return null;
    return SrsProfileDeparture.tryParse(
      jsonDecode(await f.readAsString()),
      dir: dir,
    );
  } on FormatException {
    // 半截 / 坏文件 = 这一轮当作没有这条通知。
    return null;
  } on FileSystemException {
    return null;
  } finally {
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // 临时目录留给系统清理。
    }
  }
}

/// 设备本地的离开记账：发件箱（本机删掉的 profile，还没在各位置上投递的通知）+ 已读集合（别的设备的通知里用户
/// 确认过的）。一个 JSON 文件，写入先落临时文件再改名；改动串行排队。
class SrsDepartureLedger {
  SrsDepartureLedger({
    required Future<File> Function() file,
    DateTime Function() clock = DateTime.now,
  }) : _file = file,
       _clock = clock;

  final Future<File> Function() _file;
  final DateTime Function() _clock;
  Future<void> _tail = Future<void>.value();

  Future<T> _serially<T>(Future<T> Function() body) {
    final Completer<T> done = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        done.complete(await body());
      } on Object catch (e, stack) {
        done.completeError(e, stack);
      }
    });
    return done.future;
  }

  Future<_LedgerState> _load() async {
    final File f = await _file();
    if (!f.existsSync()) return _LedgerState.empty();
    final Object? json;
    try {
      json = jsonDecode(await f.readAsString());
    } on FormatException {
      // 文件坏了（写到一半断电时改名之前的临时文件不会落到这里；这是别的原因写坏的）：记账从空开始。丢掉的
      // 只是「提醒」——没投递的通知不再投递、已确认过的通知再提醒一次——不涉及任何复习数据。
      return _LedgerState.empty();
    }
    return _LedgerState.fromJson(json);
  }

  Future<void> _store(_LedgerState state) async {
    final File f = await _file();
    await f.parent.create(recursive: true);
    final File tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(state.toJson()), flush: true);
    await tmp.rename(f.path);
  }

  bool _expired(SrsProfileDeparture d) =>
      _clock().millisecondsSinceEpoch - d.at >
      kSrsDepartureRetention.inMilliseconds;

  /// 把本机刚删掉的 profile 的离开记录放进发件箱。
  Future<void> addPending(SrsProfileDeparture departure) => _serially(() async {
    final _LedgerState s = await _load();
    s.pending.removeWhere((_Pending p) => p.departure.key == departure.key);
    s.pending.add(_Pending(departure, <String>{}));
    await _store(s);
  });

  /// 发件箱里还没在位置 [directoryKey] 上查过的记录。过期的顺手清掉。
  Future<List<SrsProfileDeparture>> pendingFor(String directoryKey) =>
      _serially(() async {
        final _LedgerState s = await _load();
        final int before = s.pending.length;
        s.pending.removeWhere((_Pending p) => _expired(p.departure));
        if (s.pending.length != before) await _store(s);
        return <SrsProfileDeparture>[
          for (final _Pending p in s.pending)
            if (!p.checked.contains(directoryKey)) p.departure,
        ];
      });

  /// [departure] 在位置 [directoryKey] 上查过了（投递了，或本机不是那里的成员）。
  Future<void> markChecked(
    SrsProfileDeparture departure,
    String directoryKey,
  ) => _serially(() async {
    final _LedgerState s = await _load();
    for (final _Pending p in s.pending) {
      if (p.departure.key == departure.key) p.checked.add(directoryKey);
    }
    await _store(s);
  });

  /// 用户确认过的通知（[SrsProfileDeparture.key]）。
  Future<Set<String>> seen() =>
      _serially(() async => (await _load()).seen.toSet());

  /// 用户确认了这些通知：之后不再提醒。
  Future<void> acknowledge(Iterable<SrsProfileDeparture> notices) =>
      _serially(() async {
        final _LedgerState s = await _load();
        for (final SrsProfileDeparture n in notices) {
          s.seen
            ..remove(n.key)
            ..add(n.key);
        }
        if (s.seen.length > kSrsDepartureSeenMax) {
          s.seen.removeRange(0, s.seen.length - kSrsDepartureSeenMax);
        }
        await _store(s);
      });
}

class _Pending {
  _Pending(this.departure, this.checked);

  final SrsProfileDeparture departure;
  final Set<String> checked;
}

class _LedgerState {
  _LedgerState(this.pending, this.seen);

  factory _LedgerState.empty() => _LedgerState(<_Pending>[], <String>[]);

  factory _LedgerState.fromJson(Object? json) {
    final _LedgerState out = _LedgerState.empty();
    if (json is! Map) return out;
    final Object? pending = json['pending'];
    if (pending is List) {
      for (final Object? p in pending) {
        final SrsProfileDeparture? d = SrsProfileDeparture.tryParse(p);
        if (d == null || p is! Map) continue;
        final Object? checked = p['checked'];
        out.pending.add(
          _Pending(d, <String>{
            if (checked is List)
              for (final Object? c in checked)
                if (c is String) c,
          }),
        );
      }
    }
    final Object? seen = json['seen'];
    if (seen is List) {
      for (final Object? k in seen) {
        if (k is String) out.seen.add(k);
      }
    }
    return out;
  }

  final List<_Pending> pending;

  /// 按确认先后排（旧的在前）。
  final List<String> seen;

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'pending': <Object?>[
      for (final _Pending p in pending)
        <String, Object?>{
          ...p.departure.toJson(),
          'checked': p.checked.toList()..sort(),
        },
    ],
    'seen': seen,
  };
}

/// 离开通知的收发（调度器每轮同步成功后调一次 [exchange]）。
class SrsProfileDepartures {
  SrsProfileDepartures({
    required this.ledger,
    required void Function(List<SrsProfileDeparture> notices) onNotices,
    DateTime Function() clock = DateTime.now,
  }) : _onNotices = onNotices,
       _clock = clock;

  final SrsDepartureLedger ledger;
  final void Function(List<SrsProfileDeparture> notices) _onNotices;
  final DateTime Function() _clock;

  /// 位置 + 集合目录 → 上次读通知的时刻。
  final Map<String, DateTime> _readAt = <String, DateTime>{};

  /// 最近各位置上读到、用户还没确认的通知（按 [SrsProfileDeparture.key]）。
  final Map<String, SrsProfileDeparture> _unseen =
      <String, SrsProfileDeparture>{};

  /// 用户还没确认的通知（按时刻排）。
  List<SrsProfileDeparture> get notices =>
      _unseen.values.toList()..sort(SrsProfileDeparture.byTime);

  /// 本机删掉了一份 profile：记进发件箱，之后的同步轮次投递。
  Future<void> record(SrsProfileDeparture departure) =>
      ledger.addPending(departure);

  /// 位置 [directoryKey]（[backend]）上的一轮同步刚跑成功：
  /// 1. 投递发件箱里还没在这个位置上查过的记录；
  /// 2. 读本机集合目录 [dir] 里别的设备的通知（本机设备 [device] 自己的不算），其中没确认过、且不早于本机在这
  ///    个集合定下的时刻 [joinedAt]（null = 还没定下，不提醒）的，经 `onNotices` 交给界面。读按
  ///    [kSrsLeaveNoticeReadInterval] 节流。
  Future<void> exchange(
    SyncAssetStore backend, {
    required String directoryKey,
    required String? dir,
    required String? device,
    required int? joinedAt,
  }) async {
    for (final SrsProfileDeparture d in await ledger.pendingFor(directoryKey)) {
      await srsWriteLeaveNotice(backend, d);
      await ledger.markChecked(d, directoryKey);
    }
    if (dir == null || joinedAt == null) return;
    final String readKey = '$directoryKey|$dir';
    final DateTime now = _clock();
    final DateTime? last = _readAt[readKey];
    if (last != null && now.difference(last) < kSrsLeaveNoticeReadInterval) {
      return;
    }
    final List<SrsProfileDeparture> read = await srsReadLeaveNotices(
      backend,
      dir,
    );
    _readAt[readKey] = now;
    final Set<String> seen = await ledger.seen();
    bool added = false;
    for (final SrsProfileDeparture n in read) {
      if (n.device == device || n.at < joinedAt || seen.contains(n.key)) {
        continue;
      }
      if (_unseen.containsKey(n.key)) continue;
      _unseen[n.key] = n;
      added = true;
    }
    if (added) _onNotices(notices);
  }

  /// 用户确认了 [confirmed]：记进已读集合，从待提醒里去掉。
  Future<void> acknowledge(List<SrsProfileDeparture> confirmed) async {
    await ledger.acknowledge(confirmed);
    for (final SrsProfileDeparture n in confirmed) {
      _unseen.remove(n.key);
    }
  }
}
