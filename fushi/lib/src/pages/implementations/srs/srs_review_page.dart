/// 复习页：问题面 →「显示答案」→ 四个评分（带间隔预览）→ 下一张，直到当天做完。
///
/// - 键盘 / 手柄（只在本页焦点作用域里生效）按快捷键注册表的 [ShortcutScope.srsReview]
///   解析（设置 → 快捷键 →「SRS 复习」可改键，反馈 itlb0djDq6）。默认：空格 / Enter /
///   手柄 A = 显示答案，翻面后 = 「良好」；1–4 = 四个评分；R = 重播音频；Ctrl+Z = 撤销；
///   Ctrl+= / - / 0 = 卡面缩放。本页没解析中的键（Esc / Alt+← / 手柄 B）冒泡到根，由
///   universal 的「返回上一级」兜底。全局的裸空格中和（`global_navigation.dart` 的
///   `_neutralizeBareSpace`）挂在根上，本页的 [Focus.onKeyEvent] 更近、先消费，所以空格
///   只在复习页有「翻面 / 良好」的含义。
/// - WebView 卡面持有键盘焦点时，按键经键盘桥交回本页（键表按注册表当前绑定导出，
///   [srsReviewBridgeTokens]），与 Flutter 焦点路径同一个 `resolve`；焦点回收走
///   [PageFocusOwnership]（不裸调 requestFocus）。
/// - 卡面音频：当前卡所在牌组（取参数继承的 own 祖先，[SrsDeckTree.paramsOwner]）开着
///   「自动播放音频」时，出题 / 翻面自动按顺序播卡上的音频；「重播音频」随时手动再播（规则见
///   srs_card_autoplay.dart，对齐 Anki 按预设的 autoplay / replayq）。
/// - 撤销栈挂在 store 上（srs_review_undo.dart，退出复习页再进来仍可撤）：撤评分调 [SrsDbStore.undo]（别的设备已复习过这张卡时返回
///   false，提示后丢掉这一步）；撤暂停 / 埋卡 / 旗标 / 移牌组 / 编辑 = 再写一次
///   改回原值。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ViewFocusEvent;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        PointerDeviceKind,
        PointerDownEvent,
        PointerScrollEvent,
        PointerSignalEvent,
        kSecondaryMouseButton;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart' show SrsCardCacheRow;
import 'package:fushi_anki/fushi_anki_core.dart'
    show CardSourceLink, FushiCardBlock;
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_media_store.dart' show SrsMediaStore;
import 'package:fushi_engine/srs/srs_card_tts.dart'
    show SrsTtsSound, srsIsTtsSoundName;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_fushi_card_native_media.dart'
    show SrsCardNativeFallback;
import 'package:fushi_engine/srs/srs_rwkv_service.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/anki/card_source_origin.dart'
    show cardSourceKindIcon, cardSourceLinkOfFields;
import 'package:fushi/src/anki/card_source_router.dart'
    show cardSourceOpenerProvider;
import 'package:fushi/src/focus/page_focus_ownership.dart';
import 'package:fushi/src/second_screen/companion/companion_page_link.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/utils/components/content_language_picker.dart'
    show contentLanguageLabelOf;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_appearance_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_companion.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_settings_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_action.dart';
import 'package:fushi/src/pages/implementations/srs/srs_fushi_card_view.dart';
import 'package:fushi/src/pages/implementations/srs/srs_html_card_view.dart';
import 'package:fushi/src/pages/implementations/srs/srs_note_editor_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_rating_guide.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_edit_bar.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_gestures_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_layout_sheet.dart';
import 'package:fushi/src/pages/implementations/srs/srs_template_editor_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent, resolveSurfaceGamepadButton;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show SurfaceShortcutHit, resolveSurfaceShortcut;
import 'package:fushi/src/srs/srs_card_autoplay.dart';
import 'package:fushi/src/srs/srs_card_tts_audio.dart'
    show SrsTtsResolution, srsResolveTtsSound;
import 'package:fushi/src/srs/srs_fushi_card_media.dart';
import 'package:fushi/src/srs/srs_card_face_route.dart';
import 'package:fushi/src/srs/srs_fushi_card_plan.dart' show srsFushiCardPlan;
import 'package:fushi/src/srs/srs_html_card.dart';
import 'package:fushi/src/srs/srs_card_media.dart' show srsMediaNameFromUrl;
import 'package:fushi/src/srs/srs_change_note_type.dart';
import 'package:fushi/src/srs/srs_field_catalog.dart' as catalog;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_edit.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/srs/srs_review_layout.dart';
import 'package:fushi/src/srs/srs_review_tts.dart';
import 'package:fushi/src/srs/srs_review_undo.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart'
    show FushiBackdropPage;
import 'package:fushi/src/utils/adaptive/page_backdrop_style.dart'
    show PageBackdropPage;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/pages/implementations/srs/srs_load_error.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/srs/srs_navigation.dart';
import 'package:fushi/src/srs/srs_review_freshness.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';
import 'package:fushi/src/srs/srs_answer_timer.dart';
import 'package:fushi/src/stats/study_clock_run_gate.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_actions.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show dispatchClaimedMouseAction;

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 评分按钮上的间隔文案：按界面语言给单位（文案照 Anki 答题按钮：英文 m / h / d /
/// mo / y，中文 分钟 / 小时 / 天 / 个月 / 年），不再让「1m」与「11.1mo」混着读。
String srsIntervalLabel(({String amount, SrsIntervalUnit unit}) p) =>
    switch (p.unit) {
      SrsIntervalUnit.minutes => t.srs_interval_minutes(n: p.amount),
      SrsIntervalUnit.hours => t.srs_interval_hours(n: p.amount),
      SrsIntervalUnit.days => t.srs_interval_days(n: p.amount),
      SrsIntervalUnit.months => t.srs_interval_months(n: p.amount),
      SrsIntervalUnit.years => t.srs_interval_years(n: p.amount),
    };

/// 预取好的下一张（数据层：详情 + 渲染结果）。
class _PrefetchedCard {
  const _PrefetchedCard({
    required this.detail,
    required this.rendered,
    required this.audioOwner,
    required this.stamp,
  });

  final SrsCardDetail detail;
  final SrsRenderedCard? rendered;

  /// 这张卡的音频设置所在牌组（own 祖先）。
  final SrsDeckView? audioOwner;

  /// 读自库的哪一版（取用前按它判断还新不新鲜，见 `_takePrefetch`）。
  final SrsShownCardStamp stamp;

  _PrefetchedCard rebased(SrsStoreMark now) => _PrefetchedCard(
    detail: detail,
    rendered: rendered,
    audioOwner: audioOwner,
    stamp: stamp.rebased(now),
  );
}

/// 一张卡在复习页上的牌组上下文：音频设置所在牌组 + 读自库的哪一版。
typedef _CardContext = ({SrsDeckView? audioOwner, SrsShownCardStamp stamp});

/// 卡片菜单动作。
enum _CardAction {
  edit(ShortcutAction.srsReviewEditNote),
  deleteNote(ShortcutAction.srsReviewDeleteNote),
  flag(ShortcutAction.srsReviewFlag),
  bury(ShortcutAction.srsReviewBury),
  suspend(ShortcutAction.srsReviewSuspend),
  move(ShortcutAction.srsReviewMove),
  reset(ShortcutAction.srsReviewReset);

  const _CardAction(this.shortcut);
  final ShortcutAction shortcut;
}

class SrsReviewPage extends ConsumerStatefulWidget {
  const SrsReviewPage({
    super.key,
    required this.deckId,
    required this.deckName,
    this.custom,
  });

  final String deckId;
  final String deckName;

  /// 自定义学习的临时会话（[SrsCustomStudy]）：出卡换成会话的选卡条件（Rust 排队内核），作答照常排程；
  /// null = 正常复习。
  final SrsCustomStudy? custom;

  /// 集成测试探针：打开首张卡的各阶段（null = 不记）。
  @visibleForTesting
  static void Function(String phase)? debugPhase;

  @override
  ConsumerState<SrsReviewPage> createState() => _SrsReviewPageState();
}

/// 复习页卡面键盘桥要交回 Dart 的 token（[InputBinding.bridgeToken]），按注册表**当前**
/// 绑定导出而不是写死：[ShortcutScope.srsReview] 的全部键盘绑定 + 「返回上一级」
/// （universal 的 globalBack，WebView 持焦时 Esc 也要能退出复习）+ `Escape`（查词弹窗
/// 关一层，用户把返回键改走了也照样要）。去重、保持顺序。
List<String> srsReviewBridgeTokens(FushiShortcutRegistry registry) {
  final List<String> tokens = <String>[];
  void add(String token) {
    if (!tokens.contains(token)) tokens.add(token);
  }

  for (final ShortcutAction action in <ShortcutAction>[
    ...ShortcutAction.actionsForScope(ShortcutScope.srsReview),
    ShortcutAction.globalBack,
  ]) {
    for (final InputBinding binding
        in registry.bindingsFor(action).keyboardBindings) {
      add(binding.bridgeToken);
    }
  }
  add('Escape');
  return tokens;
}

/// 卡面键桥的 `popupKeys`：查词弹窗自己四个动作的键（BUG-5968：卡面持焦时弹窗的键也要
/// 回到 Dart），**只在有可见弹窗时**截获——卡片模板脚本平时照常收到这些键。已在
/// [srsReviewBridgeTokens] 里的不重复。
List<String> srsReviewPopupBridgeTokens(FushiShortcutRegistry registry) {
  final List<String> always = srsReviewBridgeTokens(registry);
  final List<String> tokens = <String>[];
  for (final ShortcutAction action in ShortcutAction.actionsForScope(
    ShortcutScope.dictionaryPopup,
  )) {
    for (final InputBinding binding
        in registry.bindingsFor(action).keyboardBindings) {
      final String token = binding.bridgeToken;
      if (!always.contains(token) && !tokens.contains(token)) tokens.add(token);
    }
  }
  return tokens;
}

/// 卡面缩放：每档 10%，范围 60%–200%。
const double _kZoomStep = 0.1;
const double _kZoomMin = 0.6;
const double _kZoomMax = 2.0;

