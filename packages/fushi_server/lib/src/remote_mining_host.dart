/// 互联「制卡到服务端」：对端（手机 / 浏览器扩展）把制卡请求发到 `/api/mine`、
/// `/api/mine/forward`，服务端用**自己的** Anki 设置渲染，写进 [ServerAnkiLanding] 选定的那个 Anki：
/// 本机的同步客户端库（`fushi-anki-sync` 会话，再随常规同步上到 AnkiWeb / 自建同步服务器），或用户自己电脑上
/// 正在运行的 Anki（外部 AnkiConnect）。
///
/// 与 app 的 `_AppModelRemoteLookupService` 的挖词部分一一对应；差别都是服务端的
/// 真实能力边界：
/// * 沉浸制卡（截图 / 动图 / 句子音频要从视频流现裁）依赖 app 里的
///   `ImmersionMiningEngine`，服务端不做 —— 回明确的失败原因与 [kServerImmersionUnsupportedCode]；
/// * 「在 Anki 中打开这个词」只有接了外部 Anki 才做得到（在那台电脑上打开），同步客户端库没有桌面程序，恒
///   failed；笔记类型模板读写与 collection.media 去重不经服务端做（null / false）。
library;

import 'dart:convert';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/forwarded_mine_materialize.dart';
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_engine/sync/remote_mine_preview.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsDeckTree, SrsDeckView;
import 'package:fushi_server/src/anki_landing.dart';
import 'package:fushi_server/src/config/server_srs_config.dart';
import 'package:fushi_server/src/dictionary_host.dart';
import 'package:fushi_server/src/server_srs.dart';
import 'package:fushi_cli/cli_output.dart';

/// 落一张卡：未渲染的载荷 JSON + 制卡上下文 → 结果。
typedef ServerMineCard =
    Future<MineOutcome> Function(
      String rawPayloadJson,
      AnkiMiningContext context,
    );

/// 沉浸制卡在服务端不可用时回给对端的稳定分类码：扩展据此显示自己语言的说法。
const String kServerImmersionUnsupportedCode = 'immersion_unsupported';

/// 沉浸制卡在服务端不可用时回给对端的原因。会发来这种请求的只有浏览器扩展（app 自己裁好媒体再转发），所以只说
/// 用户在那边做得到的事。
String get kServerImmersionMiningUnsupported => tr(
  '这台服务端做不了带截图、动图或句子音频的卡，这类卡请连接电脑上的 Fushi 来制',
  'This server cannot make cards with screenshots, animations or sentence audio. Connect to Fushi on your computer for these cards.',
);

/// 卡要去的那份复习库还在打开时，先等它这么久再答复：手机的待发队列把服务端回的失败记成「被拒收」、不再自动重发，
/// 所以能等到就等到。要明显短于手机一次制卡请求的时限（60 秒），免得手机先放弃、卡却已经落下。
const Duration kServerReviewOpenWait = Duration(seconds: 20);

/// 把一次 [MineOutcome] 映射成 wire 结果，失败写进服务端日志（与 app 的
/// `remoteMineResultFromOutcome` 同一语义：error 带原因与分类码、success 带部分成功的音频警告与
/// 实际落卡牌组）。落卡阶段的失败（没登录 / 同步客户端起不来 / 牌组缺失）是环境问题，标 transient：扩展据此不计
/// 那一项的尝试次数，不会因为服务端没登录就把整条待生成队列移进失败分组。
RemoteMineResult serverRemoteMineResult(
  MineOutcome outcome, {
  String source = 'ServerMining',
}) {
  switch (outcome.result) {
    case MineResult.error:
      final String reason =
          ankiConnectionReason(outcome.errorCode) ??
          outcome.errorDetail ??
          'Mining failed';
      engineLog.log(source, outcome.error ?? reason, outcome.stackTrace);
      return RemoteMineResult(
        result: outcome.result.name,
        message: reason,
        detail: outcome.errorDetail,
        errorKind: RemoteMineErrorKind.transient,
        errorCode: outcome.errorCode,
      );
    case MineResult.success:
      return RemoteMineResult.successOf(outcome);
    case MineResult.duplicate:
    case MineResult.notConfigured:
    case MineResult.queued:
      return RemoteMineResult(result: outcome.result.name);
  }
}

