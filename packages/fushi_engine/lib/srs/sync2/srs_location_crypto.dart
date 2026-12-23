/// 存储位置的端到端加密（docs/specs/2026-10-25-srs-sync-v2-design.md §9）：每个位置一个可选开关，默认关。
///
/// - 集合密钥 = Argon2id(口令, 盐, 参数)（内核 `derive_key`，后台 isolate 跑）。盐与参数写进该位置的 `meta.json`
///   的 `kdf`，外加一个**密钥校验值** `check`（密钥的 SHA-256 截断，不能反推密钥），别的设备输入口令后靠它判断
///   口令对不对，不必先去解一个段。
/// - 段由内核按位置加密（outbox / ingest 收 key）；媒体放 `media-e/`，内容经内核 `seal` / `open`（AAD 绑定文件名）。
///   开加密之前传上去的明文段 / 媒体留在原处，本机按新的上传进度身份（`<位置>#e`）把自己的段全部重传成密文；
///   旧明文由用户「清理此位置」删除（与「取消用途不删文件」同一纪律）。
/// - 开了就不能在这里关：关掉要把全部设备的段重传成明文，等于另起一个位置。**本机开过加密的位置，`meta.json`
///   上的 `kdf` 不见了（被删 / 被别的版本整份重写）一律报 [kSrsSync2EncryptionMissing] 停下，绝不降级成明文**；
///   `meta.json` 读不到但位置上已经有数据（最终一致的网盘暂时列不到）也不重写它（[kSrsSync2MetaUnavailable]）。
///   本机没有密钥的设备同样：**本机一旦见过这个位置是加密的**（[SrsLocationSeal]：读到过 `kdf`、用密钥收发过、拉到过
///   密封的段 / 位置上有密封媒体），之后 `kdf` 不见了、`meta.json` 列不到、密钥被清掉都不再写明文（BUG-4299）。
/// - 上传进度按「位置 + 密钥指纹」记（[srsLocationProgressId]）：两台设备同时开加密、后写的 `kdf` 胜出时，先开的那台
///   换上正确口令后密钥指纹变了，进度归零、全部段按新密钥重传；加密媒体同理按指纹分目录（[SrsMediaCipher.folder]）。
/// - KDF 参数来自不可信的 `meta.json`：越界（[kSrsKdfMinMemoryKib] 等）报 [kSrsSync2BadKdf]，不派生。
/// - 口令丢失 = 这个位置上的数据解不开，但每台设备本机都有完整日志，换个口令（或换个位置）重新发布即可。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/srs/sync2/srs_kernel_reply.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsKernelOp, SrsSync2Result;

/// 位置开了加密但本机没有口令：这一轮不同步该位置（UI 提示输入口令）。
const String kSrsSync2NeedsKey = 'srs location needs passphrase';

/// 本机记的口令与位置上的不符（别的设备改过口令）：这一轮不同步该位置（UI 提示重新输入）。
const String kSrsSync2WrongKey = 'srs location passphrase mismatch';

/// 本机开过加密的位置，`meta.json` 上却没有 `kdf`（被删 / 被整份重写）：停下，不降级成明文。
const String kSrsSync2EncryptionMissing =
    'srs location lost its encryption settings';

/// 位置上 `meta.json` 的加密参数越界或格式不对：不派生、不同步。
const String kSrsSync2BadKdf = 'srs location encryption parameters invalid';

/// `meta.json` 此刻读不到 / 解析不了，但位置上已经有数据：不重写它（可能是最终一致的列目录还没看到），下一轮再试。
const String kSrsSync2MetaUnavailable = 'srs location meta.json unavailable';

/// 加密位置上媒体的目录（与明文 `media/` 分开，不会把开加密前的明文文件当密文解）；下一级按密钥指纹分。
const String kSrsSealedMediaFolder = 'media-e';

