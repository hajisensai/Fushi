/// 复习历史捐赠页：说明、同意文案、统计、「词与查词数据」开关与排除牌组、捐赠 / 更新 / 撤回。
///
/// 词与查词数据（docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」）：新捐赠者默认开，按下「捐赠」即按页上的
/// 文案同意；按旧文案捐过的人页上先出一张选择卡，选定之前不上传内容文件（[srsDonationIncludesContent]）。
/// 收件人不可用（[srsDonationContentRecipientProvider] 为 null，只有测试会这样覆盖）时整项显示「暂不可用」。
/// 关掉这一项时立即删服务端上的内容文件（[deleteSrsDonationContent]），删成了才记成「不包含」；删失败开关保持开、
/// 页上出失败说明与重试——偏好始终与服务端上有没有这份数据一致。
/// 排除名单（牌组 / 逐卡）一变也删（[SrsDonationExclusions]）：没删成的记着自动补删，页上留一行说明；下次「更新捐赠」
/// 按新名单重传。
///
/// 首页横幅「了解并捐赠」「更新捐赠」与复习页「⋯」里的「复习历史捐赠」都进这一页；
/// 状态（GET）、更新捐赠与撤回（DELETE）也都在这里（设计 `docs/specs/2026-11-26-srs-review-donation.md`）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsDeckTree, SrsDeckView;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_exclusions.dart';
import 'package:fushi/src/srs/donation/srs_donation_flow.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi/src/srs/srs_navigation.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/build_version.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 打开捐赠页。[autoDonate]：进页就开始上传（旧格式提示的「更新捐赠」，一键替换服务端上的旧文件）。
Future<void> openSrsDonationPage(
  BuildContext context, {
  bool autoDonate = false,
}) =>
    srsPushPage<void>(context, (_) => SrsDonationPage(autoDonate: autoDonate));

/// 预览数是否够捐（与首页横幅同一门槛：1000 次 / 14 天）。
bool srsDonationPreviewEligible(SrsDonationPreview preview, DateTime now) {
  final DateTime? first = preview.firstReviewAt;
  return preview.reviewCount >= kSrsDonationMinReviews &&
      first != null &&
      now.difference(first).inDays >= kSrsDonationMinDays;
}

class SrsDonationPage extends ConsumerStatefulWidget {
  const SrsDonationPage({super.key, this.autoDonate = false});

  /// 复习库打开后立即开始上传，不等预览（服务端上已有捐赠，门槛当时已过）。
  final bool autoDonate;

  @override
  ConsumerState<SrsDonationPage> createState() => _SrsDonationPageState();
}

enum _Busy {
  none,
  exporting,
  uploading,
  withdrawing,
  deletingContent,
  clearingExclusions,
}

/// 只在捐赠页可见时读取，跟随当前复习库及跨设备同步刷新。
final _donationCardExclusions = FutureProvider.autoDispose<Set<String>>((
  Ref ref,
) async {
  ref.watch(srsContentRevisionProvider);
  final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
  if (store == null) return const <String>{};
  return (await store.donationExcludedCardNotes()).keys.toSet();
});

class _SrsDonationPageState extends ConsumerState<SrsDonationPage> {
  SrsDbStore? _store;
  bool _storeFailed = false;

  /// 牌组树（排除牌组一行的名字与对话框选项）；复习库打开后读一次。
  SrsDeckTree? _decks;

  /// 预览（复习数 / 卡片数 / 最早复习）。没到之前页面照常显示：说明卡不依赖它，统计行显示「正在统计」。
  SrsDonationPreview? _preview;
  bool _previewFailed = false;

  _Busy _busy = _Busy.none;
  double? _progress;
  String? _error;

  /// 上次关掉「词与查词数据」时删服务端内容文件失败的原因（null = 没失败 / 已重试成功）。
  String? _contentDeleteError;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// 捐赠身份（build 里显示用；按钮回调里用 `ref.read(srsDonationIdentityProvider.future)`）。
  ({String donorId, String donorKey})? get _identity =>
      ref.watch(srsDonationIdentityProvider).valueOrNull;