/// 连不上用户电脑上的 Anki 时说清楚该做什么；别的失败返回 null，用原来的原因。
String? ankiConnectionReason(String? errorCode) => switch (errorCode) {
  AnkiErrorCode.connectionRefused => tr(
    '服务端连不上你电脑上的 Anki。请打开那台电脑和上面的 Anki（要装 AnkiConnect 插件），再检查「Anki」页填的地址',
    'The server cannot reach Anki on your computer. Turn that computer on, open Anki there (with the AnkiConnect add-on), and check the address on the Anki page',
  ),
  AnkiErrorCode.connectionTimeout => tr(
    '连上了你填的地址，但那边没有按 AnkiConnect 应答：端口可能被别的程序占用，或 Anki 卡住了',
    'The address you entered answers, but not as AnkiConnect: another program may be using that port, or Anki is frozen',
  ),
  AnkiErrorCode.tlsError => tr(
    '和你电脑上的 Anki 建立加密连接失败，请检查地址该用 http 还是 https',
    'Could not set up a secure connection to Anki on your computer; check whether the address should use http or https',
  ),
  _ => null,
};

/// 只渲染字段预览，不碰任何 Anki。
final class _FieldPreviewComposer with AnkiNoteComposer {
  const _FieldPreviewComposer();
}

/// 没点名落点的卡此刻落到哪（浏览器扩展制的卡都是，WebUI「连接浏览器扩展」据此说明）。
final class ServerMiningDestination {
  const ServerMiningDestination({
    required this.kind,
    required this.ready,
    this.external = false,
  });

  /// [kRemoteMiningKindAnki] / [kRemoteMiningKindReview]；null = 两边都没有可用的。
  final String? kind;

  /// 真落得下：Anki 已登录并选好牌组 / 笔记类型 / 字段，或有可用（含还在打开）的复习库。
  final bool ready;

  /// [kind] 是 Anki 时：那个 Anki 是用户自己电脑上的（[ServerAnkiLanding.external]）。
  final bool external;

  Map<String, Object?> toJson() => <String, Object?>{
    'destination': kind,
    'ready': ready,
    if (external) 'external': true,
  };
}