/// Argon2id 参数上下限（与内核 `KdfParams::MIN_*` / `MAX_*` 同一组）：参数来自不可信的 `meta.json`。
const int kSrsKdfMinMemoryKib = 8 * 1024;
const int kSrsKdfMaxMemoryKib = 256 * 1024;
const int kSrsKdfMinIterations = 1;
const int kSrsKdfMaxIterations = 10;
const int kSrsKdfMinParallelism = 1;
const int kSrsKdfMaxParallelism = 4;
const int kSrsKdfMinSaltBytes = 16;
const int kSrsKdfMaxSaltBytes = 64;

/// 密钥指纹（[srsKeyCheck] 的前 16 位 hex）：进度身份与加密媒体目录按它分。
String srsKeyFingerprint(String keyHex) => srsKeyCheck(keyHex).substring(0, 16);

/// 一个位置的上传进度身份：明文 = 位置本身；加密 = `<位置>#e<密钥指纹>`。换了密钥（另一台设备的 `kdf` 胜出、
/// 重新输入口令）就是另一个身份，进度从零开始，本机的段全部按新密钥重传（同名覆盖）。
String srsLocationProgressId(String locationId, String? keyHex) =>
    keyHex == null ? locationId : '$locationId#e${srsKeyFingerprint(keyHex)}';

/// [srsLocationProgressId] 的逆：进度身份 → 位置（界面把同一个位置的明文 / 加密进度合起来显示）。
String srsLocationOfProgressId(String progressId) {
  final int i = progressId.indexOf('#e');
  return i < 0 ? progressId : progressId.substring(0, i);
}

/// Argon2id 参数与盐（存进 `meta.json` 的 `kdf`）。
class SrsKdf {
  const SrsKdf({
    required this.saltHex,
    this.memoryKib = 64 * 1024,
    this.iterations = 3,
    this.parallelism = 1,
  });

  /// 解析并检查（参数来自不可信的 `meta.json`）：盐不是 [kSrsKdfMinSaltBytes]..[kSrsKdfMaxSaltBytes] 字节的 hex、
  /// 参数越界或类型不对一律抛 [FormatException]。缺的参数取默认值（默认值在界内）。
  factory SrsKdf.fromJson(Map<String, Object?> j) {
    final Object? salt = j['salt'];
    if (salt is! String ||
        salt.length.isOdd ||
        salt.length < 2 * kSrsKdfMinSaltBytes ||
        salt.length > 2 * kSrsKdfMaxSaltBytes ||
        !RegExp(r'^[0-9a-fA-F]+$').hasMatch(salt)) {
      throw const FormatException('srs kdf: bad salt');
    }
    int param(String key, int fallback, int lo, int hi) {
      final Object? v = j[key];
      if (v == null) return fallback;
      if (v is! int || v < lo || v > hi) {
        throw FormatException('srs kdf: $key out of range', v);
      }
      return v;
    }

    return SrsKdf(
      saltHex: salt,
      memoryKib: param(
        'm',
        64 * 1024,
        kSrsKdfMinMemoryKib,
        kSrsKdfMaxMemoryKib,
      ),
      iterations: param('t', 3, kSrsKdfMinIterations, kSrsKdfMaxIterations),
      parallelism: param('p', 1, kSrsKdfMinParallelism, kSrsKdfMaxParallelism),
    );
  }

  /// 新盐（16 字节，系统安全随机源）。
  factory SrsKdf.fresh() {
    final Random r = Random.secure();
    return SrsKdf(
      saltHex: _hex(<int>[for (int i = 0; i < 16; i++) r.nextInt(256)]),
    );
  }

  final String saltHex;
  final int memoryKib;
  final int iterations;
  final int parallelism;

  Map<String, Object?> toJson() => <String, Object?>{
    'alg': 'argon2id',
    'salt': saltHex,
    'm': memoryKib,
    't': iterations,
    'p': parallelism,
  };
}

/// 本机为一个位置记下的密钥（设备本地凭据：不进备份、不出现在日志里）。
class SrsLocationKey {
  const SrsLocationKey({
    required this.keyHex,
    required this.kdf,
    this.pendingEnable = false,
  });