class _SrsReviewPageState extends ConsumerState<SrsReviewPage>
    with WidgetsBindingObserver, StateResourceScope<SrsReviewPage> {
  /// 卡面缩放（Ctrl / ⌘ + 滚轮、Ctrl + 加减号 / 0）：原生区按倍率放大文字，WebView
  /// 走页面 `zoom`（随主题样式原地更新，不重放卡片）。持久化为偏好，下次打开沿用。
  void _setZoom(double value) {
    final double z =
        (value.clamp(_kZoomMin, _kZoomMax) * 20).roundToDouble() / 20;
    if ((z - ref.read(srsReviewZoomProvider)).abs() < 0.001) return;
    unawaited(ref.read(preferencesRepositoryProvider).setSrsReviewZoom(z));
  }

  void _zoomBy(double delta) =>
      _setZoom(ref.read(srsReviewZoomProvider) + delta);

  /// 滚轮一格放大 / 缩小一档（向上 = 放大，与浏览器一致）。
  void _zoomWheel(double deltaY) {
    if (deltaY == 0) return;
    _zoomBy(deltaY < 0 ? _kZoomStep : -_kZoomStep);
  }

  final FocusNode _focusNode = FocusNode(debugLabel: 'srs-review');
  late final PageFocusOwnership _focusOwnership = PageFocusOwnership(
    node: _focusNode,
    // 本页之上压着对话框 / 菜单 / 编辑页时不抢焦点。
    canOwn: (FocusReclaimCause cause) =>
        mounted && (ModalRoute.of(context)?.isCurrent ?? false),
  );

  /// 卡面查词（点词 / 悬停 → 查词弹窗，弹窗里继续嵌套查）。弹窗开着时空格 / Enter /
  /// 数字键不翻面、不评分（[SrsCardLookupController.guardKey]）。
  final SrsCardLookupController _lookup = SrsCardLookupController();

  SrsCollection? _store;
  bool _loading = true;
  bool _busy = false;
  bool _finished = false;
  Object? _error;

  /// Discord 动态的「在复习闪卡」来源（`presence_hub.dart`）。只报牌组语言与剩余张数（D7：
  /// 不报连胜 / 保持率）；每答一张计数就变，hub 据此判「人还在」。
  final PresenceSlot _presence = PresenceHub.instance.open();
  final DateTime _presenceStartedAt = DateTime.now();

  /// 把动态对齐到剩余张数；排空了（复习完）就清空。牌组没有自己的语言，复习页给卡面
  /// 用的是默认内容语言，这里同口径。
  void _syncPresence() {
    // 计数可能在本页卸载后的 await 回来才落（`ref` 那时已不可读）。
    if (!mounted || _presence.isClosed) return;
    final int left = _newCount + _learnCount + _reviewCount;
    if (left <= 0) {
      _presence.update(null);
      return;
    }
    final String language = ref.read(appProvider).defaultContentLanguage;
    _presence.update(
      PresenceActivity(
        kind: PresenceKind.review,
        subject: const PresenceReviewSubject(),
        title: '',
        progress: PresenceReviewProgress(
          language: language.isEmpty ? null : srsPresenceLanguageName(language),
          cardsLeft: left,
        ),
        startedAt: _presenceStartedAt,
      ),
    );
  }

  /// 队列空了之后，库在本页之外变了（同步拉入新卡、别处取消暂停 / 改期）又排得出卡：「复习完」页给一个回到复习的
  /// 入口（[_recheckFinished]），不自动把卡塞到用户眼前。只在 [_finished] 时有意义，出卡 / 再次排空时清掉。
  bool _moreDue = false;

  /// 「复习完」时等下一张卡自己到点（[SrsStudyState.wakeIn]：RWKV 间隔守卫只差时间的卡解除、学习卡进入提前窗口）
  /// 的计时器：到点按库重排一次（[_recheckFinished]），排得出就亮出「继续」（[_moreDue]），排程不变。应用内反馈
  /// LAk5vHGWUe：以前「复习完」只在库变化时重查，几十秒后到期的卡要退出再进才看得到。
  Timer? _wakeTimer;

  /// 队列空了是因为 RWKV 还没准备好（[SrsStudyState.rwkvPending]）：RWKV 牌组的复习卡不退回按 FSRS-7 的到期日
  /// 出，这里显示 RWKV 的准备 / 失败状态，就绪后自动重新排队（[_onRwkvStatus]）。
  bool _rwkvPending = false;
  SrsRwkvStatusSource? _rwkv;
  SrsRwkvStatus? _rwkvStatus;
  StreamSubscription<SrsRwkvStatus>? _rwkvSubscription;

  /// 悬浮顶栏（[srsReviewChromeFloatingProvider]，默认开）当前是否被唤出。默认收起；
  /// 点卡面空白 / 右键在唤出与收起间切换，不自动收起（与小说、漫画阅读器同一口径：
  /// 点击是唯一的开关）。固定页头时不用它。
  bool _chromeShown = false;

  /// 浮在卡面上的底栏（显示答案 / 评分 / 重播行，含底部安全区）的实测高度：整面
  /// WebView 卡面停在它上沿，原生卡面把它当底部滚动内边距（见 [_buildCard]）。
  double _bottomBarHeight = 0;

  /// 同一高度的可监听版本，交给原生卡面（身份不变，不进卡面缓存键，见 [_cardFace]）。
  final ValueNotifier<double> _bottomBarInset = ValueNotifier<double>(0);

  /// 卡面区域（单击分区按它横向三等分）。
  final GlobalKey _cardSurfaceKey = GlobalKey(debugLabel: 'srs-card-surface');

  /// 滑动途中的视觉反馈（卡面跟手位移 + 松手会执行的动作提示）；null = 没在滑。
  final ValueNotifier<SrsSwipeHint?> _swipeHint = ValueNotifier<SrsSwipeHint?>(
    null,
  );

  SrsCardDetail? _detail;
  SrsRenderedCard? _rendered;
  SrsAnswerPreview? _preview;
  SrsDayContext? _day;
  bool _showingAnswer = false;

  /// 这张卡的作答计时（总用时 + 翻面前用时）。切后台 / 窗口失焦 / 被别的页面或对话框盖住时停表（[_answerClockGate]），
  /// 与漫画 / PDF 学习计时同一份判据。
  final SrsAnswerTimer _answerClock = SrsAnswerTimer();
  late final StudyClockRunGate _answerClockGate = StudyClockRunGate(
    apply: _answerClock.setMayRun,
  );

  int _newCount = 0;
  int _learnCount = 0;
  int _reviewCount = 0;

  /// 牌组按分钟计复习上限时今天还剩的复习分钟（[SrsDeckSummary.reviewMinutesLeft]），顶栏到期一格显示它。
  int? _reviewMinutesLeft;

  /// 到期数含 RWKV 牌组的卡（[SrsDeckSummary.rwkvScheduled]），是估计值。准备中时它们没算进来，不算。
  bool _reviewEstimated = false;

  /// 每日上限截断前的合格数（[SrsDeckSummary.reviewEligible]）。
  int? _reviewEligible;

  /// 到期一格：顶栏、伴屏与「复习完」页的原因说明同一份。
  SrsReviewCell get _reviewCell => SrsReviewCell(
    due: _reviewCount,
    minutesLeft: _reviewMinutesLeft,
    estimated: _reviewEstimated,
    eligible: _reviewEligible,
  );

  /// 牌组当前的全名（随计数一起现读；复习中在牌组设置里改了名立即换标题）。
  String? _deckTitle;

  String get _title => widget.custom == null
      ? _deckTitle ?? widget.deckName
      : '${t.srs_custom_study_title} · ${_deckTitle ?? widget.deckName}';

  /// 复习时编辑：卡面上最后一次选中的文字（换卡清空；[SrsCardFace.onEditSelection]）。
  SrsCardSelection? _editSelection;

  /// 自定义学习会话的进度（[SrsStudyState.custom]，随每次排队更新）。
  SrsCustomStudyProgress? _customProgress;
  int _reviewedThisSession = 0;
  final Object _ratingSession = Object();

  /// 撤销栈挂在 store 上（[SrsReviewUndoStack]），退出复习页再进来照样能撤上一次评分
  /// （反馈 gvyN7EzzDD；以前是本 State 的字段，dispose 即丢）。
  SrsReviewUndoStack? get _undoStack {
    final SrsCollection? store = _store;
    return store == null ? null : SrsReviewUndoStack.of(store);
  }

  bool get _canUndo => _undoStack?.isNotEmpty ?? false;

  /// 最近一次评分的结果（反馈 fiTLYrWbDW：点完评分界面直接换下一张，看不出点的是哪一档）。
  /// 下一张的问题面上方显示「已评：良好 · 3 天后到期」，翻面 / 撤销时收起
  /// （[SrsRatedFeedbackChip]）。[SrsRatedFeedback.serial] 每次评分递增，连续两次同档也重放进场。
  SrsRatedFeedback? _lastRated;
  int _ratedSerial = 0;

  void _pushUndo(SrsReviewUndoStep step) => _undoStack?.push(step);

  /// 一次可撤销写入压一步（没改动 = 凭据为空，不压）。
  void _pushEdits(String cardId, SrsEditUndo undo) {
    if (undo.isNotEmpty) {
      _pushUndo(SrsReviewUndoStep(cardId: cardId, edits: undo));
    }
  }

  /// 卡面音频的自动播放 / 重播序列（换卡、翻面、离开本页都会打断）。
  ///
  /// 在 [initState] 里建好：以前是惰性初始化，首张卡还没出来就离开本页时它第一次被读是在
  /// [dispose] 里，`ref.read` 在卸载中抛错，`super.dispose()` 被跳过、State 永远 mounted。
  late final SrsCardAudioSequencer _audio;

  /// 当前卡的音频设置来自哪个牌组（卡所在牌组的 own 祖先）；随换卡 / 改设置重读。
  SrsDeckView? _audioOwner;

  /// 本页焦点取证（OO3O-3ljda：macOS 上点过卡面后空格失灵）：Flutter 焦点离开 / 回到本页、
  /// 窗口视图焦点变化各记一条，封顶 [_kMaxFocusReports] 条免得刷满诊断日志。与卡面的
  /// `SrsWebCardFace.keyNotBridged`（页面收到了键却没交回）合起来能分清键落在了哪一层。
  int _focusReports = 0;
  static const int _kMaxFocusReports = 12;
  bool? _lastPageFocus;

  void _reportFocus(String what) {
    if (_focusReports >= _kMaxFocusReports) return;
    _focusReports++;
    ErrorLogService.instance.logDiagnostic(
      'SrsReviewPage.focus',
      '$what (primary=${FocusManager.instance.primaryFocus?.debugLabel})',
    );
  }

  void _onPageFocusChanged() {
    final bool has = _focusNode.hasFocus;
    if (_lastPageFocus == has) return;
    final bool first = _lastPageFocus == null;
    _lastPageFocus = has;
    if (first && has) return;
    _reportFocus(has ? 'page focus regained' : 'page focus lost');
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    _reportFocus('view ${event.viewId} ${event.state.name}');
  }

  /// 当前卡上引用了、但媒体库里没有的文件（换卡后异步探一次）：不给它们出重播键，自动
  /// 播放也跳过（#15）。
  Set<String> _missingMedia = const <String>{};

  /// 整面 WebView 卡面上报的「这一面看得见的发音键」（[SrsCardFace.onVisibleSounds]）：
  /// 问题面 / 答案面各一份，只属于 [_pageSoundsCard] 这张卡；null = 那一面还没上报。
  String? _pageSoundsCard;
  List<String>? _pageQuestionSounds;
  List<String>? _pageAnswerSounds;

  /// 这一面该自动播、但页面还没上报可见发音：等上报到了再播。
  bool _autoplayPending = false;

  /// 「正在复习」计数（[srsActiveReviewSessionsProvider]：本机是 runtime 监听的那个，远程作用域里是作用域自己的）。
  late final ValueNotifier<int> _activeSessions;

  /// 库的变更流入口（initState 里取：dispose 时不能再碰 ref）。
  late final SrsStoreChangeFeed _changeFeed;

  /// 正在显示的这张读自库的哪一版（[_syncWithStore] 据此判断库的变化关不关它的事）。
  SrsShownCardStamp? _stamp;

  /// [_syncWithStore] 的串行化：在跑的那一轮，以及跑的途中又来了请求（跑完再对一轮）。
  Future<void>? _syncRun;
  bool _syncRequested = false;

  @override
  void initState() {
    super.initState();
    // Discord 动态槽位随本页撤销（initState 半途抛错时 dispose 不会来）。
    onTeardown(_presence.close);
    _audio = SrsCardAudioSequencer(
      ref.read(srsCardAudioOutputProvider),
      onPlayingChanged: (bool playing) =>
          DesktopAudioPlayback.holdLearningSequence(this, active: playing),
    );
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    _answerClockGate.setLifecycleStopped(
      _lifecycleStopsAnswerClock(WidgetsBinding.instance.lifecycleState),
    );
    _focusNode.addListener(_onPageFocusChanged);
    // 正在复习：自动优化让路（在跑的那一轮立即取消，见 srs_optimization_scheduler.dart）。
    _activeSessions = ref.read(srsActiveReviewSessionsProvider);
    _activeSessions.value++;
    _changeFeed = ref.read(srsStoreChangeFeedProvider.notifier);
    // 库在本页之外变了（同步拉入、操作目录 / AI 写入、压在上面的页面写入）：listen 而不是 watch——修订号
    // 一跳不重建本页，由 [_syncWithStore] 判断关不关正在显示的卡。
    ref.listenManual<int>(
      srsDeckCountsRevisionProvider,
      (int? previous, int next) =>
          srsRunLogged('SrsReviewPage.syncWithStore', _syncWithStore),
    );
    // 「复习选项 › 朗读」里改了影响卡面渲染的开关（认 `{{tts}}` / 没有音频的字段出朗读键）：
    // 预取的下一张按旧选项渲染，作废；当前这张原地重渲。
    ref.listenManual<SrsCardTtsOptions>(
      srsReviewTtsProvider.select((SrsReviewTts v) => v.renderOptions),
      (SrsCardTtsOptions? previous, SrsCardTtsOptions next) {
        if (previous == next) return;
        _prefetch = null;
        srsRunLogged('SrsReviewPage.reloadForTts', _reloadCurrent);
      },
    );
    _companion.startSnapshots(_companionSnapshot);
    unawaited(_start());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _companionRoute = ModalRoute.of(context);
    _answerClockGate.attach(_companionRoute);
    _claimCompanion(force: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // 切到别的 app / 浏览器标签页、最小化、窗口失焦：作答计时停表，回来接着走（切走的时间不算作答用时）。
    _answerClockGate.setLifecycleStopped(_lifecycleStopsAnswerClock(state));
  }

  /// 哪些生命周期状态下作答计时不走：只有 resumed（前台且有焦点）计时；null（还没报过）按前台算。
  static bool _lifecycleStopsAnswerClock(AppLifecycleState? state) =>
      state != null && state != AppLifecycleState.resumed;

  @override
  void dispose() {
    _wakeTimer?.cancel();
    _companion.dispose();
    unawaited(_rwkvSubscription?.cancel());
    // 本页的评分压着没让列表重读（[_guarded]）：退出时补一次（没评分也发：列表回到屏上，到期数随时间走）。
    // 晚一个微任务——dispose 途中不能改 provider。
    final SrsStoreChangeFeed feed = _changeFeed;
    scheduleMicrotask(() => feed.settle(resurfaced: true));
    _activeSessions.value--;
    _answerClockGate.dispose();
    _focusNode.removeListener(_onPageFocusChanged);
    _lookup.dispose();
    srsRunLogged('SrsReviewPage.stopAudio', _audio.cancel);
    _focusNode.dispose();
    _bottomBarInset.dispose();
    _swipeHint.dispose();
    super.dispose();
  }

  /// 加载失败后重试：还没拿到库就从头来（[_start]），拿到了就重新排队出卡（远程库连不上 / 回包不合契约后，
  /// 主机恢复了点这里接着复习）。
  void _retryLoad() {
    setState(() {
      _loading = true;
      _error = null;
    });
    if (_store == null) {
      // 库没打开成：作废缓存着失败的 provider，[_start] 才会真的重开一次。
      retrySrsStoreOpen(ref);
      unawaited(_start());
    } else {
      unawaited(_loadNext());
    }
  }

  Future<void> _start() async {
    final SrsCollection? store;
    try {
      store = await readSrsCollection(ref);
    } on Exception catch (e, stack) {
      // 打开失败：原样交给错误态（[SrsLoadErrorView] 出可读说明 + 重试），不再报成「内核不可用」。
      ErrorLogService.instance.log('SrsReviewPage.openStore', e, stack);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e;
        });
      }
      return;
    }
    if (!mounted) return;
    if (store == null) {
      // 这里没有复习库（模块关着 / 存储此刻不可用）。
      setState(() {
        _loading = false;
        _error = t.module_disabled_hint;
      });
      return;
    }
    _store = store;
    // 先把 RWKV 服务装配到 store 上（[SrsDbStore.rwkv]）再排第一次队：没装配的 store 会把 RWKV 牌组当成
    // 「宿主没有 RWKV」按到期日排。
    SrsRwkvStatusSource? rwkv;
    try {
      // 本机复习：就是 RWKV 服务（[srsRwkvServiceProvider]，读它即完成装配）；远程复习：主机状态的影子。
      rwkv = await ref.read(srsRwkvStatusProvider.future);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsReviewPage.rwkv', e, stack);
    }
    if (!mounted) return;
    _rwkv = rwkv;
    _rwkvStatus = rwkv?.status;
    final StreamSubscription<SrsRwkvStatus>? rwkvSubscription = rwkv
        ?.statusChanges
        .listen(_onRwkvStatus);
    _rwkvSubscription = rwkvSubscription == null
        ? null
        : ownSubscription(rwkvSubscription, slot: #rwkv);
    SrsReviewPage.debugPhase?.call('store');
    await _loadNext();
  }

  void _onRwkvStatus(SrsRwkvStatus status) {
    if (!mounted) return;
    setState(() => _rwkvStatus = status);
    // 等的就是它：就绪后重新排队，RWKV 牌组的复习卡按 RWKV 回忆率出（今天答过的按此刻 R，其余按今天结束时的 R）。
    if (status.phase == SrsRwkvPhase.ready && _finished && _rwkvPending) {
      unawaited(_loadNext());
    }
  }

  Future<SrsDeckSummary?> _deckSummary() async {
    final SrsCustomStudy? custom = widget.custom;
    if (custom == null) return _store!.deckSummary(widget.deckId);
    // 自定义学习：进度只有排队结果里有（同一次命令也给计数）。
    final SrsStudyState? s = await _store!.studyState(
      widget.deckId,
      custom: custom,
    );
    _customProgress = s?.custom;
    return s?.summary;
  }

  void _applyCounts(SrsDeckSummary? sum) {
    _newCount = sum?.newCount ?? 0;
    _learnCount = sum?.learnCount ?? 0;
    _reviewCount = sum?.reviewCount ?? 0;
    _reviewMinutesLeft = sum?.reviewMinutesLeft;
    final bool pending = sum?.rwkvPending ?? false;
    _reviewEstimated = sum != null && SrsReviewCell.ofDeck(sum).showsEstimate;
    _reviewEligible = pending ? null : sum?.reviewEligible;
    _deckTitle = sum?.fullName;
    _syncPresence();
  }

  Future<void> _refreshCounts() async => _applyCounts(await _deckSummary());

  /// 显示当前卡时在后台取好的「下一张」候选（只在评分后消费，见 [_loadNext]）。
  Future<_PrefetchedCard?>? _prefetch;

  /// 每显示一张卡 +1：后台补算（计数 / 预览）只落到它出发时的那张卡上。
  int _shownGeneration = 0;

  /// 后台预取「当前这张之外的下一张」并渲染好（数据层）。排程不变：真正的下一张
  /// 仍由评分后的排队（[SrsDbStore.answerAndStudy]）决定，预取只是它的猜测，不一致就丢。
  ///
  /// [afterKnown]：排出当前这张的那次排队已经顺带排好了它之后的一张（[SrsStudyState.after]，可能为 null =
  /// 没有了），直接用，不再发一次排队。
  void _startPrefetch(
    String currentCardId, {
    bool afterKnown = false,
    String? after,
  }) {
    final SrsCollection? store = _store;
    if (store == null) {
      _prefetch = null;
      return;
    }
    _prefetch = () async {
      try {
        SrsReviewPage.debugPhase?.call('prefetch:begin');
        final String? id = afterKnown
            ? after
            : await store.nextCard(
                widget.deckId,
                exclude: <String>{currentCardId},
                custom: widget.custom,
              );
        SrsReviewPage.debugPhase?.call('prefetch:nextCard');
        if (id == null) return null;
        final SrsStoreMark mark = SrsStoreMark.of(store);
        final SrsCardDetail? detail = await store.cardDetail(id);
        SrsReviewPage.debugPhase?.call('prefetch:detail');
        if (detail == null) return null;
        final SrsRenderedCard? rendered = await store.renderCard(
          id,
          detail: detail,
          tts: _ttsRenderOptions,
        );
        SrsReviewPage.debugPhase?.call('prefetch:render');
        // 卡面预处理（媒体改写、抽样式、样式哈希）趁出题间隙算好，换卡时全命中。
        if (rendered != null) {
          srsWarmCardFace(
            css: rendered.css,
            bodies: <String>[
              rendered.question,
              rendered.answer,
              ?rendered.fushiCardDefinitions,
            ],
          );
          // 卡面路线（原生 HTML / 区块判据，按内容记忆）同样提前算好。
          _routeOf(rendered, detail);
          SrsReviewPage.debugPhase?.call('prefetch:warm');
        }
        final _CardContext ctx = await _cardContextOf(store, detail, mark);
        return _PrefetchedCard(
          detail: detail,
          rendered: rendered,
          audioOwner: ctx.audioOwner,
          stamp: ctx.stamp,
        );
      } on Exception catch (e, stack) {
        ErrorLogService.instance.log('SrsReviewPage.prefetch', e, stack);
        return null;
      }
    }();
  }

  /// 预取的卡还能不能直接用：必须正是排程选出的 [id]，且预取之后库里没有关它显示的变化——卡片行、笔记字段、
  /// 笔记类型（模板 / CSS）、牌组设置（[srsShownCardStale]；以前只比卡片行，同步 / 别处改了笔记或模板照样
  /// 拿旧内容上屏）。有变化就按常规路径重取。
  Future<_PrefetchedCard?> _takePrefetch(
    Future<_PrefetchedCard?>? pending,
    String id,
  ) async {
    if (pending == null) return null;
    final _PrefetchedCard? hit = await pending;
    if (hit == null || hit.detail.card.id != id) return null;
    final SrsCollection store = _store!;
    // 先记版本再比：比的途中落库的写入留给下一次 [_syncWithStore]。
    final SrsStoreMark now = SrsStoreMark.of(store);
    if (await srsShownCardStale(
      store,
      hit.stamp,
      reviewDeckId: widget.deckId,
    )) {
      return null;
    }
    return hit.rebased(now);
  }

  /// 取下一张（或 [cardId] 指定的那张，撤销后回到被撤的卡）并显示问题面。
  ///
  /// [usePrefetch]：评分后的常规前进。排程选出的下一张正是预取的那张时直接显示
  /// 预取好的内容，间隔预览随后在后台补齐（预览只在翻面后才看得到）。
  ///
  /// [planned]：评分时已在同一次命令里排好的队（下一张 + 计数 + 再下一张）；没给且没指定 [cardId] 时
  /// 这里排一次（[SrsDbStore.studyState]，一次命令）。计数、下一张、预取的猜测都出自这一次排队。
  Future<void> _loadNext({
    String? cardId,
    bool usePrefetch = false,
    SrsStudyState? planned,
  }) async {
    final SrsCollection? store = _store;
    if (store == null) return;
    final Future<_PrefetchedCard?>? pending = usePrefetch ? _prefetch : null;
    _prefetch = null;
    try {
      final SrsStudyState? plan =
          planned ??
          (cardId == null
              ? await store.studyState(widget.deckId, custom: widget.custom)
              : null);
      if (plan != null && widget.custom != null) {
        _customProgress = plan.custom;
      }
      final String? id = cardId ?? plan?.next;
      // 排队给的「再下一张」只对它排出的那张有效（指定了 [cardId] 时不是）。
      final bool afterKnown = cardId == null && plan != null;
      if (id == null) {
        if (plan != null) {
          _applyCounts(plan.summary);
        } else {
          await _refreshCounts();
        }
        if (!mounted) return;
        final bool rwkvPending = plan?.rwkvPending ?? false;
        setState(() {
          _loading = false;
          _finished = true;
          _moreDue = false;
          _rwkvPending = rwkvPending;
          // 状态以服务此刻的为准：等排队结果的途中发来的事件（例如打分失败转「出错」）已被 [_onRwkvStatus]
          // 记下，这里再对一次，免得界面停在排队前的阶段。
          _rwkvStatus = _rwkv?.status ?? _rwkvStatus;
          _detail = null;
          _rendered = null;
          _preview = null;
        });
        srsRunLogged('SrsReviewPage.stopAudio', _audio.cancel);
        _armWake(plan?.wakeIn);
        // 「就绪」可能在这次排队等结果时就已经来过：那时 [_finished] 还是 false，[_onRwkvStatus] 不重排，
        // 之后也不会再有就绪事件——页面会一直停在「等 RWKV」。所以 pending 落定后当场看一次服务：已就绪就
        // 重排。不会空转：服务就绪时打分失败会转「出错」（RWKV 排程内核，native/fushi_rwkv 的 sched），store 也不会
        // 在 RWKV 就绪且打分成功时报 pending，所以「就绪 + pending」只可能是这个竞态。
        if (rwkvPending && (_rwkv?.ready ?? false)) {
          await _loadNext();
        }
        return;
      }
      final _PrefetchedCard? hit = await _takePrefetch(pending, id);
      if (hit != null) {
        if (!mounted) return;
        if (plan != null) _applyCounts(plan.summary);
        _show(
          hit.detail,
          hit.rendered,
          preview: null,
          day: _day,
          audioOwner: hit.audioOwner,
          stamp: hit.stamp,
          afterKnown: afterKnown,
          after: plan?.after,
        );
        unawaited(_completeShown(id, _shownGeneration, counted: plan != null));
        return;
      }
      SrsReviewPage.debugPhase?.call('nextCard');
      if (plan != null) {
        _applyCounts(plan.summary);
      } else {
        await _refreshCounts();
      }
      SrsReviewPage.debugPhase?.call('counts');
      final SrsStoreMark mark = SrsStoreMark.of(store);
      final SrsCardDetail? detail = await store.cardDetail(id);
      final SrsRenderedCard? rendered = detail == null
          ? null
          : await store.renderCard(id, detail: detail, tts: _ttsRenderOptions);
      SrsReviewPage.debugPhase?.call('render');
      if (detail == null) {
        // 排程选中的卡读不到（例如刚被同步删掉）：报错，不把 null 当「还在读」——
        // 加载指示只认 detail == null，静默转圈且「显示答案」永远禁用。
        throw SrsUnavailableException.missing('scheduled card $id');
      }
      final _CardContext ctx = await _cardContextOf(store, detail, mark);
      if (!mounted) return;
      // 问题面只要卡片内容：间隔预览（只在翻面后的评分键上）与日界在卡面上屏后补齐，
      // 与预取命中同一条路径（[_completeShown]），不挡首张卡。
      _show(
        detail,
        rendered,
        preview: null,
        day: _day,
        audioOwner: ctx.audioOwner,
        stamp: ctx.stamp,
        afterKnown: afterKnown,
        after: plan?.after,
      );
      unawaited(_completeShown(id, _shownGeneration, counted: true));
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsReviewPage.loadNext', e, stack);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e;
        });
      }
    }
  }

  /// 显示一张卡的问题面，并开始预取它之后的那张。
  void _show(
    SrsCardDetail? detail,
    SrsRenderedCard? rendered, {
    required SrsAnswerPreview? preview,
    required SrsDayContext? day,
    required SrsDeckView? audioOwner,
    required SrsShownCardStamp? stamp,
    bool afterKnown = false,
    String? after,
  }) {
    _shownGeneration++;
    _stamp = stamp;
    _armWake(null);
    SrsReviewPage.debugPhase?.call('show');
    // 换卡：上一张卡上查的词弹窗收起。
    _lookup.closeAll();
    setState(() {
      _loading = false;
      _finished = false;
      _moreDue = false;
      _error = null;
      _detail = detail;
      _rendered = rendered;
      _preview = preview;
      _day = day;
      _audioOwner = audioOwner;
      _showingAnswer = false;
      _missingMedia = const <String>{};
      _editSelection = null;
      // 换了一张卡：上一张卡页面上报的可见发音作废（同一张卡重新上屏时卡面不一定重报，留着）。
      if (_pageSoundsCard != detail?.card.id) {
        _pageSoundsCard = null;
        _pageQuestionSounds = null;
        _pageAnswerSounds = null;
      }
    });
    unawaited(_probeMedia(_shownGeneration));
    if (detail == null) {
      _answerClock.finish();
    } else {
      _answerClock.startCard();
    }
    _autoplayAudio();
    // 换卡后卡面先 build 完再收回（reclaimAfterFrame 自己把帧要出来，BUG-1168）。
    _focusOwnership.reclaimAfterFrame(FocusReclaimCause.contentReady);
    if (detail != null) {
      _startPrefetch(detail.card.id, afterKnown: afterKnown, after: after);
    }
  }

  /// 上屏后补齐间隔预览与日界（只落到仍在显示的那张卡上）；[counted] = 计数已随排队拿到，不再数一遍。
  Future<void> _completeShown(
    String cardId,
    int generation, {
    bool counted = false,
  }) async {
    final SrsCollection? store = _store;
    if (store == null) return;
    try {
      final SrsDeckSummary? sum = counted ? null : await _deckSummary();
      SrsReviewPage.debugPhase?.call('deckSummary');
      final SrsDayContext day = await store.dayContext();
      final SrsAnswerPreview preview = await store.preview(cardId);
      SrsReviewPage.debugPhase?.call('preview');
      if (!mounted || generation != _shownGeneration) return;
      setState(() {
        if (!counted) _applyCounts(sum);
        _day = day;
        _preview = preview;
      });
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsReviewPage.completeShown', e, stack);
    }
  }

  /// 本页里的写操作统一入口：串行、出错留痕。
  ///
  /// 写入经 [SrsStoreChangeFeed.quietly]：库照常发事件、互联推送照常收到，但不叫醒列表——本页压在牌组列表 / 首页
  /// 之上，叫醒它们就是每评一张卡整库重算一遍计数、把看不见的列表整页重建两三次，正撞在下一张卡上屏的那几帧
  /// （实测 Windows debug：每次评分 1.5 s 内重建约 9500 个 element，其中约 7000 个是被盖住的牌组列表）。
  /// 欠下的那一次重读在本页退出时补（[dispose] 里的 [SrsStoreChangeFeed.settle]），不靠各个入口（牌组列表、首页
  /// 复习条、导航速览、桌面小组件）记得。
  Future<void> _guarded(String where, Future<void> Function() body) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _changeFeed.quietly(body);
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsReviewPage.$where', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showAnswer() {
    if (_detail == null || _showingAnswer) return;
    setState(() {
      _showingAnswer = true;
      _lastRated = null;
    });
    _answerClock.flip();
    _autoplayAudio();
  }

  // ------------------------------------------------------------------ 卡面音频

  /// 卡的牌组上下文（同一份牌组树读出）：音频设置所在牌组 = 卡所在牌组的 own 祖先（与算法 / 记忆率同一条
  /// 继承）；以及这张卡读自库的哪一版（[mark] 是读 [detail] 之前记下的）。
  Future<_CardContext> _cardContextOf(
    SrsCollection store,
    SrsCardDetail detail,
    SrsStoreMark mark,
  ) async {
    final SrsDeckTree tree = await store.deckTree();
    final String deckId = tree.effectiveDeckOf(
      detail.card.deckId,
      fallback: store.defaultDeckId,
    );
    return (
      audioOwner: tree[deckId] == null ? null : tree.paramsOwner(deckId),
      stamp: SrsShownCardStamp.of(
        mark,
        detail,
        tree,
        reviewDeckId: widget.deckId,
        defaultDeckId: store.defaultDeckId,
      ),
    );
  }

  /// 牌组没读到时按缺省（开），与 [SrsDeckView] 的缺省一致。
  bool get _autoplayEnabled => _audioOwner?.autoplayAudio ?? true;
  bool get _replayIncludesQuestion => _audioOwner?.replayQuestionAudio ?? true;

  /// 一张卡两面的媒体清单（问题面、答案面，按卡面从上到下的顺序，保留重复以便按次数
  /// 扣掉 `{{FrontSide}}` 带过来的）。
  ///
  /// 只收卡面上**看得见**的（HrB0STYm3E），与卡面同一来源：
  /// - 原生 Fushi 卡面：[srsFushiCardPlan]（字段 + 外观区块显隐），与 `SrsFushiCardView` 画发音键
  ///   / 片段用的是同一份计划——关了「显示图片」的片段、没画出来的例句块里的例句音频都不在里面；
  ///   释义区里词典自带的音频、模板复制的多份容器也不是卡面上的按钮（#15）。
  /// - 整面 WebView 卡面：页面渲染后上报的可见发音键（[SrsCardFace.onVisibleSounds]），不再用
  ///   正则扫整张 HTML（CSS 隐藏的容器、收起的 `<details>` 里的也会被扫进来）。还没上报的那一面
  ///   按空算，两处例外（都不依赖「上报赶在翻面之前」这种时序）：
  ///   - 答案面已上报、问题面清单却没有（慢卡：问题面卡片脚本还没跑完用户就翻面了，问题面那次
  ///     上报被换卡作废、之后也不会再来）：问题面退回问题 HTML 的 `[sound:]` 作扣减基准，
  ///     `{{FrontSide}}` 带过来的正面音频不被当成答案新出现的再自动播 / 重播一遍。
  ///   - [layout]（底栏逐段键排键位）且答案面还没上屏：答案面看得见什么只有它渲染后才知道，
  ///     键位先按答案 HTML 的 `[sound:]` 预排「答案新出现」的那几段（两份 HTML 同口径相减），
  ///     接在问题面可见清单之后——翻面前后同一位置、同样多，正面还没有的那段先不可点。
  ({List<String> question, List<String> answer}) _mediaOf(
    SrsRenderedCard rendered, {
    bool layout = false,
  }) {
    final SrsCardFaceRoute? route = _routeOf(rendered);
    if (route is SrsCardFaceFushiNative) {
      final SrsFushiCardMedia media = srsFushiCardPlan(
        rendered.fields,
        ref.read(srsCardAppearanceProvider),
        front: rendered.fushiCardFront,
        back: rendered.fushiCardBack,
      ).media;
      return (question: media.front, answer: media.back);
    }
    if (route is SrsCardFaceHtmlNative) {
      final SrsHtmlCard html = route.card;
      // 原生 HTML 卡面：盒子树里看得见的发音键（与卡面画出来的同一份，两面都现成）。
      final bool dark = Theme.of(context).brightness == Brightness.dark;
      List<String> sounds(SrsHtmlCardFace f) => srsHtmlVisibleSounds(
        f.layout(dark: dark, foreground: dark ? 0xFFFFFFFF : 0xFF000000),
      );
      return (question: sounds(html.question), answer: sounds(html.answer));
    }
    final bool current =
        _pageSoundsCard != null && _pageSoundsCard == _detail?.card.id;
    final List<String>? pageQuestion = current ? _pageQuestionSounds : null;
    final List<String>? pageAnswer = current ? _pageAnswerSounds : null;
    if (pageAnswer == null) {
      final List<String> question = pageQuestion ?? const <String>[];
      if (!layout || _showingAnswer) {
        return (question: question, answer: const <String>[]);
      }
      final List<String> predictedAnswerOnly = srsAnswerOnlyOf(
        srsCardSoundNames(rendered.question),
        srsCardSoundNames(rendered.answer),
      );
      return (
        question: question,
        answer: <String>[...question, ...predictedAnswerOnly],
      );
    }
    return (
      question: pageQuestion ?? srsCardSoundNames(rendered.question),
      answer: pageAnswer,
    );
  }

  /// 这一面的可见发音页面报上来没有（原生卡面不靠上报，总是现成的）。
  bool _faceSoundsKnown(SrsRenderedCard rendered, {required bool answerSide}) {
    if (_nativeFace(rendered)) return true;
    if (_pageSoundsCard == null || _pageSoundsCard != _detail?.card.id) {
      return false;
    }
    return (answerSide ? _pageAnswerSounds : _pageQuestionSounds) != null;
  }

  /// 整面 WebView 卡面上报这一面看得见的发音键（[SrsCardFace.onVisibleSounds]）。
  void _onVisibleSounds(String cardId, bool answerSide, List<String> names) {
    if (!mounted || cardId != _detail?.card.id) return;
    setState(() {
      if (_pageSoundsCard != cardId) {
        _pageSoundsCard = cardId;
        _pageQuestionSounds = null;
        _pageAnswerSounds = null;
      }
      if (answerSide) {
        _pageAnswerSounds = List<String>.unmodifiable(names);
      } else {
        _pageQuestionSounds = List<String>.unmodifiable(names);
      }
    });
    unawaited(_probeMedia(_shownGeneration));
    // 这一面正等着上报才能自动播：现在播（换主题后的重报不会再触发自动播放）。
    if (_autoplayPending && answerSide == _showingAnswer) _autoplayAudio();
  }

  /// 去掉媒体库里没有的文件。
  List<String> _present(List<String> names) => <String>[
    for (final String n in names)
      if (!_missingMedia.contains(n)) n,
  ];

  /// 换卡 / 重载后探一次这张卡引用的媒体在不在库里（经播放出口解析，与真正开播同一判据）。
  Future<void> _probeMedia(int generation) async {
    final SrsRenderedCard? rendered = _rendered;
    if (rendered == null) return;
    // 连底栏预排的答案面键位一起探（[_mediaOf] 的 layout）：库里没有的那段翻面前就不出键。
    final ({List<String> question, List<String> answer}) m = _mediaOf(
      rendered,
      layout: true,
    );
    final SrsCardAudioOutput output = ref.read(srsCardAudioOutputProvider);
    final Set<String> missing = <String>{};
    try {
      for (final String name in <String>{...m.question, ...m.answer}) {
        // 朗读键不探：解析它就是合成（在线声音按次计费），换卡时不替用户把两面都念一遍；
        // 真正播的时候再合成 / 取缓存。
        if (srsIsTtsSoundName(name)) continue;
        if (await output.resolve(name) == null) missing.add(name);
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsReviewPage.probeMedia', e, stack);
      return;
    }
    if (!mounted || generation != _shownGeneration) return;
    if (missing.length == _missingMedia.length &&
        missing.containsAll(_missingMedia)) {
      return;
    }
    setState(() => _missingMedia = missing);
  }

  /// 卡面上的发音键 / 底栏逐段键：交给同一个序列（新的一段打断上一段，同一时刻只出一路
  /// 声音，#10）。
  void _playNames(List<String> names) =>
      srsRunLogged('SrsReviewPage.play', () => _audio.play(names));

  /// 当前这一面的音频要不要自动播：开关关着时只打断上一张卡还在播的序列。
  void _autoplayAudio() {
    _autoplayPending = false;
    final SrsRenderedCard? rendered = _rendered;
    if (rendered == null || !_autoplayEnabled) {
      srsRunLogged('SrsReviewPage.stopAudio', _audio.cancel);
      return;
    }
    if (!_faceSoundsKnown(rendered, answerSide: _showingAnswer)) {
      // 整面 WebView 卡面还没报上这一面看得见哪些发音：先停掉上一面的序列，上报到了再播
      // （[_onVisibleSounds]）。
      _autoplayPending = true;
      srsRunLogged('SrsReviewPage.stopAudio', _audio.cancel);
      return;
    }
    final ({List<String> question, List<String> answer}) m = _mediaOf(rendered);
    // 「自动播放也念朗读键」关着时只自动播卡里真有的音频（朗读键仍可点、可重播）。
    final bool speakTts = ref.read(srsReviewTtsProvider).autoplay;
    final List<String> names = <String>[
      for (final String n in _present(
        srsAutoplayOf(
          question: m.question,
          answer: m.answer,
          answerSide: _showingAnswer,
        ),
      ))
        if (speakTts || !srsIsTtsSoundName(n)) n,
    ];
    srsRunLogged('SrsReviewPage.autoplay', () => _audio.play(names));
  }

  /// 手动「重播音频」该播的那几段（这一面没有音频时为空）。
  ///
  /// [layout]：给底栏逐段键排键位用（答案面还没上屏时按答案 HTML 预排，见 [_mediaOf]）。
  List<String> _replayNames({
    required bool includeQuestion,
    bool answerSide = false,
    bool layout = false,
  }) {
    final SrsRenderedCard? rendered = _rendered;
    if (rendered == null) return const <String>[];
    final ({List<String> question, List<String> answer}) m = _mediaOf(
      rendered,
      layout: layout,
    );
    return _present(
      srsReplayOf(
        question: m.question,
        answer: m.answer,
        answerSide: answerSide || _showingAnswer,
        includeQuestion: includeQuestion,
      ),
    );
  }

  void _replayAudio() {
    final List<String> names = _replayNames(
      includeQuestion: _replayIncludesQuestion,
    );
    srsRunLogged('SrsReviewPage.replay', () => _audio.play(names));
  }

  void _rate(int rating) {
    final SrsCardDetail? detail = _detail;
    final SrsCollection? store = _store;
    if (detail == null || store == null || !_showingAnswer) return;
    // 评分结果提示用按钮上看到的那个间隔（出题时的预览；关了「显示间隔」就只报评分名）。
    final String ratedInterval = ref.read(srsReviewShowIntervalsProvider)
        ? _ratingInterval(rating)
        : '';
    unawaited(
      _guarded('answer', () async {
        _answerClock.finish();
        SrsReviewPage.debugPhase?.call('answer:begin');
        // 不把显示问题面时算的预览传进去：预览的时刻是出题那一刻，日志的发生时刻
        // 必须是现在（学习步长按分钟算，差几十秒就差一档）。
        // 评分与排出下一张是一次调用（落库 + 计数 + 下一张 + 再下一张，SrsDbStore.answerAndStudy）。
        final SrsAnswerOutcome out;
        try {
          out = await store.answerAndStudy(
            detail.card.id,
            rating,
            // 记真实用时（切走的时间不算）；单次封顶 60 秒只在统计聚合处做（kSrsMaxAnswerDurationMs）。
            // 另记翻面前用时：总用时与它都进日志，训练可按任一种取。
            durationMs: _answerClock.totalMs,
            questionMs: _answerClock.questionMs,
            studyDeckId: widget.deckId,
            custom: widget.custom,
          );
        } on SrsCardChangedError {
          // 远程复习：这张卡出题后已在别处复习过，这次没记。跳过它、按最新状态重排。
          FushiToast.show(
            msg: t.srs_remote_review_card_changed,
            severity: ToastSeverity.warning,
          );
          await _loadNext();
          return;
        }
        SrsReviewPage.debugPhase?.call('answer:done');
        _pushUndo(
          SrsReviewUndoStep(
            cardId: detail.card.id,
            logId: out.log.id,
            ratingSession: _ratingSession,
          ),
        );
        _reviewedThisSession++;
        _lastRated = SrsRatedFeedback(
          serial: ++_ratedSerial,
          rating: rating,
          interval: ratedInterval,
        );
        await _loadNext(usePrefetch: true, planned: out.study);
      }),
    );
  }

  // ---- 副屏（双屏掌机）伴侣：复习中认领 srs 上下文，发计数 / 阶段 / 评分间隔，收翻面 / 评分 / 撤销 ----

  final CompanionPageLink _companion = CompanionPageLink();
  Route<Object?>? _companionRoute;
  String? _companionTitle;

  /// 认领（或更新标题）。标题随牌组改名变，没变就不重复认领。
  void _claimCompanion({bool force = false}) {
    final String title = _title;
    if (!force && title == _companionTitle) return;
    _companionTitle = title;
    _companion.claim(
      CompanionContext(CompanionContextKind.srs, title: title),
      route: _companionRoute,
      onCommand: _onCompanionCommand,
    );
  }

  /// 复习状态的每次变化（翻面、评分、撤销、计数、加载）都走 setState：在这里顺手
  /// 把快照推给副屏（未启用副屏时 [CompanionPageLink.publishNow] 只是两次布尔判断）。
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _claimCompanion();
    _companion.publishNow();
  }

  Map<String, Object?> _companionSnapshot() {
    final bool showIntervals = ref.read(srsReviewShowIntervalsProvider);
    return buildSrsCompanionSnapshot(
      deck: _title,
      phase: srsCompanionPhase(
        loading: _loading,
        hasError: _error != null,
        finished: _finished,
        rwkvPending: _rwkvPending,
        hasCard: _detail != null,
        showingAnswer: _showingAnswer,
      ),
      newCount: _newCount,
      learnCount: _learnCount,
      reviewCount: _reviewCount,
      reviewEstimated: _reviewCell.showsEstimate,
      doneTitle: _finished ? _finishedText.title : '',
      doneNote: _finished ? _finishedText.reason ?? '' : '',
      // 与评分按钮上显示的同一份间隔文案（关了「显示间隔」就是空串）。
      intervals: <String>[
        for (int rating = 1; rating <= 4; rating++)
          showIntervals ? _ratingInterval(rating) : '',
      ],
      canUndo: _canUndo,
      busy: _busy,
      twoButtons: ref.read(srsReviewHideHardEasyProvider),
    );
  }

  void _onCompanionCommand(String action, Map<String, Object?> args) {
    if (!mounted) return;
    handleSrsCompanionCommand(
      action,
      args,
      busy: _busy,
      showAnswer: _showAnswer,
      rate: _rate,
      undo: _undoLast,
    );
    _companion.publishNow();
  }

  void _undoLast() {
    final SrsCollection? store = _store;
    if (store == null || !_canUndo) return;
    unawaited(
      _guarded('undo', () async {
        final SrsReviewUndoOutcome? result = await SrsReviewUndoStack.of(
          store,
        ).undoLast();
        if (result == null || !mounted) return;
        final SrsReviewUndoStep step = result.step;
        _lastRated = null;
        if (result.blocked) {
          FushiToast.show(
            msg: t.srs_review_undo_blocked,
            severity: ToastSeverity.warning,
          );
          return;
        }
        if (identical(step.ratingSession, _ratingSession)) {
          _reviewedThisSession--;
        }
        if (result.kept > 0) {
          FushiToast.show(
            msg: t.srs_undo_kept_changed(n: result.kept),
            severity: ToastSeverity.warning,
          );
        }
        await _loadNext(cardId: step.cardId);
      }),
    );
  }

  // ------------------------------------------------------------------ 卡片菜单

  Future<void> _onCardAction(_CardAction action) async {
    final SrsCardDetail? detail = _detail;
    final SrsCollection? store = _store;
    if (detail == null || store == null) return;
    final SrsCardCacheRow card = detail.card;
    switch (action) {
      case _CardAction.edit:
        await _editNote(detail);
      case _CardAction.suspend:
        await _guarded('suspend', () async {
          _pushEdits(
            card.id,
            await store.editFieldsUndoable(<SrsFieldChange>[
              SrsFieldChange(
                SrsEntityKind.card,
                card.id,
                SrsFieldKeys.suspended,
                true,
              ),
            ]),
          );
          await _loadNext();
        });
      case _CardAction.bury:
        await _guarded('bury', () async {
          final SrsDayContext day = await store.dayContext();
          final int today = day.dayIndexOf(store.now().$1);
          _pushEdits(
            card.id,
            await store.editFieldsUndoable(<SrsFieldChange>[
              SrsFieldChange(
                SrsEntityKind.card,
                card.id,
                SrsFieldKeys.buriedUntilDay,
                today + 1,
              ),
            ]),
          );
          await _loadNext();
        });
      case _CardAction.flag:
        final int? flag = await _focusOwnership.guardOverlay(
          () => showFushiChoiceDialog<int>(
            context: context,
            title: t.srs_card_flag,
            icon: FushiIcons.flag,
            selected: card.flag,
            options: <FushiChoiceOption<int>>[
              for (int f = 0; f <= 7; f++)
                FushiChoiceOption<int>(value: f, label: srsFlagLabel(f)),
            ],
          ),
        );
        if (flag == null || flag == card.flag || !mounted) return;
        await _guarded('flag', () async {
          _pushEdits(
            card.id,
            await store.editFieldsUndoable(<SrsFieldChange>[
              SrsFieldChange(
                SrsEntityKind.card,
                card.id,
                SrsFieldKeys.flag,
                flag,
              ),
            ]),
          );
          await _reloadCurrent();
        });
      case _CardAction.move:
        final List<SrsDeckSummary> decks = await store.deckSummaries();
        if (!mounted) return;
        final String? target = await _focusOwnership.guardOverlay(
          () => pickSrsDeck(
            context,
            decks: decks,
            selected: card.deckId,
            title: t.srs_card_move,
          ),
        );
        if (target == null || target == card.deckId || !mounted) return;
        await _guarded('move', () async {
          _pushEdits(
            card.id,
            await store.editFieldsUndoable(<SrsFieldChange>[
              SrsFieldChange(
                SrsEntityKind.card,
                card.id,
                SrsFieldKeys.cardDeck,
                target,
              ),
            ]),
          );
          await _loadNext();
        });
      case _CardAction.reset:
        final bool ok = await _focusOwnership.guardOverlay(
          () => showFushiConfirmDialog(
            context: context,
            title: t.srs_card_reset,
            message: t.srs_card_reset_confirm,
            confirmLabel: t.srs_card_reset,
            cancelLabel: t.cancel,
            icon: FushiIcons.restart,
            destructive: true,
          ),
        );
        if (!ok || !mounted) return;
        await _guarded('reset', () async {
          final String? logId = await store.resetCard(card.id);
          if (logId != null) {
            _pushUndo(SrsReviewUndoStep(cardId: card.id, logId: logId));
          }
          await _loadNext();
        });
      case _CardAction.deleteNote:
        final bool ok = await _focusOwnership.guardOverlay(
          () => showFushiConfirmDialog(
            context: context,
            title: t.srs_note_delete,
            message: t.srs_note_delete_confirm,
            confirmLabel: t.srs_note_delete,
            cancelLabel: t.cancel,
            icon: FushiIcons.delete,
            destructive: true,
            nearTrigger: true,
          ),
        );
        if (!ok || !mounted) return;
        await _guarded('deleteNote', () async {
          _pushEdits(
            card.id,
            await store.editFieldsUndoable(<SrsFieldChange>[
              SrsFieldChange(
                SrsEntityKind.note,
                detail.note.id,
                SrsFieldKeys.deleted,
                store.now().$1,
              ),
            ]),
          );
          await _loadNext();
        });
    }
  }

  // ------------------------------------------------------------------ 复习时编辑

  void _onEditSelection(SrsCardSelection selection) {
    if (!mounted || selection.key.isEmpty) return;
    final SrsCardSelection? prev = _editSelection;
    if (prev != null &&
        prev.text == selection.text &&
        prev.occurrence == selection.occurrence &&
        prev.definitionsOnly == selection.definitionsOnly) {
      return;
    }
    setState(() => _editSelection = selection);
  }

  /// 能写文字的字段（文字 / 富文本类，按笔记类型字段顺序）：字段 id → 当前值。
  /// [definitionsOnly] = 只要 Fushi 卡片释义区的字段。
  Map<String, String> _textFieldsOf(
    SrsCardDetail detail, {
    bool definitionsOnly = false,
  }) {
    final Set<String>? defs = definitionsOnly
        ? FushiCardBlock.definitions.fields.toSet()
        : null;
    return <String, String>{
      for (final SrsFieldDef f in detail.noteType.fields)
        if ((defs == null || defs.contains(f.name)) &&
            switch (catalog.srsFieldKind(f)) {
              catalog.SrsFieldKind.text || catalog.SrsFieldKind.rich => true,
              _ => false,
            })
          f.id: detail.note.field(f.id),
    };
  }

  /// 可 AI 改写的字段（AI 模块开着时；与编辑页字段旁的 AI 键同一判据）。
  List<SrsFieldDef> _aiFieldsOf(SrsCardDetail detail) {
    if (!isAiModuleEnabled(ref.read(appProvider).moduleVisibility)) {
      return const <SrsFieldDef>[];
    }
    return <SrsFieldDef>[
      for (final SrsFieldDef f in detail.noteType.fields)
        if (srsFieldAiEligible(f)) f,
    ];
  }

  /// 几个字段里选一个（选区同时出现在几个字段里 / AI 改写没有选区时）；只有一个直接用。
  Future<SrsFieldDef?> _pickField(
    SrsCardDetail detail,
    List<String> fieldIds,
    String title,
  ) async {
    if (fieldIds.isEmpty) return null;
    final Map<String, SrsFieldDef> byId = <String, SrsFieldDef>{
      for (final SrsFieldDef f in detail.noteType.fields) f.id: f,
    };
    if (fieldIds.length == 1) return byId[fieldIds.single];
    final String? picked = await _focusOwnership.guardOverlay(
      () => showSrsReviewFieldPicker(
        context,
        title: title,
        fields: <(String, String)>[
          for (final String id in fieldIds)
            if (byId[id] != null) (id, catalog.srsFieldDisplayName(byId[id]!)),
        ],
      ),
    );
    return picked == null ? null : byId[picked];
  }

  /// 写一个字段并压一步「改回原值」进撤销栈，原地刷新卡面（保持答案面）。
  Future<void> _writeField(
    SrsCardDetail detail,
    String fieldId,
    String before,
    String after,
  ) async {
    final SrsCollection? store = _store;
    if (store == null || before == after) return;
    // 页内改了卡片内容：列表上的预览 / 浏览页此刻就该是新的，这一笔不压（评分欠下的那一次重读也一并还了）。
    _pushEdits(
      detail.card.id,
      await _changeFeed.loudly(
        () => store.editFieldsUndoable(<SrsFieldChange>[
          SrsFieldChange(
            SrsEntityKind.note,
            detail.note.id,
            SrsFieldKeys.noteField(fieldId),
            after,
          ),
        ]),
      ),
    );
    if (mounted) setState(() => _editSelection = null);
    // 与外部写入同一个入口：这一跳的监听与这里的调用并成一轮，只重读一次。
    await _syncWithStore();
  }

  /// 卡面选区 → 对应字段加粗 / 高亮 / 清除格式（srs_review_edit.dart）。
  Future<void> _quickFormat(SrsQuickFormat format) async {
    final SrsCardDetail? detail = _detail;
    final SrsCardSelection? sel = _editSelection;
    if (detail == null || sel == null || sel.key.isEmpty) {
      FushiToast.show(msg: t.srs_review_edit_select_hint);
      return;
    }
    await _guarded('quickFormat', () async {
      final Map<String, String> fields = _textFieldsOf(
        detail,
        definitionsOnly: sel.definitionsOnly,
      );
      final List<String> hits = srsFieldsContaining(fields, sel);
      if (hits.isEmpty) {
        FushiToast.show(
          msg: t.srs_review_edit_not_found,
          severity: ToastSeverity.warning,
        );
        return;
      }
      final SrsFieldDef? field = await _pickField(
        detail,
        hits,
        t.srs_review_edit_pick_field,
      );
      if (field == null || !mounted) return;
      final String before = fields[field.id]!;
      final String? after = srsApplyQuickFormat(before, sel, format);
      if (after == null) {
        FushiToast.show(
          msg: t.srs_review_edit_not_found,
          severity: ToastSeverity.warning,
        );
        return;
      }
      await _writeField(detail, field.id, before, after);
    });
  }

  /// 字段 AI 改写（复用编辑页的字段 AI 抽屉与请求，不新增 AI 能力）：有选区时改选区所在的字段，否则选一个。
  Future<void> _reviewFieldAi() async {
    final SrsCardDetail? detail = _detail;
    if (detail == null) return;
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    final AiProviderConfig? provider = srsFieldAiProvider(prefs);
    if (provider == null) return;
    final List<SrsFieldDef> candidates = _aiFieldsOf(detail);
    final SrsCardSelection? sel = _editSelection;
    List<String> ids = <String>[for (final SrsFieldDef f in candidates) f.id];
    if (sel != null && sel.key.isNotEmpty) {
      final List<String> hits = srsFieldsContaining(
        _textFieldsOf(detail, definitionsOnly: sel.definitionsOnly),
        sel,
      );
      if (hits.isNotEmpty) ids = hits;
    }
    final SrsFieldDef? field = await _pickField(
      detail,
      ids,
      t.srs_review_edit_pick_field,
    );
    if (field == null || !mounted) return;
    final String before = detail.note.field(field.id);
    final String? value = await _focusOwnership.guardOverlay(
      () => showSrsFieldAiFor(
        context,
        prefs: prefs,
        provider: provider,
        noteType: detail.noteType,
        field: field,
        current: before,
        valuesById: () => <String, String>{
          for (final SrsFieldDef f in detail.noteType.fields)
            f.id: detail.note.field(f.id),
        },
      ),
    );
    if (value == null || !mounted || _detail?.card.id != detail.card.id) {
      return;
    }
    await _guarded(
      'fieldAi',
      () => _writeField(detail, field.id, before, value),
    );
  }

  /// 编辑笔记；保存了改动时压一步进撤销栈（编辑页交回这次保存的撤销凭据）。
  Future<void> _editNote(SrsCardDetail detail) async {
    SrsEditUndo saved = SrsEditUndo.empty;
    await _pushOver(
      (_) => SrsNoteEditorPage(
        noteId: detail.note.id,
        onSaved: (SrsEditUndo undo) => saved = saved.merge(undo),
      ),
    );
    if (!mounted) return;
    _pushEdits(detail.card.id, saved);
  }

  /// 在本页之上压一页（编辑笔记 / 浏览 / 牌组设置 / 模板编辑器），回来后按库对齐当前这张（[_syncWithStore]）。
  ///
  /// 压着的页面写库时库发变更事件，本页那时就已对齐；回来再对一次是兜住库外的变化（对齐
  /// 只在当前这张真有变化时才重读，没变化只是比一下版本）。四个入口共用这一处，不再各自记得重读。
  Future<void> _pushOver(WidgetBuilder builder) async {
    await _focusOwnership.guardOverlay(
      () => srsPushPage<void>(context, builder),
    );
    if (mounted) await _syncWithStore();
  }

  /// 库变了之后让本页与库对齐：同步拉入、操作目录 / AI 写入、压在上面的页面写入，以及本页自己的编辑。
  ///
  /// 只在变化关系到正在显示的这张（卡片行、笔记字段、模板 / CSS、牌组设置，[srsShownCardStale]）时走
  /// [_reloadCurrent]（保持正反面）；与它无关的变化不 setState、不重建本页。预取的下一张变了就重新预取（不上屏）。
  /// 已到「复习完」时没有当前卡，改为重新看一次还排不排得出卡（[_recheckFinished]）。
  ///
  /// 串行：一轮在跑时又来的请求不另起，跑完再对一轮——上一轮的重读已把版本记到它开始读的那一刻，第二轮只会
  /// 看到那之后落库的写入。
  Future<void> _syncWithStore() {
    _syncRequested = true;
    return _syncRun ??= _drainSync().whenComplete(() => _syncRun = null);
  }

  Future<void> _drainSync() async {
    while (_syncRequested && mounted) {
      _syncRequested = false;
      await _syncOnce();
    }
  }

  Future<void> _syncOnce() async {
    final SrsCollection? store = _store;
    final SrsShownCardStamp? stamp = _stamp;
    if (store == null) return;
    // 队列已排空：没有正在显示的卡可对，要对的是「还排不排得出卡」。
    if (_finished) {
      await _recheckFinished(store);
      return;
    }
    if (stamp != null && _detail?.card.id == stamp.cardId) {
      final bool stale = await srsShownCardStale(
        store,
        stamp,
        reviewDeckId: widget.deckId,
      );
      // 比的途中已换了卡（评分 / 撤销）：新卡是刚读的，不用再管旧卡。
      if (!mounted || !identical(stamp, _stamp)) return;
      if (stale) {
        await _reloadCurrent();
        return;
      }
    }
    final Future<_PrefetchedCard?>? pending = _prefetch;
    if (pending == null) return;
    final _PrefetchedCard? hit = await pending;
    if (hit == null || !identical(pending, _prefetch)) return;
    final bool stale = await srsShownCardStale(
      store,
      hit.stamp,
      reviewDeckId: widget.deckId,
    );
    final String? current = _detail?.card.id;
    if (stale && mounted && identical(pending, _prefetch) && current != null) {
      _startPrefetch(current);
    }
  }

  /// 「复习完」（含等 RWKV）时库变了：按库重排一次队（与出卡同一条 [SrsDbStore.studyState]），排得出卡就亮出
  /// 回到复习的入口（[_moreDue]），排不出就收起；计数随之更新。只改入口与计数，不出卡——出卡由用户点入口
  /// （[_resumeMoreDue]）。
  Future<void> _recheckFinished(SrsCollection store) async {
    final SrsStudyState? plan = await store.studyState(
      widget.deckId,
      custom: widget.custom,
    );
    // 排队途中已离开「复习完」（撤销 / 点了入口 / 重试）：那边已重新排过队。
    if (!mounted || !_finished) return;
    setState(() {
      if (plan != null) {
        _applyCounts(plan.summary);
        if (widget.custom != null) _customProgress = plan.custom;
      }
      _moreDue = plan?.next != null;
    });
    // 排不出就按这次排队重新定下一次到点；排得出（入口已亮）就不用再等。
    _armWake(plan?.next == null ? plan?.wakeIn : null);
  }

  /// 「复习完」页按 [wakeIn] 定时重排（[_wakeTimer]）；null 或已离开「复习完」= 只取消旧的。等 RWKV 时不定：
  /// 那边由就绪事件重排（[_onRwkvStatus]）。
  void _armWake(Duration? wakeIn) {
    _wakeTimer?.cancel();
    _wakeTimer = null;
    if (wakeIn == null || !_finished || _rwkvPending) return;
    _wakeTimer = ownTimer(
      Timer(wakeIn, () {
        _wakeTimer = null;
        if (mounted && _finished) unawaited(_syncWithStore());
      }),
      slot: #wake,
    );
  }

  /// 「复习完」页的入口：重新排队出卡（与加载同一条路径 [_loadNext]）。
  void _resumeMoreDue() {
    setState(() => _moreDue = false);
    unawaited(_loadNext());
  }

  /// 渲染卡面时的朗读选项（「复习选项 › 朗读」，srs_review_tts.dart）。
  SrsCardTtsOptions get _ttsRenderOptions =>
      ref.read(srsReviewTtsProvider).renderOptions;

  /// 原地刷新当前这张（库里关它的内容变了，经 [_syncWithStore]；或本页的标记等操作之后），保持正反面状态。
  ///
  /// 除了卡面内容与音频设置，间隔预览、顶栏计数与标题也现读（BUG-3547）：它们是本页
  /// 在出题时算好缓存的，牌组设置改了学习步长 / 记忆率 / 最大间隔 / 每日上限 / 名字，
  /// 浏览里改了期，都会让缓存值过期——原先只刷卡面，评分按钮上的间隔仍是旧设置算的。
  Future<void> _reloadCurrent() async {
    final SrsCardDetail? detail = _detail;
    final SrsCollection? store = _store;
    if (detail == null || store == null) return;
    // 刷新途中已换了卡（评分 / 撤销）：旧卡的结果不能盖回去。
    final int generation = _shownGeneration;
    final String id = detail.card.id;
    SrsReviewPage.debugPhase?.call('reloadCurrent');
    // 先记版本再读：读的途中落库的写入留给下一次 [_syncWithStore]。
    final SrsStoreMark mark = SrsStoreMark.of(store);
    final SrsCardCacheRow? row = await store.cardRow(id);
    if (!mounted || generation != _shownGeneration) return;
    final SrsCardDetail? fresh = row == null || row.hidden
        ? null
        : await store.cardDetail(id);
    if (!mounted || generation != _shownGeneration) return;
    // 改完变成空卡 / 被删：直接下一张。
    if (fresh == null) {
      await _loadNext();
      return;
    }
    final SrsRenderedCard? rendered = await store.renderCard(
      id,
      detail: fresh,
      tts: _ttsRenderOptions,
    );
    final _CardContext ctx = await _cardContextOf(store, fresh, mark);
    final SrsDeckSummary? sum = await _deckSummary();
    final SrsDayContext day = await store.dayContext();
    final SrsAnswerPreview preview = await store.preview(id);
    if (!mounted || generation != _shownGeneration) return;
    final bool wasAutoplay = _autoplayEnabled;
    _stamp = ctx.stamp;
    setState(() {
      _detail = fresh;
      _rendered = rendered;
      _audioOwner = ctx.audioOwner;
      _applyCounts(sum);
      _day = day;
      _preview = preview;
    });
    // 牌组设置里刚打开自动播放：当前这一面立刻按新设置播；刚关掉：停掉正在自动播的
    // （卡面页内的片段由卡面闸门随 [SrsCardFace.autoplayMedia] 重放 / 停下）。
    if (wasAutoplay != _autoplayEnabled) _autoplayAudio();
    unawaited(_probeMedia(generation));
    // 编辑可能改了同一笔记的兄弟卡、设置可能改了下一张的音频设置：预取作废重来。
    _startPrefetch(id);
  }

  // ------------------------------------------------------------------ 键盘

  FushiShortcutRegistry get _shortcuts =>
      ref.read(appProvider).shortcutRegistry;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final Set<ModifierKey> modifiers = <ModifierKey>{
      if (HardwareKeyboard.instance.isControlPressed) ModifierKey.ctrl,
      if (HardwareKeyboard.instance.isShiftPressed) ModifierKey.shift,
      if (HardwareKeyboard.instance.isAltPressed) ModifierKey.alt,
      if (HardwareKeyboard.instance.isMetaPressed) ModifierKey.meta,
    };
    // 查词弹窗自己的键（词条导航 / 制卡 / 发音）先于下面那道「弹窗开着吞翻面 / 评分键」
    // 的门：那道门按裸键名吞 Enter，Ctrl+Enter 制卡原本在这里被吃掉（BUG-5968）。
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      final SurfaceShortcutHit? popupHit = resolveSurfaceShortcut(
        _shortcuts,
        ShortcutSurface.srsReview,
        KeyboardShortcutInput(
          event.logicalKey,
          modifiers: modifiers,
          physicalKey: event.physicalKey,
        ),
        isRepeat: event is KeyRepeatEvent,
      );
      if (popupHit != null && popupHit.ranOnPopup) {
        return KeyEventResult.handled;
      }
    }
    // 查词弹窗开着：Esc 与绑在「关闭词典」/「返回上一级」上的键关一层，翻面 / 评分键吞掉。
    final KeyEventResult? lookup = _lookup.guardKey(
      event,
      dismiss:
          _lookup.isOpen &&
          _dismissesLookup(
            event.logicalKey,
            modifiers,
            physicalKey: event.physicalKey,
          ),
    );
    if (lookup != null) return lookup;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ShortcutAction? action = _resolvePageAction(
      KeyboardShortcutInput(
        event.logicalKey,
        modifiers: modifiers,
        physicalKey: event.physicalKey,
      ),
    );
    // 没命中本页动作的键（Esc / Alt+← 等）原样冒泡：根上的 universal「返回上一级」兜底。
    // 手柄 gameButton* 键事件同样冒泡，由全局 wrapper 转成 GamepadButtonIntent 交回
    // [_handleGamepadButton]（键盘绑定里没有它们）。
    return action != null && _executeShortcut(action)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  /// 手柄按钮（桌面轮询的 [GamepadButtonIntent]，Android 的 gameButton* 键事件经全局
  /// wrapper 汇合到同一 Intent）。返回 false 交回 GamepadService 的兜底（弹窗词条导航、
  /// B = 返回上一级…）。
  ///
  /// 解析经 [resolveSurfaceGamepadButton] 按分派计划走（覆盖层位置由计划决定，命中
  /// 弹窗动作已在弹窗上执行完）；页面层只取本页动作，「返回上一级」冒泡给根。
  bool _handleGamepadButton(GamepadButton button) {
    final ({ShortcutAction action, bool ranOnPopup})? hit =
        resolveSurfaceGamepadButton(
          _shortcuts,
          ShortcutSurface.srsReview,
          button,
        );
    if (hit == null) return false;
    if (hit.ranOnPopup) return true;
    final ShortcutAction action = hit.action;
    if (action.scope != ShortcutScope.srsReview) return false;
    if (action == ShortcutAction.srsReviewDismissDict) {
      // 只关词典：弹窗没开时不消费（交回兜底，绝不做别的）。
      return _lookup.isOpen && _lookup.closeTop();
    }
    // 查词弹窗开着时翻面 / 评分键让给弹窗的手柄兜底（与键盘一侧 guardKey 吞键同义：
    // 不翻面、不评分）。
    if (_lookup.isOpen && _flipsOrRates(action)) return false;
    return _executeShortcut(action);
  }

  /// 这个键在注册表里是不是「关闭词典」（[ShortcutAction.srsReviewDismissDict]）或 universal 的
  /// 「返回上一级」（[ShortcutAction.globalBack]）：查词弹窗开着时它们只关一层，不退出复习页
  /// （反馈 wJmcCQBVn1：此前只认写死的 Esc，用户改过 / 自绑的键在复习页关不掉弹窗）。
  bool _dismissesLookup(
    LogicalKeyboardKey key,
    Set<ModifierKey> modifiers, {
    PhysicalKeyboardKey? physicalKey,
  }) => switch (_shortcuts.resolveInLayers(
    // 只问页面层：弹窗自己的键在 [_onKey] / [_onBridgeKey] 里先处理过了。
    ShortcutSurface.srsReview.resolutionLayers(dictionaryPopupVisible: false),
    KeyboardShortcutInput(key, modifiers: modifiers, physicalKey: physicalKey),
  )) {
    ShortcutAction.srsReviewDismissDict || ShortcutAction.globalBack => true,
    _ => false,
  };

  /// 复习页分派计划（[ShortcutSurface.srsReview]：srsReview → universal）上的命中，
  /// 只取本页动作；「返回上一级」不在页内执行，冒泡给根上的兜底（键桥那一路除外，
  /// 见 [_onBridgeKey]）。
  ShortcutAction? _resolvePageAction(ShortcutInput input) {
    // 只问页面层：弹窗自己的键在 [_onKey] 里先经共享入口处理过了（BUG-5968）。
    final ShortcutAction? hit = _shortcuts.resolveInLayers(
      ShortcutSurface.srsReview.resolutionLayers(dictionaryPopupVisible: false),
      input,
    );
    return hit?.scope == ShortcutScope.srsReview ? hit : null;
  }

  /// 页面级返回（[PopScope]）：查词弹窗开着时先关一层、不退出复习页。根上「返回上一级」的
  /// 键盘 / 手柄 / 鼠标兜底与 Android 系统返回都经 [Navigator.maybePop] 到这里，与其他模块的
  /// 逐级退出一致（反馈 wJmcCQBVn1）。
  void _onPopInvoked(bool didPop, Object? result) {
    if (didPop) return;
    _lookup.closeTop();
  }

  /// 会翻面 / 评分（换卡）的动作：查词弹窗开着时一律不执行。
  static bool _flipsOrRates(ShortcutAction action) => switch (action) {
    ShortcutAction.srsReviewPrimary ||
    ShortcutAction.srsReviewAgain ||
    ShortcutAction.srsReviewHard ||
    ShortcutAction.srsReviewGood ||
    ShortcutAction.srsReviewEasy => true,
    _ => false,
  };

  /// 复习页动作的唯一执行体（键盘 / 卡面键盘桥 / 手柄三条入口共用）。返回是否消费。
  bool _executeShortcut(ShortcutAction action) {
    // 改了键的翻面 / 评分键不在 guardKey 的固定吞键表里：弹窗开着时在这里吞掉。
    if (_lookup.isOpen && _flipsOrRates(action)) return true;
    // 卡片菜单与改绑后的键盘、卡面桥和手柄共用确认、写入与撤销路径。
    for (final _CardAction item in _CardAction.values) {
      if (item.shortcut != action) continue;
      if (_lookup.isOpen ||
          _busy ||
          _detail == null ||
          _error != null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return true;
      }
      unawaited(_onCardAction(item));
      return true;
    }
    switch (action) {
      case ShortcutAction.srsReviewPrimary:
        _primary();
        return true;
      case ShortcutAction.srsReviewAgain:
        return _rateByKey(1);
      case ShortcutAction.srsReviewHard:
        return _rateByKey(2);
      case ShortcutAction.srsReviewGood:
        return _rateByKey(3);
      case ShortcutAction.srsReviewEasy:
        return _rateByKey(4);
      case ShortcutAction.srsReviewReplayAudio:
        // 重播音频（对齐 Anki 的 R）。
        _replayAudio();
        return true;
      case ShortcutAction.srsReviewUndo:
        _undoLast();
        return true;
      case ShortcutAction.srsReviewZoomIn:
        _zoomBy(_kZoomStep);
        return true;
      case ShortcutAction.srsReviewZoomOut:
        _zoomBy(-_kZoomStep);
        return true;
      case ShortcutAction.srsReviewZoomReset:
        _setZoom(1);
        return true;
      case ShortcutAction.srsReviewDismissDict:
        // 弹窗开着时已在键盘闸（guardKey）/ 桥闸（guardBridgeToken）/ 手柄入口关掉；走到这里
        // 说明弹窗没开：不消费。
        return false;
      default:
        return false;
    }
  }

  /// 评分键只在答案面生效；问题面不消费（与改造前一致）。
  bool _rateByKey(int rating) {
    if (!_showingAnswer) return false;
    _rate(rating);
    return true;
  }

  /// 按钮提示里的快捷键：取该动作**当前**的第一条键盘绑定（改了键提示跟着变，清空了就
  /// 不挂）。
  String _withKeyHint(String label, ShortcutAction action) {
    final List<InputBinding> keys = _shortcuts
        .bindingsFor(action)
        .keyboardBindings;
    return keys.isEmpty ? label : '$label (${keys.first.displayLabel})';
  }

  /// 空格 / Enter / 手柄 A：问题面 → 显示答案；答案面 →「良好」。
  void _primary() {
    if (_showingAnswer) {
      _rate(3);
    } else {
      _showAnswer();
    }
  }

  /// 卡面键盘桥的键表（按注册表当前绑定导出），内容没变时复用同一个实例：卡面 widget
  /// 缓存（[_cardFace]）按身份比较输入。
  List<String> _bridgeKeys = const <String>[];

  List<String> _currentBridgeKeys() {
    final List<String> fresh = srsReviewBridgeTokens(_shortcuts);
    if (!listEquals(fresh, _bridgeKeys)) _bridgeKeys = fresh;
    return _bridgeKeys;
  }

  /// 卡面键桥的弹窗键表（[srsReviewPopupBridgeTokens]），同样按内容复用实例。
  List<String> _popupBridgeKeys = const <String>[];

  List<String> _currentPopupBridgeKeys() {
    final List<String> fresh = srsReviewPopupBridgeTokens(_shortcuts);
    if (!listEquals(fresh, _popupBridgeKeys)) _popupBridgeKeys = fresh;
    return _popupBridgeKeys;
  }

  /// WebView 持焦时经键盘桥回传的 token：反解析成绑定后走与 Flutter 焦点路径同一个
  /// `resolve`；本页没中的再按 universal 解析「返回上一级」（桥已
  /// preventDefault 掐掉了这次按键，不自己兜底它就被吞了）。
  void _onBridgeKey(String token) {
    final InputBinding? binding = InputBinding.fromBridgeToken(token);
    // 弹窗自己的键先于「弹窗开着整条吞掉」的门（BUG-5968，与 [_onKey] 同理）。
    final SurfaceShortcutHit? hit = binding == null
        ? null
        : resolveSurfaceShortcut(
            _shortcuts,
            ShortcutSurface.srsReview,
            KeyboardShortcutInput.binding(binding),
          );
    if (hit != null && hit.ranOnPopup) return;
    if (_lookup.guardBridgeToken(
      token,
      dismiss:
          _lookup.isOpen &&
          binding != null &&
          _dismissesLookup(binding.key, binding.modifiers),
    )) {
      return;
    }
    final ShortcutAction? action = hit?.action;
    if (action == null) return;
    // 桥已 preventDefault 掐掉了这次按键，「返回上一级」不自己兜底就被吞了。
    if (action == ShortcutAction.globalBack) {
      unawaited(Navigator.of(context).maybePop());
      return;
    }
    _executeShortcut(action);
  }

  /// 当前卡笔记里的出处链接（制卡时写进来源字段的 `fushi://source`）。顶栏「回到
  /// 出处」按它显示——不依赖卡面模板是否把来源字段渲染出来。
  CardSourceLink? get _currentSourceLink {
    final SrsCardDetail? detail = _detail;
    return detail == null
        ? null
        : cardSourceLinkOfFields(detail.note.fields.values);
  }

  /// 卡面里点了 Fushi 来源链接 / 顶栏「回到出处」：跳回书 / 漫画 / 视频 / 游戏 /
  /// 音乐的对应位置。
  void _openSource(CardSourceLink link) {
    _lookup.closeAll();
    srsRunLogged(
      'SrsReview.openSource',
      () => ref.read(cardSourceOpenerProvider)(ref: ref, link: link),
    );
  }

  /// WebView 卡面里点了图片（[SrsCardFace.onImageTap]）：页内地址换回媒体名，用原生卡
  /// 那个可缩放的全屏查看；关掉后焦点回复习页（WebView 拿走过 OS 焦点）。
  void _viewCardImage(String src, [Offset? menuAt]) {
    final Uri? url = src.startsWith('data:') ? null : Uri.tryParse(src);
    final String? requested = url == null ? src : srsMediaNameFromUrl(url);
    if (requested == null) return;
    // 卡片脚本运行时拼出的原名（BUG-5950）按笔记类型的媒体别名换成内容名，与卡面拦截器同一规则。
    final String name =
        _rendered?.mediaAliases.storedNameOf(requested) ?? requested;
    srsRunLogged('SrsReview.viewCardImage', () async {
      final int generation = _shownGeneration;
      final SrsMediaStore? store = await ref.read(srsMediaStoreProvider.future);
      if (!mounted || generation != _shownGeneration) return;
      final ImageProvider<Object>? provider = srsCardImageProvider(name, store);
      final Widget? picture = srsCardImageWidget(
        name,
        store,
        fit: BoxFit.contain,
      );
      if (picture == null || provider == null) return;
      _lookup.closeAll();
      Future<void> zoom() async {
        if (!mounted || generation != _shownGeneration) return;
        await showSrsImageViewer(context, picture, provider);
        if (mounted) _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
      }

      if (menuAt == null) {
        await zoom();
      } else {
        await showSrsImageMenu(
          context,
          menuAt,
          provider: provider,
          zoom: () => unawaited(zoom()),
        );
      }
    });
  }

  // ------------------------------------------------------------------ 界面

  String get _countsText {
    final SrsCustomStudyProgress? custom = _customProgress;
    if (widget.custom != null && custom != null) {
      return '${t.srs_custom_study_left} ${custom.left} · '
          '${t.srs_count_learn} ${custom.learn}';
    }
    final String review = _reviewCell.label() ?? '';
    return '${t.srs_count_new} $_newCount · ${t.srs_count_learn} $_learnCount · '
        '$review';
  }

  bool get _pendingDecision => _detail?.note.hasPendingDecision ?? false;

  void _openPendingNote() {
    final SrsCardDetail? detail = _detail;
    if (detail == null) return;
    unawaited(_editNote(detail));
  }

  /// 复习中高频的几项（撤销 / 待决 / 重播 / 编辑），优先级最高、最后才收进「⋯」；其余卡片
  /// 操作与设置在 [_menuItems]，优先级最低、宽度不够时先收。撤销在没有可撤销的评分时不占位
  /// （Ctrl+Z 照常）。
  List<FushiToolbarItem> _actionItems() => <FushiToolbarItem>[
    if (_canUndo)
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_undo'),
        icon: FushiIcons.undo,
        label: t.undo,
        tooltip: _withKeyHint(t.undo, ShortcutAction.srsReviewUndo),
        onPressed: _busy ? null : _undoLast,
      ),
    if (_pendingDecision)
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_pending'),
        icon: FushiIcons.warning,
        label: t.srs_review_pending_decision,
        selected: true,
        onPressed: _openPendingNote,
      ),
    if (_detail != null &&
        _replayNames(includeQuestion: _replayIncludesQuestion).isNotEmpty)
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_replay_audio'),
        icon: FushiIcons.replay,
        label: t.srs_review_replay_audio,
        onPressed: _replayAudio,
      ),
    if (_currentSourceLink case final CardSourceLink source)
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_open_source'),
        icon: cardSourceKindIcon(source.kind),
        label: t.card_source_open,
        onPressed: () => _openSource(source),
      ),
    if (_detail != null)
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_edit'),
        icon: FushiIcons.edit,
        label: t.srs_note_edit,
        tooltip: _withKeyHint(t.srs_note_edit, _CardAction.edit.shortcut),
        onPressed: _busy
            ? null
            : () => unawaited(_onCardAction(_CardAction.edit)),
      ),
  ];

  /// 像 Anki 一样从复习跳到浏览、直接落在正在复习的这张卡上（旁边就是预览与编辑）；
  /// 浏览里改了它、挂起了它或删了它，本页按库对齐（[_pushOver]）。
  Future<void> _openBrowse() async {
    final SrsCardDetail? detail = _detail;
    if (detail == null) return;
    await _pushOver(
      (_) => SrsBrowsePage(
        initialCardId: detail.card.id,
        onChangeNoteType: showSrsChangeNoteTypeFlow,
        onMigrateToFushiCard: srsMigrateNotesToFushiCard,
      ),
    );
  }

  /// 卡面样式入口，按当前这张卡的笔记类型分流：Fushi 卡片 → 可视化外观页；其它类型 →
  /// 这张卡所用模板的编辑器（正面 / 背面 / 样式 + 预览，即 Anki 式的渲染规则自定义）。
  FushiToolbarItem? get _appearanceItem {
    final SrsCardDetail? detail = _detail;
    if (detail == null) return null;
    if (detail.noteType.builtinKey == kSrsBuiltinFushiCardKey) {
      return FushiToolbarItem(
        key: const ValueKey<String>('srs_review_appearance'),
        icon: FushiIcons.appearance,
        label: t.srs_card_appearance_title,
        onPressed: () => srsRunLogged(
          'SrsReview.appearance',
          () => openSrsCardAppearancePage(context),
        ),
      );
    }
    final SrsTemplateDef? tpl = detail.template;
    if (tpl == null) return null;
    return FushiToolbarItem(
      key: const ValueKey<String>('srs_review_edit_template'),
      // 模板编辑器（正面 / 背面 / 样式源码）用代码图标，不与卡面外观的调色板混成一样。
      icon: FushiIcons.code,
      label: t.srs_card_edit_template(name: detail.noteType.name),
      // 模板 / CSS 改了，当前这张（及预取的下一张）按新模板重画（[_pushOver]）。
      onPressed: () => srsRunLogged(
        'SrsReview.editTemplate',
        () => _pushOver(
          (_) => SrsTemplateEditorPage(
            noteTypeId: detail.noteType.id,
            templateId: tpl.id,
          ),
        ),
      ),
    );
  }

  /// 低优先级的卡片操作与设置，按优先级从高到低排（宽度不够时从**末尾**起先收进「⋯」）：
  /// 复习中常用的标记 / 埋卡 / 暂停在前，浏览与设置居中，低频又带破坏性的移牌组 / 重置 /
  /// 删除最后、最先收起。显示类开关（只留重来 / 良好、卡面跟随设计系统、间隔、剩余数）
  /// 不再各占一颗顶栏按钮，统一在「复习选项」面板里（[showSrsReviewLayoutSheet]）。
  List<FushiToolbarItem> _menuItems() {
    final SrsCardDetail? detail = _detail;
    if (detail == null) return const <FushiToolbarItem>[];
    final bool fushiCard =
        detail.noteType.builtinKey == kSrsBuiltinFushiCardKey;
    return <FushiToolbarItem>[
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_flag'),
        icon: FushiIcons.flag,
        label: t.srs_card_flag,
        tooltip: _withKeyHint(t.srs_card_flag, _CardAction.flag.shortcut),
        onPressed: _busy
            ? null
            : () => unawaited(_onCardAction(_CardAction.flag)),
      ),
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_bury'),
        icon: FushiIcons.schedule,
        label: t.srs_card_bury,
        tooltip: _withKeyHint(t.srs_card_bury, _CardAction.bury.shortcut),
        onPressed: _busy
            ? null
            : () => unawaited(_onCardAction(_CardAction.bury)),
      ),
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_suspend'),
        icon: FushiIcons.pause,
        label: t.srs_card_suspend,
        tooltip: _withKeyHint(t.srs_card_suspend, _CardAction.suspend.shortcut),
        onPressed: _busy
            ? null
            : () => unawaited(_onCardAction(_CardAction.suspend)),
      ),
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_browse'),
        icon: FushiIcons.search,
        label: t.srs_browse_title,
        onPressed: () => srsRunLogged('SrsReview.browse', _openBrowse),
      ),
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_layout'),
        icon: FushiIcons.dashboardCustomize,
        label: t.srs_review_layout_title,
        onPressed: () => srsRunLogged(
          'SrsReview.layout',
          () => _focusOwnership.guardOverlay(
            () => showSrsReviewLayoutSheet(context, showDesignSkin: !fushiCard),
          ),
        ),
      ),
      ..._audioSettingItems(),
      ?_appearanceItem,
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_move'),
        icon: FushiIcons.moveFile,
        label: t.srs_card_move,
        tooltip: _withKeyHint(t.srs_card_move, _CardAction.move.shortcut),
        onPressed: _busy
            ? null
            : () => unawaited(_onCardAction(_CardAction.move)),
      ),
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_reset'),
        icon: FushiIcons.restart,
        label: t.srs_card_reset,
        tooltip: _withKeyHint(t.srs_card_reset, _CardAction.reset.shortcut),
        onPressed: _busy
            ? null
            : () => unawaited(_onCardAction(_CardAction.reset)),
      ),
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_delete'),
        icon: FushiIcons.delete,
        label: t.srs_note_delete,
        tooltip: _withKeyHint(
          t.srs_note_delete,
          _CardAction.deleteNote.shortcut,
        ),
        onPressed: _busy
            ? null
            : () => unawaited(_onCardAction(_CardAction.deleteNote)),
      ),
    ];
  }

  /// 「牌组设置」：打开当前卡的音频 / 排程设置所在的牌组（own 祖先）。音频两项是
  /// 按牌组的（Anki 按预设），在这里改；回来后按新设置重读当前卡。
  List<FushiToolbarItem> _audioSettingItems() {
    final SrsDeckView? owner = _audioOwner;
    if (owner == null) return const <FushiToolbarItem>[];
    return <FushiToolbarItem>[
      FushiToolbarItem(
        key: const ValueKey<String>('srs_review_deck_settings'),
        icon: FushiIcons.settingsGear,
        label: t.srs_deck_settings,
        onPressed: () => srsRunLogged(
          'SrsReview.deckSettings',
          () => _openDeckSettings(owner.id),
        ),
      ),
    ];
  }

  /// 牌组设置页回来后，当前会话立即按新设置走（BUG-3547 / BUG-3546）。
  ///
  /// 排程层没有跨调用的配置快照：`SrsDbStore.nextCard` / `answer` / `preview` 每次都现读
  /// 牌组树，所以「下一张选谁」（每日上限、学习卡优先）与「评分后的间隔」（学习步长、
  /// 记忆率、最大间隔）在下一次调用时自然用新值，**没有预排好的队列需要重建**。
  /// 过期的只有本页自己缓存的东西，由 [_pushOver] → [_syncWithStore] 按牌组链的签名认出：
  /// - 当前这张的间隔预览、计数、标题、音频开关：[_reloadCurrent] 现读，自动播放开关变了当场按新设置播 / 停；
  /// - 预取的下一张：它连同出发时读到的音频设置一起缓存（[_PrefetchedCard.audioOwner]），取用前比版本
  ///   （[_takePrefetch]），设置页一关就按评分键也不会拿旧快照显示下一张。
  ///
  /// 当前这张卡本身不换：用户正在看它（可能已翻到答案面），与 Anki 一样让它答完；
  /// 调低了每日上限时，答完这张后的选卡按新上限走。
  Future<void> _openDeckSettings(String deckId) =>
      _pushOver((_) => SrsDeckSettingsPage(deckId: deckId));

  /// 悬浮态下没有卡面可点（读失败 / 复习完 / 读完了却没有库）：顶栏常驻，不然连返回键都
  /// 唤不出来。
  bool get _chromeForced =>
      _error != null || _finished || (!_loading && _store == null);

  void _toggleChrome() {
    if (!mounted || !ref.read(srsReviewChromeFloatingProvider)) return;
    setState(() => _chromeShown = !_chromeShown);
  }

  // ------------------------------------------------------------------ 卡面手势

  SrsReviewSide get _side =>
      _showingAnswer ? SrsReviewSide.back : SrsReviewSide.front;

  /// 当前这一面开着的识别器（随映射 / 「只留重来 / 良好」/ 翻面变）。
  SrsCardGestureArming get _gestureArming => ref
      .read(srsReviewGesturesProvider)
      .arming(_side, hideHardEasy: ref.read(srsReviewHideHardEasyProvider));

  /// [g] 在当前这一面实际执行的动作。
  SrsReviewGestureAction _resolveGesture(SrsReviewGesture g) => ref
      .read(srsReviewGesturesProvider)
      .resolve(_side, g, hideHardEasy: ref.read(srsReviewHideHardEasyProvider));

  /// 卡面回报的手势（WebView 卡面经页内指针脚本、原生卡面经 [SrsCardGestureRegion]，同一
  /// 套判据）。查词弹窗开着时卡面上的点按是关弹窗，不执行手势。
  void _onCardGesture(SrsCardGestureEvent event) {
    if (!mounted) return;
    switch (event.kind) {
      case SrsCardGestureKind.drag:
        _onCardDrag(event.delta);
        return;
      case SrsCardGestureKind.cancel:
        _swipeHint.value = null;
        return;
      case SrsCardGestureKind.release:
        _swipeHint.value = null;
        if (_lookup.isOpen) return;
        final SrsCardGestureArming arming = _gestureArming;
        final SrsReviewGesture? swipe = srsClassifySwipe(
          event.delta,
          event.velocity,
          horizontal: arming.swipeHorizontal,
          vertical: arming.swipeVertical,
        );
        if (swipe != null) _runGestureAction(_resolveGesture(swipe));
        return;
      case SrsCardGestureKind.tap:
      case SrsCardGestureKind.doubleTap:
      case SrsCardGestureKind.longPress:
        if (_lookup.isOpen) return;
        final SrsReviewGesture gesture = switch (event.kind) {
          SrsCardGestureKind.doubleTap => SrsReviewGesture.doubleTap,
          SrsCardGestureKind.longPress => SrsReviewGesture.longPress,
          _ => srsTapGestureOf(_tapZoneOf(event.position)),
        };
        _runGestureAction(_resolveGesture(gesture));
    }
  }

  /// 单击落点在卡面区域的哪一个三分之一。
  SrsTapZone _tapZoneOf(Offset global) {
    final RenderObject? box = _cardSurfaceKey.currentContext
        ?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return SrsTapZone.center;
    final Offset local = box.globalToLocal(global);
    return srsTapZoneOf(local.dx, left: 0, width: box.size.width);
  }

  /// 滑动途中：只有朝着绑了动作的方向拖时卡面才跟手、显示松手会执行什么。
  void _onCardDrag(Offset delta) {
    final SrsCardGestureArming arming = _gestureArming;
    final ({SrsReviewGesture gesture, Offset offset, double progress})?
    preview = srsSwipePreview(
      delta,
      horizontal: arming.swipeHorizontal,
      vertical: arming.swipeVertical,
    );
    final SrsReviewGestureAction action = preview == null || _lookup.isOpen
        ? SrsReviewGestureAction.none
        : _resolveGesture(preview.gesture);
    _swipeHint.value = action == SrsReviewGestureAction.none
        ? null
        : SrsSwipeHint(
            offset: preview!.offset,
            progress: preview.progress,
            action: action,
            interval: _gestureInterval(action),
          );
  }

  /// 滑动提示上跟着评分名显示的下次间隔（与评分按钮同一份，同受「显示间隔」管）；不是评分
  /// 为空串。评分按钮藏掉后只有这里看得到。
  String _gestureInterval(SrsReviewGestureAction action) {
    final int? rating = action.rating;
    if (rating == null || !ref.read(srsReviewShowIntervalsProvider)) return '';
    return _ratingInterval(rating);
  }

  /// 答案面不显示评分按钮：用户开了「隐藏评分按钮」，而且不靠按钮也评得了（现算，手势被
  /// 清掉按钮当场回来）。读屏开着时手势归读屏，按钮照常显示。
  bool _ratingBarHidden(BuildContext context) =>
      ref.watch(srsReviewHideRatingBarProvider) &&
      ref.watch(srsReviewRatingBarHideableProvider) &&
      !MediaQuery.accessibleNavigationOf(context);

  /// 答案面底栏里一样东西都没有：评分按钮藏着、没开直接编辑、没有重播键与朗读键。这时
  /// 四周的留白也收掉，卡面铺满。
  bool _bottomBarEmpty(BuildContext context) =>
      _showingAnswer &&
      _ratingBarHidden(context) &&
      !ref.watch(srsReviewInlineEditProvider) &&
      _bottomReplaySlots().isEmpty &&
      !(ref.watch(srsReviewTtsProvider).speakSelection &&
          (_editSelection?.key ?? '').isNotEmpty);

  /// 执行手势绑定的动作：一律走复习页现成的实现（与按钮 / 快捷键同一条路径），按钮在
  /// 忙碌时禁用的（评分、撤销）这里同样不响应。
  void _runGestureAction(SrsReviewGestureAction action) {
    switch (action) {
      case SrsReviewGestureAction.none:
        return;
      case SrsReviewGestureAction.showAnswer:
        _showAnswer();
      case SrsReviewGestureAction.rateAgain ||
          SrsReviewGestureAction.rateHard ||
          SrsReviewGestureAction.rateGood ||
          SrsReviewGestureAction.rateEasy:
        if (!_busy) _rate(action.rating!);
      case SrsReviewGestureAction.undo:
        if (!_busy) _undoLast();
      case SrsReviewGestureAction.replayAudio:
        _replayAudio();
      case SrsReviewGestureAction.toggleToolbar:
        _toggleChrome();
      case SrsReviewGestureAction.editNote:
        unawaited(_onCardAction(_CardAction.edit));
      case SrsReviewGestureAction.bury:
        unawaited(_onCardAction(_CardAction.bury));
      case SrsReviewGestureAction.suspend:
        unawaited(_onCardAction(_CardAction.suspend));
      case SrsReviewGestureAction.flag:
        unawaited(_onCardAction(_CardAction.flag));
    }
  }

  /// 图片、视频先认领，未消费的右键才切换悬浮顶栏。
  void _onPagePointerDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse ||
        (event.buttons & kSecondaryMouseButton) == 0 ||
        _lookup.isOpen) {
      return;
    }
    dispatchClaimedMouseAction(event, () {
      _toggleChrome();
      return true;
    });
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
        title: _title,
        subtitle: _finished || !ref.watch(srsReviewShowCountsProvider)
            ? ''
            : _countsText,
        leading: fushiRouteBackLeading(
          context,
          key: const ValueKey<String>('srs_review_back'),
        ),
        actions: <List<FushiToolbarItem>>[_actionItems()],
        // 牌组名与卡片计数优先完整显示，动作放不下先收进「⋯」（用户 2026-11-03）。
        titleFirst: true,
        // 默认平铺、宽度不够才按优先级收进「⋯」（自适应溢出，CLAUDE.md 工具栏规则）。
        overflow: _menuItems(),
      ),
    );
  }

  /// Apple：全部平铺成图标，放不下时由页头按优先级收进「⋯」（[FushiPageScaffold] 的
  /// 自适应收纳，同级越靠后越先收：[_menuItems] 先收，高频项最后收）。
  List<Widget> _buildAppleActions() => <Widget>[
    for (final FushiToolbarItem item in <FushiToolbarItem>[
      ..._actionItems(),
      ..._menuItems(),
    ])
      FushiIconButton(
        key: item.key,
        icon: item.icon,
        tooltip: item.tooltip ?? item.label,
        enabled: item.onPressed != null,
        selected: item.selected,
        onTap: item.onPressed,
      ),
  ];

  @override
  Widget build(BuildContext context) {
    // 悬浮顶栏：页头不占布局（空页头），两套设计系统都改由正文上层的悬浮胶囊栏
    // （[_buildTopBar]）承载，默认收起、点空白 / 右键唤出。
    final bool floating = ref.watch(srsReviewChromeFloatingProvider);
    // 手柄：Actions 必须是本页焦点节点的祖先——桌面轮询与 Android 键事件都从
    // primaryFocus 往上派发 GamepadButtonIntent。
    // 复习答题页单独取背景（拍板台 xxbbL0j15l）：默认继承复习模块（牌组总览），
    // 可在「外观 › 页面背景 › 复习」里单独换图或关掉。
    // 查词弹窗开着时页面级返回先关一层（[_onPopInvoked]）：弹窗挂在根 Overlay、不是路由，
    // 不拦的话根上的「返回上一级」/ 系统返回会连页带弹窗一起退出复习（反馈 wJmcCQBVn1）。
    return ListenableBuilder(
      listenable: _lookup,
      builder: (BuildContext context, Widget? child) => PopScope<Object?>(
        canPop: !_lookup.isOpen,
        onPopInvokedWithResult: _onPopInvoked,
        child: child!,
      ),
      child: FushiBackdropPage(
        page: PageBackdropPage.srsReview,
        child: Actions(
          actions: <Type, Action<Intent>>{
            GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
              onInvoke: (GamepadButtonIntent intent) =>
                  _handleGamepadButton(intent.button),
            ),
          },
          child: Focus(
            focusNode: _focusNode,
            autofocus: true,
            onKeyEvent: _onKey,
            child: FushiPageScaffold(
              title: _title,
              masthead: false,
              header: floating ? const SizedBox.shrink() : null,
              materialHeader: floating ? null : _buildTopBar(context),
              actions: floating ? const <Widget>[] : _buildAppleActions(),
              headerBottom:
                  !floating &&
                      !_finished &&
                      ref.watch(srsReviewShowCountsProvider)
                  ? SrsCountTriple(
                      newCount: _newCount,
                      learnCount: _learnCount,
                      reviewCount: _reviewCount,
                      reviewMinutesLeft: _reviewMinutesLeft,
                      reviewEstimated: _reviewEstimated,
                      reviewEligible: _reviewEligible,
                      dense: true,
                    )
                  : null,
              body: Builder(
                builder: (BuildContext context) => _withFloatingChrome(
                  context,
                  floating: floating,
                  child: Padding(
                    // 正文从浮动页头底下开始：整面 WebView 的卡面滚不到页头下面，整体让位。
                    // 原生 Fushi 卡面例外：铺到页头底下、把让位高度当滚动内边距（见
                    // [SrsFushiCardView.topInset]），往下翻页头收起后不留一条空带。
                    padding: EdgeInsets.only(
                      top: _cardScrollsUnderHeader
                          ? 0
                          : MediaQuery.paddingOf(context).top,
                    ),
                    child: AnimatedSwitcher(
                      duration: fushiMotionDuration(
                        context,
                        FushiMotion.medium,
                      ),
                      switchInCurve: FushiMotion.enter,
                      switchOutCurve: FushiMotion.exit,
                      child: KeyedSubtree(
                        // 读首张卡期间与出卡后同一棵子树（'review'）：卡面平台视图在读库的同时
                        // 就开始创建，不在数据到了之后才冷建（见 [_buildBody]）。
                        key: ValueKey<String>(
                          _error != null
                              ? 'error'
                              : _finished
                              ? 'finished'
                              : 'review',
                        ),
                        child: _buildBody(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 悬浮态：正文之上压一条悬浮顶栏（与小说、漫画阅读器同款弹簧滑入 / 淡出），右键
  /// 切换显隐。固定页头时原样返回 [child]。
  Widget _withFloatingChrome(
    BuildContext context, {
    required bool floating,
    required Widget child,
  }) {
    if (!floating) return child;
    return Listener(
      onPointerDown: _onPagePointerDown,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          child,
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: FushiChromeReveal(
              key: const ValueKey<String>('srs-review-floating-chrome'),
              visible: _chromeShown || _chromeForced,
              child: SafeArea(bottom: false, child: _buildTopBar(context)),
            ),
          ),
        ],
      ),
    );
  }

  /// 当前显示的是原生卡面（Flutter 滚动，能滚到浮动页头底下）。
  bool get _cardScrollsUnderHeader =>
      !_loading &&
      _error == null &&
      !_finished &&
      _detail != null &&
      _nativeFace(_rendered);

  /// 这张卡走哪种卡面（[srsCardFaceRoute]：原生 Fushi 混合卡面 / 原生 HTML 卡面 / 整面 WebView，
  /// 判据按内容记忆）。[detail] 缺省为当前卡（预取时传那张卡的）。
  SrsCardFaceRoute? _routeOf(
    SrsRenderedCard? rendered, [
    SrsCardDetail? detail,
  ]) => rendered == null
      ? null
      : srsCardFaceRoute(
          rendered,
          fushiCard:
              (detail ?? _detail)?.noteType.builtinKey ==
              kSrsBuiltinFushiCardKey,
          languageCode: ref.read(appProvider).defaultContentLanguage,
        );

  /// 卡面由 Flutter 原生画（Fushi 卡片混合渲染或原生 HTML 卡面）。
  bool _nativeFace(SrsRenderedCard? rendered) =>
      _routeOf(rendered)?.isNative ?? false;

  /// 已记过的整面 WebView 回退（笔记类型 × 模板 × 原因类别），会话内每种只记一次。
  final Set<String> _loggedWebFallbacks = <String>{};

  /// 卡面走了整面 WebView：把卡在哪一道记进诊断日志（反馈 O5YDP27Xko：以前静默回退，
  /// 查不出是模板、样式、媒体还是区块的原因）。
  void _logWebFallback(SrsCardDetail detail, SrsCardNativeFallback fallback) {
    final String key =
        '${detail.noteType.id}\u0000${detail.template?.id}\u0000'
        '${fallback.code.name}';
    if (!_loggedWebFallbacks.add(key)) return;
    ErrorLogService.instance.logDiagnostic(
      'SrsCardFace.webFallback',
      'noteType=${detail.noteType.name} '
          'builtin=${detail.noteType.builtinKey ?? '-'} '
          'tpl=${detail.template?.name ?? '-'} reason=$fallback',
    );
  }

  Widget _buildBody(BuildContext context) {
    // 首张卡还在读：先把卡面（WebView 外壳）建起来、上面压加载指示。WebView 冷建 +
    // 外壳加载与读库并行，数据一到只在同一个平台视图里换内容（BUG-3579 实测这段在
    // 数据之后串行要 0.8~1.3 s）。
    if (_loading) return _buildCard(context);
    final Object? error = _error;
    if (error != null) {
      return SrsLoadErrorView(
        error: error,
        retryKey: const ValueKey<String>('srs-review-load-retry'),
        onRetry: _retryLoad,
      );
    }
    if (_finished && _rwkvPending) return _buildRwkvPending(context);
    if (_finished) return _buildFinished(context);
    return _buildCard(context);
  }

  /// 队列空了而 RWKV 还没准备好：说清楚在等什么（下载 / 回放 / 失败），失败给「重试」。
  Widget _buildRwkvPending(BuildContext context) {
    final SrsRwkvStatus? status = _rwkvStatus;
    final SrsRwkvStatusSource? service = _rwkv;
    final bool failed = status?.phase == SrsRwkvPhase.failed;
    final String? detail = switch (status?.phase) {
      SrsRwkvPhase.failed => t.srs_settings_rwkv_failed(
        error: '${status!.error}',
      ),
      SrsRwkvPhase.downloading => t.srs_settings_rwkv_downloading(
        percent: status!.total > 0
            ? (status.done / status.total * 100).round()
            : 0,
      ),
      SrsRwkvPhase.preparing when status!.total > 0 =>
        t.srs_settings_rwkv_preparing(done: status.done, total: status.total),
      SrsRwkvPhase.preparing ||
      SrsRwkvPhase.idle => t.srs_settings_rwkv_preparing_start,
      _ => null,
    };
    return FushiEntranceScope(
      child: Center(
        child: FushiStaggeredEntrance(
          index: 0,
          child: FushiPlaceholderMessage(
            key: const ValueKey<String>('srs-review-rwkv-pending'),
            icon: failed ? FushiIcons.error : FushiIcons.warning,
            tone: failed
                ? FushiPlaceholderTone.error
                : FushiPlaceholderTone.neutral,
            message: t.srs_review_rwkv_pending,
            detail: detail,
            action: _finishedActions(<Widget>[
              if (failed && service != null)
                FushiFilledButton(
                  key: const ValueKey<String>('srs-review-rwkv-retry'),
                  onPressed: () => srsRunLogged(
                    'SrsRwkvService.start',
                    () => service.start(force: true),
                  ),
                  child: Text(t.retry),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  /// 「复习完」页的标题与说明。RWKV 牌组归零只是「没答过的卡估计都高于目标」，不等于今天做完了；上限用完时还有合格
  /// 的卡没出。又排得出卡（[_moreDue]）而数字是估计时说明它会变。自定义学习不看上限与估计，照旧。
  ({String title, String? reason}) get _finishedText {
    if (widget.custom != null) return (title: t.srs_review_done, reason: null);
    final SrsReviewCell review = _reviewCell;
    return (
      title: review.emptyTitle(t.srs_review_done),
      reason:
          review.note ??
          (review.showsEstimate ? t.srs_count_review_estimated_tip : null),
    );
  }

  Widget _buildFinished(BuildContext context) {
    final ({String title, String? reason}) text = _finishedText;
    final NavigatorState navigator = Navigator.of(context);
    return FushiEntranceScope(
      child: Center(
        child: FushiStaggeredEntrance(
          index: 0,
          child: FushiPlaceholderMessage(
            key: const ValueKey<String>('srs-review-finished'),
            icon: FushiIcons.success,
            message: text.title,
            detail: t.srs_review_done_detail(n: _reviewedThisSession),
            details: <String>[?text.reason],
            action: _finishedActions(<Widget>[
              if (_canUndo)
                FushiOutlinedButton.icon(
                  onPressed: _busy ? null : _undoLast,
                  icon: const FushiIcon(FushiIcons.undo),
                  label: Text(t.undo),
                ),
              if (navigator.canPop())
                FushiFilledButton.tonalIcon(
                  onPressed: () => unawaited(navigator.maybePop()),
                  icon: const FushiIcon(FushiIcons.back),
                  label: Text(t.srs_review_back_to_decks),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  /// 「复习完」/「等 RWKV」页的动作行：[_moreDue] 时在最前面加「有新的到期卡」入口。入口随库变化出现 / 收起，
  /// 整行交叉淡入淡出（不跳）。一个动作都没有时 null。
  Widget? _finishedActions(List<Widget> actions) {
    final List<Widget> children = <Widget>[
      if (_moreDue)
        FushiFilledButton.icon(
          key: const ValueKey<String>('srs-review-more-due'),
          onPressed: _resumeMoreDue,
          icon: const FushiIcon(FushiIcons.play),
          label: Text(t.srs_review_more_due_continue),
        ),
      ...actions,
    ];
    if (children.isEmpty) return null;
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      child: Wrap(
        key: ValueKey<bool>(_moreDue),
        spacing: FushiDesignTokens.of(context).spacing.gap,
        children: children,
      ),
    );
  }

  /// 上一次建好的卡面 widget 与建它用的输入（[_cardFace]）。
  ({Object inputs, Widget face})? _faceCache;

  /// 卡面 widget：输入没变时原样返回上一次的**同一个实例**，框架据此跳过整棵卡面子树的重建。
  ///
  /// 本页的 setState 大多与卡面无关（忙碌态开 / 关、计数与间隔预览补齐、媒体探测），以前每次都
  /// 新建 [SrsCardFace] → 原生 Fushi 卡面 / 释义 WebView 整棵重建；换一张卡要重建三四遍，与下一张
  /// 卡的进场动画抢同几帧。卡面自己订阅的主题 / 外观 / provider 变了，照样由它自己重建。
  Widget _cardFace(
    BuildContext context, {
    required SrsCardDetail? detail,
    required SrsRenderedCard? rendered,
    required SrsCardFaceBuilder faceBuilder,
    required String language,
    required double zoom,
    required String hostCss,
    required MediaQueryData media,
    required SrsCardGestureArming gestureArming,
  }) {
    final List<String> bridgeKeys = _currentBridgeKeys();
    final List<String> popupBridgeKeys = _currentPopupBridgeKeys();
    final bool inlineEdit = ref.watch(srsReviewInlineEditProvider);
    // 选区上报给「复习时编辑」与「朗读选中文字」共用（[_editSelection]）。
    final bool reportSelection =
        inlineEdit ||
        ref.watch(
          srsReviewTtsProvider.select((SrsReviewTts v) => v.speakSelection),
        );
    final Object inputs = (
      reportSelection,
      bridgeKeys,
      popupBridgeKeys,
      gestureArming,
      detail?.card.id,
      detail?.noteType.builtinKey,
      rendered,
      _showingAnswer,
      faceBuilder,
      language,
      zoom,
      hostCss,
      _autoplayEnabled,
      media,
    );
    final ({Object inputs, Widget face})? hit = _faceCache;
    if (hit != null && hit.inputs == inputs) return hit.face;
    final SrsCardFace face = SrsCardFace(
      cardId: detail?.card.id ?? '',
      showingAnswer: _showingAnswer,
      bodyHtml: rendered == null
          ? ''
          : _showingAnswer
          ? rendered.answer
          : rendered.question,
      css: rendered?.css ?? '',
      mediaAliases: rendered?.mediaAliases ?? SrsMediaAliases.empty,
      languageCode: language.isEmpty ? null : language,
      onBridgeKey: _onBridgeKey,
      bridgeKeys: bridgeKeys,
      popupBridgeKeys: popupBridgeKeys,
      fushiCard: detail?.noteType.builtinKey == kSrsBuiltinFushiCardKey,
      pageZoom: zoom == 1 ? null : zoom,
      onZoomWheel: _zoomWheel,
      onSourceLink: _openSource,
      // 「卡面图片大小」随主题原地下发（不重放卡片）；Fushi 卡片的原生图片读同一设置。
      hostCss: hostCss,
      onImageTap: _viewCardImage,
      onImageMenu: _viewCardImage,
      onMenuMiss: () {
        if (!_lookup.isOpen) _toggleChrome();
      },
      // 卡面页内自己出声的媒体（视频制卡的同步片段等）同样服从牌组的自动播放开关
      // （BUG-3546）；`[sound:]` 由 [_autoplayAudio] 按同一开关处理。
      autoplayMedia: _autoplayEnabled,
      onPlayAudio: _playNames,
      onVisibleSounds: _onVisibleSounds,
      onCardGesture: _onCardGesture,
      gestureArming: gestureArming,
      onEditSelection: reportSelection ? _onEditSelection : null,
    );
    // 内置 Fushi 卡片（模板未改或只调了区块布局）走原生 + 释义 WebView 的混合渲染；其余卡片两面都在原生
    // 认得的 HTML / CSS 子集里就整面原生（[srsHtmlCardOf]），否则整面 WebView。
    final SrsCardFaceRoute? route = _routeOf(rendered);
    if (route is SrsCardFaceWeb && detail != null) {
      _logWebFallback(detail, route.fallback);
    }
    final Widget built = route is SrsCardFaceHtmlNative
        ? SrsHtmlCardView(
            key: const ValueKey<String>('srs-html-card-view'),
            face: face,
            source: route.card.face(answerSide: _showingAnswer),
            topInset: media.padding.top,
            bottomInset: _bottomBarInset,
            zoom: zoom,
          )
        : route is SrsCardFaceFushiNative
        ? MediaQuery(
            // 原生区跟随卡面缩放：在系统字号倍率上再乘缩放倍率。
            data: media.copyWith(
              textScaler: TextScaler.linear(media.textScaler.scale(1) * zoom),
            ),
            child: SrsFushiCardView(
              key: const ValueKey<String>('srs-fushi-card-view'),
              face: face,
              fields: rendered!.fields,
              definitionsHtml: rendered.fushiCardDefinitions!,
              nsfw: rendered.nsfw,
              front: rendered.fushiCardFront,
              back: rendered.fushiCardBack,
              topInset: media.padding.top,
              bottomInset: _bottomBarInset,
            ),
          )
        : faceBuilder(context, face);
    _faceCache = (inputs: inputs, face: built);
    return built;
  }

  Widget _buildCard(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // null = 首张卡还在读（[_buildBody]）：空卡面先建平台视图，上面压加载指示。
    final SrsCardDetail? detail = _detail;
    final SrsRenderedCard? rendered = _rendered;
    final SrsCardFaceBuilder faceBuilder = ref.watch(
      srsCardFaceBuilderProvider,
    );
    final String language = ref.read(appProvider).defaultContentLanguage;
    final double zoom = ref.watch(srsReviewZoomProvider);
    final String hostCss = srsReviewImageSizeCss(
      ref.watch(srsReviewImageSizeProvider),
    );
    final MediaQueryData media = MediaQuery.of(context);
    final SrsCardGestureArming gestureArming = ref
        .watch(srsReviewGesturesProvider)
        .arming(_side, hideHardEasy: ref.watch(srsReviewHideHardEasyProvider));
    // 原生卡面（Fushi 卡片 / 原生 HTML 卡面）铺到底栏背后、把底栏高度当滚动内边距；整面
    // WebView 卡面滚不到底栏下面，停在底栏上沿（与顶端让位浮动页头同一口径，见
    // [_cardScrollsUnderHeader]）。
    final bool underBar = _nativeFace(rendered);
    // 底栏一律不画底（含卡面自定义配色时）：背后是路由层的页面背景（柔光 / 形状 / 自定义
    // 图片）。滚到底栏背后的原生卡面内容在整条底栏上沿裁掉（[_SrsBottomCutClipper]），
    // 不从按钮之间透出来。重播键那一行是底栏的固定行、一样算在内：以前只裁到按钮块上沿，
    // 重播键压在卡面上，滚动途中正好挡住它底下的释义（反馈 i9wAZdYMUT；这一口径取代
    // BUG-5617）。没有发音的卡那行收成 0 高，不占位。末尾内容靠卡面的底部滚动内边距（同一
    // 高度）滚到底栏以上。
    final double barCut = underBar ? _bottomBarHeight : 0;
    final Widget cardFace = _cardFace(
      context,
      detail: detail,
      rendered: rendered,
      faceBuilder: faceBuilder,
      language: language,
      zoom: zoom,
      hostCss: hostCss,
      media: media,
      gestureArming: gestureArming,
    );
    return SrsCardLookupHost(
      controller: _lookup,
      lookupEventSource: SrsLookupSource.srsReview,
      inputSurface: ShortcutSurface.srsReview,
      forwardedActions: const <ShortcutAction>{
        ShortcutAction.srsReviewDismissDict,
        ShortcutAction.globalBack,
      },
      // 弹窗整栈关掉：焦点回复习页（WebView / 弹窗拿走过 OS 焦点）。
      onClosed: () => _focusOwnership.reclaim(FocusReclaimCause.overlayClosed),
      // 结构恒定（卡面与底栏都是 Stack 里的 Positioned，只换 bottom 值）：换卡在原生 /
      // WebView 卡面间切换时不重挂卡面平台视图。卡面不画自己的底板、不留左右页边距，
      // 透出路由层的形状背景并铺满正文；底栏浮在卡面上面。
      child: Stack(
        children: <Widget>[
          Positioned(
            left: 0,
            top: 0,
            right: 0,
            bottom: underBar ? 0 : _bottomBarHeight,
            // Ctrl / ⌘ + 滚轮落在原生区（WebView 上的由页面脚本截下转来）：缩放卡面，
            // 并认领这次滚轮，外层不再滚动。
            child: Listener(
              key: _cardSurfaceKey,
              onPointerSignal: (PointerSignalEvent event) {
                if (event is! PointerScrollEvent) return;
                final HardwareKeyboard kb = HardwareKeyboard.instance;
                if (!kb.isControlPressed && !kb.isMetaPressed) return;
                GestureBinding.instance.pointerSignalResolver.register(
                  event,
                  (PointerSignalEvent e) =>
                      _zoomWheel((e as PointerScrollEvent).scrollDelta.dy),
                );
              },
              child: SizedBox.expand(
                key: const ValueKey<String>('srs-card-surface'),
                // 结构恒定（卡面在 Stack 第一格）：读首张卡时建起的卡面平台视图出卡后
                // 原地复用，加载指示只是压在上面的第二格。
                child: Stack(
                  fit: StackFit.passthrough,
                  children: <Widget>[
                    // 结构恒定：没在滑时位移为零，卡面平台视图不因手势重挂；裁切层恒在、
                    // 只换裁切高度（同样不重挂）。裁在滑动位移外面：底栏上沿固定不动。
                    ClipRect(
                      key: const ValueKey<String>('srs-card-under-bar-clip'),
                      clipper: _SrsBottomCutClipper(barCut),
                      clipBehavior: barCut > 0 ? Clip.hardEdge : Clip.none,
                      child: SrsSwipeFollow(hint: _swipeHint, child: cardFace),
                    ),
                    SrsSwipeHintBadge(hint: _swipeHint),
                    SrsRatedFeedbackChip(
                      // 原生卡面铺在底栏背后：提示抬到底栏上沿，不被底栏盖住。
                      bottomInset: underBar ? _bottomBarHeight : 0,
                      feedback: _showingAnswer || detail == null
                          ? null
                          : _lastRated,
                    ),
                    IgnorePointer(
                      child: AnimatedSwitcher(
                        duration: fushiMotionDuration(
                          context,
                          FushiMotion.medium,
                        ),
                        switchInCurve: FushiMotion.enter,
                        switchOutCurve: FushiMotion.exit,
                        child: detail == null
                            ? const FushiLoadingView(
                                key: ValueKey<String>('srs-card-loading'),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            // 底栏整条（按钮之间、四周留白、底部安全区）归底栏，点按不穿到下面的卡面：
            // 原生 Fushi 卡面铺在底栏背后，穿过去会被 SrsCardGestureRegion 当成点卡面空白、
            // 切换悬浮顶栏（按偏一点评分按钮就弹顶栏）；整面 WebView 卡面停在底栏上沿，
            // 这条本来就点不到卡面——两条路径同一口径。
            child: Listener(
              key: const ValueKey<String>('srs-review-bottom-bar'),
              behavior: HitTestBehavior.opaque,
              child: _SrsHeightReporter(
                onHeight: _onBottomBarHeight,
                child: SafeArea(
                  top: false,
                  child: AnimatedPadding(
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    curve: FushiMotion.standard,
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spacing.page,
                      vertical: _bottomBarEmpty(context)
                          ? 0
                          : tokens.spacing.gap * 1.5,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildSpeakSelectionRow(context),
                        _withBottomReplay(
                          context,
                          AnimatedSwitcher(
                            duration: fushiMotionDuration(
                              context,
                              FushiMotion.short,
                            ),
                            switchInCurve: FushiMotion.enter,
                            switchOutCurve: FushiMotion.exit,
                            child: _showingAnswer
                                ? _buildAnswerBar(context)
                                : _buildShowAnswer(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _onBottomBarHeight(double height) {
    if (!mounted || (height - _bottomBarHeight).abs() < 0.5) return;
    _bottomBarInset.value = height;
    setState(() => _bottomBarHeight = height);
  }

  /// 底栏按钮的设计系统高度：MD3 = M3E 中号按钮（56），Apple = 50（大于 HIG 44 的 iOS
  /// 大按钮档）；两者都 ≥ 48dp 命中区。
  static const double _kBarButtonHeightApple = 50;

  /// 「显示答案」的最小宽度（底部重播键再多也不把它挤得更窄）。
  static const double _kShowAnswerMinWidth = 220;

  /// 「显示答案」：设计系统主按钮（MD3 = M3E 中号胶囊 + 按压变形，Apple = 强调色胶囊），
  /// 不再通栏铺满——居中、宽度封顶，与评分按钮同高，翻面时两者原地交替。
  Widget _buildShowAnswer(BuildContext context) {
    // 首张卡还在读时（卡面已先建着）不可按。
    final bool enabled = !_busy && _detail != null;
    Widget button({ButtonStyle? style}) => FushiFilledButton.icon(
      key: const ValueKey<String>('srs-show-answer'),
      onPressed: enabled ? _showAnswer : null,
      size: FushiButtonSize.m,
      style: style,
      icon: const FushiIcon(FushiIcons.visibility),
      label: Text(t.srs_review_show_answer),
    );
    return Center(
      key: const ValueKey<String>('srs-show-answer-row'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: _kShowAnswerMinWidth,
          maxWidth: 420,
        ),
        child: FushiPressScale(
          enabled: enabled,
          // 按钮自带文字，悬停不再弹重复的文字 + 快捷键提示（用户 11-20）。
          child: SizedBox(
            width: double.infinity,
            // Apple 版与评分按钮同高（[_kBarButtonHeightApple]）；M3E 取中号胶囊本身的高度。
            child: FushiSkinSwitch(
              material: (BuildContext context) => button(),
              apple: (BuildContext context) => button(
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll<Size>(
                    Size(_kBarButtonHeightApple, _kBarButtonHeightApple),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 底部重播键的边长：≥ 48dp 命中区，比「显示答案」/ 评分按钮（56 / 50）小一号——它是
  /// 辅助操作，单独一行放在评分按钮上方，不和评分按钮并排抢同一高度（#17）。
  static const double _kReplayButtonExtent = 48;

  /// 底栏重播行的键位（空 = 没有这一行：没选位置 / 还没有卡 / 这张卡没有音频）。
  List<String> _bottomReplaySlots() =>
      ref.watch(srsReviewReplayButtonProvider) == SrsReviewReplayButton.off ||
          _detail == null
      ? const <String>[]
      : _replayNames(includeQuestion: true, answerSide: true, layout: true);

  /// 底栏重播键（⋯「复习选项」里选左 / 右，默认不放）：单独一行、放在「显示答案」/ 评分
  /// 按钮**上方**，靠选定那一侧（#17：以前与评分按钮并排同高，挤在同一行里很怪）。
  ///
  /// **每段音频一个键**（只想听例句就只点例句那颗；R 仍是整面重播）。键位按两面全部音频定
  /// （问题面在前，与卡面从上到下的顺序一致），翻面前后同一位置、同样多——正面还没有的那段
  /// 先不可点；「重播含问题音频」只管整面重播（R），逐段键在哪一面都能点问题面那段。
  /// 媒体库里没有的文件不出键（#15）；一行放不下逐段键、只有一段时退回一颗整面重播键；
  /// 这张卡完全没有音频时整行收起。
  Widget _withBottomReplay(BuildContext context, Widget row) {
    final SrsReviewReplayButton side = ref.watch(srsReviewReplayButtonProvider);
    // 关掉 / 还没有卡时按「没有音频」处理：结构恒定，整行收成 0 高。
    final bool off = side == SrsReviewReplayButton.off || _detail == null;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    const double extent = _kReplayButtonExtent;
    final List<String> slots = _bottomReplaySlots();
    final Set<String> playable = off
        ? const <String>{}
        : _replayNames(includeQuestion: true).toSet();
    final bool canReplayFace =
        !off &&
        _replayNames(includeQuestion: _replayIncludesQuestion).isNotEmpty;

    Widget replayButton(int i, {required bool split}) {
      final String? name = split ? slots[i] : null;
      final VoidCallback? onPressed = _busy
          ? null
          : !split
          ? (canReplayFace ? _replayAudio : null)
          : playable.contains(name)
          ? () => _playNames(<String>[name!])
          : null;
      final String label = split
          ? '${t.srs_review_replay_audio} ${i + 1}/${slots.length}'
          : t.srs_review_replay_audio;
      return FushiPressScale(
        enabled: onPressed != null,
        child: FushiTooltip(
          message: split
              ? label
              : _withKeyHint(label, ShortcutAction.srsReviewReplayAudio),
          child: SizedBox.square(
            dimension: extent,
            child: FushiFilledButton.tonal(
              key: ValueKey<String>('srs-bottom-replay-$i'),
              onPressed: onPressed,
              size: FushiButtonSize.m,
              style: const ButtonStyle(
                minimumSize: WidgetStatePropertyAll<Size>(Size(extent, extent)),
                maximumSize: WidgetStatePropertyAll<Size>(
                  Size(double.infinity, extent),
                ),
                padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
                  EdgeInsets.zero,
                ),
              ),
              // 多段时图标旁标序号（与卡面上从上到下的顺序一致）。
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: <Widget>[
                  FushiIcon(FushiIcons.volumeUp, semanticLabel: label),
                  if (split) ExcludeSemantics(child: Text('${i + 1}')),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final bool start = side == SrsReviewReplayButton.start;
    final Widget replay = slots.isEmpty
        ? const SizedBox(width: double.infinity)
        : LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) {
              final double unit = extent + tokens.spacing.gap;
              // 逐段键只在一行放得下时用，否则退回一颗整面重播键。
              final bool split =
                  slots.length > 1 &&
                  slots.length * unit - tokens.spacing.gap <= c.maxWidth;
              final int count = split ? slots.length : 1;
              return Align(
                alignment: start
                    ? AlignmentDirectional.centerStart
                    : AlignmentDirectional.centerEnd,
                child: Row(
                  key: const ValueKey<String>('srs-bottom-replay-row'),
                  mainAxisSize: MainAxisSize.min,
                  spacing: tokens.spacing.gap,
                  children: <Widget>[
                    for (int i = 0; i < count; i++)
                      replayButton(i, split: split),
                  ],
                ),
              );
            },
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 换到没有音频的卡时整行平滑收起，有音频时展开（不让评分按钮上下跳）；行高随整条
        // 底栏一起回报给卡面（[_buildCard]）。
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.enter,
          alignment: Alignment.bottomCenter,
          child: slots.isEmpty
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: EdgeInsets.only(bottom: tokens.spacing.gap),
                  child: replay,
                ),
        ),
        row,
      ],
    );
  }

  /// 「朗读选中文字」键单独占的一行（卡面上有选区、「复习选项 › 朗读」开着时淡入）。答案面开着
  /// 「复习时直接编辑」时这个键在编辑键那一排里（[_buildAnswerBar]），这里不重复出。
  Widget _buildSpeakSelectionRow(BuildContext context) {
    final bool speak = ref.watch(srsReviewTtsProvider).speakSelection;
    final bool inEditBar =
        _showingAnswer &&
        _detail != null &&
        ref.watch(srsReviewInlineEditProvider);
    final bool show =
        speak && !inEditBar && (_editSelection?.key ?? '').isNotEmpty;
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      child: AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.short),
        switchInCurve: FushiMotion.enter,
        switchOutCurve: FushiMotion.exit,
        child: show
            ? Padding(
                key: const ValueKey<String>('srs-review-speak-row'),
                padding: EdgeInsets.only(
                  bottom: FushiDesignTokens.of(context).spacing.gap,
                ),
                child: Center(
                  child: SrsReviewSpeakKey(
                    hasSelection: true,
                    enabled: !_busy,
                    onTap: () => unawaited(_speakSelection()),
                  ),
                ),
              )
            : const SizedBox(width: double.infinity),
      ),
    );
  }

  /// 朗读卡面上选中的文字（拍板台 YmWT1x57XV）：按复习朗读的声音合成（落进媒体库缓存，下次同一段
  /// 直接播），交给卡面的播放序列（打断正在播的那段，同一时刻只出一路声音）。合成失败带原因提示。
  Future<void> _speakSelection() async {
    final String text = _editSelection?.speechText ?? '';
    if (text.isEmpty) {
      FushiToast.show(msg: t.srs_review_edit_select_hint);
      return;
    }
    final String name = SrsTtsSound(text: text).name;
    // 不走 [_guarded]：朗读不写库，也不该在合成的这一两秒里把评分键锁住。只接合成 / 落盘的
    // 失败（IO、复习库打不开）；编程错误照常抛出。
    try {
      final SrsTtsResolution r = await srsResolveTtsSound(
        ref.read(srsCardTtsAudioProvider),
        await ref.read(srsMediaStoreProvider.future),
        name,
        manual: true,
      );
      if (!mounted || r.file == null) return;
      _playNames(<String>[name]);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsReviewPage.speakSelection', e, stack);
    }
  }

  /// 答案面底栏：评分按钮（[_ratingBarHidden] 时没有）；开着「复习时直接编辑」时上面多一排
  /// 编辑键（[SrsReviewEditBar]）。
  Widget _buildAnswerBar(BuildContext context) {
    final bool showRating = !_ratingBarHidden(context);
    final bool inlineEdit = ref.watch(srsReviewInlineEditProvider);
    final SrsCardDetail? detail = _detail;
    // 第一次复习：评分按钮上方说明四颗按钮各在什么时候点（点「知道了」后不再出现）。
    // 说明讲的是按钮，按钮藏着就不出。
    final bool guide = showRating && ref.watch(srsRatingGuideVisibleProvider);
    return FushiAnimatedSize(
      key: const ValueKey<String>('srs-answer-bar'),
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: FushiDesignTokens.of(context).spacing.gap,
        children: <Widget>[
          if (inlineEdit && detail != null)
            SrsReviewEditBar(
              hasSelection: (_editSelection?.key ?? '').isNotEmpty,
              enabled: !_busy,
              onFormat: (SrsQuickFormat f) => unawaited(_quickFormat(f)),
              onAi: _aiFieldsOf(detail).isEmpty
                  ? null
                  : () => unawaited(_reviewFieldAi()),
              onEditNote: () => unawaited(_editNote(detail)),
              onSpeak: ref.watch(srsReviewTtsProvider).speakSelection
                  ? () => unawaited(_speakSelection())
                  : null,
            ),
          if (guide)
            SrsRatingGuide(
              twoButtons: ref.watch(srsReviewHideHardEasyProvider),
            ),
          if (showRating) _buildRatingRow(context),
        ],
      ),
    );
  }

  /// 评分按钮上的下次间隔文案（出题时的预览）；预览缺失 / RWKV 复习队列给空串。
  String _ratingInterval(int rating) {
    final SrsAnswerPreview? preview = _preview;
    final SrsDayContext? day = _day;
    if (preview == null || day == null) return '';
    final SrsScheduleResult next = preview.plan[rating];
    // RWKV 牌组（RWKV-Instant）：进复习队列的卡在估计回忆率降到目标时出现，不看到期日，
    // FSRS-7 算的天数不是它真正回来的时间，不显示。学习 / 重学步仍按步长计时，照常显示。
    if (preview.algorithm == SrsAlgorithm.rwkv &&
        next.queue == SrsQueue.review) {
      return '';
    }
    return srsIntervalLabel(
      srsIntervalParts(
        next,
        nowMs: preview.nowMs,
        today: day.dayIndexOf(preview.nowMs),
      ),
    );
  }

  Widget _buildRatingRow(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 评分按钮的下次间隔可在 ⋯「复习选项」里关掉；关掉或调度器给不出间隔（预览缺失）
    // 时按钮只剩评价词一行。
    final bool showIntervals = ref.watch(srsReviewShowIntervalsProvider);
    Widget button(int rating, String label, SrsRatingTone tone) => Expanded(
      child: SrsRatingButton(
        key: ValueKey<String>('srs-rate-$rating'),
        tone: tone,
        interval: showIntervals ? _ratingInterval(rating) : '',
        label: label,
        onPressed: _busy ? null : () => _rate(rating),
      ),
    );

    // 只留「重来 / 良好」时两颗各占半行（对齐 AnkiDroid：不留空位）；key 随模式变，
    // 外层 AnimatedSwitcher 借此在两种布局间淡入淡出。
    final bool twoButtons = ref.watch(srsReviewHideHardEasyProvider);
    final Key key = ValueKey<String>(
      twoButtons ? 'srs-rating-row-two' : 'srs-rating-row',
    );
    final List<Widget> buttons = <Widget>[
      button(1, t.srs_rating_again, SrsRatingTone.again),
      if (!twoButtons) button(2, t.srs_rating_hard, SrsRatingTone.hard),
      button(3, t.srs_rating_good, SrsRatingTone.good),
      if (!twoButtons) button(4, t.srs_rating_easy, SrsRatingTone.easy),
    ];
    final bool narrow = MediaQuery.sizeOf(context).width < 400;
    return Row(
      key: key,
      spacing: narrow ? math.min(4.0, tokens.spacing.gap) : tokens.spacing.gap,
      children: buttons,
    );
  }
}

/// 一颗评分按钮：上行间隔预览、下行评分名。MD3 = M3E 中号色调按钮（56 高，按压变形）；
/// Apple = 实色胶囊（[FushiPlainButton] 底，按下变淡）。两套都包 [FushiPressScale]，
/// 命中区 ≥ 48dp，内容随系统字号增高不截断。
class SrsRatingButton extends StatelessWidget {
  const SrsRatingButton({
    super.key,
    required this.tone,
    required this.interval,
    required this.label,
    required this.onPressed,
  });

  final SrsRatingTone tone;
  final String interval;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ({Color background, Color foreground}) c = srsRatingColors(
      context,
      tone,
    );
    // MD3 禁用态（M3 规范：容器 onSurface 12%、内容 onSurface 38%）：评分色只给可点的按钮，
    // 否则禁用的按钮看起来和可点的一模一样。内容文字自带颜色，不读按钮的 foregroundColor，
    // 所以这里按同一判据给文字也换成禁用色。
    final bool enabled = onPressed != null;
    final Color disabledBackground = scheme.onSurface.withValues(alpha: 0.12);
    final Color disabledForeground = scheme.onSurface.withValues(alpha: 0.38);
    final bool narrow = MediaQuery.sizeOf(context).width < 400;
    final double hPad = narrow ? 4 : 8;
    Widget content(Color fg) => Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (interval.isNotEmpty)
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              interval,
              style: context.fushiType.labelMedium.copyWith(
                color: fg.withValues(alpha: 0.8),
              ),
              maxLines: 1,
              softWrap: false,
            ),
          ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            style: context.fushiType.labelLargeEmphasized.copyWith(color: fg),
            maxLines: 1,
            softWrap: false,
          ),
        ),
      ],
    );
    final Widget button = FushiSkinSwitch(
      apple: (_) => FushiPlainButton(
        onPressed: onPressed,
        semanticLabel: interval.isEmpty ? label : '$label, $interval',
        borderRadius: BorderRadius.circular(
          _SrsReviewPageState._kBarButtonHeightApple / 2,
        ),
        fill: c.background,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: _SrsReviewPageState._kBarButtonHeightApple,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 4),
            child: Center(child: content(c.foreground)),
          ),
        ),
      ),
      material: (_) => FushiFilledButton(
        onPressed: onPressed,
        size: FushiButtonSize.m,
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith<Color>(
            (Set<WidgetState> states) => states.contains(WidgetState.disabled)
                ? disabledBackground
                : c.background,
          ),
          foregroundColor: WidgetStateProperty.resolveWith<Color>(
            (Set<WidgetState> states) => states.contains(WidgetState.disabled)
                ? disabledForeground
                : c.foreground,
          ),
          // 两行内容：高度至少 56，系统字号放大时随内容长高（不截断）。
          maximumSize: const WidgetStatePropertyAll<Size>(
            Size(double.infinity, double.infinity),
          ),
          padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
            EdgeInsets.symmetric(horizontal: hPad, vertical: 6),
          ),
        ),
        child: content(enabled ? c.foreground : disabledForeground),
      ),
    );
    // 按钮自带评价词（FittedBox 保全显、不截断），悬停不再弹重复 tooltip（用户 11-20；
    // srs_pages_test.dart:1878 守卫 srs-rate-* 内不含 FushiTooltip）。
    return FushiPressScale(enabled: onPressed != null, child: button);
  }
}

/// 卡面裁到底栏上沿：底部裁掉 [cut]（0 = 不裁），左右与顶端放宽，不裁横向滑动位移与
/// 页头底下的内容。
class _SrsBottomCutClipper extends CustomClipper<Rect> {
  const _SrsBottomCutClipper(this.cut);

  final double cut;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    -size.width,
    -size.height,
    size.width * 2,
    math.max(0, size.height - cut),
  );

  @override
  bool shouldReclip(_SrsBottomCutClipper oldClipper) => oldClipper.cut != cut;
}

/// 布局后回报子树高度（变了才报，排在本帧绘制之后）：复习页据此给浮动底栏让位。
class _SrsHeightReporter extends SingleChildRenderObjectWidget {
  const _SrsHeightReporter({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSrsHeightReporter(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSrsHeightReporter renderObject,
  ) => renderObject.onHeight = onHeight;
}

class _RenderSrsHeightReporter extends RenderProxyBox {
  _RenderSrsHeightReporter(this.onHeight);

  ValueChanged<double> onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final double height = size.height;
    if (height == _reported) return;
    _reported = height;
    // 布局阶段不能 setState：本帧收尾时再报（布局发生在帧内，帧后回调必然会跑）。
    SchedulerBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}

// ------------------------------------------------------------------ 滑动反馈

/// 滑动途中的反馈：按主轴锁定的拖动位移、离「松手即触发」的进度（0..1）、松手会执行的动作。
@immutable
class SrsSwipeHint {
  const SrsSwipeHint({
    required this.offset,
    required this.progress,
    required this.action,
    this.interval = '',
  });

  final Offset offset;
  final double progress;
  final SrsReviewGestureAction action;

  /// 评分动作的下次间隔；不是评分 / 不显示间隔为空串。
  final String interval;

  bool get committed => progress >= 1;

  @override
  bool operator ==(Object other) =>
      other is SrsSwipeHint &&
      other.offset == offset &&
      other.progress == progress &&
      other.action == action &&
      other.interval == interval;

  @override
  int get hashCode => Object.hash(offset, progress, action, interval);
}

/// 卡面跟手：滑动途中按拖动位移的一部分平移卡面，松手 / 作废时弹回（[FushiMotion.release]）。
/// 墨水屏 / 系统「减弱动态效果」下不移动。结构恒定，[child]（卡面平台视图）不会因此重挂。
class SrsSwipeFollow extends StatelessWidget {
  const SrsSwipeFollow({super.key, required this.hint, required this.child});

  final ValueListenable<SrsSwipeHint?> hint;
  final Widget child;

  /// 卡面跟手的比例（拖 100 逻辑像素，卡面走 40）。
  static const double kFollow = 0.4;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<SrsSwipeHint?>(
    valueListenable: hint,
    child: child,
    builder: (BuildContext context, SrsSwipeHint? h, Widget? child) {
      final bool motion = fushiMotionEnabled(context);
      final Offset target = motion && h != null
          ? h.offset * kFollow
          : Offset.zero;
      return TweenAnimationBuilder<Offset>(
        tween: Tween<Offset>(end: target),
        // 跟手时零时长（逐帧即到）；松手 / 作废时弹回。
        duration: h != null
            ? Duration.zero
            : fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiMotion.release,
        child: child,
        builder: (BuildContext context, Offset offset, Widget? child) =>
            Transform.translate(
              key: const ValueKey<String>('srs-swipe-follow'),
              offset: offset,
              child: child,
            ),
      );
    },
  );
}

/// 一次评分的结果（[SrsRatedFeedbackChip] 显示）。
@immutable
class SrsRatedFeedback {
  const SrsRatedFeedback({
    required this.serial,
    required this.rating,
    required this.interval,
  });

  /// 每次评分递增：连续两次评同一档时也按新的一次重放进场。
  final int serial;

  /// 1–4（重来 / 困难 / 良好 / 简单）。
  final int rating;

  /// 评分时按钮上显示的下次间隔；空串 = 不报间隔。
  final String interval;
}

/// 评分档的显示名（与评分按钮同一套文案）。
String srsRatingLabel(int rating) => switch (rating) {
  1 => t.srs_rating_again,
  2 => t.srs_rating_hard,
  3 => t.srs_rating_good,
  _ => t.srs_rating_easy,
};

/// 评分结果提示（反馈 fiTLYrWbDW）：评分后下一张的问题面卡面底部居中一枚胶囊
/// 「已评：良好 · 3天后到期」，配色与那颗评分按钮同一套（[srsRatingColors]，MD3 / Apple
/// 各自的色调），翻面 / 撤销时收起。进出场走 [FushiMotion]（淡入 + 由 0.9 放大到位），
/// 减弱动态效果下直接到位；读屏经 liveRegion 播报。不吃指针，不挡卡面点按与手势。
///
/// 只闪一下（反馈 vKGS1y9-v2：原来一直挂到翻面才收，太久）：每次评分（新的
/// [SrsRatedFeedback.serial]）出现后停留 [FushiNoticeDwell.flash] 自行收起；
/// 时长归提示类别统一管，不在这里另写毫秒数。翻面 / 撤销仍立即收起。
class SrsRatedFeedbackChip extends StatefulWidget {
  const SrsRatedFeedbackChip({
    super.key,
    required this.feedback,
    this.bottomInset = 0,
  });

  final SrsRatedFeedback? feedback;

  /// 卡面区底部被底栏盖住的高度（原生卡面铺在底栏背后时）。
  final double bottomInset;

  @override
  State<SrsRatedFeedbackChip> createState() => _SrsRatedFeedbackChipState();
}

class _SrsRatedFeedbackChipState extends State<SrsRatedFeedbackChip>
    with StateResourceScope<SrsRatedFeedbackChip> {
  /// 正在计时的那次评分；null = 当前没有提示在计时。
  int? _armedSerial;

  /// 已停留满、收起的那次评分（同一次评分重建时不再冒出来）。
  int? _expiredSerial;

  Timer? _dwell;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(SrsRatedFeedbackChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _arm();
  }

  /// 按当前 [SrsRatedFeedbackChip.feedback] 对齐计时：没有提示就停表；换成新的
  /// 一次评分就从头计 [FushiNoticeDwell.flash]。
  void _arm() {
    final SrsRatedFeedback? f = widget.feedback;
    if (f == null) {
      _dwell?.cancel();
      _dwell = null;
      _armedSerial = null;
      return;
    }
    if (f.serial == _armedSerial || f.serial == _expiredSerial) return;
    _dwell?.cancel();
    _armedSerial = f.serial;
    final int serial = f.serial;
    _dwell = ownTimer(
      Timer(FushiNoticeDwell.flash, () {
        if (!mounted) return;
        setState(() {
          _expiredSerial = serial;
          _armedSerial = null;
          _dwell = null;
        });
      }),
      slot: #dwell,
    );
  }

  @override
  void dispose() {
    _dwell?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SrsRatedFeedback? shown = widget.feedback;
    final SrsRatedFeedback? f = shown == null || shown.serial == _expiredSerial
        ? null
        : shown;
    final double bottomInset = widget.bottomInset;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return IgnorePointer(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.all(
            tokens.spacing.gap * 1.5,
          ).copyWith(bottom: tokens.spacing.gap * 1.5 + bottomInset),
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            reverseDuration: fushiMotionDuration(context, FushiMotion.micro),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            transitionBuilder: (Widget child, Animation<double> a) =>
                FadeTransition(
                  opacity: a,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.9, end: 1).animate(a),
                    child: child,
                  ),
                ),
            child: f == null
                ? const SizedBox.shrink(key: ValueKey<String>('srs-rated-none'))
                : _chip(context, f),
          ),
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, SrsRatedFeedback f) {
    final ({Color background, Color foreground}) c = srsRatingColors(
      context,
      SrsRatingTone.values[(f.rating - 1).clamp(0, 3)],
    );
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String rating = srsRatingLabel(f.rating);
    final String text = f.interval.isEmpty
        ? t.srs_review_rated(rating: rating)
        : t.srs_review_rated_interval(rating: rating, interval: f.interval);
    return Semantics(
      key: ValueKey<String>('srs-rated-${f.serial}'),
      liveRegion: true,
      label: text,
      child: ExcludeSemantics(
        child: DecoratedBox(
          key: ValueKey<String>('srs-rated-chip-${f.rating}'),
          decoration: ShapeDecoration(
            color: c.background,
            shape: const StadiumBorder(),
            shadows: kElevationToShadow[1],
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacing.page,
              vertical: tokens.spacing.gap,
            ),
            child: Text(
              text,
              style: context.fushiType.labelLargeEmphasized.copyWith(
                color: c.foreground,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}

/// 滑动途中卡面中央的动作提示：评分按评分按钮同一套色调（两套设计系统各自的配色），
/// 其余动作用次要容器色 + 图标；越接近「松手即触发」越实，到了略放大。淡入淡出走
/// [FushiMotion]，墨水屏 / 减弱动态效果下直接到位。
class SrsSwipeHintBadge extends StatefulWidget {
  const SrsSwipeHintBadge({super.key, required this.hint});

  final ValueListenable<SrsSwipeHint?> hint;

  @override
  State<SrsSwipeHintBadge> createState() => _SrsSwipeHintBadgeState();
}

class _SrsSwipeHintBadgeState extends State<SrsSwipeHintBadge> {
  /// 最近一次非空的提示：淡出期间照旧画它。
  SrsSwipeHint? _last;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<SrsSwipeHint?>(
      valueListenable: widget.hint,
      builder: (BuildContext context, SrsSwipeHint? h, Widget? _) {
        if (h != null) _last = h;
        final SrsSwipeHint? shown = _last;
        final double opacity = h == null
            ? 0
            : (h.committed ? 1 : 0.35 + 0.5 * h.progress);
        return AnimatedOpacity(
          opacity: opacity,
          duration: fushiMotionDuration(context, FushiMotion.micro),
          curve: FushiMotion.standard,
          child: shown == null
              ? const SizedBox.shrink()
              : Center(
                  child: AnimatedScale(
                    scale: shown.committed && fushiMotionEnabled(context)
                        ? 1.08
                        : 1,
                    duration: fushiMotionDuration(context, FushiMotion.short),
                    curve: FushiMotion.release,
                    child: _badge(context, shown),
                  ),
                ),
        );
      },
    ),
  );

  Widget _badge(BuildContext context, SrsSwipeHint h) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final int? rating = h.action.rating;
    final ({Color background, Color foreground}) colors = rating != null
        ? srsRatingColors(context, SrsRatingTone.values[rating - 1])
        : (
            background: cs.secondaryContainer,
            foreground: cs.onSecondaryContainer,
          );
    final IconData? icon = srsReviewGestureActionIcon(h.action);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return DecoratedBox(
      key: ValueKey<String>('srs-swipe-hint-${h.action.wire}'),
      decoration: ShapeDecoration(
        color: colors.background,
        shape: const StadiumBorder(),
        shadows: kElevationToShadow[2],
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.page,
          vertical: tokens.spacing.gap,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            if (icon != null) FushiIcon(icon, color: colors.foreground),
            Text(
              srsReviewGestureActionLabel(h.action),
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(color: colors.foreground),
            ),
            if (h.interval.isNotEmpty)
              Text(
                h.interval,
                key: const ValueKey<String>('srs-swipe-hint-interval'),
                style: Theme.of(
                  context,
                ).textTheme.labelLarge?.copyWith(color: colors.foreground),
              ),
          ],
        ),
      ),
    );
  }
}

/// 动态里的语言名：语言自称（「日本語」），去掉 [contentLanguageLabelOf] 附带的
/// ` (标签)`；不认识的标签原样返回。
String srsPresenceLanguageName(String tag) {
  final String label = contentLanguageLabelOf(tag);
  final String suffix = ' ($tag)';
  return label.endsWith(suffix)
      ? label.substring(0, label.length - suffix.length)
      : label;
}
