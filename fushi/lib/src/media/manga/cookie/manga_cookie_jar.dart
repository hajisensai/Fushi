import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Cloudflare 放行 cookie 的名字；WebView 里出现它即视为挑战已解。
const String kCloudflareClearanceCookie = 'cf_clearance';

/// 一条按域名作用的 cookie。
///
/// Mihon 桌面 sidecar（JVM 子进程，okhttp 的 jar 是进程内存、重启即失）与
/// LNReader 小说源共用这一份：都需要「宿主持有真值、每次调用重新注入」，所以
/// 数据结构与匹配规则只应该有一份。
class MangaCookie {
  const MangaCookie({
    required this.name,
    required this.value,
    required this.domain,
    this.path = '/',
    this.secure = false,
    this.hostOnly = false,
    this.expiresAt,
    this.userAgent,
  });

  factory MangaCookie.fromJson(Map<String, Object?> json) => MangaCookie(
    name: json['name']?.toString() ?? '',
    value: json['value']?.toString() ?? '',
    domain: json['domain']?.toString() ?? '',
    path: json['path']?.toString() ?? '/',
    secure: json['secure'] == true,
    hostOnly: json['hostOnly'] == true,
    expiresAt: (json['expiresAt'] as num?)?.toInt(),
    userAgent: json['userAgent']?.toString(),
  );

  final String name;
  final String value;

  /// 注册域（可带前导点）。匹配规则同 RFC 6265：host 等于它或以 `.<domain>` 结尾。
  final String domain;
  final String path;
  final bool secure;

  /// 只对 [domain] **这一个** host 生效（浏览器里 `Set-Cookie` 未写 `Domain=`
  /// 属性的那种），不覆盖子域。
  ///
  /// 必须随线格式一起传：okhttp 的 jar 把 `secure` 与 `hostOnly` 算进 cookie 的
  /// **身份**（`WrappedCookie.equals`）。宿主注入的条目若把这两位丢成默认值，
  /// 它与站点自己 `Set-Cookie` 写进去的同名条目就是两条不同的 cookie，谁也覆盖
  /// 不了谁——okhttp 于是把 `session=旧值; session=新值` 一起发出去，取首值的
  /// 服务端拿到的是作废的那个。
  final bool hostOnly;

  /// 过期时刻（毫秒时间戳）；null = 会话 cookie，随文件保留直到被替换。
  final int? expiresAt;

  /// 拿到这条 cookie 的那个浏览器的 UA；null = 不知道（运行时自己收到的 cookie）。
  ///
  /// cookie 与 UA 是**同一份身份**：`cf_clearance` 只认解题时的 UA，而解题时的 UA 又
  /// 必须是浏览器引擎自己的——让 WebKit 冒充 Chrome 去解题，Cloudflare 照样发一条
  /// `cf_clearance`，但那条是废的，下一个请求立刻再被拦（BUG-6371）。所以 UA 由浏览器
  /// 定、跟着 cookie 存，发请求的一方照它发，而不是反过来让浏览器迁就请求方。
  final String? userAgent;

  /// 同一条 cookie，换上 [userAgent]。
  MangaCookie withUserAgent(String? userAgent) => MangaCookie(
    name: name,
    value: value,
    domain: domain,
    path: path,
    secure: secure,
    hostOnly: hostOnly,
    expiresAt: expiresAt,
    userAgent: userAgent,
  );

  bool get isClearance => name == kCloudflareClearanceCookie;

  /// Cloudflare 自己下发的 cookie（`cf_clearance` / `__cf_bm` / `_cfuvid` …）：只跟
  /// 浏览器过没过验证有关，与站点登录会话无关。
  bool get isCloudflareManaged =>
      name.startsWith('cf_') ||
      name.startsWith('__cf') ||
      name.startsWith('_cf');

  /// 去掉前导点的规范域，用于匹配与去重。
  String get canonicalDomain => canonicalizeDomain(domain);

