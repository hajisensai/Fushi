import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show FfcDecodedImage, FfcInterpolation, FushiComputeImage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_isbn_backfill.dart';
import 'package:fushi_engine/leaderboard/cover_hash.dart';
import 'package:fushi_engine/leaderboard/leaderboard_client.dart';
import 'package:fushi_engine/leaderboard/leaderboard_device_link.dart';
import 'package:fushi_engine/leaderboard/leaderboard_identity.dart';
import 'package:fushi_engine/leaderboard/leaderboard_models.dart';
import 'package:fushi_engine/leaderboard/leaderboard_sync.dart';
import 'package:fushi_engine/leaderboard/local_shelf.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:http/http.dart' as http;

import 'package:fushi/src/leaderboard/leaderboard_endpoint.dart';
import 'package:fushi/src/leaderboard/leaderboard_store.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/utils/misc/card_screenshot_downsampler.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

export 'package:fushi/src/leaderboard/leaderboard_endpoint.dart';

/// 后台同步的最小间隔。
const Duration kLeaderboardBackgroundSyncInterval = Duration(minutes: 30);

/// 存量 EPUB 的 ISBN 回填重跑间隔（新导入的书导入时就解析了；这是给「导入后才补了
/// OPF」之类的少数情况兜底）。
const Duration kLeaderboardIsbnBackfillInterval = Duration(days: 7);

/// 要打开上传，但本机账户还没同意公开（登录 / 导入恢复码时没勾选）：UI 须先展示公开
/// 清单、用户确认后带 `consent: true` 重试。
class LeaderboardConsentRequired implements Exception {
  const LeaderboardConsentRequired();

  @override
  String toString() => 'LeaderboardConsentRequired';
}

/// 头像边长（正方形 JPEG）。「超级大西瓜」页的最大球直径 192 逻辑像素，还会被
/// 「适应屏幕」放大、可双指再放大，128px 的头像在 1.5x 屏上就明显发糊；384 让
/// 大球在常见缩放下也是原生像素。
const int kLeaderboardAvatarSize = 384;

/// 头像上传字节上限，与服务端 `AVATAR_MAX_BYTES`（services/leaderboard/src/media.js）
/// 一致：超了服务端直接 413。
const int kLeaderboardAvatarMaxBytes = 64 * 1024;

enum LeaderboardStatus {
  /// 本 Profile 没有排行榜账户（默认；此时零网络请求）。
  disabled,

  /// 本机有账户（钥匙在本机文件里）。
  active,
}

/// 一个 Profile 的排行榜账户与书架同步（设计 docs/specs/2026-09-28-leaderboard-accounts.md）。
///
/// 所有依赖都经构造注入（数据库 / 数据目录 / Profile / 出站 HTTP / 时钟 / 图片处理），
/// 生产装配见 [leaderboardServiceProvider]。未开启（[LeaderboardStatus.disabled]）时
/// 除了用户显式发起的「请求验证码 / 注册 / 登录 / 导入恢复码」之外不发任何网络请求。
class LeaderboardService extends ChangeNotifier {
  LeaderboardService({
    required FushiDatabase Function() database,
    required Future<Directory> Function() supportRoot,
    required Future<int> Function() profileId,
    required Future<http.Client> Function() httpClientFactory,
    Uri? defaultBaseUrl,
    int Function()? clockMs,
    Future<Uint8List?> Function(LocalShelfEntry entry)? coverThumb,
    Future<Uint8List> Function(String path)? avatarEncoder,
    Future<LocalShelf> Function(FushiDatabase db, int profileId, DateTime now)?
    shelfBuilder,
    Future<int> Function(FushiDatabase db)? isbnBackfill,
    Duration requestTimeout = kLeaderboardRequestTimeout,
    Duration uploadTimeout = kLeaderboardUploadTimeout,
  }) : _database = database,
       _supportRoot = supportRoot,
       _profileId = profileId,
       _httpClientFactory = httpClientFactory,
       _defaultBaseUrl =
           defaultBaseUrl ?? Uri.parse(kLeaderboardDefaultBaseUrl),
       _clockMs = clockMs ?? _systemClockMs,
       _coverThumb = coverThumb ?? leaderboardCoverThumb,
       _avatarEncoder = avatarEncoder ?? encodeLeaderboardAvatar,
       _injectedShelfBuilder = shelfBuilder,
       _isbnBackfill = isbnBackfill ?? backfillEpubIsbns,
       _requestTimeout = requestTimeout,
       _uploadTimeout = uploadTimeout;

  final FushiDatabase Function() _database;
  final Future<Directory> Function() _supportRoot;
  final Future<int> Function() _profileId;
  final Future<http.Client> Function() _httpClientFactory;
  final Uri _defaultBaseUrl;
  final int Function() _clockMs;

  /// 当前时刻（毫秒）：与同步 / 同意记录同一个可注入时钟，界面按周期取数时用它。
  int nowMs() => _clockMs();
  final Future<Uint8List?> Function(LocalShelfEntry entry) _coverThumb;
  final Future<Uint8List> Function(String path) _avatarEncoder;
  final Future<LocalShelf> Function(
    FushiDatabase db,
    int profileId,
    DateTime now,
  )?
  _injectedShelfBuilder;
  final Future<int> Function(FushiDatabase db) _isbnBackfill;
  final Duration _requestTimeout;
  final Duration _uploadTimeout;