  /// 打开复习库，然后算预览（后台 isolate 读全库）。捐赠状态由 [srsDonationStatusProvider] 自己取（网络），
  /// 与预览互不等待。
  Future<void> _load() async {
    setState(() => _storeFailed = false);
    final SrsDbStore store;
    try {
      store = await requireSrsStore(ref);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsDonationPage.load', e, stack);
      if (!mounted) return;
      setState(() => _storeFailed = true);
      return;
    }
    if (!mounted) return;
    setState(() => _store = store);
    if (widget.autoDonate) unawaited(_donate());
    unawaited(_loadDecks(store));
    await _loadPreview(store);
  }

  Future<void> _loadDecks(SrsDbStore store) async {
    try {
      final SrsDeckTree tree = await store.deckTree();
      if (mounted) setState(() => _decks = tree);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsDonationPage.decks', e, stack);
    }
  }

  /// 收件人公钥（null = 内容上传不可用）。
  String? get _recipient => ref.watch(srsDonationContentRecipientProvider);

  /// 服务端确认捐过 / 没捐过；状态没到或失败时 null。
  bool? get _donatedKnown =>
      ref.watch(srsDonationStatusProvider).valueOrNull?.donated;

  /// 这次捐赠带不带内容文件（开关显示的值）。服务端状态不知道时按「捐过」算：已捐赠者没明确选包含就不带。
  bool _contentOn(SrsDonationPrefsState prefs) => srsDonationIncludesContent(
    available: _recipient != null,
    choice: prefs.contentChoice,
    donatedBefore: _donatedKnown ?? true,
  );

  Future<void> _setContentChoice(SrsDonationContentChoice choice) =>
      updateSrsDonationPrefs(
        ref,
        (SrsDonationPrefs p) => p.setContentChoice(choice),
      );

  /// 开关：打开只记偏好（下次捐赠带上）；关掉走 [_turnContentOff]。
  Future<void> _onContentToggle(bool on) async {
    if (!on) return _turnContentOff();
    setState(() => _contentDeleteError = null);
    await _setContentChoice(SrsDonationContentChoice.include);
  }

  /// 关掉「词与查词数据」：服务端确认没捐过就只记偏好；否则先删服务端上的内容文件（幂等），删成了再记「不包含」。
  /// 删失败偏好不动（开关仍开），出失败说明与重试，不让「已关掉」与服务端上还留着数据并存。也用于「已关掉但服务端
  /// 还留着」（旧版本关掉时不删）的补删。
  Future<void> _turnContentOff() async {
    if (_busy != _Busy.none) return;
    final SrsDonationStatusNotifier notifier = ref.read(
      srsDonationStatusProvider.notifier,
    );
    final SrsDonationTurnOffResult result = await notifier.turnContentOff(
      onDeleting: () {
        if (!mounted) return;
        setState(() {
          _busy = _Busy.deletingContent;
          _contentDeleteError = null;
        });
      },
    );
    if (result.deleteError != null) {
      ErrorLogService.instance.log(
        'SrsDonationPage.deleteContent',
        result.deleteError!,
        result.deleteStack,
      );
      if (!mounted) return;
      final String error = _errorText(result.deleteError!);
      setState(() {
        _busy = _Busy.none;
        _contentDeleteError = error;
      });
      FushiToast.show(
        msg: t.srs_donation_content_delete_failed(error: error),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = _Busy.none;
      _contentDeleteError = null;
    });
    if (result.showDeletedToast) {
      FushiToast.show(
        msg: t.srs_donation_content_deleted,
        severity: ToastSeverity.success,
      );
    }
  }

  /// 已捐赠者的选择卡上「包含并更新捐赠」：记下选择，再整份重传（内容文件要与新 `.revlog` 同一次导出才对得齐）。
  Future<void> _includeContentAndUpdate() => _donate(forceIncludeContent: true);