  bool get isValid => name.isNotEmpty && canonicalDomain.isNotEmpty;

  bool isExpiredAt(int nowMs) => expiresAt != null && expiresAt! <= nowMs;

  /// 与 [other] 的**全部**持久化字段都相同（值、域、路径、标志位、过期时刻、UA）。
  ///
  /// 合并判「有没有变化」必须看全字段：只比值的话，服务端同值续期（同名同值、
  /// 只把 `Expires` / `Max-Age` 往后推）会被当成无变化丢掉，jar 里留着旧的过期
  /// 时刻，到点后 cookie 不再发出——会话凭空掉线。
  bool sameAs(MangaCookie other) =>
      name == other.name &&
      value == other.value &&
      canonicalDomain == other.canonicalDomain &&
      path == other.path &&
      secure == other.secure &&
      hostOnly == other.hostOnly &&
      expiresAt == other.expiresAt &&
      userAgent == other.userAgent;

  /// 这条 cookie 该不该发给 [host]。
  ///
  /// host-only 的条目只认完全相等；其余按 RFC 6265 的域匹配。
  bool matchesHost(String host) => hostOnly
      ? canonicalizeDomain(host) == canonicalDomain
      : hostMatchesDomain(host, canonicalDomain);

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'value': value,
    'domain': canonicalDomain,
    'path': path,
    'secure': secure,
    if (hostOnly) 'hostOnly': true,
    if (expiresAt != null) 'expiresAt': expiresAt,
    if (userAgent != null) 'userAgent': userAgent,
  };

  static String canonicalizeDomain(String domain) {
    String value = domain.trim().toLowerCase();
    while (value.startsWith('.')) {
      value = value.substring(1);
    }
    return value;
  }

  static bool hostMatchesDomain(String host, String domain) {
    final String lowerHost = host.trim().toLowerCase();
    if (lowerHost.isEmpty || domain.isEmpty) return false;
    return lowerHost == domain || lowerHost.endsWith('.$domain');
  }
}

/// [host] 对 [userAgent] 这个浏览器直接放行、没有发 `cf_clearance`。
///
/// 有放行 cookie 时 UA 跟着 cookie 走（[MangaCookie.userAgent]），不另记这一条；这里只记
/// 「没有 cookie 可带、放行的凭据就是 UA」的站。只对这一个 host 生效：验证只在它身上
/// 做过。
///
/// 与 cookie 存在同一个文件的同一个数组里，但**没有 `name`**：不认识它的旧版本把它当
/// 无效 cookie 跳过，不会因为文件变形而丢掉整份登录态。
class MangaBrowserPass {
  const MangaBrowserPass({required this.host, required this.userAgent});

  static MangaBrowserPass? fromJson(Map<String, Object?> json) {
    final Object? host = json['passedHost'];
    final Object? userAgent = json['userAgent'];
    if (host is! String || userAgent is! String) return null;
    final String canonical = MangaCookie.canonicalizeDomain(host);
    if (canonical.isEmpty || userAgent.isEmpty) return null;
    return MangaBrowserPass(host: canonical, userAgent: userAgent);
  }

  final String host;
  final String userAgent;

  Map<String, Object?> toJson() => <String, Object?>{
    'passedHost': host,
    'userAgent': userAgent,
  };
}

/// 文件持久化的 cookie jar。
///
/// **宿主是 cookie 的唯一所有者**：扩展运行时（Rust wasm host / JVM sidecar）
/// 自己的 cookie 存储一律当成易失缓存，每次调用由宿主重新注入。运行时重启、
/// 子进程被杀、`clearSourceData` 清库都不该让用户重新登录一次。
///
/// 只存扩展源站的 cookie，设备本地、不进同步/备份。
class MangaCookieJar {
  MangaCookieJar(File file, {int Function()? clock})
    : _resolveFile = (() async => file),
      _clock = clock ?? _defaultClock;

