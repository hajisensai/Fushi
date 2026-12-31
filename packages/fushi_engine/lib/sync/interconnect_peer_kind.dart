/// 配对表（`fushi_paired_peers`）里一行是什么。种类只由 peerId 的前缀决定（不加列、不升 schema），
/// 归类只在 [interconnectPeerKindOf] 写一次：鉴权（`auth.part.dart`）、设备列表与计数
/// （[pairedInterconnectDevices]）、吊销都从它派生，不各自比前缀。
library;

import 'package:fushi_core/fushi_core.dart';

/// 没有稳定 deviceId 的配对（v1 `/api/pair`、不带 `clientDeviceId` 的 v2 confirm）
/// 落库时 peerId 的前缀。这类 token 能单独吊销，但权限与共享 token 相同：只过普通
/// 鉴权，不过只认已配对设备 token 的敏感服务门（BUG-4393）。
const String kFushiLegacyPeerIdPrefix = 'legacy-';

/// 签给浏览器扩展的凭据行的 peerId 前缀。**故意套在 [kFushiLegacyPeerIdPrefix] 里面**：不认识这一类的旧版
/// 服务端（降级）按 `legacy-` 行处理它，不会当成已配对设备。单靠这一点还不够——`legacy-` 行与共享口令同权，
/// 所以这类行的 `token` 列存的不是浏览器手里那枚 token（`interconnect_extension_tokens.dart`），旧版谁都不放行。
const String kBrowserExtensionPeerIdPrefix =
    '${kFushiLegacyPeerIdPrefix}extension-';

/// 配对表里一行的种类。
enum InterconnectPeerKind {
  /// 带稳定 deviceId 配上的设备：专属口令够「已配对设备」信任级。
  device,

  /// 没有稳定 deviceId 的老式配对：是一台设备，权限同共享口令。
  legacyDevice,

  /// 管理员签给浏览器扩展的凭据：不是设备，只过扩展自己那几个端点
  /// （`interconnect_credential_scope.dart`）。
  browserExtension,
}

InterconnectPeerKind interconnectPeerKindOf(String peerId) {
  // 窄前缀先判：它本身也以 `legacy-` 开头。
  if (peerId.startsWith(kBrowserExtensionPeerIdPrefix)) {
    return InterconnectPeerKind.browserExtension;
  }
  return peerId.startsWith(kFushiLegacyPeerIdPrefix)
      ? InterconnectPeerKind.legacyDevice
      : InterconnectPeerKind.device;
}

bool isBrowserExtensionPeerId(String peerId) =>
    interconnectPeerKindOf(peerId) == InterconnectPeerKind.browserExtension;

/// 全部已配对**设备**（不含签给浏览器扩展的凭据），按配对先后。给人看的设备列表、设备数、「有没有已配对
/// 设备」一律用它；要全部凭据行（鉴权、token 反查）才直接读 [FushiDatabase.getPairedPeers]。
Future<List<FushiPairedPeerRow>> pairedInterconnectDevices(
  FushiDatabase db,
) async => <FushiPairedPeerRow>[
  for (final FushiPairedPeerRow row in await db.getPairedPeers())
    if (!isBrowserExtensionPeerId(row.peerId)) row,
];