  /// 解析并检查（存的是本机偏好，但可能被旧版本 / 手改 / 坏盘写坏）：字段类型不对一律
  /// 抛 [FormatException]（[SrsKdf.fromJson] 同一约定），调用方只接这一种异常就能逐项丢弃
  /// 坏项，不让一个坏项连累整张表。
  factory SrsLocationKey.fromJson(Map<String, Object?> j) {
    final Object? key = j['key'];
    if (key != null && key is! String) {
      throw FormatException('srs location key: key is not a string', key);
    }
    final Object? kdf = j['kdf'];
    if (kdf != null && kdf is! Map) {
      throw FormatException('srs location key: kdf is not an object', kdf);
    }
    final Object? pending = j['pending'];
    if (pending != null && pending is! bool) {
      throw FormatException('srs location key: pending is not a bool', pending);
    }
    final Map<String, Object?> kdfJson = <String, Object?>{};
    if (kdf is Map) {
      for (final MapEntry<Object?, Object?> e in kdf.entries) {
        final Object? k = e.key;
        if (k is! String) {
          throw FormatException('srs location key: kdf key is not a string', k);
        }
        kdfJson[k] = e.value;
      }
    }
    return SrsLocationKey(
      keyHex: key as String? ?? '',
      kdf: SrsKdf.fromJson(kdfJson),
      pendingEnable: pending as bool? ?? false,
    );
  }

  final String keyHex;
  final SrsKdf kdf;

  /// 用户刚在本机开了加密、位置上的 `meta.json` 还没写上 `kdf`（下一轮写）。
  final bool pendingEnable;

  /// 密钥校验值（写进 `meta.json`）。
  String get check => srsKeyCheck(keyHex);

  SrsLocationKey enabled() => SrsLocationKey(keyHex: keyHex, kdf: kdf);

  Map<String, Object?> toJson() => <String, Object?>{
    'key': keyHex,
    'kdf': kdf.toJson(),
    if (pendingEnable) 'pending': true,
  };
}

/// 密钥校验值：SHA-256(密钥 ‖ 常量) 的前 16 字节（hex）。
String srsKeyCheck(String keyHex) => sha256
    .convert(<int>[..._unhex(keyHex), ...utf8.encode('fushi-srs-key-check')])
    .toString()
    .substring(0, 32);

/// 用 [passphrase] 派生密钥（[kdf] 为空 = 新开加密，生成新盐）。
Future<SrsLocationKey> srsDeriveLocationKey(
  SrsSync2Host host,
  String passphrase, {
  SrsKdf? kdf,
  bool pendingEnable = false,
}) async {
  final SrsKdf k = kdf ?? SrsKdf.fresh();
  final SrsSync2Result r = await host
      .sync2Command(SrsKernelOp.deriveKey, <String, Object?>{
        'passphrase': passphrase,
        'salt': k.saltHex,
        'm': k.memoryKib,
        't': k.iterations,
        'p': k.parallelism,
      });
  return SrsLocationKey(
    keyHex: srsReply<String>('derive_key.key', r.map['key']),
    kdf: k,
    pendingEnable: pendingEnable,
  );
}

/// 本机记下的「这个位置是加密的」（内核 native/fushi_fsrs/src/store/sync2/sealed.rs，BUG-4299）：本机一旦见过就
/// 持久记住，此后不论位置上的 `meta.json` 怎么样（被整份重写丢了 `kdf` / 暂时读不到 / 本机密钥被清掉），都不向它
/// 写明文。
class SrsLocationSeal {
  const SrsLocationSeal({required this.sealed, this.kdf, this.check});

  /// 本机见过这个位置是加密的。
  final bool sealed;

  /// 最近见到的 kdf（让没有密钥的设备照它派生口令）；只从段 / 媒体看到时为 null。
  final SrsKdf? kdf;

  /// 最近见到的密钥校验值（[SrsLocationKey.check]）：位置上的 `kdf` 不见了时，靠它判断输入的口令对不对。
  final String? check;

