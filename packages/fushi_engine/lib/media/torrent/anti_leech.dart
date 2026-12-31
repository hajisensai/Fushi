import 'dart:math' as math;

/// 反吸血判定引擎的纯 Dart 核心（复刻 PeerBanHelper 的规则语义）。
///
/// 定位：将来内置 libtorrent 引擎的反吸血层的**纯逻辑核心**。本文件不碰
/// libtorrent、不碰网络、不执行封禁——只做判定：输入一批抽象 peer 快照
/// （[PeerSnapshot]）+ 种子上下文（[TorrentContext]），输出每个 peer 的
/// [BanVerdict]（该不该封 / 封哪个 CIDR 段 / 原因）。native 引擎负责把
/// libtorrent `peer_info` 映射成 [PeerSnapshot]，再把 [BanVerdict] 翻译成
/// libtorrent `ip_filter`。
///
/// 核心洞察（进度作弊检测，PCB）：「我实际喂给这个 peer 多少字节」
/// （[PeerSnapshot.totalUpload]，可信）对「peer 自报进度」
/// （[PeerSnapshot.reportedProgress]，可伪造），对不上就是吸血。
///
/// PCB 的状态键、上传增量累计、封禁前等待窗口与过量基准移植自 PeerBanHelper 的
/// `ProgressCheatBlocker`（GPL-3.0，https://github.com/PBH-BTN/PeerBanHelper
/// 提交 24b03647d839）。
///
/// 零外部依赖；所有时间经 `nowMs` 参数注入，绝不内部调 `DateTime.now()`。

/// peer 快照（libtorrent `peer_info` 的中性子集；native 引擎映射后喂入）。
class PeerSnapshot {
  const PeerSnapshot({
    required this.ip,
    required this.peerId,
    required this.client,
    required this.reportedProgress,
    required this.totalUpload,
    this.totalDownload = 0,
    this.port = 0,
    this.uploadSpeed = 0,
    this.peerInterested = true,
  });

  /// 如 `'1.2.3.4'`（IPv4）或 `'2001:db8::1'`（IPv6）。
  final String ip;

  /// 20 字节 peer_id 的可读形式，如 `'-XL0012-abcdef...'`。
  final String peerId;

  /// 客户端名，如 `'Xunlei 0.0.1.2'` / `'qBittorrent 4.6.5'`。
  final String client;

  /// 0..1，peer 自报进度（可作弊）。
  final double reportedProgress;

  /// 本连接我实际上传给它的字节（可信，反吸血基准）。
  final int totalUpload;

  /// 本连接我从它实际下载到的字节（它给过我们数据 → 抄 ClientBlocker 的
  /// ignoreByDownloaded：下载超阈值不自动封，避免误伤真正在喂我们的 peer）。
  final int totalDownload;

  /// peer 端口（抄 ClientBlocker 的 maxIPPortCount 多端口检测；0=未知）。
  final int port;

  /// 当前上传速率 B/s（预留字段，当前规则未使用）。
  final int uploadSpeed;

  /// peer 是否 interested（在问我要数据；预留字段，当前规则未使用）。
  final bool peerInterested;
}

/// 种子上下文。
class TorrentContext {
  const TorrentContext({
    required this.infoHash,
    required this.totalSize,
    this.completedSize,
    this.isSeeding = false,
  });

  final String infoHash;

  /// 种子总字节。
  final int totalSize;

  /// 未完成任务时用它做 excessive 比较（null 用 [totalSize]）。
  final int? completedSize;

  final bool isSeeding;
}

/// 封禁原因。
enum BanReason {
  /// PCB differenceTest：实喂进度比自报进度高出阈值 = 谎报低进度骗上传。
  progressCheat,

  /// PCB：自报进度倒退超阈值。
  progressRewind,

  /// PCB：单 peer 从我这下走的量超种子数倍 = PCDN 回源/过量白嫖。
  excessiveDownload,