  /// 服务器时钟偏移：本服务建的所有客户端共用，换账户 / 重建客户端不丢校准。
  final LeaderboardServerClock _serverClock = LeaderboardServerClock();

  static int _systemClockMs() => DateTime.now().millisecondsSinceEpoch;

  Future<LocalShelf> _shelfBuilder(
    FushiDatabase db,
    int profileId,
    DateTime now,
  ) {
    final Future<LocalShelf> Function(FushiDatabase, int, DateTime)? injected =
        _injectedShelfBuilder;
    if (injected != null) return injected(db, profileId, now);
    return _defaultShelfBuilder(db, profileId, now);
  }

  /// 同机多个 Profile 共享同一个库：哪个 Profile 都没有学习记录的作品只让同机代表
  /// Profile 计入作品读者数（BUG-2870）。
  Future<LocalShelf> _defaultShelfBuilder(
    FushiDatabase db,
    int profileId,
    DateTime now,
  ) async {
    final LeaderboardLocalAccount account = _requireAccount();
    final Directory root = await _supportRoot();
    return buildAccountShelf(
      db,
      profileId: profileId,
      account: account,
      defaultBaseUrl: _defaultBaseUrl,
      now: now,
      readProfile: (int id) =>
          LeaderboardStore(supportRoot: root, profileId: id).read(),
    );
  }

  Future<void>? _loading;
  Future<void>? _syncing;
  Future<void> _writes = Future<void>.value();
  int? _resolvedProfileId;
  int? _lastBackgroundAttemptAt;
  int? _droppedForShelfLimit;
  bool _uploadAccepted = false;
  LeaderboardStore? _store;
  LeaderboardLocalAccount? _account;
  LeaderboardClient? _client;
  LeaderboardSelf? _self;

  /// [_self] 是本进程从服务端取到的（而不只是冷启动时读的本机缓存）。
  bool _selfFresh = false;
  bool _accountGone = false;
  bool _disposed = false;

  LeaderboardStatus get status =>
      _account == null ? LeaderboardStatus.disabled : LeaderboardStatus.active;

  /// 最近一次拿到的自己：本进程联网取过就是服务端的最新值；还没取过时是 [load] 从本机
  /// 缓存读出的上一次的值（冷启动首页头像不必等网络，反馈 hDfesbQvxB）；都没有为 null。
  /// 要最新值看 [selfFresh]，不是就调 [refreshSelf]。
  LeaderboardSelf? get self => _self;

  /// [self] 是本进程从服务端取到的（false = 还是缓存或没有）。
  bool get selfFresh => _selfFresh;

  /// 已开启时的签名客户端（UI 读榜 / 好友等直接用）；未开启为 null。
  LeaderboardClient? get client => _client;

  /// 反馈用的客户端：已开启排行榜账户时是签名客户端（提交可关联账户、开发者可处理
  /// 反馈），否则是匿名客户端（反馈本身不要求账户）。两者连同一个服务。
  LeaderboardClient feedbackClient() => _client ?? _anonymousClient();

  /// 本机账户（上传开关 / 上次同步时刻等）；未开启为 null。
  LeaderboardLocalAccount? get account => _account;

  /// 自己的公开主页（服务端只读网页 `/u/<id>`，匿名可看，可见性由服务端按账户设置裁）；
  /// 未开启为 null。
  Uri? get publicProfileUrl {
    final LeaderboardClient? client = _client;
    final LeaderboardLocalAccount? account = _account;
    if (client == null || account == null) return null;
    return LeaderboardClient.shareUserUrl(client.baseUrl, account.accountId);
  }

  /// 书架上一部本地作品（[LocalShelfKey]）在排行榜上的公开作品页 `/w/<id>`：按上次成功
  /// 同步时服务端落到的 workId 反查，没开启 / 还没同步上去为 null。
  Uri? publicWorkUrl(String localKey) {
    final LeaderboardClient? client = _client;
    final String? workId = _account?.syncState.entries[localKey]?.workId;
    if (client == null || workId == null || workId.isEmpty) return null;
    return LeaderboardClient.shareWorkUrl(client.baseUrl, workId);
  }

  /// 已解析到的本实例所属 Profile id；[load] 还没解析完前为 null。
  int? get resolvedProfileId => _resolvedProfileId;

  /// 最近一次同步因服务端书架上限（8000 部）而没有上传的本地作品数；本进程还没同步过
  /// 为 null，0 = 没有丢弃。UI 在 > 0 时提示。
  int? get droppedForShelfLimit => _droppedForShelfLimit;

  /// 本机账户因服务端 401 `unknown_account`（账户已在其它设备删除，或本设备已被解绑）
  /// 被自动退出。UI 在未开启页显示原因；再次注册 / 登录 / 导入后清掉。
  bool get accountGoneNotice => _accountGone;

  /// 读取本 Profile 的账户文件（幂等；其余方法会先等它）。失败（如数据目录还没就绪）
  /// 不缓存，下次调用重试。
  Future<void> load() =>
      _loading ??= _load().catchError((Object e, StackTrace st) {
        _loading = null;
        Error.throwWithStackTrace(e, st);
      });