  Future<void> _pickExcludedDecks() async {
    final SrsDeckTree? tree = _decks;
    final SrsDbStore? store = _store;
    if (tree == null || store == null) return;
    final Set<String> before = <String>{
      for (final String id
          in ref.read(srsDonationPrefsProvider).contentExcludedDecks)
        if (tree[id] != null) id,
    };
    final List<SrsDeckView> decks = tree.decks.toList()
      ..sort(
        (SrsDeckView a, SrsDeckView b) =>
            tree.fullName(a.id).compareTo(tree.fullName(b.id)),
      );
    final Set<String>? picked = await showFushiMultiChoiceDialog<String>(
      context: context,
      title: t.srs_donation_content_excluded_decks,
      message:
          '${t.srs_donation_content_excluded_decks_hint}\n\n'
          '${t.srs_donation_content_excluded_effect}',
      options: <FushiChoiceOption<String>>[
        for (final SrsDeckView d in decks)
          FushiChoiceOption<String>(value: d.id, label: tree.fullName(d.id)),
      ],
      initial: before,
    );
    if (picked == null || !mounted || setEquals(picked, before)) return;
    await ref
        .read(srsDonationExclusionsProvider)
        .changeDecks(
          store.profileUid,
          () => updateSrsDonationPrefs(
            ref,
            (SrsDonationPrefs p) => p.setContentExcludedDecks(picked),
          ),
        );
    await _purgeOldContent();
  }

  /// 名单变了：等服务端旧内容删掉并说明结果。没删成时 [_purgePendingRow] 留在页上，之后自动补删。
  Future<void> _purgeOldContent() async {
    if (!mounted || _busy != _Busy.none) return;
    final bool had =
        ref.read(srsDonationStatusProvider).valueOrNull?.hasContent ?? false;
    final SrsDonationExclusions exclusions = ref.read(
      srsDonationExclusionsProvider,
    );
    setState(() => _busy = _Busy.deletingContent);
    final bool done = await exclusions.flush();
    if (!mounted) return;
    setState(() => _busy = _Busy.none);
    if (done && had) {
      FushiToast.show(
        msg: t.srs_donation_content_purged,
        severity: ToastSeverity.success,
      );
    }
  }

  /// 预览：库内容没变（同 profile、同 [SrsDbStore.contentFingerprint]）就用上次的结果，否则放后台 isolate 重算。
  Future<void> _loadPreview(SrsDbStore store) async {
    final String fingerprint = store.contentFingerprint;
    final SrsDonationPreviewSnapshot? cached = ref.read(
      srsDonationPreviewCacheProvider,
    );
    if (cached != null &&
        cached.profileUid == store.profileUid &&
        cached.fingerprint == fingerprint) {
      setState(() {
        _preview = cached.preview;
        _previewFailed = false;
      });
      return;
    }
    setState(() => _previewFailed = false);
    // 统计要等约 20 秒，用户期间离开页面时 ref 已失效：缓存的写入口在 await 前取好，
    // 页面没了也照样把结果记进缓存，再进页不用重算。
    final StateController<SrsDonationPreviewSnapshot?> cache = ref.read(
      srsDonationPreviewCacheProvider.notifier,
    );
    try {
      final SrsDonationPreview preview = await previewSrsDonationInBackground(
        store: store,
      );
      cache.state = (
        profileUid: store.profileUid,
        fingerprint: fingerprint,
        preview: preview,
      );
      if (!mounted) return;
      setState(() => _preview = preview);
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsDonationPage.preview', e, stack);
      if (!mounted) return;
      setState(() => _previewFailed = true);
    }
  }

  Future<void> _donate({bool forceIncludeContent = false}) async {
    final SrsDbStore? store = _store;
    if (store == null || _busy != _Busy.none) return;
    setState(() {
      _busy = _Busy.exporting;
      _progress = null;
      _error = null;
    });
    final AppModel app = ref.read(appProvider);
    final SrsDonationStatusNotifier notifier = ref.read(
      srsDonationStatusProvider.notifier,
    );
    // 只有网络与服务端这一步的失败（[SrsDonationHttpException]，客户端把连不上 / 超时 / 非 2xx 都收成它）归
    // 「捐赠失败」。导出与加密走原生内核（复习库、age 加密），原生库缺失或 ABI 不符照常抛出、不被当成一次上传
    // 失败吞掉；状态与偏好更新在 notifier 内部完成，页面中途关闭也能落地（BUG-5599 / BUG-6315）。
    try {
      await notifier.donate(
        store: store,
        appVersion: resolveCurrentAppVersion(app.packageInfo.version),
        forceIncludeContent: forceIncludeContent,
        onPhase: (SrsDonationPhase phase) {
          if (!mounted) return;
          setState(
            () => _busy = phase == SrsDonationPhase.exporting
                ? _Busy.exporting
                : _Busy.uploading,
          );
        },
        onProgress: (int sent, int total) {
          if (!mounted || total <= 0) return;
          setState(() => _progress = sent / total);
        },
      );
    } on SrsDonationHttpException catch (e, stack) {
      ErrorLogService.instance.log('SrsDonationPage.donate', e, stack);
      if (!mounted) return;
      setState(() {
        _busy = _Busy.none;
        _error = _errorText(e);
      });
      return;
    } on Object {
      // 别的失败原样抛出；只把按钮从「忙」放回来，页面不卡在进度上。
      if (mounted) setState(() => _busy = _Busy.none);
      rethrow;
    }
    if (!mounted) return;
    setState(() => _busy = _Busy.none);
    FushiToast.show(msg: t.srs_donation_done, severity: ToastSeverity.success);
  }