  /// peer_id 前缀黑名单命中。
  peerIdBlacklist,

  /// 客户端名关键词黑名单命中。
  clientBlacklist,

  /// 【已停产，仅保留兼容】旧「迅雷做种特例」的原因值。BUG-1274 把该特例的
  /// 相位逻辑（仅做种期封、下载期放行）推广为整个身份黑名单的统一规则后，
  /// 迅雷（`-XL` / xunlei / thunder）改走普通 [peerIdBlacklist] /
  /// [clientBlacklist] 路径，引擎不再产生本值；枚举保留是为了不破坏可能
  /// 持有该值的消费方/序列化数据。
  xunleiSeeding,

  /// 多拨/PCDN：同段同种子连接数超容忍值。
  multiDialing,

  /// 多端口：同 IP 用的端口数超容忍值（抄 ClientBlocker maxIPPortCount）。
  multiPort,

  /// 绝对「进度+上传」作弊（抄 ClientBlocker banByProgressUploaded：实喂字节
  /// 远超自报进度应得的量 × 容错倍率）。
  progressUploadedCheat,

  /// 相对「进度+上传」作弊（抄 ClientBlocker banByRelativeProgressUploaded：
  /// 两次采样间的上传增量远超进度增量应得的量）。
  relativeProgressUploadedCheat,

  /// 连坐：IP 落在已封 CIDR 段内。
  autoRangeBan,
}

/// 判定结果。[banned]=false 时其余字段忽略。
class BanVerdict {
  const BanVerdict.allow()
    : banned = false,
      reason = null,
      cidr = null,
      banDurationMs = null;

  const BanVerdict.ban(this.reason, {this.cidr, this.banDurationMs})
    : banned = true;

  final bool banned;
  final BanReason? reason;

  /// 要封的 CIDR：段（如 `'1.2.3.0/24'`，多拨/连坐）或单 IP（如
  /// `'1.2.3.4/32'`，身份黑名单，BUG-1275）。null = 由
  /// [AntiLeechEngine.evaluate] 回退到配置前缀的段默认（见其内注释）。
  final String? cidr;

  /// 封禁时长；null=用默认长封。
  final int? banDurationMs;
}

/// 阈值配置。
///
/// PCB 与连坐的默认值取自 PeerBanHelper 的 `profile.yml`；多拨容忍值比它宽
/// （它是 2），免得误伤运营商共享出口后面的真实用户。
class AntiLeechConfig {
  const AntiLeechConfig({
    this.maxProgressDifference = 0.1,
    this.progressRewindThreshold = 0.07,
    this.excessiveThreshold = 1.5,
    this.banDelayMs = 30000,
    this.minTorrentSizeForPcb = 50000000,
    this.autoRangeIpv4PrefixLength = 30,
    this.ipv4PrefixLength = 24,
    this.ipv6PrefixLength = 60,
    this.multiDialTolerance = 8,
    this.multiDialMemoryMs = 24 * 60 * 60 * 1000,
    this.peerMemoryMs = 14 * 24 * 60 * 60 * 1000,
    this.ignoreEmptyPeer = true,
    this.ignoreByDownloadedBytes = 100 * 1024 * 1024,
    this.banByProgressUploaded = false,
    this.progressUploadedStartBytes = 20 * 1024 * 1024,
    this.progressUploadedAntiErrorRatio = 3.0,
    this.banByRelativeProgressUploaded = false,
    this.relativeStartBytes = 20 * 1024 * 1024,
    this.relativeAntiErrorRatio = 3.0,
    this.maxIpPortCount = 0,
    this.banTimeMs = 0,
    this.peerIdBlacklistPrefixes = const <String>[
      '-XL',
      '-SD',
      '-XF',
      '-DL',
      '-BN',
      '-DT',
      '-QD',
    ],
    this.clientNameKeywords = const <String>[
      'xunlei',
      'thunder',
      'qqdownload',
      'xfplay',
      'dandanplay',
      'offline',
    ],
  });