  Future<void> _load() async {
    final int profileId = await _profileId();
    final LeaderboardStore store = LeaderboardStore(
      supportRoot: await _supportRoot(),
      profileId: profileId,
    );
    _resolvedProfileId = profileId;
    _store = store;
    final LeaderboardLocalAccount? account = await store.read();
    if (account == null) return;
    try {
      _activate(
        account,
        LeaderboardIdentity.fromRecoveryCode(account.recoveryCode),
      );
    } on FormatException catch (_, st) {
      ErrorLogService.instance.log(
        'LeaderboardService.load',
        'stored recovery code is invalid; treated as not enabled',
        st,
      );
    }
    // 冷启动先用上次缓存的自己（昵称 / 头像），联网刷新回来再覆盖。期间若已有新鲜值
    // （load 与登录 / refreshSelf 交错）不拿旧缓存盖它。
    if (_account != null && _self == null) {
      _self = await store.readSelf(accountId: account.accountId);
    }
    _notify();
  }

  // ---- 开启 / 登录 ----

  /// 请求邮箱验证码。[forLogin] = 换设备登录（否则注册）；[lang] = `zh` | `en` | `ja`。
  /// 邮箱形状不对抛 [ArgumentError]（UI 可先用 [isPlausibleLeaderboardEmail] 提示）。
  Future<void> requestEmailCode(
    String email, {
    required bool forLogin,
    String? lang,
  }) async {
    await load();
    await _anonymousClient().requestEmailCode(
      email: email,
      purpose: forLogin ? 'login' : 'register',
      lang: lang,
    );
  }

  /// 首次开启：生成本机钥匙 → 邮箱验证码注册 → 存盘。注册账户与公开上传是两件事
  /// （服务端注册不要求同意）：[consent] = 用户在注册页勾选了同意公开；没勾选时本机
  /// 上传默认关闭、不记同意时刻，之后在账户页打开上传时再确认（同 [loginWithEmail]）。
  Future<void> enable({
    required String nickname,
    required String email,
    required String code,
    bool consent = true,
  }) async {
    await load();
    final LeaderboardIdentity identity = LeaderboardIdentity.generate();
    final LeaderboardSelf self = await _clientFor(
      identity,
    ).register(nickname: nickname, email: email, code: code);
    await _adopt(identity, self, consent: consent);
  }

  /// 换设备：生成本机新钥匙 → 邮箱验证码登录（服务端把这把钥匙绑到已有账户）→ 存盘。
  /// 同步状态清空，下次同步 reset 全量对账。[consent] = 用户在登录页勾选了同意公开；
  /// 没勾选时本机上传默认关闭（`uploadEnabled=false`、不记同意时刻），之后在账户页打开
  /// 上传时再确认。
  Future<void> loginWithEmail({
    required String email,
    required String code,
    required bool consent,
  }) async {
    await load();
    final LeaderboardIdentity identity = LeaderboardIdentity.generate();
    final LeaderboardSelf self = await _clientFor(
      identity,
    ).login(email: email, code: code);
    await _adopt(identity, self, consent: consent);
  }

  /// 备用的换设备方式：导入恢复码。先经 `me()` 确认账户在服务端存在再存盘；同步状态
  /// 清空以触发对账。恢复码格式错抛 [FormatException]。[consent] 同 [loginWithEmail]。
  Future<void> importRecoveryCode(String code, {required bool consent}) async {
    await load();
    final LeaderboardIdentity identity = LeaderboardIdentity.fromRecoveryCode(
      code,
    );
    final LeaderboardSelf self = await _clientFor(identity).me();
    await _adopt(identity, self, consent: consent);
  }

  /// 导出本机恢复码（含私钥）。未开启抛 [StateError]。
  String exportRecoveryCode() => _requireAccount().recoveryCode;

  // ---- 跟随已配对设备自动登录（设计见 interconnect_leaderboard_link.dart 文件头） ----

  /// 本机可以跟随已配对设备自动登录：没有账户，且这个 Profile 在本机**从没**登录过
  /// （主动退出过就不再自动登回去，见 [LeaderboardStore.signedInMarker]）。
  Future<bool> canFollowPairedLogin() async {
    await load();
    if (_account != null) return false;
    return !await _requireStore().hasSignedInBefore();
  }

  /// 新设备侧：生成本机钥匙 → 只把公钥 + 持有证明交给 [link]（经已认证的互联通道送到
  /// 已登录的对端，由对端代绑）→ 用对端转回的服务端应答存盘。私钥 / 恢复码从不离开
  /// 本机。不再向服务端二次确认：对端已经绑定成功，这时再因网络问题丢弃钥匙只会在账户
  /// 上留下一台永远用不上的设备（占 10 台名额）；万一对端所述不实，本机第一次签名请求就会
  /// 收到 401 `unknown_account` 自动退出，且之后不再自动登录。没有公开同意（这条路没有任何界面，不能替用户勾选），所以与
  /// 「邮箱登录没勾同意」一样：本机上传默认关闭，之后在账户页打开时再确认。
  ///
  /// 本机已有账户（并发登录过）时返回 null、不调 [link]。
  Future<LeaderboardSelf?> adoptFromPairedDevice(
    Future<({Map<String, dynamic> account, String? serverUrl})> Function(
      LeaderboardDeviceLinkRequest request,
    )
    link,
  ) async {
    await load();
    if (_account != null) return null;
    final LeaderboardIdentity identity = LeaderboardIdentity.generate();
    final LeaderboardDeviceLinkRequest request =
        LeaderboardDeviceLinkRequest.sign(
          identity,
          _serverClock.serverNow(_clockMs()),
        );
    final ({Map<String, dynamic> account, String? serverUrl}) linked =
        await link(request);
    // 配对设备回的账户 JSON 是不可信数据：形状不对按 FormatException 交给调用方（不以 TypeError
    // 冲出只接 Exception 的边界）。
    final LeaderboardSelf self =
        parseUntrusted<Map<String, dynamic>, LeaderboardSelf>(
          'paired device account',
          linked.account,
          LeaderboardSelf.fromJson,
        );
    if (self.account.id.isEmpty) {
      throw const FormatException('paired device returned no account id');
    }
    final String? serverUrl = linked.serverUrl;
    if (serverUrl != null && !_acceptablePairedServerUrl(serverUrl)) {
      throw const FormatException('paired device returned a bad server url');
    }
    if (_account != null) return null;
    await _adopt(identity, self, consent: false, serverUrl: serverUrl);
    return self;
  }

