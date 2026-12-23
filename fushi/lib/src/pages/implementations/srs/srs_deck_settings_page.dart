/// 牌组设置：名称、每日上限、目标记忆率、学习 / 重学步长、复习音频（自动播放 / 重播含问题）；「高级」默认收起：排程算法、
/// 自动优化（上次优化时间与 log loss、「立即优化」「恢复默认参数」）、最大间隔、参数继承与
/// 「立即重排整组」。
///
/// 只写真正改动过的键（与物化视图逐项比较），没碰过的设置不产生修改记录——否则
/// 每打开保存一次就在同步里多一批与默认值相同的记录，还会无谓地和别的设备冲突。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show FushiFieldRole;
import 'package:fushi_engine/srs/srs_card_tts.dart'
    show kSrsTtsFillableAudioRoles, srsTtsFillFieldsOf;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_optimizer.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/srs/srs_app_runtime.dart';
import 'package:fushi_engine/srs/srs_optimization_scheduler.dart';
import 'package:fushi/src/pages/implementations/srs/srs_rwkv_panel.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_tts.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/pages/implementations/srs/srs_load_error.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';

/// 步长输入（「1 10」/「1, 10」，单位分钟）→ 列表；有解析不了的项返回 null。
List<double>? parseSrsSteps(String text) {
  final List<String> parts = text
      .split(RegExp(r'[\s,，、]+'))
      .where((String s) => s.isNotEmpty)
      .toList();
  // 留空 = 不用步长（直接进复习）。
  if (parts.isEmpty) return const <double>[];
  final List<double> out = <double>[];
  for (final String p in parts) {
    final double? v = double.tryParse(p);
    if (v == null) return null;
    out.add(v);
  }
  return out;
}

String _formatSteps(List<double> steps) => steps
    .map((double s) => s == s.roundToDouble() ? '${s.round()}' : '$s')
    .join(' ');

String _two(int v) => v.toString().padLeft(2, '0');

/// 「上次优化」的时刻（本地时区，`yyyy-MM-dd HH:mm`）。
String srsFormatOptimizedAt(int ms) {
  final DateTime d = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  return '${d.year}-${_two(d.month)}-${_two(d.day)} '
      '${_two(d.hour)}:${_two(d.minute)}';
}

String _algorithmLabel(SrsAlgorithm a) => switch (a) {
  SrsAlgorithm.fsrs7 => 'FSRS-7',
  SrsAlgorithm.fsrs6 => 'FSRS-6',
  SrsAlgorithm.rwkv => 'RWKV',
};

class SrsDeckSettingsPage extends ConsumerStatefulWidget {
  const SrsDeckSettingsPage({super.key, required this.deckId});

  final String deckId;

  @override
  ConsumerState<SrsDeckSettingsPage> createState() =>
      _SrsDeckSettingsPageState();
}