  /// computedProgress 比自报高出这么多即作弊。
  final double maxProgressDifference;

  /// 进度倒退超此值即作弊。
  final double progressRewindThreshold;

  /// 单 peer 上传量超种子大小这么多倍即过量。
  final double excessiveThreshold;

  /// 封禁前等待窗口（毫秒）：进度对不上时从**那一刻**起计时，窗口内恢复正常就
  /// 作罢，到期仍不正常才封（对方的进度消息可能只是晚到）。
  final int banDelayMs;

  /// 小于此大小（字节）的种子不做进度比对（小文件噪声大）；过量下载的基准也
  /// 不低于它。
  final int minTorrentSizeForPcb;

  /// 行为类封禁连坐的 IPv4 段前缀位数。证据只来自一个 IP，段要远小于多拨的
  /// [ipv4PrefixLength]（那边是整段都有证据）。
  final int autoRangeIpv4PrefixLength;

  /// 多拨判定用的 IPv4 段前缀位数。
  final int ipv4PrefixLength;

  /// 连坐/多拨用的 IPv6 段前缀位数。
  final int ipv6PrefixLength;

  /// 同段同种子容忍的连接数，超即多拨。
  final int multiDialTolerance;

  /// 多拨计数记住一个 IP 多久（毫秒）。运营商会把同段地址轮流分给不同用户，
  /// 一直记着会把长期做种期间先后来过的人算成多拨。
  final int multiDialMemoryMs;

  /// 一个 peer 不再出现后，它的上传量与进度还记多久（毫秒）。
  final int peerMemoryMs;

  /// 抄 ClientBlocker `ignoreEmptyPeer`：peerId 与 client 都为空的 peer 跳过所有
  /// 判定（除已在封段的连坐）——握手未完成/信息缺失时不误判。默认开。
  final bool ignoreEmptyPeer;

  /// 抄 ClientBlocker `ignoreByDownloaded`：从该 peer 下载到的字节达此值即不再对它
  /// 做自动封（进度/上传类规则）——它确实在给我们喂数据。0=不启用该豁免。
  final int ignoreByDownloadedBytes;

  /// 抄 ClientBlocker `banByProgressUploaded`（默认关，opt-in）：绝对「进度+上传」
  /// 作弊——实喂字节超过 `自报进度 × 种子大小 × [progressUploadedAntiErrorRatio]`
  /// 且超过 [progressUploadedStartBytes] 起测量即判作弊。
  final bool banByProgressUploaded;

  /// [banByProgressUploaded] 起测的最小上传字节（低于此不判，避早期误判）。
  final int progressUploadedStartBytes;

  /// [banByProgressUploaded] 容错倍率（抗自报进度滞后误判，越大越宽松）。
  final double progressUploadedAntiErrorRatio;

  /// 抄 ClientBlocker `banByRelativeProgressUploaded`（默认关，opt-in）：相对
  /// 「进度+上传」作弊——两次采样间的上传增量超过 `进度增量 × 种子大小 ×
  /// [relativeAntiErrorRatio]` 且增量超 [relativeStartBytes] 即判。
  final bool banByRelativeProgressUploaded;

  /// [banByRelativeProgressUploaded] 起测的最小上传增量字节。
  final int relativeStartBytes;

  /// [banByRelativeProgressUploaded] 容错倍率。
  final double relativeAntiErrorRatio;

  /// 抄 ClientBlocker `maxIPPortCount`：同 IP 用的端口数超此值即封（多端口白嫖/
  /// 多拨的另一维度）。0=关闭该检测。
  final int maxIpPortCount;

  /// 抄 ClientBlocker `banTime`：封禁时长（毫秒）。0=永久（保持既有行为，需调用
  /// 方 [AntiLeechEngine.pruneExpired] 才会解封）。>0 时封禁到期可被 prune 解封。
  final int banTimeMs;

