/// 签给浏览器扩展的凭据：配对表里的一行（[InterconnectPeerKind.browserExtension]），名字是管理员起的标签。
/// 每个浏览器一枚、可单独吊销，只到扩展自己那几个端点（`interconnect_credential_scope.dart`）。
///
/// **库里不存浏览器手里那枚 token**：行的 `token` 列是一段随机的行密钥，交给浏览器的是它的单向派生
/// （[browserExtensionTokenFor]），认人时按 [presentedPeerCredential] 现算。这样降级到不认识这类行的旧版时
/// 是关着的：旧版把行密钥当 `legacy-` 口令（全权限）比，浏览器拿的那枚对不上、一律 401，也反推不出行密钥。
///
/// 这里只管落库。在跑的 host 上签发 / 吊销走 `InterconnectHostRuntime`，那边会让 server 重读凭据。
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/interconnect_peer_kind.dart';
import 'package:fushi_engine/sync/pairing/fushi_pairing_protocol.dart';

/// 名字的长度上限（按 Unicode 码点数）。
const int kBrowserExtensionTokenNameMaxLength = 64;

/// 控制字符、行 / 段分隔符与双向控制符：会打乱终端输出或让一行看起来像另一行。
final RegExp _forbiddenNameCharacters = RegExp(
  '[\u0000-\u001f\u007f-\u009f\u061c\u2028\u2029\u200e\u200f\u202a-\u202e\u2066-\u2069]',
);

/// 一个看得见的字符都没有：空白、零宽 / 不可见字符（Unicode Default_Ignorable，含韩文填充符）、盲文空格。
/// 只看整个名字：emoji 序列要用零宽连接符，夹在里面的不拦。
final RegExp _blankName = RegExp(
  r'^[\s\p{Default_Ignorable_Code_Point}\u2800]*$',
  unicode: true,
);

const String _kExtensionTokenLabel = 'fushi-extension-token-v1';

/// 一枚扩展凭据给人看的那部分。**没有 token 字段**：token 只在签发那一次交出去。
final class BrowserExtensionToken {
  const BrowserExtensionToken({
    required this.id,
    required this.name,
    required this.createdAtMs,
  });

  /// 配对表里的 peerId（随机，不是凭据）。
  final String id;

  /// null = 没起名字，怎么称呼由界面按自己的语言说。
  final String? name;
  final int createdAtMs;
}

/// 由行密钥 [rowSecret] 派生的、交给浏览器的那枚 token：
/// `base64url(无填充)(HMAC-SHA256(key: utf8(rowSecret), msg: utf8('fushi-extension-token-v1')))`。
String browserExtensionTokenFor(String rowSecret) => base64Url
    .encode(
      Hmac(
        sha256,
        utf8.encode(rowSecret),
      ).convert(utf8.encode(_kExtensionTokenLabel)).bytes,
    )
    .replaceAll('=', '');

/// 配对表里 [row] 的持有者请求时实际出示的口令：设备行就是 `token` 列，扩展行是它的派生。凡是拿请求里的
/// 口令去对配对表的地方都从这里取，不直接读 `token` 列。
String presentedPeerCredential(FushiPairedPeerRow row) =>
    isBrowserExtensionPeerId(row.peerId)
    ? browserExtensionTokenFor(row.token)
    : row.token;

/// 管理员给的名字 → 落库的名字：去首尾空白；没给、或没有一个看得见的字符回 null（没起名字）；太长或带控制
/// 字符抛 [FormatException]。
String? normalizeBrowserExtensionTokenName(String? raw) {
  final String name = (raw ?? '').trim();
  if (name.runes.length > kBrowserExtensionTokenNameMaxLength) {
    throw const FormatException(
      'name must be at most $kBrowserExtensionTokenNameMaxLength characters',
    );
  }
  if (_forbiddenNameCharacters.hasMatch(name)) {
    throw const FormatException('name must not contain control characters');
  }
  return _blankName.hasMatch(name) ? null : name;
}

/// 已签发、未吊销的扩展凭据，按签发先后。
Future<List<BrowserExtensionToken>> listBrowserExtensionTokens(
  FushiDatabase db,
) async => <BrowserExtensionToken>[
  for (final FushiPairedPeerRow row in await db.getPairedPeers())
    if (isBrowserExtensionPeerId(row.peerId))
      BrowserExtensionToken(
        id: row.peerId,
        name: row.deviceName,
        createdAtMs: row.pairedAtMs,
      ),
];

/// 签一枚新凭据并落行。[name] 须已过 [normalizeBrowserExtensionTokenName]。返回的 `token` 是交给浏览器的那枚，
/// 只在这里出现一次，库里没有它。
Future<({BrowserExtensionToken entry, String token})>
insertBrowserExtensionToken(
  FushiDatabase db, {
  required String? name,
  required DateTime now,
}) async {
  final Random random = Random.secure();
  final String rowSecret = base64Url.encode(<int>[
    for (int i = 0; i < 32; i++) random.nextInt(256),
  ]);
  final BrowserExtensionToken entry = BrowserExtensionToken(
    id: '$kBrowserExtensionPeerIdPrefix${FushiPairingProtocol.generateNonce()}',
    name: name,
    createdAtMs: now.millisecondsSinceEpoch,
  );
  await db.upsertPairedPeer(
    FushiPairedPeersCompanion.insert(
      peerId: entry.id,
      token: rowSecret,
      pairedAtMs: entry.createdAtMs,
      deviceName: Value<String?>(entry.name),
    ),
  );
  return (entry: entry, token: browserExtensionTokenFor(rowSecret));
}

/// 吊销一枚扩展凭据，返回是否真的删了行。只认扩展凭据的 id：拿设备的 peerId 来删不掉任何东西。
Future<bool> revokeBrowserExtensionToken(FushiDatabase db, String id) async =>
    isBrowserExtensionPeerId(id) && await db.revokePairedPeer(id) > 0;