  /// 已配对 host 交来的账户服务地址能不能落进本机账户：只认 HTTPS（带主机名），或与本机
  /// 已配置的默认服务地址完全一致（自建 / 开发环境的 http 地址要先在本机配好）。之后本机
  /// 每个签名请求都发往这个地址——明文或乱填的地址会把账户请求交给不该收的人。
  bool _acceptablePairedServerUrl(String serverUrl) {
    final Uri? uri = Uri.tryParse(serverUrl);
    if (uri == null) return false;
    if (uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty) {
      return true;
    }
    return uri == _defaultBaseUrl;
  }

  /// 已登录设备侧：代已配对的新设备把 [request] 里的钥匙挂到本账户。本机没有账户返回
  /// null；服务端错误原样抛 [LeaderboardApiException]，网络异常原样透出。
  Future<({LeaderboardSelf self, String? serverUrl})?> linkPairedDevice(
    LeaderboardDeviceLinkRequest request,
  ) async {
    await load();
    final LeaderboardClient? client = _client;
    final LeaderboardLocalAccount? account = _account;
    if (client == null || account == null) return null;
    final LeaderboardSelf self = await client.linkDevice(request);
    return (self: self, serverUrl: account.serverUrl);
  }

  Future<void> _adopt(
    LeaderboardIdentity identity,
    LeaderboardSelf self, {
    required bool consent,
    String? serverUrl,
  }) async {
    final LeaderboardLocalAccount account = LeaderboardLocalAccount(
      recoveryCode: identity.toRecoveryCode(),
      accountId: self.account.id,
      consentAt: consent ? _clockMs() : null,
      uploadEnabled: consent,
      serverUrl: serverUrl ?? _account?.serverUrl,
    );
    final LeaderboardStore store = _requireStore();
    await _serialWrite(() async {
      if (_disposed) return;
      await store.write(account);
      await store.markSignedIn();
      _activate(account, identity);
      _self = self;
      _selfFresh = true;
      _resetSessionState();
      await _writeSelfCache(store, self);
      _notify();
    });
  }

  /// 换号 / 退出时清掉只属于上一个账户的进程内状态（含后台同步节流：新账户不该被旧
  /// 账户的失败尝试挡 30 分钟）。
  void _resetSessionState() {
    _uploadAccepted = false;
    _droppedForShelfLimit = null;
    _lastBackgroundAttemptAt = null;
    _accountGone = false;
  }

  // ---- 资料 ----

  Future<LeaderboardSelf> refreshSelf() async {
    await load();
    final LeaderboardClient client = _requireClient();
    final LeaderboardSelf self = await client.me();
    await _adoptFreshSelf(client, self);
    return self;
  }

  /// [visibility] = `public` | `friends`；null 字段不改。
  Future<void> updateProfile({String? nickname, String? visibility}) async {
    await load();
    final LeaderboardClient client = _requireClient();
    await _adoptFreshSelf(
      client,
      await client.updateProfile(nickname: nickname, visibility: visibility),
    );
  }

  /// 把本地图片裁成 128px 正方形 JPEG（后台 isolate）后上传为头像。
  Future<void> setAvatarFromFile(String path) async {
    await load();
    final LeaderboardClient client = _requireClient();
    await client.setAvatar(await _avatarEncoder(path));
    await _adoptFreshSelf(client, await client.me());
  }

  /// 服务端刚回的自己：记进内存、写本机缓存、通知。在写队列里做，且只认发请求时的
  /// 那个客户端仍是当前客户端——请求在飞时退出 / 换号，旧账户的资料不落到新状态上，
  /// 也不在退出后重新写出缓存文件。
  Future<void> _adoptFreshSelf(
    LeaderboardClient client,
    LeaderboardSelf self,
  ) => _serialWrite(() async {
    if (_disposed || !identical(client, _client)) return;
    _self = self;
    _selfFresh = true;
    await _writeSelfCache(_requireStore(), self);
    _notify();
  });

  /// 写资料缓存失败只影响下次冷启动能不能先画头像，不影响本次结果：记日志、不抛。
  Future<void> _writeSelfCache(
    LeaderboardStore store,
    LeaderboardSelf self,
  ) async {
    try {
      await store.writeSelf(self);
    } catch (e, st) {
      ErrorLogService.instance.log('LeaderboardService.selfCache', e, st);
    }
  }