  /// 内核回包 → 记下的加密事实。记着的 `kdf` 是从位置的 `meta.json` 抄来的，不可信：参数认不出就只留「加密过」；参数
  /// 认得、校验值却不是文本 = 这条记录坏了，说不清该信哪把钥匙，抛 [FormatException]（调用方这一轮什么都不写）。
  static SrsLocationSeal _of(Map<String, Object?> m) {
    final bool sealed = srsReply<bool>('location_sealed.sealed', m['sealed']);
    final Object? k = m['kdf'];
    if (k is! Map) return SrsLocationSeal(sealed: sealed);
    final SrsKdf kdf;
    try {
      kdf = SrsKdf.fromJson(k.cast<String, Object?>());
    } on FormatException {
      return SrsLocationSeal(sealed: sealed);
    }
    final Object? check = k['check'];
    if (check != null && check is! String) {
      throw const FormatException(
        'the encryption record of this location is damaged (key check)',
      );
    }
    return SrsLocationSeal(
      sealed: sealed,
      kdf: kdf,
      check: check is String ? check : null,
    );
  }
}

/// 读本机为 [locationId]（位置的稳定身份，不是带密钥指纹的进度身份）记下的加密事实。
Future<SrsLocationSeal> srsLocationSealed(
  SrsSync2Host host,
  String locationId,
) async => SrsLocationSeal._of(
  (await host.sync2Command(SrsKernelOp.locationSealed, <String, Object?>{
    'location': locationId,
  })).map,
);

/// 记下 [locationId] 是加密的：[kdf] + [check] = 这一刻见到的加密参数（位置 `meta.json` 上的，或本机密钥的）；
/// [seen] = 别的旁证（`kdf` 认不出、位置上有密封媒体）；[segmentPrefixes] = 从位置上读到的段 / 转发件（内核看开头几个
/// 字节判断对这个位置是不是密封的）。没有任何证据时内核什么都不写。返回记下之后的状态。
Future<SrsLocationSeal> srsNoteLocationSealed(
  SrsSync2Host host,
  String locationId, {
  required int nowMs,
  SrsKdf? kdf,
  String? check,
  bool seen = false,
  List<Uint8List> segmentPrefixes = const <Uint8List>[],
}) async => SrsLocationSeal._of(
  (await host.sync2Command(
    SrsKernelOp.locationSeal,
    <String, Object?>{
      'location': locationId,
      'now': nowMs,
      if (kdf != null)
        'kdf': <String, Object?>{...kdf.toJson(), 'check': ?check},
      if (seen) 'seen': true,
    },
    <Uint8List>[
      for (final Uint8List s in segmentPrefixes)
        Uint8List.sublistView(s, 0, min(s.length, kSrsSegmentPrefixBytes)),
    ],
  )).map,
);

/// [srsNoteLocationSealed] 交给内核的每个段的开头字节数（段与转发件都是 `魔数[4] | 版本 | flags` 开头）。
const int kSrsSegmentPrefixBytes = 8;

/// 本机见过加密、而这一刻没有可用的密钥（或位置上的 `kdf` 不见了）时，握手怎么拒绝：记得 kdf 就报
/// [kSrsSync2NeedsKey] 并交回 kdf（界面照它让用户输入口令）；不记得（只从段 / 媒体看到）就报
/// [kSrsSync2EncryptionMissing]（界面让用户设口令重新开启加密）。两种都不写明文。
void _refuseSealed(SrsLocationHandshake h, SrsLocationSeal seal) {
  h.kdf = seal.kdf;
  h.error = srsSealedRefusal(seal);
}

/// 见过加密的位置这一刻没有可用密钥时报的错（见 [_refuseSealed]）。
String srsSealedRefusal(SrsLocationSeal seal) =>
    seal.kdf != null ? kSrsSync2NeedsKey : kSrsSync2EncryptionMissing;

/// 一个位置的 `meta.json` 握手结论。
class SrsLocationHandshake {
  SrsLocationHandshake();