/// 互联制卡在服务端的落点分派（docs/specs/2026-11-05-server-srs-design.md §4.8）：
/// - Anki：[ServerAnkiLanding] 选定的那个（同步客户端库，或用户电脑上的 Anki）；
/// - Fushi 复习：[ServerSrs] 里某份 profile 的复习库（[SrsMiner]）；
/// - 手机可在请求里带 `target` 挑落点（[FushiRemoteMiningTargetService]），不带 = 服务端默认
///   （`srs.mining_target`；`auto` = 选了复习库且 Anki 没配好时进复习，否则进 Anki）。复习默认落到手机自己那份
///   profile（`target.profile`，新客户端会带），服务端没有那份就落默认 profile。「没有」= 不在配置里，或已有结论用
///   不了（加密 / 要升级 / 打开失败）；还在打开的（刚启动、刚勾选）先等它，等不到回可重试的 `srs_opening`，不改落别处。
class ServerRemoteMiningService
    implements
        FushiRemoteMiningService,
        FushiRemoteMiningTargetService,
        FushiRemoteMinePreviewService,
        FushiRemoteMiningAvailability {
  ServerRemoteMiningService({
    ServerMineCard? mineCard,
    Future<bool> Function(String expression, String reading)? isDuplicateInAnki,
    Future<AnkiOpenWordOutcome> Function(String expression, String reading)?
    openInAnki,
    Future<void> Function(String dictionaryMediaJson)? writeDictionaryMedia,
    ServerSrs? srs,
    ServerSrsConfig Function()? srsConfig,
    AnkiSettings Function()? ankiSettings,
    bool Function()? ankiReady,
    bool Function()? ankiAvailable,
    bool Function()? ankiExternal,
    Future<bool> Function()? ankiConfigured,
    this.reviewOpenWait = kServerReviewOpenWait,
  }) : _mineCard = mineCard,
       _isDuplicateInAnki = isDuplicateInAnki,
       _openInAnki = openInAnki,
       _isAnkiExternal = ankiExternal ?? (() => false),
       _isAnkiAvailable = ankiAvailable ?? (() => mineCard != null),
       _writeDictionaryMedia = writeDictionaryMedia,
       _srs = srs,
       _srsConfig = srsConfig ?? (() => const ServerSrsConfig()),
       _ankiSettings = ankiSettings ?? (() => const AnkiSettings()),
       _ankiReady = ankiReady ?? (() => mineCard != null),
       _ankiConfigured = ankiConfigured ?? (() async => mineCard != null);

  /// 生产装配：Anki 走 [landing]（带了 `fushi-anki-sync` 或接了外部 Anki 才有），复习走 [srs]；词典外字从 [dictionaries]
  /// （服务端装了词典引擎时）落进媒体缓存。
  factory ServerRemoteMiningService.forHost({
    required ServerAnkiLanding landing,
    required ServerSrs srs,
    required ServerSrsConfig Function() srsConfig,
    ServerDictionaryHost? dictionaries,
  }) => ServerRemoteMiningService(
    mineCard: landing.mineCard,
    isDuplicateInAnki: landing.isDuplicate,
    openInAnki: landing.openWord,
    writeDictionaryMedia: dictionaries?.writeDictionaryMediaCache,
    srs: srs,
    srsConfig: srsConfig,
    ankiSettings: () => landing.settings,
    // 登录过、拉到过牌组清单 = Anki 配好了（auto 据此判断）。
    ankiReady: () =>
        landing.acceptsCards && landing.settings.availableDecks.isNotEmpty,
    ankiAvailable: () => landing.acceptsCards,
    ankiExternal: () => landing.external.enabled,
    ankiConfigured: landing.miningConfigured,
  );

  /// 只有 Anki 落地的装配（测试与没有复习库的场合）。
  factory ServerRemoteMiningService.forLanding(
    ServerAnkiLanding landing, {
    ServerDictionaryHost? dictionaries,
  }) => ServerRemoteMiningService(
    mineCard: landing.mineCard,
    isDuplicateInAnki: landing.isDuplicate,
    openInAnki: landing.openWord,
    writeDictionaryMedia: dictionaries?.writeDictionaryMediaCache,
    ankiSettings: () => landing.settings,
  );

  final ServerMineCard? _mineCard;
  final Future<bool> Function(String expression, String reading)?
  _isDuplicateInAnki;
  final Future<AnkiOpenWordOutcome> Function(String expression, String reading)?
  _openInAnki;

  /// 有地方落 Anki 卡（[ServerAnkiLanding.acceptsCards]）。每次现问：外部 Anki 可以随时在 WebUI 里开关。
  final bool Function() _isAnkiAvailable;
  final bool Function() _isAnkiExternal;
  final Future<void> Function(String dictionaryMediaJson)?
  _writeDictionaryMedia;
  final ServerSrs? _srs;
  final ServerSrsConfig Function() _srsConfig;
  final AnkiSettings Function() _ankiSettings;
  final bool Function() _ankiReady;

  /// Anki 此刻真落得下卡（[ServerAnkiLanding.miningConfigured]）：比 [_ankiReady] 严，只用来如实说明，不参与
  /// 选落点。
  final Future<bool> Function() _ankiConfigured;

  /// 等还在打开的复习库多久（[kServerReviewOpenWait]；测试改短）。
  final Duration reviewOpenWait;

  /// 有可用、或还在打开的复习库。
  bool get _reviewAvailable => _srs?.defaultMiningProfile != null;

  /// 没带 Anki helper、没接外部 Anki、也没有可用的复习库：制卡路由当没接线（`capabilities.mining: false`）。复习库正在升级 / 升级受阻
  /// 时照样算接着：请求回类型化的「升级中 / 升级受阻」（[_upgradeLanding]），不是「主机没开制卡」。一份都还没打开好时
  /// 仍当没接线：手机把 404 当「确定没送到」，卡留在待发队列里之后自动重发，比回失败好。
  @override
  bool get miningAvailable =>
      _ankiAvailable ||
      _srs?.defaultProfile != null ||
      _reviewUpgradeRefusal != null;
  bool get _ankiAvailable => _mineCard != null && _isAnkiAvailable();

  /// 服务端默认落到哪一类。[reviewServed] = 复习库能用（升级中 / 打开中按「好了就能用」算，见 [_upgradeRefusalFor]）。
  String _defaultKind({bool? reviewServed}) {
    switch (_srsConfig().miningTarget) {
      case ServerMiningTarget.anki:
        return kRemoteMiningKindAnki;
      case ServerMiningTarget.review:
        return kRemoteMiningKindReview;
      case ServerMiningTarget.auto:
        return (reviewServed ?? _reviewAvailable) && !_ankiReady()
            ? kRemoteMiningKindReview
            : kRemoteMiningKindAnki;
    }
  }

  /// 复习库因换代不可用（[ServerSrs.upgradeRefusal]）且服务端选了 profile 时的回答；否则 null。
  ServerSrsUpgradeRefusal? get _reviewUpgradeRefusal {
    final ServerSrsUpgradeRefusal? refusal = _srs?.upgradeRefusal;
    if (refusal == null || _srsConfig().profiles.isEmpty) return null;
    return refusal;
  }

  /// 这次请求本该落进复习库、而复习库正在升级 / 升级受阻：回类型化的拒绝，不按「点名的给不了」退回 Anki（拍板
  /// 2026-11-08 的退回只针对 profile / 牌组真的不在了；升级几分钟后同一份就回来，悄悄落进 Anki 是错的落点）。
  /// 本该落复习 = 点名复习；或没点名类别、服务端默认（按复习库可用算）是复习；或 Anki 根本没接（只剩复习可落）。点名
  /// Anki 且 Anki 可用的照常进 Anki。
  ServerSrsUpgradeRefusal? _upgradeRefusalFor(RemoteMiningTarget? target) {
    final ServerSrsUpgradeRefusal? refusal = _reviewUpgradeRefusal;
    if (refusal == null) return null;
    final String kind = target?.kind ?? _defaultKind(reviewServed: true);
    return kind == kRemoteMiningKindReview || !_ankiAvailable ? refusal : null;
  }

  /// [refusal] 的制卡回包：`error` + 稳定分类码（[ServerSrsUpgradeRefusal.reason]：`srs_upgrading` /
  /// `srs_upgrade_blocked`）+ 分型（升级中可自行恢复 = transient，升级受阻要管理员处理 = permanent）。
  RemoteMineLanding _upgradeLanding(ServerSrsUpgradeRefusal refusal) {
    final bool upgrading = refusal == ServerSrsUpgradeRefusal.upgrading;
    final String message = upgrading
        ? tr(
            '服务端的复习库正在升级，升级完成后再制卡',
            'The review library on the server is being upgraded; mine again once it finishes',
          )
        : tr(
            '服务端的复习库升级没有完成，需要在服务端处理（ctl srs migration）',
            'The review library on the server could not finish its upgrade; it needs attention on the server (ctl srs migration)',
          );
    return _refused(
      message: message,
      detail: _srs?.generation.advice,
      errorKind: upgrading
          ? RemoteMineErrorKind.transient
          : RemoteMineErrorKind.permanent,
      errorCode: refusal.reason,
    );
  }

  static RemoteMineLanding _refused({
    required String message,
    required String? detail,
    required RemoteMineErrorKind errorKind,
    required String errorCode,
  }) {
    engineLog.logDiagnostic('ServerMining', '$errorCode: $message');
    return RemoteMineLanding(
      RemoteMineResult(
        result: MineResult.error.name,
        message: message,
        detail: detail,
        errorKind: errorKind,
        errorCode: errorCode,
      ),
    );
  }

  /// [to] 要去的那份复习还在打开时是它的 uid，否则 null。
  String? _openingProfileOf(RemoteMiningResolution? to) {
    final String? uid = to?.profile;
    return uid != null && _srs!.isOpening(uid) ? uid : null;
  }

  /// [target] → 实际落点（与桌面 host 同一套语义：[resolveRemoteMiningTarget]）。手机没点名牌组时复习用配置给
  /// 那份 profile 定的制卡牌组（全名；空 = 默认牌组）。点名的牌组没有了 → 整个退回服务端默认。还在打开的 profile 按
  /// 「有」算，落点就是它（调用方用 [_openingProfileOf] 判断）。
  Future<RemoteMiningResolution?> _resolve(RemoteMiningTarget? target) {
    final ServerSrs? srs = _srs;
    return resolveRemoteMiningTarget(
      target,
      defaultKind: _defaultKind(),
      ankiAvailable: _ankiAvailable,
      defaultReviewProfile: srs?.defaultMiningProfile,
      servesReviewProfile: (String uid) =>
          srs != null && (srs.storeFor(uid) != null || srs.isOpening(uid)),
      configuredReviewDeck: (String uid) => _srsConfig().miningDecks[uid],
      ankiDeckExists: (String deck) async {
        final List<AnkiDeck> decks = _ankiSettings().availableDecks;
        // 没拉到过牌组清单：无从判断，交给 Anki 落卡时自己回落（回包仍按实际牌组报）。
        return decks.isEmpty || decks.any((AnkiDeck d) => d.name == deck);
      },
      reviewDeckExists: (String uid, String deck) async {
        final SrsDbStore? store = srs?.storeFor(uid);
        // 库还没打开：牌组在不在要等打开了才知道。
        if (store == null) return srs?.isOpening(uid) ?? false;
        final SrsDeckTree tree = await store.deckTree();
        return tree.decks.any((SrsDeckView d) => tree.fullName(d.id) == deck);
      },
    );
  }

  /// 没点名落点的卡此刻落到哪、落不落得下。与真制卡同一个判定（[_upgradeRefusalFor] / [_resolve]）。
  Future<ServerMiningDestination> defaultDestination() async {
    if (_upgradeRefusalFor(null) != null) {
      return const ServerMiningDestination(
        kind: kRemoteMiningKindReview,
        ready: false,
      );
    }
    final String? kind = (await _resolve(null))?.kind;
    return ServerMiningDestination(
      kind: kind,
      external: kind == kRemoteMiningKindAnki && _isAnkiExternal(),
      ready: switch (kind) {
        null => false,
        kRemoteMiningKindAnki => await _ankiConfigured(),
        _ => true,
      },
    );
  }

  Future<RemoteMineLanding> _mineTo(
    RemoteMiningTarget? target,
    String rawPayloadJson,
    AnkiMiningContext context,
    String source,
  ) async {
    final ServerSrsUpgradeRefusal? refusal = _upgradeRefusalFor(target);
    if (refusal != null) return _upgradeLanding(refusal);
    RemoteMiningResolution? to = await _resolve(target);
    if (_openingProfileOf(to) case final String uid) {
      await _srs!.openingSettled(uid).timeout(reviewOpenWait, onTimeout: () {});
      // 有了结论：按打开后的实际情况重新定落点（真用不了的这时才退回默认）。
      to = await _resolve(target);
    }
    if (_openingProfileOf(to) case final String uid) {
      return _refused(
        message: tr(
          '服务端的复习库还在打开，过一会再制卡',
          'The review library on the server is still opening; mine again in a moment',
        ),
        detail: _srs!.profile(uid)?.lastError,
        errorKind: RemoteMineErrorKind.transient,
        errorCode: 'srs_opening',
      );
    }
    if (to == null) {
      return RemoteMineLanding(
        RemoteMineResult(result: MineResult.notConfigured.name),
      );
    }
    final ({String raw, bool own}) withDeck = withRemoteMiningDeck(
      rawPayloadJson,
      to.deck,
    );
    final String raw = withDeck.raw;
    final MineOutcome outcome;
    if (to.kind == kRemoteMiningKindAnki) {
      outcome = await _mineCard!(raw, context);
    } else {
      final SrsMiner? miner = _srs!.minerFor(to.profile!);
      outcome = miner == null
          ? MineOutcome.failure('Fushi review is not available on the server')
          : await miner.mine(
              settings: _ankiSettings(),
              rawPayloadJson: raw,
              context: context,
            );
    }
    return remoteMineLandingFor(
      serverRemoteMineResult(outcome, source: source),
      outcome: outcome,
      to: to,
      target: target,
      ownDeck: withDeck.own,
    );
  }

  /// 没点名落点的卡此刻落到哪，就按那里的字段映射渲染（与真制卡同一个判定）。复习库升级中 / 还在打开
  /// 时答不出（null），原因由真正的制卡说。
  @override
  Future<List<MinedFieldPreview>?> previewMine(
    ImmersionMinePayload payload,
  ) async {
    if (_upgradeRefusalFor(null) != null) return null;
    final RemoteMiningResolution? to = await _resolve(null);
    if (to == null) return const <MinedFieldPreview>[];
    final AnkiMiningPayload card = AnkiMiningPayload.fromJson(payload.fields);
    final AnkiSettings settings = _ankiSettings();
    if (to.kind == kRemoteMiningKindAnki) {
      return const _FieldPreviewComposer().previewCardFields(
        settings: settings.forRequest(card.overrides),
        payload: card,
        context: payload.textContext,
      );
    }
    return _srs!
        .minerFor(to.profile!)
        ?.previewCard(
          settings: settings,
          payload: card,
          context: payload.textContext,
        );
  }

  @override
  Future<RemoteMineResult> mineEntry({
    required Map<String, String> fields,
    required String sentence,
    AnkiMiningContext? context,
  }) async => (await mineEntryTo(
    fields: fields,
    sentence: sentence,
    context: context,
  )).result;

  @override
  Future<RemoteMineLanding> mineEntryTo({
    required Map<String, String> fields,
    required String sentence,
    AnkiMiningContext? context,
    RemoteMiningTarget? target,
  }) async {
    // 弹窗把外字登记进 fields.dictionaryMedia 并渲染成占位 <img>；先把字节落缓存，
    // 渲染时才替换得上（与 app 的 BUG-2190 同一步骤）。
    await _writeDictionaryMedia?.call(fields['dictionaryMedia'] ?? '');
    return _mineTo(
      target,
      jsonEncode(fields),
      context ?? AnkiMiningContext(sentence: sentence),
      'ServerMining.mineEntry',
    );
  }

  @override
  Future<RemoteMineResult> mineForwarded(ForwardedMinePayload payload) async =>
      (await mineForwardedTo(payload)).result;

  @override
  Future<RemoteMineLanding> mineForwardedTo(
    ForwardedMinePayload payload, {
    RemoteMiningTarget? target,
  }) async {
    try {
      return await withMaterializedMiningContext<RemoteMineLanding>(
        payload,
        (String raw, AnkiMiningContext context) =>
            _mineTo(target, raw, context, 'ServerMining.mineForwarded'),
        // 客户端经本服务端查词时词典只在这里：搬不来字节的插图由本机词典补齐，
        // 与 [mineEntry] 同一步骤（反馈 PDgaHL5qmj）。
        writeHostDictionaryMedia: _writeDictionaryMedia,
      );
    } catch (e, st) {
      engineLog.log('ServerMining.mineForwarded', e, st);
      return RemoteMineLanding(
        RemoteMineResult(
          result: MineResult.error.name,
          message: tr('服务端制卡失败', 'Server-side mining failed'),
          detail: '$e',
        ),
      );
    }
  }

  @override
  Future<RemoteMineResult> mineImmersion(ImmersionMinePayload payload) async {
    engineLog.logDiagnostic(
      'ServerMining.mineImmersion',
      kServerImmersionMiningUnsupported,
    );
    return RemoteMineResult(
      result: MineResult.error.name,
      message: kServerImmersionMiningUnsupported,
      detail: 'immersion mining needs the app-side media pipeline',
      // 再试也不会成功：排队的那一项直接进失败分组，不白跑三次。
      errorKind: RemoteMineErrorKind.permanent,
      errorCode: kServerImmersionUnsupportedCode,
    );
  }

  @override
  Future<bool> isDuplicate({
    required String expression,
    required String reading,
  }) => isDuplicateIn(expression: expression, reading: reading);

  @override
  Future<bool> isDuplicateIn({
    required String expression,
    required String reading,
    RemoteMiningTarget? target,
  }) async {
    if (expression.isEmpty) return false;
    // 本该查复习库、复习库在升级：查不了，回「不重复」（与后端不可用同口径），真制卡时回升级中。
    if (_upgradeRefusalFor(target) != null) return false;
    try {
      final RemoteMiningResolution? to = await _resolve(target);
      if (to == null) return false;
      if (to.kind == kRemoteMiningKindReview) {
        final SrsMiner? miner = _srs!.minerFor(to.profile!);
        return miner != null && await miner.isDuplicate(expression, reading);
      }
      return await _isDuplicateInAnki?.call(expression, reading) ?? false;
    } catch (e, st) {
      // 查重是每次查词都跑的高频探测：后端没登录 / helper 起不来回「不重复」，真正制卡时
      // mineEntry 会把原因报给用户（与 app 的同步客户端后端同口径）。
      engineLog.log('ServerMining.isDuplicate', e, st);
      return false;
    }
  }

  @override
  Future<Map<String, Object?>> miningTargets() async {
    final ServerSrsUpgradeRefusal? refusal = _upgradeRefusalFor(null);
    final RemoteMiningResolution? def = refusal != null
        ? null
        : await _resolve(null);
    final List<Map<String, Object?>> review = <Map<String, Object?>>[];
    for (final ServerSrsProfile prof
        in _srs?.readyProfiles ?? const <ServerSrsProfile>[]) {
      final SrsDbStore? store = prof.store;
      if (store == null) continue;
      final SrsDeckTree tree = await store.deckTree();
      final List<String> decks = <String>[
        for (final SrsDeckView d in tree.decks) tree.fullName(d.id),
      ]..sort();
      // 不点名牌组时卡实际落进的那个（配置给这份定的制卡牌组，不在了 / 没配 = 库的默认牌组，与
      // resolveSrsMiningDestination 同口径）。手机据此不把它在「默认牌组」之外再列一遍（BUG-4288）。
      final String? configured = _srsConfig().miningDecks[prof.uid];
      final String? defaultDeck =
          configured != null && decks.contains(configured)
          ? configured
          : tree[store.defaultDeckId] == null
          ? null
          : tree.fullName(store.defaultDeckId);
      review.add(<String, Object?>{
        'profile': prof.uid,
        'name': prof.name,
        'decks': decks,
        'defaultDeck': ?defaultDeck,
      });
    }
    return <String, Object?>{
      'default': def?.landing.toJson(),
      'review': review,
      // 复习库在升级 / 升级受阻（[ServerSrsUpgradeRefusal.reason]）：此时 review 为空、默认落点不报，手机据此说明原因
      // 而不是「主机没开复习」。老客户端忽略。
      'reviewUnavailable': ?_reviewUpgradeRefusal?.reason,
      if (_ankiAvailable)
        'anki': <String, Object?>{
          'decks': <String>[
            for (final AnkiDeck d in _ankiSettings().availableDecks) d.name,
          ],
        },
    };
  }

  @override
  Future<AnkiOpenWordOutcome> openWordInAnki({
    required String expression,
    required String reading,
  }) async =>
      await _openInAnki?.call(expression, reading) ??
      AnkiOpenWordOutcome.failed;

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async => null;

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async =>
      false;

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async => false;

  @override
  Future<bool> probeMediaMaintenance() async => false;

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({bool dryRun = true}) async =>
      null;
}