  /// 本机账户是否已同意公开（未开启为 false）。
  bool get hasConsent => _account?.consentAt != null;

  /// 开关本机上传。打开时本机账户必须已同意公开，或本次带 [consent]（UI 刚展示过公开
  /// 清单并确认），否则抛 [LeaderboardConsentRequired]。打开后立即在后台跑一次同步
  /// （不等它；失败只记日志，后台节流照常兜底）。
  Future<void> setUploadEnabled(bool enabled, {bool consent = false}) async {
    await load();
    final LeaderboardLocalAccount account = _requireAccount();
    if (enabled) _requireConsent(account, consent);
    await _update(
      (LeaderboardLocalAccount a) => a.copyWith(
        uploadEnabled: enabled,
        consentAt: enabled && a.consentAt == null ? _clockMs() : null,
      ),
    );
    if (!enabled) return;
    _lastBackgroundAttemptAt = null;
    unawaited(
      syncNow().catchError((Object e, StackTrace st) {
        if (e is! LeaderboardUploadOwnedElsewhere) {
          ErrorLogService.instance.log(
            'LeaderboardService.syncOnEnable',
            e,
            st,
          );
        }
      }),
    );
  }

  void _requireConsent(LeaderboardLocalAccount account, bool consent) {
    if (account.consentAt == null && !consent) {
      throw const LeaderboardConsentRequired();
    }
  }

  // ---- 同步 ----

  /// 立即同步本机书架（上传关闭时什么都不做）。同一时刻只跑一次，并发调用共享结果。
  /// 失败时已推进的同步状态照样落盘，再把错误抛给调用方。上传设备是另一台时记下
  /// [LeaderboardLocalAccount.uploadBlockedByOtherDevice] 并抛
  /// [LeaderboardUploadOwnedElsewhere]（UI 据此提示「由本设备接管」）。
  Future<void> syncNow() async {
    await load();
    final Future<void>? inFlight = _syncing;
    if (inFlight != null) return inFlight;
    return _runExclusive(() => _sync(claim: false));
  }

  /// 本机的私密范围刚变大（来源库打开隐私开关）：已上报过、现在变私密的作品要从
  /// 服务端撤下。书架里不再有它们，书架同步把「本地已消失」的作品 remove 掉，所以
  /// 这里只需立即跑一次同步——排在在途同步**之后**新跑一轮（在途那轮的书架是开关
  /// 之前建的，搭它的便车撤不下）。
  ///
  /// 返回 true = 已同步撤下；false = 不需要（没开排行榜 / 上传关着 → 本来就不上传；
  /// 本机被另一台上传设备挡住 → 本机书架本来就没在上传）。同步失败照常抛给调用方
  /// （UI 须明说没撤下；后台同步节流照常兜底重试）。
  Future<bool> syncAfterPrivacyChange() async {
    await load();
    final LeaderboardLocalAccount? account = _account;
    if (account == null ||
        !account.uploadEnabled ||
        account.uploadBlockedByOtherDevice) {
      return false;
    }
    await _runExclusive(() => _sync(claim: false));
    return true;
  }

  /// 由本设备接管本账户的书架上传：清空本机同步状态、清掉「被另一台挡住」标记 →
  /// reset + claim 全量同步。接管即表示要从本机上传，上传开关一并打开。标记在开始时就
  /// 清：接管中途失败（如 429）也不能让后台同步永久停下，下一轮会从断点续传。同意语义
  /// 同 [setUploadEnabled]（[consent]）。
  Future<void> claimUploadDevice({bool consent = false}) async {
    await load();
    _requireConsent(_requireAccount(), consent);
    return _runExclusive(() async {
      await _update(
        (LeaderboardLocalAccount a) => a.copyWith(
          consentAt: a.consentAt ?? _clockMs(),
          uploadEnabled: true,
          syncState: LeaderboardSyncState.empty,
          uploadBlockedByOtherDevice: false,
        ),
      );
      await _sync(claim: true);
    });
  }

  /// 本机是否为本账户的上传设备：同步被拒记过为 false；本进程里上传成功过为 true；
  /// 否则取最近一次 `me()` 的 `uploadDevice`；未知（没联网过 / 旧服务端）为 null。
  bool? get isUploadDevice {
    if (_account == null) return null;
    if (_account!.uploadBlockedByOtherDevice) return false;
    if (_uploadAccepted) return true;
    return _self?.uploadDevice;
  }

  Future<void> _runExclusive(Future<void> Function() job) async {
    // 已有同步在跑：等它结束再跑自己的（claim 不能搭普通同步的便车）。
    while (_syncing != null) {
      try {
        await _syncing;
      } on Object {
        // 前一次同步的失败已由它自己的调用方处理；这里只是排队。
      }
    }
    final Future<void> run = job();
    _syncing = run;
    try {
      await run;
    } finally {
      if (identical(_syncing, run)) _syncing = null;
    }
  }