  /// 这一轮收发用的密钥（null = 明文位置）。
  String? keyHex;

  /// 这个位置这一轮不同步的原因（[kSrsSync2NeedsKey] / [kSrsSync2WrongKey] / [kSrsSync2EncryptionMissing] /
  /// [kSrsSync2BadKdf] / [kSrsSync2MetaUnavailable]）；null = 可以同步。
  String? error;

  /// 位置上的数据来自更新版本（`minReader` 比本机新）。
  bool needsUpgrade = false;

  /// 位置开了加密时它的参数。
  SrsKdf? kdf;

  /// 这一轮把本机的「开加密」写进了 `meta.json`。
  bool encryptionEnabled = false;
}

/// `meta.json` 的握手（设计 §6.1、§9）：同步轮次与只做媒体的位置共用这一份。
///
/// - `meta.json` 不在：位置上还没有任何设备的数据（`devices/`、加密媒体都空）才新建（本机有密钥就连 `kdf` 一起写，
///   开加密不会先留下一份明文 meta）；已经有数据却读不到 meta = 最终一致的列目录还没看到 / 被删了，**不重写**
///   （否则会盖掉一份其实存在的加密 meta），报 [kSrsSync2MetaUnavailable]。
/// - `meta.json` 在但解析不了：同样不重写，报 [kSrsSync2MetaUnavailable]。
/// - 有 `kdf`：参数检查（越界 [kSrsSync2BadKdf]），本机密钥校验值对得上才用。
/// - 没有 `kdf`：本机没开加密 = 明文；本机刚开（[SrsLocationKey.pendingEnable]）= 写上 `kdf`；本机已经开过 =
///   [kSrsSync2EncryptionMissing] 停下，绝不降级成明文。
///
/// 本机见过加密（[SrsLocationSeal]，BUG-4299）是第二道闸：单看这一刻的 `meta.json` 不够——它是多设备可改写的单文件，
/// 被旧版本整份重写丢了 `kdf`、在最终一致的网盘上暂时读不到、或本机密钥被清掉时，没有密钥的设备会把它当明文位置。
/// 所以握手读到 `kdf` / 本机用密钥收发时都记下来，此后本机没有可用密钥就一律不写（[_refuseSealed]），`meta.json`
/// 不见了也不替它重建明文 meta。[locationId] 是位置的稳定身份（记账按它，不按带密钥指纹的进度身份）。
Future<SrsLocationHandshake> srsLocationHandshake(
  SrsLocationStore location, {
  required SrsSync2Host host,
  required String locationId,
  required SrsLocationKey? key,
  required Object? collection,
  required int nowMs,
  required int protocol,
  required int minReader,
}) async {
  final SrsLocationHandshake h = SrsLocationHandshake();
  Map<String, Object?> withKdf(Map<String, Object?> meta, SrsLocationKey k) =>
      <String, Object?>{
        ...meta,
        'kdf': <String, Object?>{...k.kdf.toJson(), 'check': k.check},
      };
  // 本机这一轮要用 [k] 收发：记下（密钥的 kdf 与校验值），之后密钥丢了也不会把这里当明文位置。
  Future<void> noteKey(SrsLocationKey k) => srsNoteLocationSealed(
    host,
    locationId,
    nowMs: nowMs,
    kdf: k.kdf,
    check: k.check,
  );
  final SrsLocationSeal seal = await srsLocationSealed(host, locationId);
  final Uint8List? bytes = await location.get('meta.json');
  if (bytes == null) {
    final bool hasData =
        (await location.list('devices')).isNotEmpty ||
        (await location.list(kSrsSealedMediaFolder)).isNotEmpty;
    if (hasData) {
      h.error = kSrsSync2MetaUnavailable;
      return h;
    }
    if (key == null && seal.sealed) {
      // 列不到任何东西，但本机见过这里是加密的：可能是最终一致的网盘暂时列空，也可能真被清空了——分不出来，就不建一份
      // 明文 meta（会盖掉一份其实还在的加密 meta），也不写明文。
      _refuseSealed(h, seal);
      return h;
    }
    final Map<String, Object?> fresh = <String, Object?>{
      'v': protocol,
      'minReader': minReader,
      'collection': collection,
      'createdAt': nowMs,
    };
    await location.put(
      'meta.json',
      utf8.encode(jsonEncode(key == null ? fresh : withKdf(fresh, key))),
    );
    if (key != null) {
      await noteKey(key);
      h.kdf = key.kdf;
      h.keyHex = key.keyHex;
      h.encryptionEnabled = key.pendingEnable;
    }
    return h;
  }
  final Map<String, Object?> meta;
  try {
    final Object? j = jsonDecode(utf8.decode(bytes));
    if (j is! Map) throw const FormatException('meta.json is not an object');
    meta = j.cast<String, Object?>();
  } on FormatException {
    h.error = kSrsSync2MetaUnavailable;
    return h;
  }
  final Object? wants = meta['minReader'];
  if (wants != null && wants is! num) {
    // 解析得了却说不清要哪一版才能读：同样不重写。
    h.error = kSrsSync2MetaUnavailable;
    return h;
  }
  if (wants is num && (wants.isFinite ? wants.toInt() : wants) > protocol) {
    h.needsUpgrade = true;
    return h;
  }
  final Object? kdfJson = meta['kdf'];
  if (kdfJson == null) {
    if (key == null) {
      if (seal.sealed) {
        // `kdf` 不见了（被别的 / 旧版本整份重写、被删），但本机见过这里是加密的：不降级成明文。
        _refuseSealed(h, seal);
        return h;
      }
      // 本机从没见过加密，再看位置上有没有密封媒体（只做媒体的位置没有段可看；加密的段在拉段时由
      // [srsSync2Pull] 看）。
      if ((await location.list(kSrsSealedMediaFolder)).isNotEmpty) {
        _refuseSealed(
          h,
          await srsNoteLocationSealed(
            host,
            locationId,
            nowMs: nowMs,
            seen: true,
          ),
        );
        return h;
      }
      return h;
    }
    if (!key.pendingEnable) {
      // 本机记得的校验值与这把密钥对不上（照记下的 kdf 输错了口令）：报口令不对，别拿错的密钥去「恢复加密设置」。
      final String? check = seal.check;
      h.kdf = seal.kdf;
      h.error = check != null && check != key.check
          ? kSrsSync2WrongKey
          : kSrsSync2EncryptionMissing;
      return h;
    }
    await location.put(
      'meta.json',
      utf8.encode(jsonEncode(withKdf(meta, key))),
    );
    await noteKey(key);
    h.kdf = key.kdf;
    h.keyHex = key.keyHex;
    h.encryptionEnabled = true;
    return h;
  }
  try {
    if (kdfJson is! Map) throw const FormatException('kdf is not an object');
    h.kdf = SrsKdf.fromJson(kdfJson.cast<String, Object?>());
  } on FormatException {
    // 认不出参数，但位置声明了加密：同样记下（不派生、不同步）。
    await srsNoteLocationSealed(host, locationId, nowMs: nowMs, seen: true);
    h.error = kSrsSync2BadKdf;
    return h;
  }
  final Object? check = kdfJson['check'];
  await srsNoteLocationSealed(
    host,
    locationId,
    nowMs: nowMs,
    kdf: h.kdf,
    check: check is String ? check : null,
  );
  if (key == null) {
    h.error = kSrsSync2NeedsKey;
    return h;
  }
  if (check != key.check) {
    h.error = kSrsSync2WrongKey;
    return h;
  }
  h.keyHex = key.keyHex;
  return h;
}

