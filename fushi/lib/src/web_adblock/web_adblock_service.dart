import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/web_adblock/web_adblock_capability.dart';
import 'package:fushi/src/web_adblock/web_adblock_wiring.dart';
import 'package:fushi/src/web_adblock/web_content_rule_list.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_web_core/fushi_web_core.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// app 侧的广告拦截服务：Rust 胖核心（`AdblockCore`，状态全在 Rust 并落盘）的薄壳。
///
/// 这里只做三件事：
/// - 按 Rust 给的清单联网取过滤列表的**原始字节**（走 `createAppHttpClient` 的全局代理），交回
///   Rust；慢的编译在后台 isolate；
/// - 把 Rust 的状态快照（[snapshot]）转成 [ChangeNotifier] 通知给设置页——这是 Rust 快照的
///   最新一份，不是另存的镜像状态；
/// - 实现 [WebAdblockPolicy]，把 WebView 的逐请求 / cosmetic 查询原样转给 Rust；
/// - contentBlockers 平台（iOS / macOS）：每个**新**规则集只交原生一次（[ContentRuleListInstaller]，
///   见 `web_content_rule_list.dart`），这里只记它的 identifier，不持有规则本身（BUG-4013）。
///
/// 原生库是硬依赖：缺库时第一次用到就抛 `NativeLibraryUnavailableError`（打包错误），没有
/// 「判不可用」的降级分支。
class WebAdblockService extends ChangeNotifier
    implements WebAdblockPolicy, WebAdblockWarmup {
  /// [dataDir] 是**惰性**取的：第一次真要用核心时才求值；返回 null = 数据目录还没就绪
  /// （AppModel 还没初始化完，例如只渲染设置页的测试宿主），此时 [snapshot] 是
  /// [AdblockSnapshot.notOpened]、命令抛 [StateError]，不打开核心。
  WebAdblockService({
    required Directory? Function() dataDir,
    required AdblockHttpFetcher fetcher,
    WebAdblockNetworkMode? mode,
    ContentRuleListInstaller contentRuleLists =
        const MethodChannelContentRuleListInstaller(),
  }) : _dataDir = dataDir,
       _fetcher = fetcher,
       _mode = mode ?? currentWebAdblockNetworkMode,
       _contentRuleLists = contentRuleLists;

  /// 用 [AppModel] 的目录装配；列表下载走全应用代理（`createAppHttpClient`）。
  factory WebAdblockService.forApp(AppModel appModel) => WebAdblockService(
    dataDir: () => Directory(
      AppStorageArea.webAdblock.pathUnder(appModel.appDirectory.path),
    ),
    fetcher: httpClientAdblockFetcher(clientFactory: createAppHttpClient),
  );

  final Directory? Function() _dataDir;
  final AdblockHttpFetcher _fetcher;
  final WebAdblockNetworkMode _mode;
  final ContentRuleListInstaller _contentRuleLists;

  AdblockCore? _core;
  AdblockSnapshot? _snapshot;
  Future<void>? _inFlight;

  /// 进行中的暖机（[ensureEngineWarm]）；[_warmed]：本服务已暖过（总开关重新打开时复位）。
  Future<void>? _warming;
  bool _warmed = false;

  /// 原生当前已启用的共享规则表（只是一个 identifier，规则在原生 / WebKit store 里）。
  String? _contentRuleListId;
  bool _disposed = false;

  /// 核心能不能开：已经开着，或数据目录就绪了。「还不能开」只有数据目录没就绪这一种——
  /// 原生库加载不了不是这里的 false，[_live] 会照实抛。
  bool get _ready => _core != null || _dataDir() != null;

  AdblockCore get _live {
    final AdblockCore? open = _core;
    if (open != null) return open;
    final Directory? dir = _dataDir();
    if (dir == null) {
      throw StateError('web adblock data directory is not ready yet');
    }
    return _core = AdblockCore.open(
      dir.path,
      wantContentBlocking: _mode == WebAdblockNetworkMode.contentBlockers,
    );
  }

  /// Rust 核心的最新快照（首次读取时打开核心；数据目录未就绪时是
  /// [AdblockSnapshot.notOpened]，不缓存）。
  AdblockSnapshot get snapshot {
    final AdblockSnapshot? cached = _snapshot;
    if (cached != null) return cached;
    if (!_ready) return AdblockSnapshot.notOpened;
    return _snapshot = _live.snapshot();
  }

  void _publish(AdblockSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    notifyListeners();
  }

  // ------------------------------------------------------------------ 命令

  /// 总开关。打开时顺带发起一次同步。
  Future<void> setEnabled(bool enabled) async {
    _publish(_live.setEnabled(enabled));
    await _afterEnabled(enabled);
  }

  Future<void> _afterEnabled(bool enabled) async {
    if (enabled) {
      // 启动时总开关关着的话暖机是空操作：重新打开要再暖一次。
      _warmed = false;
      await ensureLoaded();
    }
  }

  /// 订阅 / 取消订阅一份列表，然后同步让引擎跟上。
  Future<void> setListEnabled(String id, bool enabled) async {
    _publish(_live.setListEnabled(id, enabled));
    await _afterListChanged();
  }

  Future<void> _afterListChanged() async {
    // 先暖机：联网同步不能排在暖机前面，否则此时打开的标签页要等这次联网。
    await ensureEngineWarm();
    if (_disposed) return;
    await _serialized(() => _sync(force: false));
  }

  /// 白名单原文。
  AdblockSnapshot setAllowlist(String raw) {
    final AdblockSnapshot next = _live.setAllowlist(raw);
    _publish(next);
    return next;
  }

  /// 状态检查由 Rust 完成，成功后沿用正向写入的通知与引擎同步流程。
  Future<bool> restoreIfCurrent(
    AdblockSetting field, {
    required Object expected,
    required Object previous,
    String? listId,
  }) async {
    final AdblockSnapshot? next = _live.restoreIfCurrent(
      field,
      expected: expected,
      previous: previous,
      listId: listId,
    );
    if (next == null) return false;
    _publish(next);
    switch (field) {
      case AdblockSetting.enabled:
        await _afterEnabled(next.enabled);
      case AdblockSetting.listEnabled:
        unawaited(_afterListChanged());
      case AdblockSetting.allowlist:
        break;
    }
    return true;
  }

  /// 按需同步一次：先暖机（[ensureEngineWarm]，不联网），再由 Rust 判断要不要联网 / 重编
  /// （缓存新鲜且引擎已是最新时什么也不做）。
  @override
  Future<void> ensureLoaded() {
    if (!_ready) return Future<void>.value();
    return ensureEngineWarm().then((_) {
      // 暖机期间被 dispose：别在已关的服务上重开核心。
      if (_disposed) return Future<void>.value();
      return _serialized(() => _sync(force: false));
    });
  }

  /// 不联网，把磁盘缓存对应的引擎装进内存；完成后逐请求拦截与 cosmetic 立即生效。
  /// 无缓存（首装 / 全部取消订阅）时什么也不做，引擎等 [ensureLoaded] 联网后才有。
  ///
  /// 核心打开时引擎是空的：只靠 [ensureLoaded] 的话，过期列表联网刷新那几秒（每 4 天一次）
  /// 里打开的页面整页不拦，documentStart 取 cosmetic 也只拿到空、之后不会再取。WebView
  /// 创建前 await 这里（本地反序列化，不等网络）。
  ///
  /// 本服务生命周期内只暖一次（[setEnabled] 打开时重来）：暖过之后再调立即完成，**不排在**
  /// 正在跑的联网同步后面；暖机进行中再调共用同一个 future。所有联网同步入口
  /// （[ensureLoaded] / [setListEnabled] / [updateNow]）都先 await 这里，所以暖机本身也
  /// 不会排到某次联网同步后面。
  @override
  Future<void> ensureEngineWarm() {
    if (!_ready) return Future<void>.value();
    final Future<void>? pending = _warming;
    if (pending != null) return pending;
    if (_warmed) return Future<void>.value();
    final Future<void> next = _serialized(_warm).whenComplete(() {
      _warming = null;
    });
    _warming = next;
    return next;
  }

  Future<void> _warm() async {
    if (_disposed) return;
    final AdblockCore core = _live;
    final AdblockSnapshot s = await core.loadCachedInBackground();
    _warmed = true;
    try {
      if (_mode == WebAdblockNetworkMode.contentBlockers && s.isActive) {
        await _installContentRuleList(core);
      }
    } finally {
      _publish(core.snapshot());
    }
  }

  /// 「立即更新」：强制联网核对全部订阅列表。返回是否至少有一份新取到或确认未变。
  Future<bool> updateNow() async {
    // 同 [setListEnabled]：先暖机，再联网。
    await ensureEngineWarm();
    if (_disposed) return false;
    await _serialized(() => _sync(force: true));
    return snapshot.lastSyncOk ?? false;
  }

  Future<Map<String, Object?>> subscription(
    String action, {
    String? url,
    String? text,
  }) async {
    late final Map<String, Object?> result;
    await _serialized(() async {
      if (_disposed) throw StateError('closed');
      final AdblockCore core = _live;
      result = await core.subscription(action, url: url, text: text);
      if (action == 'list' || action == 'preview') return;
      try {
        if (_mode == WebAdblockNetworkMode.contentBlockers) {
          await _installContentRuleList(core);
        }
      } finally {
        _publish(core.snapshot());
      }
    });
    return result;
  }

  Future<void> _serialized(Future<void> Function() body) {
    final Future<void>? running = _inFlight;
    if (running != null) {
      return running
          .then((_) {}, onError: (Object _) {})
          .then((_) => _serialized(body));
    }
    final Future<void> next = body().whenComplete(() => _inFlight = null);
    _inFlight = next;
    return next;
  }

  Future<void> _sync({required bool force}) async {
    final AdblockCore core = _live;
    final AdblockSyncPlan plan = core.beginSync(force: force);
    if (!plan.run) {
      _publish(core.snapshot());
      return;
    }
    _publish(core.snapshot()); // loading
    try {
      for (final AdblockFetchItem item in plan.fetch) {
        AdblockFetchResponse? resp;
        Object? failure;
        try {
          resp = await _fetcher(
            item.url,
            etag: item.etag,
            lastModified: item.lastModified,
          );
        } on Object catch (error) {
          failure = error;
        }
        if (_disposed) break;
        core.ingest(
          item.id,
          statusCode: resp?.statusCode ?? 0,
          body: resp?.body,
          etag: resp?.etag,
          lastModified: resp?.lastModified,
          error: failure?.toString(),
        );
      }
    } finally {
      // 无论如何都收尾，否则 Rust 侧一直处于同步中、后续同步都被拒。
      final AdblockSnapshot s = await core.finishSyncInBackground();
      try {
        if (_mode == WebAdblockNetworkMode.contentBlockers && s.isActive) {
          await _installContentRuleList(core);
        }
      } finally {
        _publish(core.snapshot());
      }
    }
  }

  /// 把 Rust 当前导出的 WebKit 规则表交给原生——**同一规则集只交一次**：identifier 是规则
  /// 内容的 SHA-256，与已启用的相同就什么都不发；不同时先 `activate`（原生内存 / 磁盘 store
  /// 命中，跨启动复用），未命中才把原始 JSON 字节 `compile` 一次。编译失败抛出（调用方记日志），
  /// 已启用的旧规则表保持不变（原生只在新表成功后才清旧表）。
  Future<void> _installContentRuleList(AdblockCore core) async {
    final Uint8List? json = core.contentBlockersJson();
    final String? id = json == null || json.isEmpty
        ? null
        : await contentRuleListIdentifierFor(json);
    if (id == null) {
      _contentRuleListId = null;
      return;
    }
    if (id == _contentRuleListId) return;
    if (!await _contentRuleLists.activate(id)) {
      await _contentRuleLists.compile(id, json!);
    }
    _contentRuleListId = id;
  }

  // ------------------------------------------------------------------ WebAdblockPolicy

  @override
  bool get isActive => snapshot.isActive;

  @override
  AdblockDecision check(
    String url, {
    String? sourceUrl,
    Uri? pageUrl,
    AdblockRequestType type = AdblockRequestType.other,
  }) => !_ready
      ? AdblockDecision.allow
      : _live.check(
          url,
          sourceUrl: sourceUrl,
          pageUrl: pageUrl?.toString(),
          type: type,
        );

  @override
  String? cosmeticPayload(String href, {Uri? pageUrl}) => !_ready
      ? null
      : _live.cosmeticPayload(href, pageUrl: pageUrl?.toString());

  @override
  String? genericPayload(
    String href, {
    Uri? pageUrl,
    required String classes,
    required String ids,
  }) => !_ready
      ? null
      : _live.genericPayload(
          href,
          pageUrl: pageUrl?.toString(),
          classes: classes,
          ids: ids,
        );

  @override
  String? get contentRuleListIdentifier => _contentRuleListId;

  @override
  void dispose() {
    _disposed = true;
    final AdblockCore? core = _core;
    _core = null;
    final Future<void>? running = _inFlight;
    if (core != null) {
      // 后台 isolate 可能还拿着句柄地址：等在途同步收尾再关。
      if (running == null) {
        core.close();
      } else {
        unawaited(running.whenComplete(core.close));
      }
    }
    super.dispose();
  }
}

/// 全应用共用一个 [WebAdblockService]（引擎几 MB，别每个 WebView 各编一份）。
/// 读取方：`ref.read(webAdblockServiceProvider)` 交给 [applyAdblockTo]，并在页面打开时
/// `unawaited(service.ensureLoaded())`。
final ChangeNotifierProvider<WebAdblockService> webAdblockServiceProvider =
    ChangeNotifierProvider<WebAdblockService>((ref) {
      return WebAdblockService.forApp(ref.read(appProvider));
    });