  /// 一次同步。开始时记下账户（客户端）与账户文件（Profile）的身份，收尾写回前逐一
  /// 比对：同步期间退出 / 换号 / 本实例因切 Profile 被废弃时丢弃结果，绝不把旧账户的
  /// 进度写进新账户或新实例的文件。
  Future<void> _sync({required bool claim}) async {
    final LeaderboardLocalAccount account = _requireAccount();
    if (!account.uploadEnabled) return;
    final LeaderboardClient client = _requireClient();
    final LeaderboardStore store = _requireStore();
    bool sameOwner() =>
        !_disposed && identical(_client, client) && identical(_store, store);
    final LocalShelf shelf = await _shelfBuilder(
      _database(),
      _resolvedProfileId ?? await _profileId(),
      DateTime.fromMillisecondsSinceEpoch(client.serverNowMs()),
    );
    if (!sameOwner() || _account?.uploadEnabled != true) return;
    try {
      final ShelfSyncOutcome out = await syncShelf(
        client,
        shelf,
        account.syncState,
        claim: claim,
        coverThumb: _coverThumb,
        coverHash: leaderboardCoverHash,
      );
      if (!sameOwner()) return;
      final Object? coverError = out.coverError;
      if (coverError != null) {
        // 封面投票失败不算同步失败：没投成的下次同步再投。
        ErrorLogService.instance.log(
          'LeaderboardService.coverUpload',
          coverError,
          out.coverStackTrace,
        );
      }
      _droppedForShelfLimit = out.droppedForShelfLimit;
      _uploadAccepted = true;
      await _update(
        (LeaderboardLocalAccount a) => a.copyWith(
          syncState: out.state,
          lastSyncAt: _clockMs(),
          uploadBlockedByOtherDevice: false,
        ),
        stillValid: sameOwner,
      );
    } on LeaderboardUploadOwnedElsewhere {
      if (sameOwner()) {
        _uploadAccepted = false;
        await _update(
          (LeaderboardLocalAccount a) =>
              a.copyWith(uploadBlockedByOtherDevice: true),
          stillValid: sameOwner,
        );
      }
      rethrow;
    } on LeaderboardSyncException catch (e) {
      if (sameOwner()) {
        _droppedForShelfLimit = e.droppedForShelfLimit;
        // 有批次被接受 = 本机就是上传设备：旧的「被另一台挡住」标记作废。
        if (e.anyBatchAccepted) _uploadAccepted = true;
        await _update(
          (LeaderboardLocalAccount a) => a.copyWith(
            syncState: e.partialState,
            uploadBlockedByOtherDevice: e.anyBatchAccepted ? false : null,
          ),
          stillValid: sameOwner,
        );
      }
      Error.throwWithStackTrace(e.error, e.stackTrace);
    }
  }

  /// 启动 / 空闲时的后台同步（首页周期定时器每分钟探一次）：已开启、上传开着、本机没被
  /// 另一台上传设备挡住、距上次成功同步与上次后台尝试都 ≥ 30 分钟才跑——失败的尝试同样
  /// 计入节流，429 / 断网时不会每分钟重打服务端；距上次 ≥ 7 天时先回填存量 EPUB 的
  /// ISBN（只读 OPF；失败只记日志，不挡同步）。上传设备是另一台时静默停止（状态记在
  /// 账户文件里供 UI 显示），不抛；账户在服务端已不存在（401 `unknown_account`）时本机
  /// 已自动退出，同样不抛。未开启时零网络。
  Future<void> maybeSyncInBackground() async {
    await load();
    final LeaderboardLocalAccount? account = _account;
    if (account == null ||
        !account.uploadEnabled ||
        account.uploadBlockedByOtherDevice) {
      return;
    }
    final int now = _clockMs();
    final int interval = kLeaderboardBackgroundSyncInterval.inMilliseconds;
    for (final int? last in <int?>[
      account.lastSyncAt,
      _lastBackgroundAttemptAt,
    ]) {
      if (last != null && now - last < interval) return;
    }
    _lastBackgroundAttemptAt = now;
    await _maybeBackfillIsbns(account, now);
    try {
      await syncNow();
    } on LeaderboardUploadOwnedElsewhere {
      // 已记进账户状态；后台路径不打扰用户。
    } on LeaderboardApiException catch (e) {
      // 账户已失效：客户端回调里已退出本机账户（下一轮直接 no-op）。
      if (e.code != kLeaderboardAccountGoneCode) rethrow;
    }
  }

  /// 距上次回填 ≥ [kLeaderboardIsbnBackfillInterval] 才跑。成败都记下时刻：回填是本地
  /// 全库扫 OPF，坏掉的书不该让它每 30 分钟重扫一遍；异常只记日志。
  Future<void> _maybeBackfillIsbns(
    LeaderboardLocalAccount account,
    int now,
  ) async {
    final int? last = account.isbnBackfilledAt;
    if (last != null &&
        now - last < kLeaderboardIsbnBackfillInterval.inMilliseconds) {
      return;
    }
    try {
      await _isbnBackfill(_database());
    } catch (e, st) {
      ErrorLogService.instance.log('LeaderboardService.isbnBackfill', e, st);
    }
    await _update(
      (LeaderboardLocalAccount a) => a.copyWith(isbnBackfilledAt: _clockMs()),
    );
  }

  // ---- 退出 / 删除 ----

  /// 删除服务端账户（全部数据）；成功后删本机文件。
  Future<void> deleteAccount() async {
    await load();
    await _requireClient().deleteAccount();
    await signOutLocally();
  }