  /// peer_id 前缀黑名单。
  final List<String> peerIdBlacklistPrefixes;

  /// 客户端名关键词黑名单（小写子串匹配）。
  final List<String> clientNameKeywords;
}

/// 解析 IP 字符串为字节列表（IPv4 → 4 字节，IPv6 → 16 字节）。纯函数，
/// 容错：非法输入返回 null。
List<int>? _tryParseIpBytes(String ip) {
  if (ip.contains(':')) {
    try {
      return Uri.parseIPv6Address(ip);
    } on FormatException {
      return null;
    }
  }
  final List<String> parts = ip.split('.');
  if (parts.length != 4) return null;
  final List<int> bytes = <int>[];
  for (final String part in parts) {
    // 只接受 1~3 位纯数字（拒绝空段 / '+1' / 前置符号）。
    if (!RegExp(r'^\d{1,3}$').hasMatch(part)) return null;
    final int value = int.parse(part);
    if (value > 255) return null;
    bytes.add(value);
  }
  return bytes;
}

/// 把 [bytes] 保留前 [prefixBits] 位、其余清零（就地修改）。
void _maskBytes(List<int> bytes, int prefixBits) {
  final int fullBytes = prefixBits ~/ 8;
  final int remBits = prefixBits % 8;
  for (int i = fullBytes; i < bytes.length; i++) {
    if (i == fullBytes && remBits != 0) {
      bytes[i] &= (0xFF << (8 - remBits)) & 0xFF;
    } else {
      bytes[i] = 0;
    }
  }
}

/// 算 IP 所属 CIDR 段，如 `cidrOf('1.2.3.4')` → `'1.2.3.0/24'`。纯函数。
///
/// IPv4 用 [ipv4Prefix] 位掩码；IPv6 用 [ipv6Prefix] 位掩码（输出为不压缩的
/// 8 组十六进制形式，如 `'2001:db8:0:0:0:0:0:0/60'`）。容错：非法 IPv4
/// 返回 `'$ip/32'`；非法 IPv6（含 `:` 但解析失败）原样返回。
String cidrOf(String ip, {int ipv4Prefix = 24, int ipv6Prefix = 60}) {
  final List<int>? bytes = _tryParseIpBytes(ip);
  if (ip.contains(':')) {
    if (bytes == null || bytes.length != 16) return ip;
    final int prefix = ipv6Prefix < 0
        ? 0
        : (ipv6Prefix > 128 ? 128 : ipv6Prefix);
    _maskBytes(bytes, prefix);
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < 8; i++) {
      if (i > 0) buffer.write(':');
      buffer.write(((bytes[i * 2] << 8) | bytes[i * 2 + 1]).toRadixString(16));
    }
    return '$buffer/$prefix';
  }
  if (bytes == null) return '$ip/32';
  final int prefix = ipv4Prefix < 0 ? 0 : (ipv4Prefix > 32 ? 32 : ipv4Prefix);
  _maskBytes(bytes, prefix);
  return '${bytes.join('.')}/$prefix';
}

/// 判 IP 是否落在 CIDR 段内（前缀位比较，IPv4/IPv6 都支持）。纯函数，
/// 容错：cidr 无 `/`（[cidrOf] 的 IPv6 非法回退产物）退化为精确串比较；
/// 前缀非法、地址非法或地址族不匹配返回 false。
bool ipInCidr(String ip, String cidr) {
  final int slash = cidr.lastIndexOf('/');
  if (slash < 0) return ip == cidr;
  final int? prefix = int.tryParse(cidr.substring(slash + 1));
  if (prefix == null || prefix < 0) return false;
  final List<int>? ipBytes = _tryParseIpBytes(ip);
  final List<int>? netBytes = _tryParseIpBytes(cidr.substring(0, slash));
  if (ipBytes == null || netBytes == null) return false;
  if (ipBytes.length != netBytes.length) return false;
  if (prefix > ipBytes.length * 8) return false;
  final int fullBytes = prefix ~/ 8;
  for (int i = 0; i < fullBytes; i++) {
    if (ipBytes[i] != netBytes[i]) return false;
  }
  final int remBits = prefix % 8;
  if (remBits != 0) {
    final int mask = (0xFF << (8 - remBits)) & 0xFF;
    if ((ipBytes[fullBytes] & mask) != (netBytes[fullBytes] & mask)) {
      return false;
    }
  }
  return true;
}