  Future<void> _withdraw() async {
    if (_busy != _Busy.none) return;
    final ({String donorId, String donorKey})? id = await ref.read(
      srsDonationIdentityProvider.future,
    );
    if (id == null || !mounted) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.srs_donation_withdraw,
      message: t.srs_donation_withdraw_confirm,
      icon: FushiIcons.delete,
      confirmLabel: t.srs_donation_withdraw,
      cancelLabel: t.cancel,
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = _Busy.withdrawing);
    final SrsDonationStatusNotifier notifier = ref.read(
      srsDonationStatusProvider.notifier,
    );
    final SrsDonationWithdrawResult result = await notifier.withdraw(
      donorId: id.donorId,
      donorKey: id.donorKey,
    );
    if (result.withdrawError != null) {
      ErrorLogService.instance.log(
        'SrsDonationPage.withdraw',
        result.withdrawError!,
        result.withdrawStack,
      );
      if (!mounted) return;
      setState(() => _busy = _Busy.none);
      FushiToast.show(
        msg: t.srs_donation_withdraw_failed(
          error: _errorText(result.withdrawError!),
        ),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    setState(() => _busy = _Busy.none);
    FushiToast.show(
      msg: t.srs_donation_withdrawn,
      severity: ToastSeverity.success,
    );
  }

  static String _errorText(Object e) => e is SrsDonationHttpException
      ? (e.statusCode == null ? e.message : 'HTTP ${e.statusCode}')
      : '$e';

  /// 服务端说捐过（状态没到 / 失败时按没捐过显示「捐赠」，上传本身同一 donorId 覆盖，不会重复）。
  bool get _donated =>
      ref.watch(srsDonationStatusProvider).valueOrNull?.donated ?? false;

  @override
  Widget build(BuildContext context) {
    return FushiPageScaffold(
      title: t.srs_donation_title,
      masthead: true,
      header: _buildTopBar(context),
      body: Builder(builder: _buildBody),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        title: t.srs_donation_title,
        leading: fushiRouteBackLeading(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final Widget child;
    if (_storeFailed) {
      child = SafeArea(
        key: const ValueKey<String>('srs-donation-unavailable'),
        bottom: false,
        child: Center(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.error,
            tone: FushiPlaceholderTone.error,
            message: t.error_load_failed,
            action: FushiFilledButton.tonalIcon(
              key: const ValueKey<String>('srs-donation-retry-load'),
              onPressed: () => srsRunLogged('SrsDonationPage.reload', _load),
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(t.retry),
            ),
          ),
        ),
      );
    } else {
      // 说明与同意文案不依赖库，进页即显示；统计 / 词表 / 按钮在同一张卡里等预览。
      child = KeyedSubtree(
        key: const ValueKey<String>('srs-donation-content'),
        child: SrsAdaptiveSections(
          sections: <SrsSection>[
            if (srsDonationNeedsContentDecision(
              available: _recipient != null,
              choice: ref.watch(srsDonationPrefsProvider).contentChoice,
              donated: _donatedKnown ?? false,
            ))
              SrsSection(_contentDecisionCard(context)),
            SrsSection(_aboutCard(context)),
            SrsSection(_consentCard(context)),
            SrsSection(pane: SrsPane.secondary, _donateCard(context)),
          ],
        ),
      );
    }
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      child: child,
    );
  }

  Widget _heading(BuildContext context, IconData icon, String text) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Row(
      spacing: tokens.spacing.gap * 1.5,
      children: <Widget>[
        FushiIcon(icon),
        Expanded(
          child: Text(text, style: context.fushiType.titleMediumEmphasized),
        ),
      ],
    );
  }