class _SrsDeckSettingsPageState extends ConsumerState<SrsDeckSettingsPage>
    with StateResourceScope<SrsDeckSettingsPage> {
  SrsCollection? _store;
  SrsDeckView? _deck;
  SrsDeckView? _owner;
  bool _hasParent = false;

  /// 子树里自己管参数（own）的后代牌组：「子牌组都继承这里」要改的那些。
  List<String> _ownDescendants = const <String>[];
  bool _loading = true;
  bool _saving = false;
  bool _optimizing = false;
  Object? _error;

  /// 本牌组上「被另一台设备覆盖」的设置键。
  Set<String> _conflictKeys = const <String>{};

  final TextEditingController _name = TextEditingController();
  final TextEditingController _newPerDay = TextEditingController();
  final Map<SrsLimitUnit, TextEditingController> _reviewInputs = {
    for (final SrsLimitUnit u in SrsLimitUnit.values)
      u: TextEditingController(),
  };
  TextEditingController get _reviewsPerDay => _reviewInputs[_limitUnit]!;
  final TextEditingController _learnSteps = TextEditingController();
  final TextEditingController _relearnSteps = TextEditingController();
  final TextEditingController _maxInterval = TextEditingController();
  final TextEditingController _rwkvMinReviews = TextEditingController();
  final TextEditingController _rwkvRepeatReviews = TextEditingController();
  final TextEditingController _rwkvRepeatSeconds = TextEditingController();
  final TextEditingController _rwkvRefreshEvery = TextEditingController();
  final TextEditingController _newLoadBudget = TextEditingController();
  final TextEditingController _newLoadBoost = TextEditingController();
  bool _newLoadAuto = true;
  bool _rwkvIgnoreLimit = false;
  double _retention = 0.8;
  SrsAlgorithm _algorithm = srsDefaultAlgorithm;
  bool _autoOptimize = true;
  bool _ownParams = true;
  bool _autoplayAudio = true;
  bool _replayQuestionAudio = true;

  /// 没有音频就出朗读键的音频字段（[SrsFieldKeys.deckTtsFill]，拍板台 YmWT1x57XV）。空 = 不出。
  Set<String> _ttsFill = const <String>{};
  SrsNewCardOrder _newCardOrder = SrsNewCardOrder.frequency;
  SrsNewCardMix _newCardMix = SrsNewCardMix.afterReviews;

  SrsLimitUnit _minimumReviewUnit = SrsLimitUnit.reviews;

  /// 主上限兼容旧版，也决定临时追加额度作用于哪一项。
  SrsLimitUnit _limitUnit = SrsLimitUnit.reviews;
  SrsReviewCardOrder _reviewCardOrder = SrsReviewCardOrder.retrievability;

  /// 父牌组那条继承链上的参数归属牌组（切到「随上级」后本牌组按它的算法与步长排程）；顶层为 null。
  SrsDeckView? _parentOwner;

  /// [_parentOwner] 的算法。
  SrsAlgorithm? get _parentOwnerAlgorithm => _parentOwner?.localAlgorithm;

  String? _learnError;
  String? _relearnError;

  /// 库里的值填进表单时的样子（进页面、优化 / 恢复参数 / 子牌组继承后重读都会更新）；当前
  /// [_formSnapshot] 与它不同 = 有没保存的改动，按返回时拦下来问（[_onPopBlocked]）。
  List<Object?> _baseline = const <Object?>[];

  /// 表单里所有会被保存的项，顺序即 [_formSnapshot] 的顺序。重读（[_load]）时按项比对：与上次基准相同的项
  /// 换成库里的新值，用户改过的项原样放回。
  late final List<_FormField> _fields = <_FormField>[
    _textField(_name),
    _textField(_newPerDay),
    for (final TextEditingController input in _reviewInputs.values)
      _textField(input),
    _valueField<SrsLimitUnit>(
      () => _minimumReviewUnit,
      (SrsLimitUnit v) => _minimumReviewUnit = v,
    ),
    _valueField<SrsLimitUnit>(
      () => _limitUnit,
      (SrsLimitUnit v) => _limitUnit = v,
    ),
    _textField(_learnSteps, steps: true),
    _textField(_relearnSteps, steps: true),
    _textField(_maxInterval),
    _valueField<double>(() => _retention, (double v) => _retention = v),
    _valueField<SrsAlgorithm>(
      () => _algorithm,
      (SrsAlgorithm v) => _algorithm = v,
    ),
    _valueField<bool>(() => _autoOptimize, (bool v) => _autoOptimize = v),
    _valueField<bool>(() => _ownParams, (bool v) => _ownParams = v),
    _valueField<bool>(() => _autoplayAudio, (bool v) => _autoplayAudio = v),
    _valueField<bool>(
      () => _replayQuestionAudio,
      (bool v) => _replayQuestionAudio = v,
    ),
    // 集合按排好序的内容比（`==` 只比身份）。
    (
      key: () => (_ttsFill.toList()..sort()).join(','),
      raw: () => _ttsFill,
      restore: (Object? v) => _ttsFill = v! as Set<String>,
    ),
    _valueField<SrsNewCardOrder>(
      () => _newCardOrder,
      (SrsNewCardOrder v) => _newCardOrder = v,
    ),
    _valueField<SrsNewCardMix>(
      () => _newCardMix,
      (SrsNewCardMix v) => _newCardMix = v,
    ),
    _valueField<SrsReviewCardOrder>(
      () => _reviewCardOrder,
      (SrsReviewCardOrder v) => _reviewCardOrder = v,
    ),
    _textField(_rwkvMinReviews),
    _textField(_rwkvRepeatReviews),
    _textField(_rwkvRepeatSeconds),
    _textField(_rwkvRefreshEvery),
    _valueField<bool>(() => _rwkvIgnoreLimit, (bool v) => _rwkvIgnoreLimit = v),
    _valueField<bool>(() => _newLoadAuto, (bool v) => _newLoadAuto = v),
    _textField(_newLoadBudget),
    _textField(_newLoadBoost),
  ];

  /// 输入框一项：数字框比较时去掉首尾空白；步长按解析后的规范写法比（「1,10」与「1 10」算同一个）。
  static _FormField _textField(TextEditingController c, {bool steps = false}) {
    Object? key() {
      if (!steps) return c.text.trim();
      final List<double>? parsed = parseSrsSteps(c.text);
      return parsed == null ? c.text.trim() : _formatSteps(parsed);
    }

    return (
      key: key,
      raw: () => c.text,
      restore: (Object? v) => c.text = v! as String,
    );
  }

  /// 开关 / 选项 / 滑杆一项：值本身就是比较键。
  static _FormField _valueField<T>(T Function() read, void Function(T) write) =>
      (key: read, raw: read, restore: (Object? v) => write(v as T));

  List<TextEditingController> get _controllers => <TextEditingController>[
    _name,
    _newPerDay,
    ..._reviewInputs.values,
    _learnSteps,
    _relearnSteps,
    _maxInterval,
    _rwkvMinReviews,
    _rwkvRepeatReviews,
    _rwkvRepeatSeconds,
    _rwkvRefreshEvery,
    _newLoadBudget,
    _newLoadBoost,
  ];

  @override
  void initState() {
    super.initState();
    // 每个输入框一改就重建：每日上限卡片里的联动提示（复习上限 < 10× 新卡、最少复习数超过上限）、
    // RWKV 牌组「还带着步长」的提示随输入实时刷新；返回拦截（PopScope.canPop）也要跟着
    // 「有没有没保存的改动」走，漏掉哪个框，改了它再按返回就会不问直接丢。
    for (final TextEditingController c in _controllers) {
      listenTo(c, _onFormEdited);
    }
    unawaited(_load());
  }

  void _onFormEdited() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    // 先摘监听再释放输入框控制器。
    releaseResources();
    for (final TextEditingController c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  /// 表单里所有会被保存的值（逐项的比较键，见 [_fields]）。
  List<Object?> _formSnapshot() => <Object?>[
    for (final _FormField f in _fields) f.key(),
  ];

  /// 有没保存的改动（载入中 / 载入失败时没有表单，不算）。
  bool get _dirty =>
      !_loading && _deck != null && !listEquals(_formSnapshot(), _baseline);

  /// 有改动时按返回（系统返回键、手势、顶栏返回、Esc）：问「保存 / 放弃 / 取消」。保存走
  /// [_save]（成功后它自己退出，步长不合法或写库失败就留在页面）；放弃直接 [NavigatorState.pop]
  /// （不经 PopScope）；取消、点遮罩什么都不做。
  Future<void> _onPopBlocked() async {
    final NavigatorState navigator = Navigator.of(context);
    // 直接 pop 不经 PopScope；页面是导航栈里唯一一页（没处可退）时不 pop，与 canPop 为 true 时
    // maybePop 把返回交给上层的行为一致。
    void leave() {
      if (navigator.canPop()) navigator.pop();
    }

    // 刚保存完的那次 maybePop：此时 canPop 还是上一帧的 false，但已经没有改动了。
    if (!_dirty) {
      leave();
      return;
    }
    final _UnsavedChoice? choice = await _showUnsavedDialog(context);
    if (!mounted) return;
    switch (choice) {
      case _UnsavedChoice.save:
        await _save();
      case _UnsavedChoice.discard:
        leave();
      case _UnsavedChoice.cancel:
      case null:
        break;
    }
  }

  void _retryLoad() {
    setState(() {
      _loading = true;
      _error = null;
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final SrsCollection store = await requireSrsCollection(ref);
      final SrsDeckTree tree = await store.deckTree();
      final SrsDeckView? deck = tree[widget.deckId];
      if (deck == null) {
        throw SrsUnavailableException.missing('deck ${widget.deckId}');
      }
      final Set<String> conflictKeys = <String>{
        for (final (SrsEntityKind kind, String id, SrsRegister reg)
            in await store.syncConflicts(
              entity: (kind: SrsEntityKind.deck, id: widget.deckId),
            ))
          if (kind == SrsEntityKind.deck && id == widget.deckId) reg.key,
      };
      if (!mounted) return;
      setState(() {
        // 重读（优化 / 恢复参数 / 子牌组继承之后）时表单可能已有没保存的改动：先记下哪些项改过、改成了什么，
        // 填完库里的新值后放回去——这几个动作不改这些项，重读只是为了刷新参数组 / 归属 / 子树 / 冲突键，
        // 不能把用户的编辑静默盖掉、再把基准一并重置（那样按返回也不再拦）。
        final List<Object?> before = _baseline;
        final bool keepEdits = _deck != null && before.length == _fields.length;
        // 改过的项（当前比较键 ≠ 基准里同位置的键）连同原始输入一起记下：逐项并排走，不按下标取。
        final List<(_FormField, Object?)> edits = <(_FormField, Object?)>[];
        if (keepEdits) {
          final Iterator<Object?> baseline = before.iterator;
          for (final _FormField f in _fields) {
            baseline.moveNext();
            if (f.key() != baseline.current) edits.add((f, f.raw()));
          }
        }
        _store = store;
        _deck = deck;
        _owner = tree.paramsOwner(deck.id);
        _hasParent = tree.parentOf(deck.id) != null;
        _ownDescendants = <String>[
          for (final String id in tree.subtree(deck.id).skip(1))
            if (tree[id]!.ownParams) id,
        ];
        _conflictKeys = conflictKeys;
        _name.text = deck.name;
        _newPerDay.text = '${deck.newPerDay}';
        _limitUnit = deck.limitUnit;
        _minimumReviewUnit = deck.minimumReviewUnit;
        for (final SrsLimitUnit unit in SrsLimitUnit.values) {
          _reviewInputs[unit]!.text = unit == _limitUnit
              ? deck.reviewsPerDay.toString()
              : deck.additionalReviewLimits[unit]?.toString() ?? '';
        }
        final String? parent = tree.parentOf(deck.id);
        _parentOwner = parent == null ? null : tree.paramsOwner(parent);
        _maxInterval.text = '${deck.maxIntervalDays}';
        _retention = deck.desiredRetention.clamp(0.7, 0.97);
        _algorithm = deck.localAlgorithm;
        _autoOptimize = deck.autoOptimize;
        _ownParams = deck.ownParams;
        _autoplayAudio = deck.autoplayAudio;
        _replayQuestionAudio = deck.replayQuestionAudio;
        _ttsFill = srsTtsFillFieldsOf(deck.ttsFillFields);
        _newCardOrder = deck.newCardOrder;
        _newCardMix = deck.newCardMix;
        _reviewCardOrder = deck.reviewCardOrder;
        _rwkvMinReviews.text = '${deck.rwkvQueue.minReviewsPerDay}';
        _rwkvRepeatReviews.text = '${deck.rwkvQueue.repeatMinReviews}';
        _rwkvRepeatSeconds.text = '${deck.rwkvQueue.repeatMinSeconds}';
        _rwkvRefreshEvery.text = '${deck.rwkvQueue.refreshEvery}';
        _rwkvIgnoreLimit = deck.rwkvQueue.ignoreReviewLimit;
        _newLoadAuto = deck.newCardPlan.autoLoad;
        _newLoadBudget.text = '${deck.newCardPlan.budgetPercent}';
        _newLoadBoost.text = '${deck.newCardPlan.boostPercent}';
        // 输入框是本牌组「单独设置」时自己的步长，按本牌组的算法显示（没写过步长的 RWKV 牌组为空，见
        // [SrsDeckView.learnStepsFor]）；要在 _algorithm 就位之后算。随上级时另显示上级的生效值（[_stepsFields]）。
        _learnSteps.text = _formatSteps(_baselineLearn);
        _relearnSteps.text = _formatSteps(_baselineRelearn);
        _loading = false;
        _baseline = _formSnapshot();
        for (final (_FormField field, Object? raw) in edits) {
          field.restore(raw);
        }
      });
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsDeckSettingsPage.load', e, stack);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = e;
        });
      }
    }
  }

  /// 保存后本牌组按哪个算法排程：自己管参数（或顶层）= 页面上选的算法；随上级 = 上级的。
  SrsAlgorithm get _stepsAlgorithm => (_ownParams || !_hasParent)
      ? _algorithm
      : (_parentOwnerAlgorithm ?? _algorithm);

  /// 保存后按 RWKV 排程（与内核 `DeckTree::uses_rwkv` 同一口径：参数归属祖先的算法）：「按复习量自动调整新卡」
  /// 不生效（内核恒给每日新卡上限），开关禁用、预算 / 多出两项收起。
  bool get _newPlanUnderRwkv => _stepsAlgorithm.usesRwkv;

  /// 本牌组「单独设置」、不改步长、按页面上的算法保存后实际生效的学习 / 重学步长（输入框的基准）。
  /// 没写过步长时取决于算法（RWKV 不用步长，FSRS 用默认步长）。
  List<double> get _baselineLearn => _deck!.learnStepsFor(_algorithm);
  List<double> get _baselineRelearn => _deck!.relearnStepsFor(_algorithm);

  /// 「随上级」时实际生效的步长：步长随参数继承（拍板 design-subdeck-steps-inherit），取 [_parentOwner]
  /// 的（与 `SrsDeckTree.schedulingConfig`、Rust `DeckTree::config` 同一条规则）。
  List<double> get _inheritedLearn {
    final SrsDeckView? o = _parentOwner;
    return o == null ? _baselineLearn : o.learnStepsFor(o.localAlgorithm);
  }

  List<double> get _inheritedRelearn {
    final SrsDeckView? o = _parentOwner;
    return o == null ? _baselineRelearn : o.relearnStepsFor(o.localAlgorithm);
  }

  /// 改了算法（或随上级 / 自己管）：输入框还是原先生效值的，换成新算法下的生效值，免得显示的步长与
  /// 保存后实际用的对不上；用户已改过的输入原样保留（保存时与新生效值比）。
  void _changeStepsAlgorithm(VoidCallback change) {
    final String learnBefore = _formatSteps(_baselineLearn);
    final String relearnBefore = _formatSteps(_baselineRelearn);
    change();
    bool untouched(TextEditingController c, String before) {
      final List<double>? parsed = parseSrsSteps(c.text);
      return parsed != null && _formatSteps(parsed) == before;
    }

    if (untouched(_learnSteps, learnBefore)) {
      _learnSteps.text = _formatSteps(_baselineLearn);
    }
    if (untouched(_relearnSteps, relearnBefore)) {
      _relearnSteps.text = _formatSteps(_baselineRelearn);
    }
  }

  /// 选算法。切到 RWKV 时「每天最少复习数」还是 0（从没设过）就预填参考值（复习上限的 1/5）：RWKV 按回忆率
  /// 出卡，前几张都答对时会以为今天没什么要复习的；用户可以再改，保存前不落库。
  void _selectAlgorithm(SrsAlgorithm algorithm) {
    final bool toRwkv = algorithm.usesRwkv && !_algorithm.usesRwkv;
    _changeStepsAlgorithm(() => _algorithm = algorithm);
    final int? limit = _matchingLimit;
    if (toRwkv &&
        limit != null &&
        (int.tryParse(_rwkvMinReviews.text.trim()) ?? 0) == 0) {
      _rwkvMinReviews.text =
          '${SrsRwkvQueueSettings.recommendedMinReviews(limit)}';
    }
  }

  int get _newLimit => int.tryParse(_newPerDay.text.trim()) ?? 0;
  int? get _matchingLimit =>
      int.tryParse(_reviewInputs[_minimumReviewUnit]!.text.trim());

  void _selectPrimary(SrsLimitUnit unit) {
    if (unit == _limitUnit) return;
    // 已填过的单位保留各自额度；首次换单位时沿用原有的数值。
    if (_reviewInputs[unit]!.text.isEmpty) {
      _reviewInputs[unit]!.text = _reviewsPerDay.text;
      _reviewsPerDay.clear();
    }
    setState(() => _limitUnit = unit);
  }

  /// 保存后本牌组的每日复习上限是否被「忽略每日复习上限」关掉（规则同内核 `DeckTree::ignores_review_limit`：
  /// 看参数归属牌组的算法与设置）。自己管参数时看页面上的输入；随上级时看加载时的归属牌组。
  bool get _reviewLimitIgnored {
    if (_ownParams || !_hasParent) {
      return _algorithm.usesRwkv && _rwkvIgnoreLimit;
    }
    final SrsDeckView? owner = _owner;
    return owner != null &&
        owner.id != _deck?.id &&
        owner.localAlgorithm.usesRwkv &&
        owner.rwkvQueue.ignoreReviewLimit;
  }

  /// 输入框里的 RWKV 排队设置；空 / 非数字的项沿用 [current]，越界的夹到合法范围。
  SrsRwkvQueueSettings _rwkvQueue(SrsRwkvQueueSettings current) =>
      SrsRwkvQueueSettings.fromValue(<String, Object?>{
        'minReviews':
            int.tryParse(_rwkvMinReviews.text.trim()) ??
            current.minReviewsPerDay,
        'repeatReviews':
            int.tryParse(_rwkvRepeatReviews.text.trim()) ??
            current.repeatMinReviews,
        'repeatSeconds':
            int.tryParse(_rwkvRepeatSeconds.text.trim()) ??
            current.repeatMinSeconds,
        'refreshEvery':
            int.tryParse(_rwkvRefreshEvery.text.trim()) ?? current.refreshEvery,
        'ignoreLimit': _rwkvIgnoreLimit,
      });

  /// 输入框里的新卡计划；空 / 非数字的项沿用 [current]，越界的夹到合法范围。
  SrsNewCardPlan _newCardPlan(
    SrsNewCardPlan current,
  ) => SrsNewCardPlan.fromValue(<String, Object?>{
    'auto': _newLoadAuto,
    'budget': int.tryParse(_newLoadBudget.text.trim()) ?? current.budgetPercent,
    'boost': int.tryParse(_newLoadBoost.text.trim()) ?? current.boostPercent,
  });

  /// 与物化视图逐项比较，只收改动过的键。步长不合法返回 null（并标出错误）。
  Map<String, Object?>? _changes() {
    final SrsDeckView deck = _deck!;
    final Map<String, Object?> out = <String, Object?>{};
    final String name = _name.text.trim();
    if (name.isNotEmpty && !name.contains('::') && name != deck.name) {
      out[SrsFieldKeys.name] = name;
    }
    final int newPerDay =
        int.tryParse(_newPerDay.text.trim()) ?? deck.newPerDay;
    final int reviewsPerDay =
        int.tryParse(_reviewsPerDay.text.trim()) ?? deck.reviewsPerDay;
    if (newPerDay != deck.newPerDay || reviewsPerDay != deck.reviewsPerDay) {
      out[SrsFieldKeys.deckLimits] = <String, Object?>{
        'new': newPerDay.clamp(0, 9999),
        'review': reviewsPerDay.clamp(0, 99999),
      };
    }
    // 单位单独一个键（数值仍在 limits / rwkvQueue 里），与每日上限一样是牌组自己的值。
    if (_limitUnit != deck.limitUnit) {
      out[SrsFieldKeys.deckLimitUnit] = _limitUnit.wire;
    }
    final Map<SrsLimitUnit, int> additional = {
      for (final SrsLimitUnit unit in SrsLimitUnit.values)
        if (unit != _limitUnit && _reviewInputs[unit]!.text.isNotEmpty)
          unit: (int.tryParse(_reviewInputs[unit]!.text) ?? 99999).clamp(
            0,
            99999,
          ),
    };
    if (!mapEquals(additional, deck.additionalReviewLimits)) {
      out[SrsFieldKeys.deckAdditionalReviewLimits] = <String, int>{
        for (final entry in additional.entries) entry.key.wire: entry.value,
      };
    }
    // 旧版下限缺省跟随主单位。改主单位时显式固定原下限，切换算法也不能改变它。
    final SrsLimitUnit minimum = _ownParams || !_hasParent
        ? _minimumReviewUnit
        : deck.minimumReviewUnit;
    if (minimum != deck.minimumReviewUnit || _limitUnit != deck.limitUnit) {
      out[SrsFieldKeys.deckMinimumReviewUnit] = minimum.wire;
    }
    // 新卡计划与每日上限一样是牌组自己的值（不随参数继承）。
    final SrsNewCardPlan plan = _newCardPlan(deck.newCardPlan);
    if (plan != deck.newCardPlan) {
      out[SrsFieldKeys.deckNewPlan] = plan.toValue();
    }
    // 步长随参数继承：只在本牌组自己管参数（或顶层）时可改、才保存；随上级时输入框收起，不校验也不写。
    if (_ownParams || !_hasParent) {
      final List<double>? learn = parseSrsSteps(_learnSteps.text);
      final List<double>? relearn = parseSrsSteps(_relearnSteps.text);
      _learnError = learn == null || !srsValidateSteps(learn)
          ? t.srs_settings_steps_invalid
          : null;
      _relearnError = relearn == null || !srsValidateSteps(relearn)
          ? t.srs_settings_steps_invalid
          : null;
      if (_learnError != null || _relearnError != null) return null;
      // 与「不写步长、按保存后的算法」实际生效的步长比（同一次编辑里切了算法也对得上）。
      if (_formatSteps(learn!) != _formatSteps(_baselineLearn) ||
          _formatSteps(relearn!) != _formatSteps(_baselineRelearn)) {
        out[SrsFieldKeys.deckSteps] = <String, Object?>{
          'learn': learn,
          'relearn': relearn,
        };
      }
    } else {
      _learnError = null;
      _relearnError = null;
    }
    final int maxInterval =
        int.tryParse(_maxInterval.text.trim()) ?? deck.maxIntervalDays;
    if (maxInterval != deck.maxIntervalDays) {
      out[SrsFieldKeys.deckMaxInterval] = maxInterval.clamp(1, 36500);
    }
    if (_hasParent && _ownParams != deck.ownParams) {
      out[SrsFieldKeys.deckParamsMode] = _ownParams ? 'own' : 'inherit';
    }
    // 算法 / 记忆率 / 自动优化只在本牌组自己管参数时可改（继承时由上级决定）。
    if (_ownParams || !_hasParent) {
      if ((_retention - deck.desiredRetention).abs() > 1e-9) {
        out[SrsFieldKeys.deckRetention] = double.parse(
          _retention.toStringAsFixed(2),
        );
      }
      if (_algorithm.wire != deck.algorithmWire) {
        out[SrsFieldKeys.deckAlgorithm] = <String, Object?>{
          'alg': _algorithm.wire,
          'auto': false,
        };
      }
      if (_autoOptimize != deck.autoOptimize) {
        out[SrsFieldKeys.deckAutoOptimize] = _autoOptimize;
      }
      // 音频两项与记忆率同一条继承（Anki 里它们同属一个预设）。
      if (_autoplayAudio != deck.autoplayAudio) {
        out[SrsFieldKeys.deckAutoplay] = _autoplayAudio;
      }
      if (_replayQuestionAudio != deck.replayQuestionAudio) {
        out[SrsFieldKeys.deckReplayQuestion] = _replayQuestionAudio;
      }
      final Set<String> ttsFill = srsTtsFillFieldsOf(deck.ttsFillFields);
      if (_ttsFill.length != ttsFill.length || !_ttsFill.containsAll(ttsFill)) {
        out[SrsFieldKeys.deckTtsFill] = <String>[
          for (final FushiFieldRole r in kSrsTtsFillableAudioRoles)
            if (_ttsFill.contains(r.fushiCardName)) r.fushiCardName,
        ];
      }
      if (_newCardOrder != deck.newCardOrder) {
        out[SrsFieldKeys.deckNewOrder] = _newCardOrder.wire;
      }
      if (_newCardMix != deck.newCardMix) {
        out[SrsFieldKeys.deckNewMix] = _newCardMix.wire;
      }
      if (_reviewCardOrder != deck.reviewCardOrder) {
        out[SrsFieldKeys.deckReviewOrder] = _reviewCardOrder.wire;
      }
      final SrsRwkvQueueSettings queue = _rwkvQueue(deck.rwkvQueue);
      if (queue != deck.rwkvQueue) {
        out[SrsFieldKeys.deckRwkvQueue] = queue.toValue();
      }
    }
    return out;
  }

  Future<void> _save() async {
    final SrsCollection? store = _store;
    if (store == null || _deck == null || _saving) return;
    final Map<String, Object?>? changes = _changes();
    if (changes == null) {
      setState(() {});
      return;
    }
    setState(() => _saving = true);
    try {
      if (changes.isNotEmpty) {
        await store.editFields(SrsEntityKind.deck, widget.deckId, changes);
      }
      if (!mounted) return;
      // 已落库：表单此刻的样子就是新的基准，下面的 maybePop 不再被当成「有改动」拦下。
      _baseline = _formSnapshot();
      FushiToast.show(
        msg: t.srs_settings_saved,
        severity: ToastSeverity.success,
      );
      await Navigator.of(context).maybePop();
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsDeckSettingsPage.save', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _rescheduleAll() async {
    final SrsCollection? store = _store;
    if (store == null) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.srs_settings_reschedule,
      message: t.srs_settings_reschedule_confirm,
      confirmLabel: t.srs_settings_reschedule,
      cancelLabel: t.cancel,
      icon: FushiIcons.schedule,
    );
    if (!ok || !mounted) return;
    final int n = await store.rescheduleDeck(widget.deckId);
    if (!mounted) return;
    FushiToast.show(msg: t.srs_settings_rescheduled(n: n));
  }

  /// 「子牌组都继承这里」：把子树里所有「单独设置」的后代一次改成「继承上级」，之后改这里的
  /// 记忆率 / 算法 / 学习与重学步长 / 自动优化就对整棵子树生效（Anki 导入的子牌组常各带一份预设，逐个改
  /// 太累）。后代自己的每日上限不动；后代上写过的步长留在库里但不再生效（改回「单独设置」时又用上）。
  Future<void> _childrenInherit() async {
    final SrsCollection? store = _store;
    final List<String> targets = _ownDescendants;
    if (store == null || targets.isEmpty) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.srs_settings_children_inherit(n: targets.length),
      message: t.srs_settings_children_inherit_prompt(n: targets.length),
      confirmLabel: t.srs_settings_children_inherit(n: targets.length),
      cancelLabel: t.cancel,
      icon: FushiIcons.merge,
    );
    if (!ok || !mounted) return;
    await store.writeEdits(<SrsEditSpec>[
      for (final String id in targets)
        SrsEditSpec(
          SrsEntityKind.deck,
          id,
          SrsFieldKeys.deckParamsMode,
          'inherit',
        ),
    ]);
    if (!mounted) return;
    FushiToast.show(
      msg: t.srs_settings_children_inherit_done(n: targets.length),
      severity: ToastSeverity.success,
    );
    await _load();
  }

  /// 「立即优化」：只跑本牌组所属的参数组；跳过样本门槛与触发基线（用户显式要求），
  /// 新参数在同一份数据上不比当前好就不采用（与自动优化同一条采用判据）。
  Future<void> _optimizeNow() async {
    final SrsAppRuntime? runtime = ref.read(srsAppRuntimeProvider);
    if (runtime == null || _optimizing) return;
    setState(() => _optimizing = true);
    try {
      final SrsOptimizationRound? round = await runtime.optimizer.runNow(
        onlyDeckId: widget.deckId,
        force: true,
      );
      if (!mounted) return;
      if (round == null) {
        FushiToast.show(msg: t.srs_sync_store_unavailable);
      } else if (round.applied.isEmpty) {
        FushiToast.show(msg: t.srs_settings_optimize_not_enough);
      } else if (round.applied.any((SrsOptimizationResult r) => r.adopted)) {
        FushiToast.show(
          msg: t.srs_settings_optimize_done,
          severity: ToastSeverity.success,
        );
      } else {
        FushiToast.show(msg: t.srs_settings_optimize_kept);
      }
      await _load();
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsDeckSettingsPage.optimize', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _optimizing = false);
    }
  }

  /// 「恢复默认参数」：清掉当前算法的参数组，触发基线重置为「此刻 + 当前有效复习条数」。
  Future<void> _resetParams() async {
    final SrsCollection? store = _store;
    final SrsDeckView? owner = _owner;
    if (store == null || owner == null) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.srs_settings_reset_params,
      message: t.srs_settings_reset_params_confirm,
      confirmLabel: t.srs_settings_reset_params,
      cancelLabel: t.cancel,
      icon: FushiIcons.restart,
    );
    if (!ok || !mounted) return;
    try {
      await store.resetDeckParams(owner.id);
      if (!mounted) return;
      FushiToast.show(
        msg: t.srs_settings_reset_params_done,
        severity: ToastSeverity.success,
      );
      await _load();
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsDeckSettingsPage.resetParams', e, stack);
      FushiToast.show(
        msg: srsActionFailedText(e),
        severity: ToastSeverity.error,
      );
    }
  }

  /// 参数组状态（上次优化时间与 log loss）+ 两个按钮。
  List<Widget> _optimizationSection(BuildContext context) {
    final SrsDeckView? owner = _owner;
    if (owner == null) return const <Widget>[];
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SrsParamSet? set = owner.paramSetFor(owner.localAlgorithm);
    final int? at = set?.optimizedAt;
    final double? loss = set?.logLoss;
    final bool canOptimize =
        !_optimizing &&
        _store != null &&
        ref.watch(srsAppRuntimeProvider) != null;
    return <Widget>[
      Text(
        at == null
            ? t.srs_settings_optimize_never
            : t.srs_settings_optimize_last(
                time: srsFormatOptimizedAt(at),
                loss: loss == null ? '—' : loss.toStringAsFixed(4),
              ),
        key: const ValueKey<String>('srs-settings-optimize-status'),
        style: context.fushiType.bodySmall,
      ),
      SizedBox(height: tokens.spacing.gap),
      Wrap(
        spacing: tokens.spacing.gap,
        runSpacing: tokens.spacing.gap,
        children: <Widget>[
          FushiOutlinedButton.icon(
            key: const ValueKey<String>('srs-settings-optimize-now'),
            onPressed: canOptimize
                ? () => srsRunLogged('SrsDeckSettings.optimize', _optimizeNow)
                : null,
            icon: _optimizing
                ? const SizedBox.square(
                    dimension: 18,
                    child: FushiCircularProgressIndicator(strokeWidth: 2),
                  )
                : const FushiIcon(FushiIcons.modelTraining),
            label: Text(
              _optimizing
                  ? t.srs_settings_optimize_running
                  : t.srs_settings_optimize_now,
            ),
          ),
          FushiOutlinedButton.icon(
            key: const ValueKey<String>('srs-settings-reset-params'),
            onPressed: _optimizing || set == null
                ? null
                : () => srsRunLogged('SrsDeckSettings.reset', _resetParams),
            icon: const FushiIcon(FushiIcons.restart),
            label: Text(t.srs_settings_reset_params),
          ),
        ],
      ),
    ];
  }

  FushiToolbarItem get _saveItem => FushiToolbarItem(
    key: const ValueKey<String>('srs_settings_save'),
    icon: FushiIcons.save,
    label: t.srs_settings_save,
    onPressed: _saving || _deck == null ? null : () => unawaited(_save()),
  );

  @override
  Widget build(BuildContext context) {
    final bool masthead = shellRedesignActive(context);
    final String title = t.srs_deck_settings;
    final String? deckName = _deck?.name;
    return PopScope<Object?>(
      canPop: !_dirty,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) unawaited(_onPopBlocked());
      },
      child: _buildScaffold(context, masthead, title, deckName),
    );
  }

  Widget _buildScaffold(
    BuildContext context,
    bool masthead,
    String title,
    String? deckName,
  ) {
    return FushiPageScaffold(
      title: title,
      subtitle: deckName,
      masthead: true,
      // 页头大字形态不画副标题：牌组名作页名下一行。
      mastheadBottom: deckName == null
          ? null
          : Text(
              deckName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.titleMedium.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
      header: _buildTopBar(context, title),
      actions: masthead
          ? <Widget>[
              FushiIconButton(
                key: _saveItem.key,
                icon: _saveItem.icon,
                tooltip: _saveItem.label,
                enabled: _saveItem.onPressed != null,
                onTap: _saveItem.onPressed,
              ),
            ]
          : const <Widget>[],
      body: Builder(builder: _buildBody),
    );
  }

  Widget _buildTopBar(BuildContext context, String title) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        title: title,
        subtitle: _deck?.name ?? '',
        leading: fushiRouteBackLeading(context),
        actions: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[_saveItem],
        ],
      ),
    );
  }

  /// 复习顺序选项的显示名。
  String _reviewOrderLabel(SrsReviewCardOrder o) => switch (o) {
    SrsReviewCardOrder.retrievability =>
      t.srs_settings_review_order_retrievability,
    SrsReviewCardOrder.dueDate => t.srs_settings_review_order_due_date,
    SrsReviewCardOrder.difficulty => t.srs_settings_review_order_difficulty,
    SrsReviewCardOrder.intervalAscending =>
      t.srs_settings_review_order_interval,
    SrsReviewCardOrder.random => t.srs_settings_review_order_random,
  };

  /// 「没有音频时朗读」：多选音频字段，空选 = 不出朗读键（[SrsFieldKeys.deckTtsFill]）。
  Widget _ttsFillField(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(t.srs_settings_tts_fill, style: tokens.type.sectionLabel),
        SizedBox(height: tokens.spacing.gap),
        FushiSegmentedButton<String>(
          key: const ValueKey<String>('srs-settings-tts-fill'),
          multiSelectionEnabled: true,
          emptySelectionAllowed: true,
          selected: _ttsFill,
          segments: <ButtonSegment<String>>[
            for (final FushiFieldRole r in kSrsTtsFillableAudioRoles)
              ButtonSegment<String>(
                value: r.fushiCardName,
                label: Text(srsReviewTtsFieldLabel(r)),
              ),
          ],
          onSelectionChanged: (Set<String> v) => setState(() => _ttsFill = v),
        ),
        SizedBox(height: tokens.spacing.gap),
        Text(t.srs_settings_tts_fill_hint, style: context.fushiType.bodySmall),
      ],
    );
  }

  /// 这项设置被另一台设备的修改替换了：项旁一行提示。
  Widget? _conflictNote(BuildContext context, String key) {
    if (!_conflictKeys.contains(key)) return null;
    return Text(
      t.srs_settings_conflict_replaced,
      style: context.fushiType.labelMedium.copyWith(
        color: Theme.of(context).colorScheme.error,
      ),
    );
  }

  Widget _numberField(
    TextEditingController controller,
    String label, {
    String? helper,
    String? suffix,
    bool enabled = true,
    Key? key,
  }) => FushiTextField(
    key: key,
    controller: controller,
    enabled: enabled,
    labelText: label,
    helperText: helper,
    suffixText: suffix,
    keyboardType: TextInputType.number,
    inputFormatters: <TextInputFormatter>[
      FilteringTextInputFormatter.digitsOnly,
    ],
  );

  /// RWKV-Instant 的排队设置（上游 kuma3 的 RWKV 牌组选项）里不常改的那部分；「忽略每日复习上限」与「每天
  /// 最少复习数」和每日上限放在一起（[_limitsGroup]）。
  Widget _rwkvQueueSection(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget gap = SizedBox(height: tokens.spacing.gap * 1.5);
    return SettingsCardBody(
      key: const ValueKey<String>('srs-settings-rwkv-queue'),
      children: <Widget>[
        Text(t.srs_settings_rwkv_queue, style: tokens.type.sectionLabel),
        gap,
        Text(
          t.srs_settings_rwkv_queue_defaults_hint,
          style: context.fushiType.bodySmall,
        ),
        SettingsGroupRows.fields(
          fields: <Widget>[
            _numberField(
              _rwkvRefreshEvery,
              t.srs_settings_rwkv_refresh_every,
              helper: t.srs_settings_rwkv_refresh_every_hint,
              key: const ValueKey<String>('srs-settings-rwkv-refresh-every'),
            ),
          ],
        ),
        gap,
        Text(
          t.srs_settings_rwkv_repeat,
          style: context.fushiType.titleSmallEmphasized,
        ),
        SettingsGroupRows.fields(
          fields: <Widget>[
            _numberField(
              _rwkvRepeatReviews,
              t.srs_settings_rwkv_repeat_reviews,
              key: const ValueKey<String>('srs-settings-rwkv-repeat-reviews'),
            ),
            _numberField(
              _rwkvRepeatSeconds,
              t.srs_settings_rwkv_repeat_seconds,
              helper: t.srs_settings_rwkv_repeat_hint,
              key: const ValueKey<String>('srs-settings-rwkv-repeat-seconds'),
            ),
          ],
        ),
        ?_conflictNote(context, SrsFieldKeys.deckRwkvQueue),
      ],
    );
  }

  /// 学习 / 重学步长。步长随参数继承：自己管参数（或顶层）时是两个输入框，说明只写一次、放在第二个框下面；
  /// 随上级时只读显示上级的生效值（[_inheritedSteps]）。
  List<Widget?> _stepsFields(BuildContext context) => _ownParams || !_hasParent
      ? _ownStepsFields(context)
      : <Widget?>[_inheritedSteps(context)];

  /// 随上级时的步长：上级（参数归属牌组）实际生效的学习 / 重学步长，只读。
  Widget _inheritedSteps(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    Widget row(String key, String label, List<double> steps) => Row(
      key: ValueKey<String>(key),
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        Expanded(child: Text(label, style: context.fushiType.bodyMedium)),
        Flexible(
          child: Text(
            steps.isEmpty ? t.srs_settings_steps_none : _formatSteps(steps),
            textAlign: TextAlign.end,
            style: context.fushiType.bodyMedium,
          ),
        ),
      ],
    );
    return Column(
      key: const ValueKey<String>('srs-settings-steps-inherited'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        row(
          'srs-settings-learn-steps-inherited',
          t.srs_settings_learn_steps,
          _inheritedLearn,
        ),
        row(
          'srs-settings-relearn-steps-inherited',
          t.srs_settings_relearn_steps,
          _inheritedRelearn,
        ),
        Text(
          t.srs_settings_steps_inherited_from(name: _parentOwner?.name ?? ''),
          style: context.fushiType.bodySmall,
        ),
      ],
    );
  }

  List<Widget?> _ownStepsFields(BuildContext context) => <Widget?>[
    FushiTextField(
      key: const ValueKey<String>('srs-settings-learn-steps'),
      controller: _learnSteps,
      labelText: t.srs_settings_learn_steps,
      errorText: _learnError,
    ),
    FushiTextField(
      key: const ValueKey<String>('srs-settings-relearn-steps'),
      controller: _relearnSteps,
      labelText: t.srs_settings_relearn_steps,
      helperText:
          '${t.srs_settings_steps_hint}\n${t.srs_settings_steps_empty_hint}',
      errorText: _relearnError,
    ),
    _conflictNote(context, SrsFieldKeys.deckSteps),
  ];

  /// 保存后按 RWKV 排程（自己选的或随上级）：步长推荐留空，不放在基础区，收进「高级」。
  bool get _stepsUnderRwkv => _stepsAlgorithm.usesRwkv;

  /// 输入框里还有步长（解析得出、非空）。
  bool get _hasSteps =>
      (parseSrsSteps(_learnSteps.text) ?? const <double>[]).isNotEmpty ||
      (parseSrsSteps(_relearnSteps.text) ?? const <double>[]).isNotEmpty;

  /// RWKV 牌组的步长（高级区）：说明 + 两个输入框。
  Widget _rwkvStepsSection(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return SettingsCardBody(
      key: const ValueKey<String>('srs-settings-rwkv-steps'),
      children: <Widget>[
        Text(t.srs_settings_steps_section, style: tokens.type.sectionLabel),
        SizedBox(height: tokens.spacing.gap * 1.5),
        // 「留空」的建议只对能改步长的（自己管参数 / 顶层）牌组有意义。
        if (_ownParams || !_hasParent)
          Text(
            t.srs_settings_rwkv_steps_note,
            style: context.fushiType.bodySmall,
          ),
        SettingsGroupRows.fields(
          fields: _stepsFields(context).whereType<Widget>().toList(),
        ),
      ],
    );
  }

  /// 基础区的一组：一张分组卡，每项一行（输入框 / 开关 / 提示）；[title] 是组外标题，
  /// [footnote] 是组下说明。
  Widget _group(List<Widget?> children, {String? title, String? footnote}) =>
      SettingsFieldGroup(
        title: title,
        footnote: footnote,
        bottomSpacing: 0,
        fields: children.whereType<Widget>().toList(),
      );

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const SafeArea(bottom: false, child: FushiLoadingView());
    }
    final SrsDeckView? deck = _deck;
    if (_error != null || deck == null) {
      return SrsLoadErrorView(
        error: _error,
        retryKey: const ValueKey<String>('srs-deck-settings-load-retry'),
        onRetry: _retryLoad,
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool ownsParams = _ownParams || !_hasParent;
    // 宽窗（手机横屏 / 桌面）：左栏基础项（名字、每日上限、保留率、学习步骤），
    // 右栏高级项且默认展开——横屏只有 ~400 高，右栏不必再点开一层才看得见。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = srsUsesTwoPane(constraints);
        return SrsAdaptiveSections(
          sections: <SrsSection>[
            for (final Widget w in _basicGroups(context, ownsParams))
              SrsSection(w),
            SrsSection(
              pane: SrsPane.secondary,
              FushiCard(
                padding: EdgeInsets.zero,
                child: FushiExpansionTile(
                  key: const ValueKey<String>('srs-settings-advanced'),
                  leading: const FushiIcon(FushiIcons.settingsGear),
                  title: Text(t.srs_settings_advanced),
                  initiallyExpanded: wide,
                  maintainState: true,
                  childrenPadding: EdgeInsets.only(bottom: tokens.spacing.card),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SettingsCardBody(
                      inset: tokens.spacing.card,
                      children: _buildAdvanced(context, deck, ownsParams),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  String _suffix(SrsLimitUnit unit) => switch (unit) {
    SrsLimitUnit.reviews => t.srs_settings_limit_suffix_reviews,
    SrsLimitUnit.cards => t.srs_settings_limit_suffix_cards,
    SrsLimitUnit.minutes => t.srs_settings_limit_suffix_minutes,
  };

  Widget _unitSelector(
    String key,
    String title,
    SrsLimitUnit unit,
    ValueChanged<SrsLimitUnit> onChanged, {
    bool minimum = false,
  }) => AdaptiveSettingsSegmentedRow<SrsLimitUnit>(
    key: ValueKey<String>(key),
    title: title,
    subtitle: minimum
        ? null
        : switch (unit) {
            SrsLimitUnit.reviews => t.srs_settings_limit_unit_reviews_hint,
            SrsLimitUnit.cards => t.srs_settings_limit_unit_cards_hint,
            SrsLimitUnit.minutes => t.srs_settings_limit_unit_minutes_hint,
          },
    segments: <ButtonSegment<SrsLimitUnit>>[
      ButtonSegment<SrsLimitUnit>(
        value: SrsLimitUnit.reviews,
        label: Text(t.srs_settings_limit_unit_reviews),
      ),
      ButtonSegment<SrsLimitUnit>(
        value: SrsLimitUnit.cards,
        label: Text(t.srs_settings_limit_unit_cards),
      ),
      ButtonSegment<SrsLimitUnit>(
        value: SrsLimitUnit.minutes,
        label: Text(t.srs_settings_limit_unit_minutes),
      ),
    ],
    selected: unit,
    onChanged: onChanged,
  );

  /// 上限同时生效。下限只与同单位的上限比较，分钟不能按作答次数换算。
  Widget _limitsGroup(BuildContext context, bool ownsParams) {
    final bool rwkv = (ownsParams ? _algorithm : _stepsAlgorithm).usesRwkv;
    final bool ignored = _reviewLimitIgnored;
    final SrsLimitUnit unit = _limitUnit;
    final bool minutes = unit == SrsLimitUnit.minutes;
    final int newLimit = _newLimit;
    final int? reviewLimit = _matchingLimit;
    final int recommendedReviews = SrsDeckView.recommendedReviewsPerDay(
      newLimit,
    );
    final int minReviews = int.tryParse(_rwkvMinReviews.text.trim()) ?? 0;
    final List<Widget> notices = <Widget>[
      for (final SrsLimitUnit u in SrsLimitUnit.values)
        if (u.counts &&
            !ignored &&
            newLimit > 0 &&
            (int.tryParse(_reviewInputs[u]!.text) ?? recommendedReviews) <
                recommendedReviews)
          FushiInlineNotice(
            key: ValueKey<String>(
              u == unit
                  ? 'srs-settings-review-limit-low'
                  : 'srs-settings-review-limit-low-${u.wire}',
            ),
            severity: FushiNoticeSeverity.warning,
            message: t.srs_settings_review_limit_low_scoped(
              unit: _suffix(u),
              message: t.srs_settings_review_limit_low(
                n: newLimit,
                rec: recommendedReviews,
              ),
            ),
            actions: <Widget>[
              FushiTextButton(
                key: ValueKey<String>(
                  u == unit
                      ? 'srs-settings-review-limit-fix'
                      : 'srs-settings-review-limit-fix-${u.wire}',
                ),
                onPressed: () => _reviewInputs[u]!.text = '$recommendedReviews',
                child: Text(t.srs_settings_set_to(n: recommendedReviews)),
              ),
            ],
          ),
      if (rwkv &&
          ownsParams &&
          !ignored &&
          reviewLimit != null &&
          minReviews > reviewLimit)
        FushiInlineNotice(
          key: const ValueKey<String>('srs-settings-min-over-limit'),
          severity: FushiNoticeSeverity.warning,
          message: _minimumReviewUnit == SrsLimitUnit.minutes
              ? t.srs_settings_rwkv_min_over_limit_minutes(
                  min: minReviews,
                  limit: reviewLimit,
                )
              : t.srs_settings_rwkv_min_over_limit(
                  min: minReviews,
                  limit: reviewLimit,
                ),
          actions: <Widget>[
            FushiTextButton(
              key: const ValueKey<String>('srs-settings-min-reviews-fix'),
              onPressed: () => _rwkvMinReviews.text =
                  '${SrsRwkvQueueSettings.recommendedMinReviews(reviewLimit)}',
              child: Text(
                t.srs_settings_set_to(
                  n: SrsRwkvQueueSettings.recommendedMinReviews(reviewLimit),
                ),
              ),
            ),
          ],
        ),
    ];
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    // 主上限（新卡 / 单位 / 复习）、额外上限、RWKV 每天最少复习数各是一组。
    final List<Widget> groups = <Widget>[
      _group(
        <Widget?>[
          _numberField(
            _newPerDay,
            t.srs_settings_new_per_day,
            helper: t.srs_settings_new_per_day_hint,
            key: const ValueKey<String>('srs-settings-new'),
          ),
          _unitSelector(
            'srs-settings-limit-unit',
            t.srs_settings_primary_limit_unit,
            unit,
            _selectPrimary,
          ),
          _conflictNote(context, SrsFieldKeys.deckLimitUnit),
          _numberField(
            _reviewsPerDay,
            t.srs_settings_reviews_per_day,
            helper: ignored
                ? t.srs_settings_reviews_per_day_ignored
                : rwkv
                ? (minutes
                      ? t.srs_settings_reviews_per_day_rwkv_minutes_hint
                      : t.srs_settings_reviews_per_day_rwkv_hint)
                : null,
            suffix: _suffix(unit),
            enabled: !ignored,
            key: const ValueKey<String>('srs-settings-review'),
          ),
          _conflictNote(context, SrsFieldKeys.deckLimits),
        ],
        footnote: rwkv && !ownsParams
            ? t.srs_settings_rwkv_limits_inherited(name: _owner?.name ?? '')
            : null,
      ),
      _group(<Widget?>[
        for (final SrsLimitUnit u in SrsLimitUnit.values)
          if (u != unit)
            _numberField(
              _reviewInputs[u]!,
              t.srs_settings_reviews_per_day,
              suffix: _suffix(u),
              enabled: !ignored,
              key: ValueKey<String>('srs-settings-extra-${u.wire}'),
            ),
        _conflictNote(context, SrsFieldKeys.deckAdditionalReviewLimits),
      ], footnote: t.srs_settings_extra_limits_hint),
      if (rwkv && ownsParams)
        _group(<Widget?>[
          _unitSelector(
            'srs-settings-minimum-unit',
            t.srs_settings_minimum_unit,
            _minimumReviewUnit,
            (SrsLimitUnit v) => setState(() => _minimumReviewUnit = v),
            minimum: true,
          ),
          _conflictNote(context, SrsFieldKeys.deckMinimumReviewUnit),
          _numberField(
            _rwkvMinReviews,
            _minimumReviewUnit == SrsLimitUnit.minutes
                ? t.srs_settings_rwkv_min_minutes
                : t.srs_settings_rwkv_min_reviews,
            helper: switch (_minimumReviewUnit) {
              SrsLimitUnit.reviews => t.srs_settings_rwkv_min_reviews_hint,
              SrsLimitUnit.cards => t.srs_settings_rwkv_min_cards_hint,
              SrsLimitUnit.minutes => t.srs_settings_rwkv_min_minutes_hint,
            },
            suffix: _suffix(_minimumReviewUnit),
            key: const ValueKey<String>('srs-settings-rwkv-min-reviews'),
          ),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-settings-rwkv-ignore-limit'),
            title: t.srs_settings_rwkv_ignore_limit,
            subtitle: t.srs_settings_rwkv_ignore_limit_hint,
            value: _rwkvIgnoreLimit,
            onChanged: (bool v) => setState(() => _rwkvIgnoreLimit = v),
          ),
        ]),
    ];
    // 提示条在卡片外、紧跟其下：出现 / 消失时按 FushiMotion 展开收起，没有提示时不占高度。
    return Column(
      key: const ValueKey<String>('srs-settings-limits'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final (int i, Widget group) in groups.indexed) ...<Widget>[
          if (i > 0) SizedBox(height: gap * 1.5),
          group,
        ],
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          child: notices.isEmpty
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: EdgeInsets.only(top: gap),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: gap,
                    children: notices,
                  ),
                ),
        ),
      ],
    );
  }

  List<Widget> _basicGroups(BuildContext context, bool ownsParams) {
    return <Widget>[
      _group(<Widget?>[
        FushiTextField(
          key: const ValueKey<String>('srs-settings-name'),
          controller: _name,
          labelText: t.srs_deck_name,
        ),
        _conflictNote(context, SrsFieldKeys.name),
      ]),
      _limitsGroup(context, ownsParams),
      // RWKV 牌组还带着步长（多半是 Anki 预设带来的）：步长本身收在「高级」，紧跟每日上限提示并给一键清空。
      if (ownsParams && _stepsUnderRwkv && _hasSteps)
        FushiInlineNotice(
          key: const ValueKey<String>('srs-settings-rwkv-steps-set'),
          severity: FushiNoticeSeverity.warning,
          message: t.srs_settings_rwkv_steps_set_warning,
          actions: <Widget>[
            FushiTextButton(
              key: const ValueKey<String>('srs-settings-steps-clear'),
              onPressed: () {
                _learnSteps.text = '';
                _relearnSteps.text = '';
              },
              child: Text(t.srs_settings_steps_clear),
            ),
          ],
        ),
      _group(<Widget?>[
        if (ownsParams) ...<Widget?>[
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                t.srs_settings_retention_value(p: (_retention * 100).round()),
                style: context.fushiType.titleSmallEmphasized,
              ),
              FushiSlider(
                key: const ValueKey<String>('srs-settings-retention'),
                value: _retention,
                min: 0.7,
                max: 0.97,
                divisions: 27,
                label: '${(_retention * 100).round()}%',
                onChanged: (double v) => setState(() => _retention = v),
              ),
              Text(
                t.srs_settings_retention_hint,
                style: context.fushiType.bodySmall,
              ),
            ],
          ),
          _conflictNote(context, SrsFieldKeys.deckRetention),
        ] else
          Text(
            t.srs_settings_inherited_from(name: _owner?.name ?? ''),
            style: context.fushiType.bodyMedium,
          ),
      ]),
      _group(title: t.srs_settings_audio, <Widget?>[
        if (ownsParams) ...<Widget?>[
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-settings-autoplay-audio'),
            title: t.srs_settings_autoplay_audio,
            subtitle: t.srs_settings_autoplay_audio_hint,
            value: _autoplayAudio,
            onChanged: (bool v) => setState(() => _autoplayAudio = v),
          ),
          _conflictNote(context, SrsFieldKeys.deckAutoplay),
          AdaptiveSettingsSwitchRow(
            key: const ValueKey<String>('srs-settings-replay-question-audio'),
            title: t.srs_settings_replay_question_audio,
            subtitle: t.srs_settings_replay_question_audio_hint,
            value: _replayQuestionAudio,
            onChanged: (bool v) => setState(() => _replayQuestionAudio = v),
          ),
          _conflictNote(context, SrsFieldKeys.deckReplayQuestion),
          _ttsFillField(context),
          _conflictNote(context, SrsFieldKeys.deckTtsFill),
        ] else
          Text(
            t.srs_settings_inherited_from(name: _owner?.name ?? ''),
            style: context.fushiType.bodyMedium,
          ),
      ]),
      if (!_stepsUnderRwkv) _group(_stepsFields(context)),
      // 出卡顺序（新卡顺序 / 新卡与复习 / 复习顺序）与记忆率同一条继承（只看 own 祖先，见
      // [SrsDeckView.newCardOrder]）。规则全在 Rust 排队（store/study.rs），这里只读写寄存器。
      _group(title: t.srs_settings_display_order, <Widget?>[
        if (ownsParams) ...<Widget?>[
          AdaptiveSettingsSegmentedRow<SrsNewCardOrder>(
            key: const ValueKey<String>('srs-settings-new-order'),
            title: t.srs_settings_new_order,
            subtitle: switch (_newCardOrder) {
              SrsNewCardOrder.frequency =>
                t.srs_settings_new_order_frequency_hint,
              SrsNewCardOrder.frequencyWaiting =>
                t.srs_settings_new_order_frequency_waiting_hint,
              SrsNewCardOrder.position =>
                t.srs_settings_new_order_position_hint,
              SrsNewCardOrder.deck => t.srs_settings_new_order_deck_hint,
            },
            segments: <ButtonSegment<SrsNewCardOrder>>[
              ButtonSegment<SrsNewCardOrder>(
                value: SrsNewCardOrder.frequency,
                label: Text(t.srs_settings_new_order_frequency),
              ),
              ButtonSegment<SrsNewCardOrder>(
                value: SrsNewCardOrder.frequencyWaiting,
                label: Text(t.srs_settings_new_order_frequency_waiting),
              ),
              ButtonSegment<SrsNewCardOrder>(
                value: SrsNewCardOrder.position,
                label: Text(t.srs_settings_new_order_position),
              ),
              ButtonSegment<SrsNewCardOrder>(
                value: SrsNewCardOrder.deck,
                label: Text(t.srs_settings_new_order_deck),
              ),
            ],
            selected: _newCardOrder,
            onChanged: (SrsNewCardOrder v) => setState(() => _newCardOrder = v),
          ),
          _conflictNote(context, SrsFieldKeys.deckNewOrder),
          AdaptiveSettingsSegmentedRow<SrsNewCardMix>(
            key: const ValueKey<String>('srs-settings-new-mix'),
            title: t.srs_settings_new_mix,
            subtitle: switch (_newCardMix) {
              SrsNewCardMix.afterReviews => t.srs_settings_new_mix_after_hint,
              SrsNewCardMix.beforeReviews => t.srs_settings_new_mix_before_hint,
              SrsNewCardMix.mixed => t.srs_settings_new_mix_mixed_hint,
            },
            segments: <ButtonSegment<SrsNewCardMix>>[
              ButtonSegment<SrsNewCardMix>(
                value: SrsNewCardMix.afterReviews,
                label: Text(t.srs_settings_new_mix_after),
              ),
              ButtonSegment<SrsNewCardMix>(
                value: SrsNewCardMix.beforeReviews,
                label: Text(t.srs_settings_new_mix_before),
              ),
              ButtonSegment<SrsNewCardMix>(
                value: SrsNewCardMix.mixed,
                label: Text(t.srs_settings_new_mix_mixed),
              ),
            ],
            selected: _newCardMix,
            onChanged: (SrsNewCardMix v) => setState(() => _newCardMix = v),
          ),
          _conflictNote(context, SrsFieldKeys.deckNewMix),
          // RWKV 一路的分数只有 R：按 RWKV 排程时整棵子树固定按可提取度（内核 `DeckTree::review_order`），这一行
          // 只读、不让选；寄存器里存的值照存不改，切回 FSRS 后照旧生效。
          if (_algorithm.usesRwkv)
            AdaptiveSettingsRow(
              key: const ValueKey<String>('srs-settings-review-order-rwkv'),
              title: t.srs_settings_review_order,
              subtitle: t.srs_settings_review_order_rwkv_hint,
              // 只读值是一段文字（「Lowest retrievability first」），不是自定宽的控件：
              // 非 flex 的 trailing 会按固有宽度量，窄屏上把标题挤成一字一行、整行横向溢出。
              // 给有界宽度让它自己换行。
              trailingFlexible: true,
              trailing: Text(
                t.srs_settings_review_order_retrievability,
                textAlign: TextAlign.end,
                style: context.fushiType.bodyMedium.copyWith(
                  color: Theme.of(context).disabledColor,
                ),
              ),
            )
          else
            AdaptiveSettingsPickerRow<SrsReviewCardOrder>(
              key: const ValueKey<String>('srs-settings-review-order'),
              title: t.srs_settings_review_order,
              options: <AdaptiveSettingsPickerOption<SrsReviewCardOrder>>[
                for (final SrsReviewCardOrder o in SrsReviewCardOrder.values)
                  AdaptiveSettingsPickerOption<SrsReviewCardOrder>(
                    value: o,
                    label: _reviewOrderLabel(o),
                  ),
              ],
              selected: _reviewCardOrder,
              onChanged: (SrsReviewCardOrder v) =>
                  setState(() => _reviewCardOrder = v),
            ),
          _conflictNote(context, SrsFieldKeys.deckReviewOrder),
        ] else
          Text(
            t.srs_settings_inherited_from(name: _owner?.name ?? ''),
            style: context.fushiType.bodyMedium,
          ),
      ]),
      // 新卡计划与每日上限一样是牌组自己的值（不随继承），放在新卡顺序之后。
      _group(title: t.srs_settings_new_plan, <Widget?>[
        AdaptiveSettingsSwitchRow(
          key: const ValueKey<String>('srs-settings-new-load-auto'),
          title: t.srs_settings_new_load_auto,
          subtitle: t.srs_settings_new_load_auto_hint,
          // RWKV 下显示实际生效值（关）并禁用；`_newLoadAuto` 照存，切回 FSRS 恢复、保存也不改写。
          value: _newPlanUnderRwkv ? false : _newLoadAuto,
          onChanged: _newPlanUnderRwkv
              ? null
              : (bool v) => setState(() => _newLoadAuto = v),
        ),
        if (_newPlanUnderRwkv)
          Text(
            t.srs_settings_new_load_rwkv_note,
            style: context.fushiType.bodySmall,
          ),
        if (_newLoadAuto && !_newPlanUnderRwkv) ...<Widget?>[
          _numberField(
            _newLoadBudget,
            t.srs_settings_new_load_budget,
            helper: t.srs_settings_new_load_budget_hint,
            key: const ValueKey<String>('srs-settings-new-load-budget'),
          ),
          _numberField(
            _newLoadBoost,
            t.srs_settings_new_load_boost,
            helper: t.srs_settings_new_load_boost_hint,
            key: const ValueKey<String>('srs-settings-new-load-boost'),
          ),
        ],
        _conflictNote(context, SrsFieldKeys.deckNewPlan),
      ]),
    ];
  }

  List<Widget> _buildAdvanced(
    BuildContext context,
    SrsDeckView deck,
    bool ownsParams,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget gap = SizedBox(height: tokens.spacing.gap * 1.5);
    final List<Widget> out = <Widget>[];
    void add(Widget? w) {
      if (w == null) return;
      if (out.isNotEmpty) out.add(gap);
      out.add(w);
    }

    if (_hasParent) {
      add(Text(t.srs_settings_params_mode, style: tokens.type.sectionLabel));
      out.add(SizedBox(height: tokens.spacing.gap));
      out.add(
        FushiSegmentedButton<bool>(
          key: const ValueKey<String>('srs-settings-params-mode'),
          showSelectedIcon: false,
          segments: <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: false,
              label: Text(t.srs_settings_params_inherit),
            ),
            ButtonSegment<bool>(
              value: true,
              label: Text(t.srs_settings_params_own),
            ),
          ],
          selected: <bool>{_ownParams},
          onSelectionChanged: (Set<bool> v) =>
              setState(() => _changeStepsAlgorithm(() => _ownParams = v.first)),
        ),
      );
      add(_conflictNote(context, SrsFieldKeys.deckParamsMode));
    }
    if (_ownDescendants.isNotEmpty) {
      add(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            FushiOutlinedButton.icon(
              key: const ValueKey<String>('srs-settings-children-inherit'),
              onPressed: () => srsRunLogged(
                'SrsDeckSettings.childrenInherit',
                _childrenInherit,
              ),
              icon: const FushiIcon(FushiIcons.merge),
              label: Text(
                t.srs_settings_children_inherit(n: _ownDescendants.length),
              ),
            ),
            SizedBox(height: tokens.spacing.gap),
            Text(
              t.srs_settings_children_inherit_hint,
              style: context.fushiType.bodySmall,
            ),
          ],
        ),
      );
    }
    if (ownsParams) {
      add(Text(t.srs_settings_algorithm, style: tokens.type.sectionLabel));
      out.add(SizedBox(height: tokens.spacing.gap));
      out.add(
        FushiSegmentedButton<SrsAlgorithm>(
          key: const ValueKey<String>('srs-settings-algorithm'),
          showSelectedIcon: false,
          segments: <ButtonSegment<SrsAlgorithm>>[
            // 默认算法（srsDefaultAlgorithm）排第一并标「推荐」，FSRS-7 次之。
            ButtonSegment<SrsAlgorithm>(
              value: SrsAlgorithm.rwkv,
              label: Text(t.srs_settings_algorithm_rwkv_recommended),
            ),
            ButtonSegment<SrsAlgorithm>(
              value: SrsAlgorithm.fsrs7,
              label: Text(_algorithmLabel(SrsAlgorithm.fsrs7)),
            ),
            ButtonSegment<SrsAlgorithm>(
              value: SrsAlgorithm.fsrs6,
              label: Text(_algorithmLabel(SrsAlgorithm.fsrs6)),
            ),
          ],
          selected: <SrsAlgorithm>{_algorithm},
          onSelectionChanged: (Set<SrsAlgorithm> v) =>
              setState(() => _selectAlgorithm(v.first)),
        ),
      );
      if (deck.algorithmUnknownLocally) {
        add(
          Text(
            t.srs_settings_algorithm_unknown(
              alg: _algorithmLabel(deck.localAlgorithm),
            ),
            style: context.fushiType.bodySmall.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        );
      }
      add(
        Text(t.srs_settings_algorithm_hint, style: context.fushiType.bodySmall),
      );
      if (_algorithm == SrsAlgorithm.rwkv) {
        add(const SrsRwkvPanel(key: ValueKey<String>('srs-settings-rwkv')));
        add(_rwkvQueueSection(context));
      }
      add(_conflictNote(context, SrsFieldKeys.deckAlgorithm));
      add(
        AdaptiveSettingsSwitchRow(
          key: const ValueKey<String>('srs-settings-auto-optimize'),
          title: t.srs_settings_auto_optimize,
          // RWKV 牌组优化的是影子记忆状态（FSRS-7）的参数（srsPrepareOptimization），要写明它管
          // 什么，否则看着像「RWKV 还得手动点优化」。
          subtitle: _algorithm.usesRwkv
              ? t.srs_settings_auto_optimize_rwkv_hint
              : t.srs_settings_auto_optimize_hint,
          value: _autoOptimize,
          onChanged: (bool v) => setState(() => _autoOptimize = v),
        ),
      );
      add(_conflictNote(context, SrsFieldKeys.deckAutoOptimize));
      final List<Widget> optimization = _optimizationSection(context);
      if (optimization.isNotEmpty) {
        add(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: optimization,
          ),
        );
      }
    }
    // RWKV 牌组（自己选的或随上级）的步长收在这里；FSRS 牌组的在基础区。
    if (_stepsUnderRwkv) add(_rwkvStepsSection(context));
    add(
      SettingsGroupRows.fields(
        fields: <Widget>[
          _numberField(
            _maxInterval,
            t.srs_settings_max_interval,
            helper: t.srs_settings_max_interval_hint,
            key: const ValueKey<String>('srs-settings-max-interval'),
          ),
        ],
      ),
    );
    add(_conflictNote(context, SrsFieldKeys.deckMaxInterval));
    add(
      FushiOutlinedButton.icon(
        key: const ValueKey<String>('srs-settings-reschedule'),
        onPressed: _store != null
            ? () => srsRunLogged('SrsDeckSettings.reschedule', _rescheduleAll)
            : null,
        icon: const FushiIcon(FushiIcons.schedule),
        label: Text(t.srs_settings_reschedule),
      ),
    );
    return out;
  }
}