/// [SrsMediaCipher.openFile] 解不开的原因（内核 native/fushi_fsrs/src/sync2/media_seal.rs `OpenError`）。
enum SrsMediaOpenFailure {
  /// 第一块就认证不过：密钥不对 / 不是按这个名字封的——证明不了密钥是对的，不怪位置上的对象。
  unauthenticated,

  /// 前面的块认证过了（密钥对），后面坏了 / 截断，或短到不像任何封装：位置上的对象（或这次下载）坏了。
  corrupt,

  /// 本机读写失败：这一轮没拿到，不怪对象也不怪密钥。
  local,
}

/// [SrsMediaCipher.openFile] 的结论：解开了是明文的 sha256（[failure] 为 null），否则是原因。
typedef SrsMediaOpened = ({String? sha256, SrsMediaOpenFailure? failure});

/// 加密位置上媒体的封装 / 解封（内核 XChaCha20-Poly1305，AAD = 内容哈希 / 文件名）。
///
/// 格式是分块流式 AEAD（native/fushi_fsrs/src/sync2/media_seal.rs，审查 S-9）：[sealFile] / [openFile] 文件到文件、
/// 内存只占一个块；只认这一种格式（S-9 之前的整份封装只在协议 1 位置上，新代拒绝那种位置，内核也不再有读它的命令）。[seal] / [open] 是同一格式的
/// 内存版（小内容用）。
class SrsMediaCipher {
  const SrsMediaCipher(this.host, this.keyHex);