/// 一个 peer 在**一个种子**里的累积状态。
///
/// 上传量、进度都是种子内的量，跨种子没有可比性：同一用户从两个种子下载时，
/// 混在一起会拿 A 的上传量去除 B 的大小，把正常用户判成进度作弊。
class _PeerState {
  /// 端口 → 该连接上次报告的累计上传。同 IP 多条连接各自计数，不能互相当成
  /// 「归零重连」。
  final Map<int, int> uploadByPort = <int, int>{};

  /// 历次连接的上传增量之和（断连重连后不归零）。
  int uploaded = 0;

  /// 上次自报的**非零**进度；刚重连、进度未到时的 0 不覆盖它。
  double lastProgress = 0;

  /// 本种子出现过的最大已完成字节（重新校验时会短暂变小）。
  int completedSize = 0;

  int lastSeenMs = 0;

  /// 可疑状态到期可封的时刻；null = 目前正常。
  int? banAfterMs;

  /// 记一次快照，返回本次的上传增量。
  int record(PeerSnapshot peer, TorrentContext ctx, int nowMs) {
    final int previous = uploadByPort[peer.port] ?? 0;
    final int delta = peer.totalUpload < previous
        ? peer.totalUpload
        : peer.totalUpload - previous;
    uploadByPort[peer.port] = peer.totalUpload;
    uploaded += delta;
    completedSize = math.max(completedSize, ctx.completedSize ?? ctx.totalSize);
    lastSeenMs = nowMs;
    return delta;
  }
}

/// 反吸血判定引擎（有状态：跨 [evaluate] 调用累积上传/进度/封段）。
///
/// 规则顺序（每 peer 走一遍，第一个命中就 ban 并短路）：
/// ① AutoRangeBan 连坐 → ② PeerId/ClientName 身份黑名单（仅做种期生效、
/// 吃 ignoreByDownloadedBytes 豁免、单 IP 封禁，BUG-1274/1275）→
/// ③ MultiDialing 多拨 → ④ ProgressCheatBlocker（PCB）。任何新 ban 都把
/// verdict 携带的 CIDR（身份类=单 IP，多拨=段）登记进连坐源；未携带的行为类
/// 判定登记 [AntiLeechConfig.autoRangeIpv4PrefixLength] 的小段。
class AntiLeechEngine {
  AntiLeechEngine({this.config = const AntiLeechConfig()});

  final AntiLeechConfig config;

  /// 种子 infohash → IP → 状态。
  final Map<String, Map<String, _PeerState>> _peers =
      <String, Map<String, _PeerState>>{};

  /// 已封段 → 到期时刻（毫秒）；[_permanentBan] = 永久。AutoRangeBan 连坐源。
  final Map<String, int> _bannedCidrs = <String, int>{};

  /// 永久封禁哨兵（[AntiLeechConfig.banTimeMs]==0 时）。
  static const int _permanentBan = -1;

  /// `infoHash@cidr` → 该段该种子近期见过的 IP → 上次见到的时刻（MultiDialing
  /// 计数）。
  final Map<String, Map<String, int>> _torrentSegmentIps =
      <String, Map<String, int>>{};

  /// 当前已封段的只读视图（native 层可据此重建 ip_filter）。
  Set<String> get bannedCidrs => Set<String>.unmodifiable(_bannedCidrs.keys);