  /// 路径延迟解析（共享实例：支持目录要等平台通道就绪）。
  MangaCookieJar.lazy(
    Future<File> Function() resolveFile, {
    int Function()? clock,
  }) : _resolveFile = resolveFile,
       _clock = clock ?? _defaultClock;

  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;

  final Future<File> Function() _resolveFile;
  final int Function() _clock;
  File? _file;
  List<MangaCookie> _cookies = const <MangaCookie>[];
  List<MangaBrowserPass> _passes = const <MangaBrowserPass>[];
  Future<void>? _loading;

  List<MangaCookie> get cookies => List<MangaCookie>.unmodifiable(_cookies);

  /// 当前时钟读数（毫秒）。子类拼 payload 时要按同一时钟过滤过期条目。
  int get nowMs => _clock();

  /// 失败不记忆：路径解析（平台通道未就绪）或 IO 失败时清掉备忘，下一次调用
  /// 重试——否则一次启动期抖动会把所有扩展调用毒到重启。
  ///
  /// **会抛**：写路径（[replaceForSite] / [clear]）拿不到文件就没法保证写入，
  /// 必须让调用方知道。只读 cookie 的调用方走 [ensureLoadedBestEffort]。
  Future<void> ensureLoaded() =>
      _loading ??= _load().onError((Object error, StackTrace stack) {
        _loading = null;
        Error.throwWithStackTrace(error, stack);
      });

  /// 读路径的加载契约：**cookie 只是增强，加载失败按无 cookie 继续**。
  ///
  /// [_load] 内部只兜住了 `jsonDecode` / `readAsString`；`_resolveFile()`
  /// （支持目录的平台通道未就绪 / 自定义数据根不可达）与 `target.exists()`
  /// 的失败会整个穿出去，把一次本来无 cookie 也能正常完成的搜索炸成
  /// `FileSystemException`。降级判据属于**调用点契约**，写在这里一次，
  /// 而不是在 [_load] 里再多包一层 catch 把写路径也一起吞掉。
  Future<void> ensureLoadedBestEffort() async {
    try {
      await ensureLoaded();
    } on Object {
      // 忽略：`_cookies` 保持空/上一次的快照，调用方按无 cookie 请求。
      // `ensureLoaded` 已经清掉了失败备忘，下一次调用会重试加载。
    }
  }