/// 表单里的一项（见 [_SrsDeckSettingsPageState._fields]）：[key] 是比较「改没改」用的值，[raw] / [restore]
/// 原样取出 / 放回用户的输入。
typedef _FormField = ({
  Object? Function() key,
  Object? Function() raw,
  void Function(Object? value) restore,
});

/// 有改动时按返回的三个选择。
enum _UnsavedChoice { save, discard, cancel }

/// 「设置未保存」对话框：保存（主按钮、默认焦点，Enter 即保存）/ 放弃更改 / 取消。点遮罩、Esc、
/// 手柄 B 返回 null（= 取消，留在页面）。
Future<_UnsavedChoice?> _showUnsavedDialog(BuildContext context) =>
    showAppDialog<_UnsavedChoice>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        key: const ValueKey<String>('srs-settings-unsaved-dialog'),
        icon: const FushiDialogHeroIcon(icon: FushiIcons.warning),
        title: Text(t.srs_deck_settings_unsaved_title),
        content: Text(t.srs_deck_settings_unsaved_body),
        actions: <Widget>[
          FushiDialogAction(
            key: const ValueKey<String>('srs-settings-unsaved-cancel'),
            label: t.cancel,
            onPressed: () =>
                Navigator.of(dialogContext).pop(_UnsavedChoice.cancel),
          ),
          FushiDialogAction(
            key: const ValueKey<String>('srs-settings-unsaved-discard'),
            label: t.srs_deck_settings_unsaved_discard,
            kind: FushiDialogActionKind.destructive,
            onPressed: () =>
                Navigator.of(dialogContext).pop(_UnsavedChoice.discard),
          ),
          FushiDialogAction(
            key: const ValueKey<String>('srs-settings-unsaved-save'),
            label: t.srs_settings_save,
            kind: FushiDialogActionKind.primary,
            autofocus: true,
            onPressed: () =>
                Navigator.of(dialogContext).pop(_UnsavedChoice.save),
          ),
        ],
      ),
    );