  /// 只删本机账户文件（服务端账户保留，可用邮箱或恢复码重新登录）。
  Future<void> signOutLocally() async {
    await load();
    await _clearLocal();
  }

  /// 删本机账户文件并清内存状态。**同步地**把写入排进队列（不先 await 别的），所以
  /// 从客户端回调里调用时，它排在触发它的那次同步的任何收尾写入之前。
  Future<void> _clearLocal({bool accountGone = false}) {
    final LeaderboardStore store = _requireStore();
    return _serialWrite(() async {
      // 退出（含账户在别处被删 / 本机被解绑）后不再跟随已配对设备自动登回去。
      await store.markSignedIn();
      await store.delete();
      _account = null;
      _client = null;
      _self = null;
      _selfFresh = false;
      _resetSessionState();
      _accountGone = accountGone;
      _notify();
    });
  }

  /// 客户端收到 401 `unknown_account`：只有发请求的仍是**当前**客户端才退出本机账户
  /// （导入恢复码时的临时客户端、已被换掉的旧客户端都不牵连当前账户）。返回的 Future
  /// 由客户端等完再把异常抛给调用方：任何路径（同步 / UI 读榜 / 好友）一接到异常，本机
  /// 退出已经落定（BUG-2801：曾是 fire-and-forget，读榜调用方看到的状态取决于落盘快慢）。
  Future<void> _onAccountGone(LeaderboardClient client) async {
    if (_disposed || !identical(client, _client)) return;
    try {
      await _clearLocal(accountGone: true);
    } catch (e, st) {
      ErrorLogService.instance.log('LeaderboardService.accountGone', e, st);
    }
  }

  // ---- 内部 ----

  void _activate(LeaderboardLocalAccount account, LeaderboardIdentity id) {
    _account = account;
    _client = _clientFor(id);
  }

  Uri get _baseUrl {
    final String? override = _account?.serverUrl;
    return override == null ? _defaultBaseUrl : Uri.parse(override);
  }

  LeaderboardClient _clientFor(LeaderboardIdentity identity) {
    late final LeaderboardClient client;
    client = LeaderboardClient(
      baseUrl: _baseUrl,
      httpClientFactory: _httpClientFactory,
      identity: identity,
      clockMs: _clockMs,
      serverClock: _serverClock,
      requestTimeout: _requestTimeout,
      uploadTimeout: _uploadTimeout,
      onAccountGone: (LeaderboardApiException _) => _onAccountGone(client),
    );
    return client;
  }

  LeaderboardClient _anonymousClient() => LeaderboardClient(
    baseUrl: _baseUrl,
    httpClientFactory: _httpClientFactory,
    clockMs: _clockMs,
    serverClock: _serverClock,
    requestTimeout: _requestTimeout,
    uploadTimeout: _uploadTimeout,
  );