  /// 抄 ClientBlocker `banTime`：清理已到期的封段（[AntiLeechConfig.banTimeMs]>0
  /// 时生效；永久封段不动），顺带丢掉过期的 peer 记忆。返回 true 表示封段集有变化（调用方据此重建
  /// ip_filter）。[nowMs] 单调毫秒时钟注入。
  bool pruneExpired(int nowMs) {
    _peers.removeWhere((String _, Map<String, _PeerState> byIp) {
      byIp.removeWhere(
        (String _, _PeerState s) => nowMs - s.lastSeenMs >= config.peerMemoryMs,
      );
      return byIp.isEmpty;
    });
    _torrentSegmentIps.removeWhere((String _, Map<String, int> ips) {
      _forgetOldIps(ips, nowMs);
      return ips.isEmpty;
    });
    final List<String> expired = <String>[
      for (final MapEntry<String, int> e in _bannedCidrs.entries)
        if (e.value != _permanentBan && e.value <= nowMs) e.key,
    ];
    for (final String cidr in expired) {
      _bannedCidrs.remove(cidr);
    }
    return expired.isNotEmpty;
  }

  void _forgetOldIps(Map<String, int> ips, int nowMs) => ips.removeWhere(
    (String _, int seenMs) => nowMs - seenMs >= config.multiDialMemoryMs,
  );

  /// 对一批 peer 快照做判定，返回 `ip → 判定` 映射。
  ///
  /// [nowMs] 由调用方注入（单调毫秒时钟），引擎内部绝不取真实时间。
  /// 每个新 ban 的 IP 的 CIDR 段立即加入连坐源，因此同一批里排在后面的
  /// 同段 peer 会直接命中 AutoRangeBan。
  Map<String, BanVerdict> evaluate(
    List<PeerSnapshot> peers,
    TorrentContext ctx, {
    required int nowMs,
  }) {
    final Map<String, BanVerdict> out = <String, BanVerdict>{};
    for (final PeerSnapshot peer in peers) {
      final BanVerdict verdict = _evaluatePeer(peer, ctx, nowMs);
      if (verdict.banned) {
        // cidr 回退语义（BUG-1275 后）：身份类（peerIdBlacklist/
        // clientBlacklist）恒带单 IP CIDR，多拨（multiDialing）与连坐
        // （autoRangeBan）恒带段；只有行为类单 IP 判定（PCB 各原因 +
        // multiPort）落到 _autoRangeOf 小段——证据只来自这一个 IP。
        _registerBan(verdict.cidr ?? _autoRangeOf(peer.ip), nowMs);
      }
      out[peer.ip] = verdict;
    }
    return out;
  }

  /// 登记/续期一个封段：banTimeMs>0 时到期时刻 = nowMs+banTimeMs（可被
  /// [pruneExpired] 解封），否则永久。
  void _registerBan(String cidr, int nowMs) {
    _bannedCidrs[cidr] = config.banTimeMs > 0
        ? nowMs + config.banTimeMs
        : _permanentBan;
  }