  /// 加载磁盘快照。
  ///
  /// **只有内容本身坏了才当作空 jar**（编码 / JSON 解不开：再读一次也一样，下一次
  /// 写入覆盖它是唯一出路）。IO 失败（权限抖动、文件被占用）一律抛出：此时磁盘上
  /// 可能好好躺着登录态 / `cf_clearance`，把它当成「加载成功、没有 cookie」的话，
  /// 紧接着任何一次写入（出站桥每个带 `Set-Cookie` 的响应都会写）都会拿空快照把
  /// 它覆盖掉。抛出后 [ensureLoaded] 清掉备忘，写路径跟着失败、不落盘，下一次调用
  /// 重新加载；读路径经 [ensureLoadedBestEffort] 按无 cookie 继续。
  Future<void> _load() async {
    final File target = _file ??= await _resolveFile();
    if (!await target.exists()) return;
    final List<int> bytes = await target.readAsBytes();
    try {
      final Object? decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! List<Object?>) return;
      final List<Map<String, Object?>> entries = decoded
          .whereType<Map<Object?, Object?>>()
          .map((Map<Object?, Object?> item) => item.cast<String, Object?>())
          .toList(growable: false);
      _cookies = entries
          .map(MangaCookie.fromJson)
          .where((MangaCookie cookie) => cookie.isValid)
          .toList(growable: false);
      _passes = entries
          .map(MangaBrowserPass.fromJson)
          .nonNulls
          .toList(growable: false);
    } on FormatException {
      // 坏文件（UTF-8 / JSON 解不开）= 没 cookie；下一次写入会覆盖它。
      _cookies = const <MangaCookie>[];
      _passes = const <MangaBrowserPass>[];
    }
  }

  /// 当前对 [url] 生效（域匹配、未过期、`Secure` 的只给 https）的 cookie。
  ///
  /// `Secure` 判据写在这里一次：出站桥、封面、章节插图都从这里取，正文里一张
  /// `http://同站/...` 的图不该把标了 `Secure` 的登录会话明文带出去。
  List<MangaCookie> cookiesFor(Uri url) {
    final int now = _clock();
    final bool secureChannel = url.scheme == 'https';
    return _cookies
        .where(
          (MangaCookie cookie) =>
              !cookie.isExpiredAt(now) &&
              cookie.matchesHost(url.host) &&
              (secureChannel || !cookie.secure),
        )
        .toList(growable: false);
  }

  /// 属于 [host] 这个**站点**的全部 cookie（不论作用在父域还是子域）。
  ///
  /// 与 [cookiesFor] 的区别是刻意的：[cookiesFor] 回答「这条 cookie 该不该发给
  /// 这个 URL」，由**发请求的一方**判断；而把登录态交给扩展运行时的时候，宿主
  /// 并不知道扩展接下来要打哪些子域（日站的登录域、api 域、viewer 域常常各不
  /// 相同），所以要把整站的条目**连同各自真实的域**一起交出去，由对端的 jar 按
  /// 每个实际请求 URL 去匹配。
  ///
  /// 用 [cookiesFor] 代替会静默丢掉子域条目：作用在 `member.example.jp` 的登录
  /// cookie 对 `https://example.jp` 不生效，于是一条都不会被交出去——表现正是
  /// 「登录了但还是锁着」。
  List<MangaCookie> cookiesForSite(String host) {
    final int now = _clock();
    final String site = MangaCookie.canonicalizeDomain(host);
    return _cookies
        .where(
          (MangaCookie cookie) =>
              !cookie.isExpiredAt(now) &&
              _sameSite(site, cookie.canonicalDomain),
        )
        .toList(growable: false);
  }

  /// 属于 [host] 这个站点的直接放行记录；选取范围与 [cookiesForSite] 相同。
  List<MangaBrowserPass> passesForSite(String host) {
    final String site = MangaCookie.canonicalizeDomain(host);
    return _passes
        .where((MangaBrowserPass pass) => _sameSite(site, pass.host))
        .toList(growable: false);
  }

  static bool _sameSite(String site, String domain) =>
      MangaCookie.hostMatchesDomain(site, domain) ||
      MangaCookie.hostMatchesDomain(domain, site);

  /// `Cookie:` 请求头值；无匹配返回 null。
  String? cookieHeaderFor(Uri url) {
    final List<MangaCookie> matched = cookiesFor(url);
    if (matched.isEmpty) return null;
    return matched
        .map((MangaCookie cookie) => '${cookie.name}=${cookie.value}')
        .join('; ');
  }

  /// 对 [url] 生效的 `cf_clearance`；没有返回 null。解题页拿它当「已被拒的旧放行」。
  MangaCookie? clearanceFor(Uri url) {
    for (final MangaCookie cookie in cookiesFor(url)) {
      if (cookie.isClearance) return cookie;
    }
    return null;
  }

  /// 发给 [url] 的请求该用的 UA；[chosen] 是请求方自己指定的（null = 没指定）。
  /// 返回 null = jar 没有意见，用请求方的默认值。
  ///
  /// 站点只放行过某个浏览器时没得选：带 `cf_clearance` 就用解题那个浏览器的 UA，没有
  /// 放行 cookie、只凭 UA 放行的（[MangaBrowserPass]）同样用它的，换一个就再被拦。
  /// 普通会话 cookie 只在请求方没自己指定时补上登录时的 UA——源可能靠 UA 选移动版 /
  /// 桌面版页面，硬改会让它解析不出内容。
  ///
  /// [sendsJarCookies] = false：请求方自带 `Cookie`、jar 的一条都不发，那么跟着 cookie
  /// 走的 UA 也不掺进去；只凭 UA 的放行不依赖 cookie，照旧。
  String? userAgentFor(Uri url, {String? chosen, bool sendsJarCookies = true}) {
    final List<MangaCookie> sent = sendsJarCookies
        ? cookiesFor(url)
        : const <MangaCookie>[];
    for (final MangaCookie cookie in sent) {
      if (cookie.isClearance && cookie.userAgent != null) {
        return cookie.userAgent;
      }
    }
    final String host = MangaCookie.canonicalizeDomain(url.host);
    for (final MangaBrowserPass pass in _passes) {
      if (pass.host == host) return pass.userAgent;
    }
    if (chosen != null) return chosen;
    for (final MangaCookie cookie in sent) {
      if (cookie.userAgent != null) return cookie.userAgent;
    }
    return null;
  }

  /// 浏览器过了 [challengeUrl] 的站点验证：记下放行身份，并并入它的 cookie。
  ///
  /// 放行身份 = 浏览器的 UA + **可选**的 `cf_clearance`。站点可能只嫌请求方的 UA、对真
  /// 浏览器根本不出挑战，这时没有放行 cookie 可存，能带回来的只有 UA——单记一条
  /// [MangaBrowserPass]，否则重试仍发旧 UA、原样再被拦，永远验证不完。
  ///
  /// 验证页**不是登录快照**：浏览器里那份会话可能是匿名的，也可能比 jar 旧（扩展运行时
  /// 会轮转 token，系统浏览器导入的登录也不一定在这个 WebView 里）。所以只有
  /// Cloudflare 自己的 cookie 以浏览器为准，其余只补 jar 没有的，不覆盖已登录的会话。
  /// 走到验证页说明旧放行已被拒，一律删掉。
  Future<void> recordBrowserVerification(
    Uri challengeUrl, {
    required String userAgent,
    required List<MangaCookie> cookies,
  }) async {
    await ensureLoaded();
    final int now = _clock();
    final String host = MangaCookie.canonicalizeDomain(challengeUrl.host);
    String keyOf(MangaCookie cookie) =>
        '${cookie.name}\n${cookie.canonicalDomain}';

    final Map<String, MangaCookie> merged = <String, MangaCookie>{
      for (final MangaCookie cookie in _cookies)
        if (!cookie.isExpiredAt(now) &&
            !(cookie.isClearance && cookie.matchesHost(host)))
          keyOf(cookie): cookie,
    };
    bool cleared = false;
    for (final MangaCookie cookie in cookies) {
      if (!cookie.isValid ||
          cookie.isExpiredAt(now) ||
          !MangaCookie.hostMatchesDomain(host, cookie.canonicalDomain)) {
        continue;
      }
      final MangaCookie owned = cookie.withUserAgent(userAgent);
      if (owned.isCloudflareManaged) {
        merged[keyOf(owned)] = owned;
        cleared = cleared || owned.isClearance;
      } else {
        merged.putIfAbsent(keyOf(owned), () => owned);
      }
    }
    _cookies = merged.values.toList(growable: false);
    _passes = <MangaBrowserPass>[
      for (final MangaBrowserPass pass in _passes)
        if (pass.host != host) pass,
      if (!cleared) MangaBrowserPass(host: host, userAgent: userAgent),
    ];
    await _persist();
  }

  /// 用浏览器导出的整组 cookie **替换**整个站点（[host] 的父域与子域全算）的
  /// 旧条目，各自的真实域原样保留。
  ///
  /// 连子域一起收：日站的会话 cookie 常常只作用在登录子域上。
  ///
  /// 已有的直接放行（[MangaBrowserPass]）改记成这次登录的浏览器：它也是真浏览器、同样
  /// 进得去，而会话与 UA 是同一份身份，新会话不能配旧浏览器的 UA。
  Future<void> replaceForSite(String host, List<MangaCookie> fresh) async {
    await ensureLoaded();
    final int now = _clock();
    final String site = MangaCookie.canonicalizeDomain(host);
    final List<MangaCookie> incoming = fresh
        .where(
          (MangaCookie cookie) =>
              cookie.isValid &&
              !cookie.isExpiredAt(now) &&
              _sameSite(site, cookie.canonicalDomain),
        )
        .toList(growable: false);
    final String? userAgent = incoming
        .map((MangaCookie cookie) => cookie.userAgent)
        .nonNulls
        .firstOrNull;
    _cookies = <MangaCookie>[
      for (final MangaCookie cookie in _cookies)
        if (!cookie.isExpiredAt(now) &&
            !_sameSite(site, cookie.canonicalDomain))
          cookie,
      ...incoming,
    ];
    if (userAgent != null) {
      _passes = <MangaBrowserPass>[
        for (final MangaBrowserPass pass in _passes)
          _sameSite(site, pass.host)
              ? MangaBrowserPass(host: pass.host, userAgent: userAgent)
              : pass,
      ];
    }
    await _persist();
  }

  /// 合并运行时回传的 `Set-Cookie` 结果：**按 (name, domain) 逐条覆盖**，不动
  /// 其它条目。
  ///
  /// 与 [replaceForSite] 的区别是刻意的、也是必须的：登录页导出的是浏览器的
  /// **完整**站点快照，整站替换才能把失效条目清干净；而运行时回传的只是**这
  /// 一次请求**碰到的增量（会话续期、轮转 token），拿它整站替换会把同站其它
  /// 域的登录 cookie 一起抹掉——那等于每发一次请求就登出一部分。
  ///
  /// `cf_clearance` 一律不收：它只能由浏览器跑完挑战脚本得到，运行时回传的只会是宿主
  /// 注入过的那条。收下来就会让刚被验证页删掉 / 换掉的旧放行，从运行时的缓存（或验证
  /// 期间还没返回的请求）里复活。
  ///
  /// 返回是否真的产生了变化（任一字段，含过期时刻——同值续期也算）：没变就不
  /// 落盘，避免每个请求都写一次文件。
  Future<bool> mergeFromRuntime(List<MangaCookie> incoming) => _mergeByKey(
    incoming
        .where((MangaCookie cookie) => !cookie.isClearance)
        .toList(growable: false),
    expiredDeletes: false,
  );

  /// 合并宿主自己发出的请求收到的 `Set-Cookie`（LNReader 出站桥）：同
  /// [mergeFromRuntime] 按 (name, domain) 逐条覆盖，另外**已过期的条目表示删除**
  /// ——站点用 `Max-Age=0` / 过去的 `Expires` 清掉一条 cookie（登出、换发前先清）
  /// 时，jar 里的同名同域条目必须跟着消失（RFC 6265 §5.3 第 11 步），否则桥会把
  /// 站点已经作废的值继续发回去。
  ///
  /// 调用方负责按 RFC 6265 §5.3 过滤 `Domain=`（只收覆盖请求 host 的）。
  Future<bool> mergeResponseCookies(List<MangaCookie> incoming) =>
      _mergeByKey(incoming, expiredDeletes: true);

  Future<bool> _mergeByKey(
    List<MangaCookie> incoming, {
    required bool expiredDeletes,
  }) async {
    await ensureLoaded();
    final int now = _clock();
    final List<MangaCookie> valid = incoming
        .where((MangaCookie cookie) => cookie.isValid)
        .toList(growable: false);
    if (valid.isEmpty) return false;

    String keyOf(MangaCookie cookie) =>
        '${cookie.name} ${cookie.canonicalDomain}';

    final Map<String, MangaCookie> merged = <String, MangaCookie>{
      for (final MangaCookie cookie in _cookies)
        if (!cookie.isExpiredAt(now)) keyOf(cookie): cookie,
    };
    final Map<String, MangaCookie> before = Map<String, MangaCookie>.from(
      merged,
    );
    for (final MangaCookie cookie in valid) {
      if (!cookie.isExpiredAt(now)) {
        // 运行时不知道 UA：它收到的续期 / 轮转是带着原条目的 UA 请求换来的，身份不变。
        merged[keyOf(cookie)] = cookie.userAgent == null
            ? cookie.withUserAgent(merged[keyOf(cookie)]?.userAgent)
            : cookie;
      } else if (expiredDeletes) {
        merged.remove(keyOf(cookie));
      }
    }
    // 全字段比较：同值续期（只刷新过期时刻）也是变化，必须进内存并落盘。
    final bool changed =
        merged.length != before.length ||
        merged.entries.any(
          (MapEntry<String, MangaCookie> entry) =>
              !(before[entry.key]?.sameAs(entry.value) ?? false),
        );
    if (!changed) return false;
    _cookies = merged.values.toList(growable: false);
    await _persist();
    return true;
  }

  /// 清掉 [host] 所属注册域的条目（登出单个源）；返回是否有变化。
  Future<bool> clearForHost(String host) async {
    await ensureLoaded();
    final List<MangaCookie> kept = _cookies
        .where((MangaCookie cookie) => !cookie.matchesHost(host))
        .toList(growable: false);
    final String canonical = MangaCookie.canonicalizeDomain(host);
    final List<MangaBrowserPass> keptPasses = _passes
        .where((MangaBrowserPass pass) => !_sameSite(canonical, pass.host))
        .toList(growable: false);
    if (kept.length == _cookies.length && keptPasses.length == _passes.length) {
      // 清除动作以落盘为准。并发清除时等先前写入完成；若上次写失败，
      // 本次明确请求仍要把内存里的清除结果写回，不能按内存空了就报成功。
      if (_snapshotPending) await _persist();
      return false;
    }
    _cookies = kept;
    _passes = keptPasses;
    await _persist();
    return true;
  }

  Future<void> clear() async {
    await ensureLoaded();
    _cookies = const <MangaCookie>[];
    _passes = const <MangaBrowserPass>[];
    await _persist();
  }

  /// 上一次落盘；写入按顺序串行。
  Future<void> _lastWrite = Future<void>.value();

  /// 已排队、**还没开始**的那次写入。
  Future<void>? _queuedWrite;

  /// 有改动仍未成功落盘，包括前一次写入失败。
  bool _snapshotPending = false;

  /// 落盘当前快照。**串行**：多个写入并发时（出站桥的并发请求各带一批
  /// `Set-Cookie`）若同时写同一个 `.tmp` 再各自 rename，内容会交错、后到的 rename
  /// 找不到源文件而抛错。前一次写入失败只报给它自己的调用方，不连坐后面的写入。
  ///
  /// **合并写**：写入取的是轮到它开始时的最新 [_cookies]，所以已有一次排队未开始
  /// 的写入时，后来的变化直接搭它的车，不再各排一次——并发请求一批批回 `Set-Cookie`
  /// 时，落盘次数最多「正在写的一次 + 排队的一次」，而不是每个响应一次。
  Future<void> _persist() {
    _snapshotPending = true;
    final Future<void>? queued = _queuedWrite;
    if (queued != null) return queued;
    late final Future<void> next;
    Future<void> write() {
      // 开始写就出队：之后的变化不在本次快照里，必须另排一次。
      if (identical(_queuedWrite, next)) _queuedWrite = null;
      return _writeSnapshot();
    }

    next = _lastWrite.then((void _) => write(), onError: (Object _) => write());
    _queuedWrite = next;
    _lastWrite = next;
    return next;
  }

  Future<void> _writeSnapshot() async {
    final File target = _file ??= await _resolveFile();
    await target.parent.create(recursive: true);
    final File staged = File('${target.path}.tmp');
    await staged.writeAsString(
      jsonEncode(<Map<String, Object?>>[
        for (final MangaCookie cookie in _cookies) cookie.toJson(),
        for (final MangaBrowserPass pass in _passes) pass.toJson(),
      ]),
      flush: true,
    );
    await staged.rename(target.path);
    if (_queuedWrite == null) _snapshotPending = false;
  }
}