  Widget _aboutCard(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool available = _recipient != null;
    final bool contentOn = _contentOn(ref.watch(srsDonationPrefsProvider));
    return FushiCard(
      key: const ValueKey<String>('srs-donation-about'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          _heading(context, FushiIcons.check, t.srs_donation_includes_title),
          Text(t.srs_donation_includes_body),
          Text(
            t.srs_donation_includes_extras,
            key: const ValueKey<String>('srs-donation-includes-extras'),
          ),
          if (available) ...<Widget>[
            SizedBox(height: tokens.spacing.gap / 2),
            _heading(context, FushiIcons.lock, t.srs_donation_content_title),
            Text(
              t.srs_donation_content_body,
              key: const ValueKey<String>('srs-donation-content-body'),
            ),
          ],
          SizedBox(height: tokens.spacing.gap / 2),
          _heading(context, FushiIcons.close, t.srs_donation_excludes_title),
          Text(
            contentOn
                ? t.srs_donation_excludes_body_with_content
                : t.srs_donation_excludes_body,
          ),
        ],
      ),
    );
  }

  Widget _consentCard(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiCard(
      key: const ValueKey<String>('srs-donation-consent'),
      tone: FushiCardTone.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          _heading(context, FushiIcons.info, t.srs_donation_consent_title),
          Text(t.srs_donation_consent),
          if (_recipient != null)
            Text(
              t.srs_donation_content_consent,
              key: const ValueKey<String>('srs-donation-content-consent'),
            ),
        ],
      ),
    );
  }

  /// 右栏唯一一张卡：统计 → 状态 → 「只含复习记录」→ 操作区。各行同一套 [FushiListItem] 几何（左栏图标、
  /// 文字左缘对齐），操作区贴在卡底，不再单独占一张只放一颗按钮的卡。
  Widget _donateCard(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsDonationPreview? preview = _preview;
    return FushiCard(
      key: const ValueKey<String>('srs-donation-card'),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _statsRow(context, preview),
          _statusRow(context),
          _reviewOnlyRow(context),
          _contentRow(context),
          ?_contentDeleteRow(context),
          ?_purgePendingRow(),
          if (_recipient != null &&
              _contentOn(ref.watch(srsDonationPrefsProvider)))
            _excludedDecksRow(context),
          _excludedCardsRow(),
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.card,
              tokens.spacing.gap,
              tokens.spacing.card,
              tokens.spacing.card,
            ),
            child: _actionArea(context, preview),
          ),
        ],
      ),
    );
  }

  Widget _statsRow(BuildContext context, SrsDonationPreview? preview) {
    final String? donorId = _identity?.donorId;
    final Widget? trailing;
    final String title;
    if (preview != null) {
      title = t.srs_donation_stats(
        reviews: preview.reviewCount,
        cards: preview.cardCount,
      );
      trailing = null;
    } else if (_previewFailed) {
      title = t.error_load_failed;
      trailing = const FushiIcon(FushiIcons.refresh);
    } else {
      title = t.srs_donation_stats_counting;
      trailing = const SizedBox.square(
        dimension: 20,
        child: FushiCircularProgressIndicator(strokeWidth: 2),
      );
    }
    final SrsDbStore? store = _store;
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-stats'),
      leading: const FushiListLeadingIcon(
        FushiIcons.history,
        tone: FushiCardTone.primary,
      ),
      title: Text(title),
      subtitle: donorId == null
          ? null
          : Text(t.srs_donation_donor_id(id: donorId.substring(0, 8))),
      trailing: trailing,
      onTap: _previewFailed && store != null
          ? () => srsRunLogged(
              'SrsDonationPage.preview',
              () => _loadPreview(store),
            )
          : null,
    );
  }

  Widget _statusRow(BuildContext context) {
    final AsyncValue<SrsDonationStatus?> remote = ref.watch(
      srsDonationStatusProvider,
    );
    final bool failed = remote.hasError && !remote.isLoading;
    final SrsDonationRecord? donation = remote.valueOrNull?.donation;
    final String statusText;
    if (failed) {
      statusText = t.srs_donation_status_unknown;
    } else if (remote.isLoading || remote.valueOrNull == null) {
      statusText = '…';
    } else if (donation == null) {
      statusText = t.srs_donation_status_none;
    } else {
      statusText = t.srs_donation_status_donated(
        reviews: donation.reviews,
        date: MaterialLocalizations.of(
          context,
        ).formatMediumDate(donation.updatedAt.toLocal()),
      );
    }
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-status'),
      leading: const FushiListLeadingIcon(FushiIcons.cloudSync),
      title: Text(statusText),
      // 旧格式（带单词）的捐赠：说明下面的「更新捐赠」会换成只有复习记录的新文件。
      subtitle: donation != null && donation.legacyFormat && !failed
          ? Text(
              t.srs_donation_status_legacy,
              key: const ValueKey<String>('srs-donation-status-legacy'),
            )
          : null,
      onTap: failed
          ? () => srsRunLogged(
              'SrsDonationPage.status',
              () async => ref.invalidate(srsDonationStatusProvider),
            )
          : null,
      trailing: failed ? const FushiIcon(FushiIcons.refresh) : null,
    );
  }

  /// 捐赠文件（`.revlog`，进 anki-rwkv）只有复习记录；带内容文件时说明另附加密的词与查词数据。
  Widget _reviewOnlyRow(BuildContext context) {
    final bool contentOn = _contentOn(ref.watch(srsDonationPrefsProvider));
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-review-only'),
      leading: const FushiListLeadingIcon(FushiIcons.check),
      title: Text(
        contentOn
            ? t.srs_donation_review_only_with_content
            : t.srs_donation_review_only,
      ),
      titleMaxLines: 2,
    );
  }

  /// 「包含词与查词数据」开关：不可用时禁用并写明；关掉时正在删服务端上的数据就写明。
  Widget _contentRow(BuildContext context) {
    final SrsDonationPrefsState prefs = ref.watch(srsDonationPrefsProvider);
    final bool available = _recipient != null;
    final bool on = _contentOn(prefs);
    final SrsDonationStatus? remote = ref
        .watch(srsDonationStatusProvider)
        .valueOrNull;
    final String subtitle = !available
        ? t.srs_donation_content_unavailable
        : _busy == _Busy.deletingContent
        ? t.srs_donation_content_deleting
        : on && remote != null && remote.needsContent
        ? t.srs_donation_content_reupload
        : on
        ? t.srs_donation_content_toggle_on
        : t.srs_donation_content_toggle_off;
    final ValueChanged<bool>? onChanged = available && _busy == _Busy.none
        ? (bool v) => srsRunLogged(
            'SrsDonationPage.contentToggle',
            () => _onContentToggle(v),
          )
        : null;
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-content-row'),
      leading: const FushiListLeadingIcon(FushiIcons.lock),
      title: Text(t.srs_donation_content_toggle),
      subtitle: Text(
        subtitle,
        key: const ValueKey<String>('srs-donation-content-row-subtitle'),
      ),
      trailing: FushiSwitch(
        key: const ValueKey<String>('srs-donation-content-switch'),
        value: on,
        onChanged: onChanged,
      ),
      onTap: onChanged == null ? null : () => onChanged(!on),
    );
  }

  /// 服务端上的内容文件还没删掉时的一行：上次删除失败（开关仍开，「重试」）或已关掉却还留着（旧版本关掉时不删，
  /// 「立即删除」）。都没有时 null。
  Widget? _contentDeleteRow(BuildContext context) {
    if (_recipient == null || _busy == _Busy.deletingContent) return null;
    final String? error = _contentDeleteError;
    final bool leftOver =
        !_contentOn(ref.watch(srsDonationPrefsProvider)) &&
        (ref.watch(srsDonationStatusProvider).valueOrNull?.hasContent ?? false);
    if (error == null && !leftOver) return null;
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-content-delete-row'),
      leading: const FushiListLeadingIcon(FushiIcons.delete),
      title: Text(
        error != null
            ? t.srs_donation_content_delete_failed(error: error)
            : t.srs_donation_content_server_left,
      ),
      titleMaxLines: 3,
      trailing: FushiPressScale(
        child: FushiTextButton(
          key: const ValueKey<String>('srs-donation-content-delete'),
          onPressed: _busy == _Busy.none
              ? () => srsRunLogged(
                  'SrsDonationPage.deleteContent',
                  _turnContentOff,
                )
              : null,
          child: Text(error != null ? t.retry : t.srs_donation_content_delete),
        ),
      ),
    );
  }

  /// 排除名单改过、服务端的旧内容还没删掉（离线 / 服务端出错）：说明会自动补删，也能立即重试。没有时 null。
  Widget? _purgePendingRow() {
    if (_busy == _Busy.deletingContent ||
        !(ref.watch(srsDonationPurgePendingProvider).valueOrNull ?? false)) {
      return null;
    }
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-purge-row'),
      leading: const FushiListLeadingIcon(FushiIcons.delete),
      title: Text(t.srs_donation_content_purge_pending),
      titleMaxLines: 3,
      trailing: FushiPressScale(
        child: FushiTextButton(
          key: const ValueKey<String>('srs-donation-purge-retry'),
          onPressed: _busy == _Busy.none
              ? () => srsRunLogged(
                  'SrsDonationPage.purgeOldContent',
                  _purgeOldContent,
                )
              : null,
          child: Text(t.retry),
        ),
      ),
    );
  }

  /// 逐卡排除随复习库同步，本机未开启内容上传时也能管理。
  Widget _excludedCardsRow() {
    final AsyncValue<Set<String>> result = ref.watch(_donationCardExclusions);
    final Set<String>? ids = result.asData?.value;
    final bool canClear = ids != null && ids.isNotEmpty;
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-content-cards'),
      leading: const FushiListLeadingIcon(FushiIcons.lock),
      title: Text(t.srs_donation_content_excluded_cards),
      subtitle: ids == null
          ? (result.hasError ? Text(t.error_load_failed) : null)
          : Text(
              ids.isEmpty
                  ? t.srs_donation_content_excluded_cards_none
                  : t.srs_donation_content_excluded_cards_count(n: ids.length),
            ),
      trailing: result.hasError
          ? FushiTextButton(
              onPressed: () => ref.invalidate(_donationCardExclusions),
              child: Text(t.retry),
            )
          : canClear
          ? FushiTextButton(
              onPressed: _busy == _Busy.none
                  ? () => srsRunLogged(
                      'SrsDonationPage.clearCards',
                      () => _clearCards(ids),
                    )
                  : null,
              child: Text(t.srs_donation_content_clear_cards),
            )
          : null,
    );
  }

  Future<void> _clearCards(Set<String> ids) async {
    final SrsDbStore? store = _store;
    if (store == null || _busy != _Busy.none) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.srs_donation_content_clear_cards,
      message:
          '${t.srs_donation_content_clear_cards_confirm}\n\n'
          '${t.srs_donation_content_excluded_effect}',
      icon: FushiIcons.delete,
      confirmLabel: t.srs_donation_content_clear_cards,
      cancelLabel: t.cancel,
      destructive: true,
      nearTrigger: true,
    );
    if (!mounted ||
        !ok ||
        _busy != _Busy.none ||
        !identical(store, ref.read(srsStoreProvider).asData?.value)) {
      return;
    }
    setState(() => _busy = _Busy.clearingExclusions);
    try {
      await ref.read(srsDonationExclusionsProvider).clearCards(store, ids);
      if (mounted) ref.invalidate(_donationCardExclusions);
    } finally {
      if (mounted) setState(() => _busy = _Busy.none);
    }
    await _purgeOldContent();
  }

  /// 排除的牌组：这些牌组（含子牌组）里的卡在内容文件里只留 id。
  Widget _excludedDecksRow(BuildContext context) {
    final SrsDeckTree? tree = _decks;
    final int n = tree == null
        ? 0
        : ref
              .watch(srsDonationPrefsProvider)
              .contentExcludedDecks
              .where((String id) => tree[id] != null)
              .length;
    return FushiListItem(
      key: const ValueKey<String>('srs-donation-content-decks'),
      leading: const FushiListLeadingIcon(FushiIcons.folder),
      title: Text(t.srs_donation_content_excluded_decks),
      subtitle: Text(
        n == 0
            ? t.srs_donation_content_excluded_decks_none
            : t.srs_donation_content_excluded_decks_count(n: n),
      ),
      trailing: const FushiIcon(FushiIcons.chevronRight),
      onTap: tree != null && _busy == _Busy.none
          ? () => srsRunLogged(
              'SrsDonationPage.excludedDecks',
              _pickExcludedDecks,
            )
          : null,
    );
  }

  /// 按旧文案捐过的人：词与查词数据要明确选一次，选定前不上传内容文件。
  Widget _contentDecisionCard(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool idle = _busy == _Busy.none && _store != null;
    return FushiCard(
      key: const ValueKey<String>('srs-donation-content-decision'),
      tone: FushiCardTone.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacing.gap,
        children: <Widget>[
          _heading(
            context,
            FushiIcons.lock,
            t.srs_donation_content_prompt_title,
          ),
          Text(t.srs_donation_content_prompt_body),
          Text(t.srs_donation_content_consent),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacing.gap,
            runSpacing: tokens.spacing.gap,
            children: <Widget>[
              FushiPressScale(
                child: FushiTextButton(
                  key: const ValueKey<String>('srs-donation-content-skip'),
                  onPressed: idle
                      ? () => srsRunLogged(
                          'SrsDonationPage.contentSkip',
                          () => _setContentChoice(
                            SrsDonationContentChoice.exclude,
                          ),
                        )
                      : null,
                  child: Text(t.srs_donation_content_prompt_skip),
                ),
              ),
              FushiPressScale(
                child: FushiFilledButton.icon(
                  key: const ValueKey<String>('srs-donation-content-include'),
                  onPressed: idle
                      ? () => srsRunLogged(
                          'SrsDonationPage.contentInclude',
                          _includeContentAndUpdate,
                        )
                      : null,
                  icon: const FushiIcon(FushiIcons.upload),
                  label: Text(t.srs_donation_content_prompt_include),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _actionArea(BuildContext context, SrsDonationPreview? preview) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 预览没到时不知道够不够门槛：按钮先禁用，也不提前说「不够」。
    final bool eligible =
        preview != null &&
        srsDonationPreviewEligible(
          preview,
          ref.read(srsDonationClockProvider)(),
        );
    final bool donated = _donated;
    final String? error = _error;
    final bool idle = _busy == _Busy.none;
    return Column(
      key: const ValueKey<String>('srs-donation-action'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        if (preview != null && !eligible)
          Text(
            t.srs_donation_below_threshold(
              reviews: kSrsDonationMinReviews,
              days: kSrsDonationMinDays,
            ),
            key: const ValueKey<String>('srs-donation-below-threshold'),
            style: context.fushiType.bodySmall,
          ),
        if (_busy == _Busy.exporting || _busy == _Busy.uploading) ...<Widget>[
          Text(
            _busy == _Busy.exporting
                ? t.srs_donation_exporting
                : t.srs_donation_uploading(
                    percent: ((_progress ?? 0) * 100).round(),
                  ),
          ),
          FushiLinearProgressIndicator(
            key: const ValueKey<String>('srs-donation-progress'),
            value: _busy == _Busy.uploading ? _progress : null,
          ),
        ],
        if (error != null)
          Text(
            t.srs_donation_failed(error: error),
            key: const ValueKey<String>('srs-donation-error'),
            style: context.fushiType.bodySmall.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            if (donated)
              FushiPressScale(
                child: FushiTextButton(
                  key: const ValueKey<String>('srs-donation-withdraw'),
                  onPressed: idle
                      ? () =>
                            srsRunLogged('SrsDonationPage.withdraw', _withdraw)
                      : null,
                  child: Text(t.srs_donation_withdraw),
                ),
              ),
            FushiPressScale(
              child: FushiFilledButton.icon(
                key: const ValueKey<String>('srs-donation-submit'),
                onPressed: idle && eligible
                    ? () => srsRunLogged('SrsDonationPage.donate', _donate)
                    : null,
                icon: FushiIcon(
                  error != null ? FushiIcons.refresh : FushiIcons.upload,
                ),
                label: Text(
                  error != null
                      ? t.retry
                      : donated
                      ? t.srs_donation_update
                      : t.srs_donation_donate,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