  /// 单 peer 判定（规则顺序见类 doc）。
  BanVerdict _evaluatePeer(PeerSnapshot peer, TorrentContext ctx, int nowMs) {
    // ① AutoRangeBan（连坐，先查）：IP 落在任一已封段直接 ban。
    for (final String cidr in _bannedCidrs.keys) {
      if (ipInCidr(peer.ip, cidr)) {
        return BanVerdict.ban(BanReason.autoRangeBan, cidr: cidr);
      }
    }

    // ①.5 ignoreEmptyPeer：peerId 与 client 都空（握手未完成）→ 不判定，避误封。
    if (config.ignoreEmptyPeer &&
        peer.peerId.trim().isEmpty &&
        peer.client.trim().isEmpty) {
      return const BanVerdict.allow();
    }

    final _PeerState state = _peers
        .putIfAbsent(ctx.infoHash, () => <String, _PeerState>{})
        .putIfAbsent(peer.ip, _PeerState.new);
    final int uploadDelta = state.record(peer, ctx, nowMs);

    // ② PeerId/ClientName 身份黑名单 —— 仅做种期生效（BUG-1274）：封禁的
    // 收益只在「不给它上传」，下载期封 peer 只减少自己的潜在数据源、毫无
    // 收益，所以下载期跳过全部身份判定、直接走后续行为规则（伪造进度照样
    // 被 PCB 封）。这是旧「迅雷做种特例」相位逻辑的推广：特例升级为常规
    // 后特例分支消除，迅雷（-XL/xunlei/thunder）命中普通黑名单路径。
    // 同时吃 ignoreByDownloadedBytes 豁免（语义同 ④ PCB 内）：确实在喂
    // 我们数据的 peer 不因身份自动封（PCB 内原豁免位置不动）。
    // 命中时显式携带单 IP CIDR（BUG-1275）：身份证据只指向该 peer 自身，
    // 不升级 /24（/60）整段连坐——CGNAT 下一个段后面是成百上千真实用户。
    final bool fedUsEnough =
        config.ignoreByDownloadedBytes > 0 &&
        peer.totalDownload >= config.ignoreByDownloadedBytes;
    if (ctx.isSeeding && !fedUsEnough) {
      for (final String prefix in config.peerIdBlacklistPrefixes) {
        if (peer.peerId.startsWith(prefix)) {
          return BanVerdict.ban(
            BanReason.peerIdBlacklist,
            cidr: _singleIpCidrOf(peer.ip),
          );
        }
      }
      final String clientLower = peer.client.toLowerCase();
      for (final String keyword in config.clientNameKeywords) {
        if (clientLower.contains(keyword)) {
          return BanVerdict.ban(
            BanReason.clientBlacklist,
            cidr: _singleIpCidrOf(peer.ip),
          );
        }
      }
    }

    // ②.5 maxIpPortCount（多端口白嫖）：同 IP 在同一种子的端口数超容忍值封 IP。
    if (config.maxIpPortCount > 0 &&
        peer.port > 0 &&
        state.uploadByPort.length > config.maxIpPortCount) {
      return const BanVerdict.ban(BanReason.multiPort);
    }

    // ③ MultiDialingBlocker（多拨/PCDN）：同段同种子 IP 数超容忍值封段。
    final String segment = _segmentOf(peer.ip);
    final Map<String, int> segmentIps = _torrentSegmentIps.putIfAbsent(
      '${ctx.infoHash}@$segment',
      () => <String, int>{},
    )..[peer.ip] = nowMs;
    _forgetOldIps(segmentIps, nowMs);
    if (segmentIps.length > config.multiDialTolerance) {
      return BanVerdict.ban(BanReason.multiDialing, cidr: segment);
    }

    // ④ ProgressCheatBlocker（PCB 核心）。
    final double previousProgress = state.lastProgress;
    if (peer.reportedProgress > 0) state.lastProgress = peer.reportedProgress;
    // ignoreByDownloaded：它确实喂过我们足够数据 → 不做自动封（状态照记）。
    if (fedUsEnough || ctx.totalSize <= 0 || state.uploaded == 0) {
      state.banAfterMs = null;
      return const BanVerdict.allow();
    }
    return _evaluatePcb(
      peer,
      ctx,
      state,
      uploadDelta: uploadDelta,
      previousProgress: previousProgress,
      nowMs: nowMs,
    );
  }

