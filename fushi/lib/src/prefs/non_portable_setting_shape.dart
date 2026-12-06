/// 偏好键登记表的两条名字形状兜底（反馈 AWp-0BtDDv 的排除清单；BUG-5908）：
///
/// - [DeviceChannelShapeRule]：同步 / 备份 / 互联 / 网络 / 更新通道与本机文件系统、窗口
///   这几族前缀。值描述的是**这台设备**的通道与状态，不是某个 Profile 的偏好，所以既不跨
///   设备同步，也不进 Profile 快照（[PrefPolicy.unscoped]）。以前它们随 Profile 走：切到
///   一个从没开过同步的 Profile，快照里没有这几个键，`applyProfile` 的剪枝就把本机的同步 /
///   互联开关删回默认（关），配对还在、开关却关了（BUG-5908）。
/// - [NonPortableSettingShapeRule]：名字里带本机路径、窗口几何、平台专属、外部工具连接
///   切词的键，只收紧「跨设备同步」（[PrefPolicy.profileUnsynced]，其它通道一概不动）——
///   这些切词也会命中真正随 Profile 走的设置（Anki、Jellyfin 的选择），不能整体挪出 Profile。
///
/// 设置同步通道只读 `policyOf(key).syncable`，Profile 快照 / 剪枝只读
/// `PrefTrait.outsideProfile`——登记的声明与形状兜底在登记表里合并成同一个结论，通道自己
/// 不再叠第二套判定。
///
/// 为什么需要兜底：只登记了名字的存量键（`kKnownPreferenceKeys`）和外部写进来的未登记键
/// 都按「普通设置」起算，其中带着本机路径、窗口几何、外部工具地址的不能流到别的设备。
/// 防漏优先于防误伤：误伤一个只是那项设置不跨设备跟随（各设备照旧各自保存），漏一个则是
/// 把别的设备的路径 / 连接地址写进这台设备。
///
/// 和所有形状兜底一样，它们**只管没有声明的键**：键族的运行时段是内容标识（视频名、书名），
/// 不拿来切词——名字里带 `Windows` / `server` 的视频不该因此单独不同步（BUG-5618）。
/// 运行时段本身是本机路径的键族（游戏 exe 路径）把整族声明成
/// [PrefPolicy.profileUnsynced]。
///
/// 登记表构造期会校验：声明的固定键 / 键族，写死的名字命中哪条形状，声明就必须已经含着
/// 那条的策略（声明不得比自己的名字宽）——`sync_` 开头的键声明成随 Profile、名字带 `path`
/// 的键声明成可同步，都在构造期红；想放宽得先在这里把规则改准，而不是在别处开特例。
library;

import 'package:fushi_core/fushi_core.dart';

/// 设备通道与本机状态：不跨设备同步，也不随 Profile（BUG-5908，见文件头）。
///
/// 值是这台设备怎么连、往哪存、窗口在哪——切 Profile 换的是「怎么学、怎么读」，不该顺手
/// 把本机的同步 / 互联开关、备份位置、代理、更新通道换掉或剪回默认。备份照旧带着它们
/// （[PrefPolicy.unscoped] 的 `backedUp`），导入时按备份恢复。
final class DeviceChannelShapeRule extends PrefShapeRule {
  /// 形状规则。
  const DeviceChannelShapeRule()
    : super(name: 'device channel', policy: PrefPolicy.unscoped);

  /// 整族属于设备通道 / 本机状态的 key 前缀（小写比较）。
  static const List<String> prefixes = <String>[
    // 同步 / 备份 / 互联 / P2P / 网络 / 更新：通道配置、基线、开关本身（「同步设置」开关若
    // 跟着同步，一台设备关掉就会把所有设备一起关掉；若跟着 Profile，切一次 Profile 就关）。
    'sync_',
    'backup_',
    'interconnect_',
    'p2p_',
    'network_',
    'update_',
    // 复习同步 v2 的存储位置、密钥。
    'srs_sync2_',
    // 数据目录 / 沙盒书签 / 桌面窗口 / 迁移结论：本机文件系统、屏幕与本库的一次性判定。
    'data_root',
    'sandbox_',
    'desktop_',
    'migration_',
  ];

  @override
  String? reasonFor(String key) {
    final String lower = key.toLowerCase();
    for (final String prefix in prefixes) {
      if (lower.startsWith(prefix)) return 'prefix "$prefix"';
    }
    return null;
  }
}

/// 登记表用的那一条实例。
const DeviceChannelShapeRule kDeviceChannelShapeRule = DeviceChannelShapeRule();

/// 名字带设备 / 通道 / 平台 / 外部工具形状的键不作为设置跨设备同步。
final class NonPortableSettingShapeRule extends PrefShapeRule {
  /// 形状规则。
  const NonPortableSettingShapeRule()
    : super(name: 'non-portable setting', policy: PrefPolicy.profileUnsynced);

  /// 整族不可移植、但仍随 Profile 的 key 前缀（小写比较）。设备通道与本机状态的前缀在
  /// [DeviceChannelShapeRule.prefixes]。
  static const List<String> prefixes = <String>[
    // galgame 文本 / 语音 hook 只在 Windows 上有，参数与具体游戏进程绑定。
    'gal_hook',
    'galgame',
    // 「上一次」系列是这台设备的使用状态，不是设置。
    'last_',
  ];

  /// key 里出现即排除的词（key 按 `[^a-z0-9]+` 切词后逐词比较，不做子串匹配，
  /// `export` 不会命中 `port`，`portrait` 也不会）。
  static const Set<String> tokens = <String>{
    // 本机路径
    'path', 'paths', 'dir', 'dirs', 'directory', 'folder', 'folders', 'root',
    'roots', 'exe', 'executable', 'binary', 'bookmark',
    // 窗口 / 屏幕几何
    'window', 'rect', 'tray', 'autostart', 'monitor',
    // 平台专属
    'windows', 'macos', 'linux', 'android', 'ios', 'overlay', 'hotkey',
    'hwdec', 'gpu', 'device', 'devices',
    // 外部工具 / 服务连接（地址、端口、外部进程）
    'host', 'port', 'url', 'urls', 'endpoint', 'server', 'servers', 'proxy',
    'anki', 'ankiconnect', 'mpv', 'ffmpeg', 'qb', 'qbittorrent', 'jellyfin',
    'plex', 'emby', 'subsonic', 'kavita', 'opds', 'alist', 'audiobookshelf',
    'yomitan', 'obs', 'texthooker', 'websocket', 'lunahook', 'torznab',
    // 缓存 / 迁移 / 一次性提示
    'cache', 'cached', 'migrated', 'migration', 'baseline', 'dismissed',
    'notice', 'onboarding',
  };

  static final RegExp _tokenSplitter = RegExp(r'[^a-z0-9]+');

  @override
  String? reasonFor(String key) {
    final String lower = key.toLowerCase();
    for (final String prefix in prefixes) {
      if (lower.startsWith(prefix)) return 'prefix "$prefix"';
    }
    for (final String token in lower.split(_tokenSplitter)) {
      if (tokens.contains(token)) return 'token "$token"';
    }
    return null;
  }
}

/// 登记表用的那一条实例。
const NonPortableSettingShapeRule kNonPortableSettingShapeRule =
    NonPortableSettingShapeRule();