  final SrsSync2Host host;
  final String keyHex;

  /// 这把密钥的媒体目录（`media-e/<密钥指纹>`）：换了密钥就换目录，旧密钥封的文件不会被当成「已经传过」。
  String get folder => '$kSrsSealedMediaFolder/${srsKeyFingerprint(keyHex)}';

  Future<Uint8List> seal(String name, Uint8List plain) async =>
      (await host.sync2Command(
        SrsKernelOp.seal,
        <String, Object?>{'key': keyHex, 'name': name},
        <Uint8List>[plain],
      )).files.single.$2;

  /// 把明文文件 [src] 封进 [dst]，返回明文的 sha256（与 [src] 此刻被读到的内容一致——内容寻址的核对不必再读一遍）。
  Future<String> sealFile(String name, File src, File dst) async =>
      srsReply<String>(
        'seal_file.sha256',
        (await host.sync2Command(SrsKernelOp.sealFile, <String, Object?>{
          'key': keyHex,
          'name': name,
          'src': src.path,
          'dst': dst.path,
        })).map['sha256'],
      );

  /// 把 [src] 解封进 [dst]，交回明文的 sha256；解不开时交回原因（[SrsMediaOpenFailure]），且不留 [dst]。
  Future<SrsMediaOpened> openFile(String name, File src, File dst) async {
    final Map<String, Object?> r;
    try {
      r = (await host.sync2Command(SrsKernelOp.openFile, <String, Object?>{
        'key': keyHex,
        'name': name,
        'src': src.path,
        'dst': dst.path,
      })).map;
    } on Object {
      // 内核把本机读写失败（打不开下载下来的文件、写不了目标）报成命令失败。
      return (sha256: null, failure: SrsMediaOpenFailure.local);
    }
    return switch (r['failure']) {
      'unauthenticated' => (
        sha256: null,
        failure: SrsMediaOpenFailure.unauthenticated,
      ),
      'corrupt' => (sha256: null, failure: SrsMediaOpenFailure.corrupt),
      _ => (
        sha256: srsReply<String>('open_file.sha256', r['sha256']),
        failure: null,
      ),
    };
  }

  /// 解不开（被篡改 / 口令不对）时返回 null。
  Future<Uint8List?> open(String name, Uint8List sealed) async {
    try {
      return (await host.sync2Command(
        SrsKernelOp.open,
        <String, Object?>{'key': keyHex, 'name': name},
        <Uint8List>[sealed],
      )).files.single.$2;
    } on Object {
      return null;
    }
  }
}

String _hex(List<int> b) =>
    b.map((int x) => x.toRadixString(16).padLeft(2, '0')).join();

List<int> _unhex(String h) => <int>[
  for (int i = 0; i + 1 < h.length; i += 2)
    int.parse(h.substring(i, i + 2), radix: 16),
];