  /// PCB：excessiveDownload → 相对增量 → differenceTest → progressRewind →
  /// 绝对「进度+上传」。
  BanVerdict _evaluatePcb(
    PeerSnapshot peer,
    TorrentContext ctx,
    _PeerState state, {
    required int uploadDelta,
    required double previousProgress,
    required int nowMs,
  }) {
    final double reported = peer.reportedProgress;

    // excessiveDownload：单 peer 下走的量超整个种子数倍 = PCDN 回源。未超整个
    // 种子时拿我们已有的量比（同一批分片反复下）；刚开始下载时已有的量很小，
    // 用最小种子大小托底，否则正常 peer 也会「超」。
    final int reference = math.max(
      state.uploaded > ctx.totalSize ? ctx.totalSize : state.completedSize,
      config.minTorrentSizeForPcb,
    );
    if (state.uploaded > reference * config.excessiveThreshold) {
      return const BanVerdict.ban(BanReason.excessiveDownload);
    }
    // 小种子噪声大，不做进度比对。
    if (ctx.totalSize < config.minTorrentSizeForPcb) {
      return const BanVerdict.allow();
    }

    // 进度为 0 时分不清「谎报」和「进度还没到」，一律先等一个窗口。
    final bool progressKnown = reported > 0;
    BanReason? suspicion;

    // banByRelativeProgressUploaded（抄 ClientBlocker，opt-in）：两次采样间的上传
    // 增量超「进度增量 × 种子大小 × 容错倍率」且过起测量 = 边报进度边白嫖。
    if (config.banByRelativeProgressUploaded &&
        previousProgress > 0 &&
        uploadDelta >= config.relativeStartBytes &&
        uploadDelta >
            ctx.totalSize *
                math.max(reported - previousProgress, 0.0) *
                config.relativeAntiErrorRatio) {
      if (progressKnown) {
        return const BanVerdict.ban(BanReason.relativeProgressUploadedCheat);
      }
      suspicion ??= BanReason.relativeProgressUploadedCheat;
    }

    // 自报不低于实喂 = 没有骗上传，后面的规则都不成立。
    final double computed = state.uploaded / ctx.totalSize;
    if (computed > reported) {
      // differenceTest：我喂给你的量对应的进度，比你自报的高出一大截 =
      // 你谎报低进度骗我持续上传。
      if (computed - reported > config.maxProgressDifference) {
        suspicion ??= BanReason.progressCheat;
      }
      // progressRewind：自报进度倒退超阈值。
      if (previousProgress - reported > config.progressRewindThreshold) {
        if (progressKnown) {
          return const BanVerdict.ban(BanReason.progressRewind);
        }
        suspicion ??= BanReason.progressRewind;
      }
      // banByProgressUploaded（抄 ClientBlocker，opt-in）：实喂字节超「自报进度 ×
      // 种子大小 × 容错倍率」且过起测量 = 谎报低进度白嫖。
      if (config.banByProgressUploaded &&
          state.uploaded >= config.progressUploadedStartBytes &&
          state.uploaded >
              ctx.totalSize *
                  reported *
                  config.progressUploadedAntiErrorRatio) {
        suspicion ??= BanReason.progressUploadedCheat;
      }
    }

    if (suspicion == null) {
      state.banAfterMs = null;
      return const BanVerdict.allow();
    }
    final int banAfterMs = state.banAfterMs ??= nowMs + config.banDelayMs;
    if (nowMs < banAfterMs) return const BanVerdict.allow();
    state.banAfterMs = null;
    return BanVerdict.ban(suspicion);
  }

  /// 行为类单 IP 判定的连坐段。
  String _autoRangeOf(String ip) => cidrOf(
    ip,
    ipv4Prefix: config.autoRangeIpv4PrefixLength,
    ipv6Prefix: config.ipv6PrefixLength,
  );

  /// 按配置前缀算 IP 所属段。
  String _segmentOf(String ip) => cidrOf(
    ip,
    ipv4Prefix: config.ipv4PrefixLength,
    ipv6Prefix: config.ipv6PrefixLength,
  );

  /// 单 IP CIDR（IPv4 `/32`、IPv6 `/128`）：身份类 ban 专用，不连坐邻居
  /// （BUG-1275）。
  String _singleIpCidrOf(String ip) =>
      cidrOf(ip, ipv4Prefix: 32, ipv6Prefix: 128);
}