  /// 账户文件的写 / 删一律排队串行：「检查仍有效 → 写」在队列里原子地完成，退出 / 换号
  /// 与同步收尾交错时，不会出现旧账户的写落在新账户之后。
  Future<void> _serialWrite(Future<void> Function() job) {
    final Future<void> next = _writes.then((_) => job());
    _writes = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// 在写队列里读当前账户 → [update] → 落盘。未开启、实例已废弃、或 [stillValid] 判
  /// 失效（同步期间换号 / 退出）时什么都不写。
  Future<void> _update(
    LeaderboardLocalAccount Function(LeaderboardLocalAccount current) update, {
    bool Function()? stillValid,
  }) => _serialWrite(() async {
    final LeaderboardLocalAccount? current = _account;
    if (_disposed || current == null) return;
    if (stillValid != null && !stillValid()) return;
    final LeaderboardLocalAccount next = update(current);
    await _requireStore().write(next);
    _account = next;
    _notify();
  });

  LeaderboardStore _requireStore() {
    final LeaderboardStore? s = _store;
    if (s == null) throw StateError('leaderboard store not loaded');
    return s;
  }

  LeaderboardLocalAccount _requireAccount() {
    final LeaderboardLocalAccount? a = _account;
    if (a == null) throw StateError('leaderboard is not enabled');
    return a;
  }

  LeaderboardClient _requireClient() {
    final LeaderboardClient? c = _client;
    if (c == null) throw StateError('leaderboard is not enabled');
    return c;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 本地封面 → ≤300px JPEG 缩略图（后台 isolate）。没有本地封面 / 文件不在 / 解不开
/// 返回 null（跳过补传）。
Future<Uint8List?> leaderboardCoverThumb(LocalShelfEntry entry) async {
  final String? path = entry.localCoverPath;
  if (path == null) return null;
  final File file = File(path);
  if (!await file.exists()) return null;
  final Uint8List thumb = await downsampleCardScreenshotAsync(
    await file.readAsBytes(),
    maxLongEdge: 300,
    quality: 80,
    encoding: CardScreenshotEncoding.jpeg,
  );
  // 解不开时降采样原样返回入参：那不是我们能保证格式的 JPEG，不传。
  return cardScreenshotEncodingOf(thumb) == CardScreenshotEncoding.jpeg
      ? thumb
      : null;
}

/// 缩略图的 dHash（封面投票按它归并相近的图），解码在后台 isolate。
Future<String?> leaderboardCoverHash(Uint8List thumb) =>
    runIsolateWithRoots<String?>(() => coverDHash(thumb));

/// 读图 → 居中裁成 [kLeaderboardAvatarSize] 正方形 → JPEG，解码 / 编码在后台
/// isolate。不是可解码图片抛 [FormatException]。
Future<Uint8List> encodeLeaderboardAvatar(String path) async {
  final Uint8List bytes = await File(path).readAsBytes();
  return runIsolateWithRoots<Uint8List>(
    () => encodeLeaderboardAvatarBytes(bytes),
  );
}

/// [encodeLeaderboardAvatar] 的同步内核（纯函数，可单测）。
Uint8List encodeLeaderboardAvatarBytes(Uint8List bytes) {
  if (bytes.isEmpty) throw const FormatException('not a decodable image');
  final FushiComputeImage ops = FushiComputeImage.instance;
  FfcDecodedImage? decoded;
  try {
    decoded = ops.decode(bytes);
  } on NativeLibraryUnavailableError {
    rethrow;
  } on Object {
    // 损坏 / 过短字节统一归为「不是可解码图片」。
    decoded = null;
  }
  if (decoded == null) throw const FormatException('not a decodable image');
  // 居中裁正方形，先保边长、逐级降质量；仍超 [kLeaderboardAvatarMaxBytes]（极高噪点图）
  // 再缩边长。最后一档 128px / 质量 60 远低于上限，循环必有结果。
  final int cropSize = decoded.width < decoded.height
      ? decoded.width
      : decoded.height;
  final int cropX = (decoded.width - cropSize) ~/ 2;
  final int cropY = (decoded.height - cropSize) ~/ 2;
  Uint8List? out;
  for (final int size in <int>[kLeaderboardAvatarSize, 256, 128]) {
    final Uint8List squared = ops.resize(
      decoded.pixels,
      stride: decoded.width * decoded.channels,
      channels: decoded.channels,
      cropX: cropX,
      cropY: cropY,
      cropWidth: cropSize,
      cropHeight: cropSize,
      dstWidth: size,
      dstHeight: size,
      interpolation: cropSize >= size
          ? FfcInterpolation.average
          : FfcInterpolation.linear,
    );
    final Uint8List rgba = decoded.channels == 4
        ? squared
        : ops.toRgba8(squared, decoded.channels, size, size);
    for (final int quality in <int>[85, 75, 60]) {
      out = ops.rgbaFitJpeg(
        rgba,
        width: size,
        height: size,
        dstWidth: size,
        dstHeight: size,
        quality: quality,
      );
      if (out.length <= kLeaderboardAvatarMaxBytes) return out;
    }
  }
  return out!;
}

/// 「本机私密范围刚变大，立即从排行榜撤下」的入口（来源库隐私开关用）：返回
/// [LeaderboardService.syncAfterPrivacyChange] 的结果。
///
/// 只是一层**惰性**转发：读这个 provider 不会构造 [LeaderboardService]（它要
/// Profile / 平台服务那一整条依赖链），只有真的调用返回的函数时才解析**当时**的
/// 当前 Profile 服务。来源库页面只需要这一个回调，不该为了它在打开页面时就硬依赖
/// 排行榜服务。
final Provider<Future<bool> Function()> leaderboardPrivacyWithdrawProvider =
    Provider<Future<bool> Function()>(
      (ref) =>
          () => ref.read(leaderboardServiceProvider).syncAfterPrivacyChange(),
    );

/// 当前 Profile 的排行榜服务。只在真正切到另一个 Profile 时重建（旧实例随之
/// dispose），换到新 Profile 的账户文件；冷启动期间 [ProfileViewModel] 从初值 -1
/// 装载到真实激活 id（或仅重建视图模型但激活 id 未变）时沿用当前实例，避免把已就绪的
/// 账户身份短暂置空。
final ChangeNotifierProvider<LeaderboardService>
leaderboardServiceProvider = ChangeNotifierProvider<LeaderboardService>((ref) {
  final int initialActive = ref.read(profileViewModelProvider).activeProfileId;
  int? trackedProfileId = initialActive > 0 ? initialActive : null;
  final AppModel app = ref.read(appProvider);
  final LeaderboardService service = LeaderboardService(
    database: () => app.database,
    supportRoot: () async => app.databaseDirectory,
    profileId: () async {
      final int? known = trackedProfileId;
      if (known != null) return known;
      final int resolved = await app.database.resolveActiveProfileId();
      return trackedProfileId ?? resolved;
    },
    // 出站必须经全应用代理装配。
    httpClientFactory: () async => createAppHttpIoClient(),
  );
  bool disposed = false;
  ref.onDispose(() => disposed = true);
  ref.listen<int>(
    profileViewModelProvider.select((ProfileUiState s) => s.activeProfileId),
    (int? previous, int next) {
      if (next <= 0) return;
      final int? current = service.resolvedProfileId ?? trackedProfileId;
      trackedProfileId = next;
      if (current != null && current != next) {
        ref.invalidateSelf();
      }
    },
  );
  unawaited(
    service
        .load()
        .then((_) {
          if (disposed) return;
          final int? resolved = service.resolvedProfileId;
          final int? target = trackedProfileId;
          if (resolved != null && target != null && resolved != target) {
            ref.invalidateSelf();
          }
        })
        .catchError((Object e, StackTrace st) {
          ErrorLogService.instance.log('LeaderboardService.load', e, st);
        }),
  );
  return service;
});
