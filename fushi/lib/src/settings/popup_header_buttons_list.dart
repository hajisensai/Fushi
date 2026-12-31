import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_handlebar_picker.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/mining/popup_mining_scheme_summary.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/pages/implementations/dictionary_popup_chrome.dart'
    show DictionaryPopupHostGlyph;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveSegmentedButton;
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_column.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/srs/srs_mining_choices.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show
        AnkiDeck,
        AnkiNoteType,
        AnkiSettings,
        CardType,
        CardTypeSwitches,
        MiningRequestOverrides;
import 'package:fushi_srs/fushi_srs.dart' show SrsNoteTypeView;

/// 设置 → 制卡 → 查词弹窗按钮（拍板台 b1JDe8McbS）：词条头上每颗按钮一行，整块可拖动
/// 排序（鼠标按下即拖、触屏长按拖），每行三档「常驻 / 更多 / 隐藏」，外加「上移 / 下移」
/// 两颗可聚焦按钮与同名无障碍动作（手柄 / 键盘抓不住拖拽把手），与导航模块排序同一套。
///
/// 额外的制卡按钮（制卡方案）也是这里的行：点行编辑，行尾可删；列表末尾「添加制卡按钮」。
/// 方案只记它和字段映射不一样的项，落卡时作为单次请求的覆盖项随 fields map 走。
///
/// 依赖收窄成偏好仓库 + 两个回调（由设置 schema 注入），不收 `SettingsContext`、不读
/// Riverpod：`SettingsContext` 持有 AppModel，收它会让本文件进 AppModel 的 import 环
/// （import_cycle_guard_test）。
class PopupHeaderButtonsList extends StatefulWidget {
  const PopupHeaderButtonsList({
    required this.prefs,
    required this.onChanged,
    required this.loadSchemeTarget,
    this.loadSchemeDecks,
    super.key,
  });

  /// 排布读写的偏好仓库（[PreferencesRepository.popupHeaderButtons]）。
  final PreferencesRepository prefs;

  /// 排布落库后通知宿主重建（设置页的 `SettingsContext.refresh`）。
  final VoidCallback onChanged;

  /// 按当前「卡落进哪」读制卡方案编辑器的落点（Anki / 本机复习）。null = 落点读不出来、调用方已经提示过
  /// 原因（复习库在换代途中，BUG-6357），不开编辑器。
  final Future<PopupMiningSchemeTarget?> Function() loadSchemeTarget;

  /// 问每颗制卡按钮（槽位）的卡此刻写进哪个牌组（行说明里的牌组名）。null = 不问，跟随设置的
  /// 按钮只写「跟随设置」。
  final Future<Map<String, PopupMiningSchemeDeck>> Function(
    PopupHeaderButtonsConfig config,
  )?
  loadSchemeDecks;

  @override
  State<PopupHeaderButtonsList> createState() => _PopupHeaderButtonsListState();
}

/// 内置按钮的行标题与图标。
({String label, IconData icon}) popupHeaderButtonIdentity(
  PopupHeaderButton button,
) => switch (button) {
  PopupHeaderButton.audio => (
    label: t.popup_header_button_audio,
    icon: FushiIcons.volumeUp,
  ),
  PopupHeaderButton.favorite => (
    label: t.popup_header_button_favorite,
    icon: FushiIcons.star,
  ),
  PopupHeaderButton.srsStatus => (
    label: t.popup_header_button_srs,
    icon: FushiIcons.restart,
  ),
  PopupHeaderButton.mine => (
    label: t.popup_header_button_mine,
    icon: FushiIcons.ankiCard,
  ),
  PopupHeaderButton.openInAnki => (
    label: t.popup_header_button_open_anki,
    icon: FushiIcons.openInNew,
  ),
  PopupHeaderButton.sentenceContext => (
    label: t.popup_header_button_context,
    icon: FushiIcons.quote,
  ),
  PopupHeaderButton.copySentence => (
    label: t.popup_header_button_copy_sentence,
    icon: FushiIcons.copy,
  ),
  PopupHeaderButton.crossAppAudio => (
    label: t.popup_header_button_cross_app_audio,
    icon: FushiIcons.mic,
  ),
  PopupHeaderButton.advancedMining => (
    label: t.popup_header_button_advanced,
    icon: FushiIcons.settings,
  ),
  PopupHeaderButton.toc => (
    label: t.popup_header_button_toc,
    icon: FushiIcons.toc,
  ),
  PopupHeaderButton.favoriteSentence => (
    label: t.popup_header_button_favorite_sentence,
    icon: DictionaryPopupHostGlyph.sentenceFavorite.icon,
  ),
  PopupHeaderButton.replaySentence => (
    label: t.popup_header_button_replay,
    icon: DictionaryPopupHostGlyph.replay.icon,
  ),
  PopupHeaderButton.playPause => (
    label: t.popup_header_button_play_pause,
    icon: DictionaryPopupHostGlyph.play.icon,
  ),
  PopupHeaderButton.playFromSentence => (
    label: t.popup_header_button_play_from,
    icon: DictionaryPopupHostGlyph.playFrom.icon,
  ),
  PopupHeaderButton.sentenceEdit => (
    label: t.popup_header_button_sentence_edit,
    icon: FushiIcons.edit,
  ),
  PopupHeaderButton.find => (
    label: t.popup_header_button_find,
    icon: FushiIcons.search,
  ),
  PopupHeaderButton.miningTarget => (
    label: t.popup_header_button_mining_target,
    icon: DictionaryPopupHostGlyph.miningTarget.icon,
  ),
};

/// 按钮在面板里的名字：内置按钮取设置页的行标题，额外制卡按钮取用户起的名字。
String popupHeaderSlotLabel(PopupHeaderButtonsConfig config, String slot) {
  final PopupHeaderButton? builtin = PopupHeaderButton.fromWire(slot);
  if (builtin != null) return popupHeaderButtonIdentity(builtin).label;
  final PopupMiningScheme? scheme = config.schemeById(
    slot.substring(kPopupMiningSchemeSlotPrefix.length),
  );
  return scheme == null ? slot : '+${scheme.label}';
}

/// 档位名。
String popupHeaderButtonTierLabel(PopupHeaderButtonTier tier) => switch (tier) {
  PopupHeaderButtonTier.pinned => t.popup_header_button_tier_pinned,
  PopupHeaderButtonTier.more => t.popup_header_button_tier_more,
  PopupHeaderButtonTier.hidden => t.popup_header_button_tier_hidden,
};

class _PopupHeaderButtonsListState extends State<PopupHeaderButtonsList> {
  /// 拖拽提交后、偏好落库前的乐观排布（同 NavModuleOrderList：FushiReorderableColumn
  /// 提交即复位成恒等映射，父级按旧值重建会让行先弹回原位）。
  PopupHeaderButtonsConfig? _pending;

  PopupHeaderButtonsConfig get _config =>
      _pending ?? widget.prefs.popupHeaderButtons;

  /// 上次问到的牌组（槽位 → 牌组）；没问到的按钮照它自己写的显示。
  Map<String, PopupMiningSchemeDeck> _decks =
      const <String, PopupMiningSchemeDeck>{};

  @override
  void initState() {
    super.initState();
    unawaited(_reloadDecks());
  }

  @override
  void didUpdateWidget(PopupHeaderButtonsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    unawaited(_reloadDecks());
  }

  int _decksGeneration = 0;

  Future<void> _reloadDecks() async {
    final Future<Map<String, PopupMiningSchemeDeck>> Function(
      PopupHeaderButtonsConfig,
    )?
    load = widget.loadSchemeDecks;
    if (load == null) return;
    final int generation = ++_decksGeneration;
    final Map<String, PopupMiningSchemeDeck> decks;
    try {
      decks = await load(widget.prefs.popupHeaderButtons);
    } on Exception catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'settings',
          context: ErrorDescription('while reading the mining button decks'),
        ),
      );
      return;
    }
    if (!mounted ||
        generation != _decksGeneration ||
        mapEquals(decks, _decks)) {
      return;
    }
    setState(() => _decks = decks);
  }

  Future<void> _save(PopupHeaderButtonsConfig next) async {
    setState(() => _pending = next);
    try {
      await widget.prefs.setPopupHeaderButtons(next);
    } finally {
      if (mounted) {
        setState(() => _pending = null);
        widget.onChanged();
      }
    }
  }

  /// 同步回调里的提交入口：落库失败进全局错误日志，而不是变成无人接的 Future 错误。
  void _commit(PopupHeaderButtonsConfig next) {
    unawaited(
      _save(next).catchError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'settings',
            context: ErrorDescription('while saving the lookup popup buttons'),
          ),
        );
      }),
    );
  }

  /// 当前在设置列表里展示的槽位下标（映射回 `_config.order`）。
  /// 目录与搜索功能关着时过滤掉这两颗，保留存量偏好顺序不删。
  List<int> _visibleOrderIndices(PopupHeaderButtonsConfig config) => <int>[
    for (int i = 0; i < config.order.length; i++)
      if (kPopupTocSearchFeatureEnabled ||
          (config.order[i] != PopupHeaderButton.toc.wire &&
              config.order[i] != PopupHeaderButton.find.wire))
        i,
  ];

  void _moveVisible(
    PopupHeaderButtonsConfig config,
    List<int> visibleIndices,
    int visibleIndex,
    int delta,
  ) {
    final int targetVisible = visibleIndex + delta;
    if (targetVisible < 0 || targetVisible >= visibleIndices.length) return;
    _commit(
      config.moved(visibleIndices[visibleIndex], visibleIndices[targetVisible]),
    );
  }

  Future<void> _editScheme(PopupMiningScheme? existing) async {
    final PopupMiningSchemeTarget? target = await widget.loadSchemeTarget();
    if (target == null || !mounted) return;
    final PopupMiningScheme? edited = await showPopupMiningSchemeEditor(
      context: context,
      existing: existing,
      target: target,
    );
    if (edited == null || !mounted) return;
    _commit(_config.withScheme(edited));
  }

  Future<void> _deleteScheme(PopupMiningScheme scheme) async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.popup_mining_scheme_delete,
      message: t.popup_mining_scheme_delete_confirm(name: scheme.label),
      confirmLabel: t.popup_mining_scheme_delete,
      icon: FushiIcons.delete,
      destructive: true,
      nearTrigger: true,
    );
    if (!ok || !mounted) return;
    _commit(_config.withoutScheme(scheme.id));
  }

  @override
  Widget build(BuildContext context) {
    final PopupHeaderButtonsConfig config = _config;
    final List<int> visibleIndices = _visibleOrderIndices(config);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 自实现的 FushiReorderableColumn（不是 SDK ReorderableListView）：整棵树活在
        // FushiAppUiScale 的 Transform.scale 之下，SDK 拖拽浮层不认祖先缩放会漂移。
        FushiReorderableColumn(
          itemCount: visibleIndices.length,
          keyForIndex: (int index) => ValueKey<String>(
            'popup-header-button-${config.order[visibleIndices[index]]}',
          ),
          onReorder: (int from, int to) =>
              _commit(config.moved(visibleIndices[from], visibleIndices[to])),
          itemBuilder: (BuildContext context, int index) =>
              FushiStaggeredEntrance(
                index: index,
                child: _buildRow(context, config, visibleIndices, index),
              ),
        ),
        FushiStaggeredEntrance(
          index: visibleIndices.length,
          child: FushiListItem(
            key: const ValueKey<String>('popup-header-button-add-scheme'),
            leading: const FushiListLeadingIcon(
              FushiIcons.add,
              tone: FushiCardTone.primary,
            ),
            title: Text(t.popup_mining_scheme_add),
            onTap: () => unawaited(_editScheme(null)),
          ),
        ),
      ],
    );
  }

  Widget _buildRow(
    BuildContext context,
    PopupHeaderButtonsConfig config,
    List<int> visibleIndices,
    int visibleIndex,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String slot = config.order[visibleIndices[visibleIndex]];
    final PopupHeaderButtonTier tier = config.tierOf(slot);
    final bool shown = tier != PopupHeaderButtonTier.hidden;
    final bool canMoveUp = visibleIndex > 0;
    final bool canMoveDown = visibleIndex < visibleIndices.length - 1;

    final PopupMiningScheme? miningScheme =
        slot.startsWith(kPopupMiningSchemeSlotPrefix)
        ? config.schemeById(slot.substring(kPopupMiningSchemeSlotPrefix.length))
        : null;
    final PopupHeaderButton? builtin = PopupHeaderButton.fromWire(slot);
    final String label;
    final IconData icon;
    final String? subtitle;
    if (miningScheme != null) {
      label = '+${miningScheme.label}';
      icon = FushiIcons.ankiCard;
      subtitle = _schemeSummary(miningScheme);
    } else if (builtin != null) {
      final ({String label, IconData icon}) identity =
          popupHeaderButtonIdentity(builtin);
      label = identity.label;
      icon = identity.icon;
      subtitle = builtin.fixed
          ? (shown
                ? t.popup_header_button_fixed
                : t.popup_header_button_restore)
          : builtin == PopupHeaderButton.sentenceContext
          ? t.popup_header_button_context_hint
          : null;
    } else {
      // normalized() 之后不会出现；防御性地不画。
      return const SizedBox.shrink();
    }

    return Semantics(
      key: ValueKey<String>('popup-header-button-semantics-$slot'),
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        if (canMoveUp)
          CustomSemanticsAction(label: t.move_up): () =>
              _moveVisible(config, visibleIndices, visibleIndex, -1),
        if (canMoveDown)
          CustomSemanticsAction(label: t.move_down): () =>
              _moveVisible(config, visibleIndices, visibleIndex, 1),
      },
      child: FushiListItem(
        key: ValueKey<String>('popup-header-button-row-$slot'),
        leading: FushiListLeadingIcon(
          icon,
          tone: shown ? FushiCardTone.secondary : FushiCardTone.neutral,
        ),
        title: Text(
          label,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: shown ? scheme.onSurface : scheme.onSurfaceVariant,
          ),
        ),
        subtitle: _buildRowDetail(context, config, slot, tier, subtitle),
        onTap: miningScheme != null
            ? () => unawaited(_editScheme(miningScheme))
            // 固定显示的按钮不分档；早先隐藏过的，点一下放回来。
            : (builtin?.fixed ?? false) && !shown
            ? () => _commit(config.withTier(slot, PopupHeaderButtonTier.pinned))
            : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (miningScheme != null)
              FushiIconButton(
                key: ValueKey<String>('popup-header-button-delete-$slot'),
                icon: FushiIcons.delete,
                size: 18,
                tooltip: t.popup_mining_scheme_delete,
                isWideTapArea: true,
                onTap: () => unawaited(_deleteScheme(miningScheme)),
              ),
            FushiIconButton(
              key: ValueKey<String>('popup-header-button-up-$slot'),
              icon: FushiIcons.expandLess,
              size: 18,
              tooltip: t.move_up,
              enabled: canMoveUp,
              isWideTapArea: true,
              onTap: () =>
                  _moveVisible(config, visibleIndices, visibleIndex, -1),
            ),
            FushiIconButton(
              key: ValueKey<String>('popup-header-button-down-$slot'),
              icon: FushiIcons.expandMore,
              size: 18,
              tooltip: t.move_down,
              enabled: canMoveDown,
              isWideTapArea: true,
              onTap: () =>
                  _moveVisible(config, visibleIndices, visibleIndex, 1),
            ),
            ExcludeSemantics(
              child: FushiIcon(
                FushiIcons.dragIndicator,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 行标题下面：说明文字 + 三档分段。分段放在标题下而不是行尾：行尾还有上移 / 下移 / 拖动，
  /// 窄屏上并排放不下。
  Widget? _buildRowDetail(
    BuildContext context,
    PopupHeaderButtonsConfig config,
    String slot,
    PopupHeaderButtonTier tier,
    String? subtitle,
  ) {
    final List<PopupHeaderButtonTier> tiers = PopupHeaderButtonsConfig.tiersFor(
      slot,
    );
    if (tiers.length < 2) return subtitle == null ? null : Text(subtitle);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (subtitle != null) Text(subtitle),
        const SizedBox(height: 6),
        KeyedSubtree(
          key: ValueKey<String>('popup-header-button-tier-$slot'),
          child: adaptiveSegmentedButton<PopupHeaderButtonTier>(
            context: context,
            segments: <ButtonSegment<PopupHeaderButtonTier>>[
              for (final PopupHeaderButtonTier value in tiers)
                ButtonSegment<PopupHeaderButtonTier>(
                  value: value,
                  label: Text(popupHeaderButtonTierLabel(value)),
                ),
            ],
            selected: <PopupHeaderButtonTier>{tier},
            onSelectionChanged: (Set<PopupHeaderButtonTier> next) =>
                _commit(config.withTier(slot, next.single)),
          ),
        ),
      ],
    );
  }

  String _schemeSummary(PopupMiningScheme s) => popupMiningSchemeLine(
    s,
    _decks[s.slot] ?? PopupMiningSchemeDeck.unresolved(s),
  );
}

/// 制卡方案编辑器里的一个字段：方案按 [name] 记模板，[template] 是不覆盖时继承的模板。
typedef PopupMiningSchemeField = ({String name, String template});

/// 制卡方案编辑器看到的制卡落点（拍板台 b1JDe8McbS）：能选的卡组、能选的笔记类型与
/// 每个类型的字段。按「卡落进哪」二选一组装——落进本机 Fushi 复习
/// （`MiningDestination.landsInLocalReview`）列复习的牌组 / 笔记类型，否则列 Anki 的；
/// 字段名与继承模板都取制卡时同一份口径（Anki：[AnkiSettings.forRequest]；复习：
/// [SrsMiningChoices.schemeFieldsByType]），编辑器里看到的就是那颗按钮真正会写的。
@immutable
class PopupMiningSchemeTarget {
  const PopupMiningSchemeTarget({
    required this.decks,
    required this.noteTypes,
    required this.inheritedFields,
    this.inheritedNoteTypeName,
    this.handlebars = const AnkiHandlebarSource(),
  });

  /// 从 Anki 制卡设置组装。
  factory PopupMiningSchemeTarget.fromAnki(
    AnkiSettings settings, {
    AnkiHandlebarSource handlebars = const AnkiHandlebarSource(),
  }) {
    final AnkiNoteType? current = settings.selectedNoteType;
    return PopupMiningSchemeTarget(
      decks: <String>[for (final AnkiDeck d in settings.availableDecks) d.name],
      noteTypes: <String, List<PopupMiningSchemeField>>{
        for (final AnkiNoteType type in settings.availableNoteTypes)
          type.name: _ankiFields(
            settings.forRequest(
              MiningRequestOverrides(noteTypeName: type.name),
            ),
            type,
          ),
      },
      inheritedFields: _ankiFields(settings, current),
      inheritedNoteTypeName: current?.name ?? settings.selectedNoteTypeName,
      handlebars: handlebars,
    );
  }

  /// 从本机复习的制卡选项组装。只列有类型记录的笔记类型（方案按名字点名，
  /// `resolveSrsMiningDestination` 只认得出有记录的）。
  factory PopupMiningSchemeTarget.fromSrs(
    SrsMiningChoices choices, {
    AnkiHandlebarSource handlebars = const AnkiHandlebarSource(),
  }) => PopupMiningSchemeTarget(
    decks: <String>[for (final (String, String) deck in choices.decks) deck.$2],
    noteTypes: <String, List<PopupMiningSchemeField>>{
      for (final SrsNoteTypeView type in choices.noteTypes)
        if (choices.schemeFieldsByType[type.id]
            case final List<PopupMiningSchemeField> fields)
          type.name: fields,
    },
    inheritedFields: choices.resolvedSchemeFields,
    inheritedNoteTypeName: choices.resolvedNoteTypeName ?? 'Lapis',
    handlebars: handlebars,
  );

  /// 能选的卡组全名。
  final List<String> decks;

  /// 笔记类型名 → 它的字段（按字段顺序）。
  final Map<String, List<PopupMiningSchemeField>> noteTypes;

  /// 不换笔记类型（跟随设置）时的字段。
  final List<PopupMiningSchemeField> inheritedFields;

  /// 不换笔记类型（跟随设置）时卡落进的笔记类型名（卡型提示里用）；不知道时为 null。
  final String? inheritedNoteTypeName;

  /// 字段模板能选哪些占位符（与字段映射页同一份）。
  final AnkiHandlebarSource handlebars;

  /// [noteTypeName] 为 null（跟随设置）或这里没有的名字时给 [inheritedFields]。
  List<PopupMiningSchemeField> fieldsFor(String? noteTypeName) =>
      (noteTypeName == null ? null : noteTypes[noteTypeName]) ??
      inheritedFields;

  /// 方案点名 [noteTypeName]（null = 跟随设置）时卡真正落进的笔记类型名：落点里找不到这个名字
  /// 时制卡照设置的类型走（与 [fieldsFor] 同一回落）。
  String? noteTypeNameFor(String? noteTypeName) =>
      noteTypeName != null && noteTypes.containsKey(noteTypeName)
      ? noteTypeName
      : inheritedNoteTypeName;

  /// 方案点名 [noteTypeName] 时卡型开关按哪些字段名认（[CardType] 能不能设看这些字段）。
  List<String> cardTypeFieldNamesFor(String? noteTypeName) => <String>[
    for (final PopupMiningSchemeField f in fieldsFor(noteTypeName)) f.name,
  ];

  static List<PopupMiningSchemeField> _ankiFields(
    AnkiSettings settings,
    AnkiNoteType? type,
  ) => <PopupMiningSchemeField>[
    for (final String name in type?.fields ?? settings.fieldMappings.keys)
      (name: name, template: settings.fieldMappings[name] ?? ''),
  ];
}

/// 新建 / 编辑一套制卡方案。返回 null = 取消。
///
/// 卡组 / 笔记类型下拉第一项是「跟随设置」。字段按这颗按钮写入的笔记类型列出，每个字段
/// 三态：输入框空着 = 继承（提示文字是继承来的模板，不写进方案）；填了 = 改用这份模板；
/// 点行尾「留空」= 这颗按钮刻意让该字段留空（方案里记空串）。
Future<PopupMiningScheme?> showPopupMiningSchemeEditor({
  required BuildContext context,
  required PopupMiningSchemeTarget target,
  PopupMiningScheme? existing,
}) => showAppDialog<PopupMiningScheme>(
  context: context,
  builder: (_) => _PopupMiningSchemeEditor(existing: existing, target: target),
);

class _PopupMiningSchemeEditor extends StatefulWidget {
  const _PopupMiningSchemeEditor({
    required this.existing,
    required this.target,
  });

  final PopupMiningScheme? existing;
  final PopupMiningSchemeTarget target;

  @override
  State<_PopupMiningSchemeEditor> createState() =>
      _PopupMiningSchemeEditorState();
}

class _PopupMiningSchemeEditorState extends State<_PopupMiningSchemeEditor> {
  late final TextEditingController _label = TextEditingController(
    text: widget.existing?.label ?? '',
  )..addListener(_onChanged);

  /// 字段名 → 输入框。按需建（换笔记类型时新类型的字段才出现），换回来时输入还在。
  final Map<String, TextEditingController> _fields =
      <String, TextEditingController>{};

  /// 这颗按钮刻意留空的字段。
  late final Set<String> _blank = <String>{
    for (final MapEntry<String, String> e
        in widget.existing?.fieldTemplates.entries ??
            const <MapEntry<String, String>>[])
      if (e.value.isEmpty) e.key,
  };

  /// 空串 = 跟随设置。
  late String _deck = widget.existing?.deckName ?? '';
  late String _noteType = widget.existing?.noteTypeName ?? '';
  late String _cardType = widget.existing?.cardType?.wire ?? '';
  late bool _omitAudio = widget.existing?.omitAudio ?? false;
  late bool _omitImage = widget.existing?.omitImage ?? false;
  late bool _openAdvanced = widget.existing?.openAdvanced ?? false;

  bool _customLabel = false;

  void _onChanged() => setState(() {});

  // pr5389a：仅新建时跟随，不从名称推断用户意图。
  void _onCardTypeChanged(String? wire) {
    setState(() {
      _cardType = wire ?? '';
      if (widget.existing != null || _customLabel) return;
      final CardType? type = CardType.tryParse(_cardType);
      final String label = type == null ? '' : cardTypeLabel(type);
      _label.value = TextEditingValue(
        text: label,
        selection: TextSelection.collapsed(offset: label.length),
      );
    });
  }

  TextEditingController _controllerFor(String name) =>
      _fields.putIfAbsent(name, () {
        final String existing = widget.existing?.fieldTemplates[name] ?? '';
        return TextEditingController(text: existing);
      });

  /// 当前笔记类型的字段；方案里有、这个类型已经没有的字段也列出来（只在没换类型时），
  /// 免得编辑一次就把它静默丢掉。
  ///
  /// 卡型开关字段（`IsAudioCard` / Senren 的 `audioCard` 等，[CardTypeSwitches]）归上面的「卡型」
  /// 下拉管：制卡时按钮卡型压过按钮字段模板（`MiningRequestOverrides.effectiveMapping`），再列成
  /// 字段行只会是一处不生效的重复入口，所以不列；方案已经给某个开关记了模板的（卡型下拉出现前
  /// 存的）照样列出，不静默丢。
  List<PopupMiningSchemeField> get _visibleFields {
    final List<PopupMiningSchemeField> all = widget.target.fieldsFor(
      _noteType.isEmpty ? null : _noteType,
    );
    final Map<String, String> stored =
        widget.existing?.fieldTemplates ?? const <String, String>{};
    final Set<String> switches = CardTypeSwitches.of(<String>[
      for (final PopupMiningSchemeField f in all) f.name,
    ]).fieldOf.values.toSet();
    final List<PopupMiningSchemeField> fields = <PopupMiningSchemeField>[
      for (final PopupMiningSchemeField f in all)
        if (!switches.contains(f.name) || stored.containsKey(f.name)) f,
    ];
    final bool sameType = _noteType == (widget.existing?.noteTypeName ?? '');
    final Set<String> names = <String>{
      for (final PopupMiningSchemeField f in all) f.name,
    };
    return <PopupMiningSchemeField>[
      ...fields,
      if (sameType)
        for (final String name
            in widget.existing?.fieldTemplates.keys ?? const <String>[])
          if (!names.contains(name)) (name: name, template: ''),
    ];
  }

  @override
  void dispose() {
    _label.dispose();
    for (final TextEditingController c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _canSubmit => _label.text.trim().isNotEmpty;

  void _submit() {
    if (!_canSubmit) return;
    final Map<String, String> templates = <String, String>{
      for (final PopupMiningSchemeField f in _visibleFields)
        if (_blank.contains(f.name))
          f.name: ''
        else if (_controllerFor(f.name).text.trim().isNotEmpty)
          f.name: _controllerFor(f.name).text.trim(),
    };
    Navigator.of(context).pop(
      PopupMiningScheme(
        id: widget.existing?.id ?? newPopupMiningSchemeId(),
        label: _label.text.trim(),
        deckName: _deck.isEmpty ? null : _deck,
        noteTypeName: _noteType.isEmpty ? null : _noteType,
        fieldTemplates: templates,
        cardType: CardType.tryParse(_cardType),
        omitAudio: _omitAudio,
        omitImage: _omitImage,
        openAdvanced: _openAdvanced,
      ),
    );
  }

  /// 下拉选项：「跟随设置」+ 落点里有的 + 方案记着、落点里已经没有的（不静默丢）。
  static List<String> _options(Iterable<String> available, String current) =>
      <String>[
        '',
        ...available,
        if (current.isNotEmpty && !available.contains(current)) current,
      ];

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final List<PopupMiningSchemeField> fields = _visibleFields;
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(icon: FushiIcons.ankiCard),
      title: Text(
        widget.existing == null
            ? t.popup_mining_scheme_add
            : t.popup_mining_scheme_edit,
      ),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiTextFieldControl(
            key: const ValueKey<String>('popup-mining-scheme-label'),
            controller: _label,
            onChanged: (String value) => _customLabel = value.trim().isNotEmpty,
            autofocus: widget.existing == null,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: t.popup_mining_scheme_label,
              hintText: t.popup_mining_scheme_label_hint,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Text(t.anki_deck, style: text.labelLarge),
          const SizedBox(height: 4),
          FushiDropdown<String>(
            key: const ValueKey<String>('popup-mining-scheme-deck'),
            options: _options(widget.target.decks, _deck),
            initialOption: _deck,
            generateLabel: (String d) =>
                d.isEmpty ? t.popup_mining_scheme_inherit : d,
            onChanged: (String? d) => setState(() => _deck = d ?? ''),
          ),
          const SizedBox(height: 16),
          Text(t.anki_note_type, style: text.labelLarge),
          const SizedBox(height: 4),
          FushiDropdown<String>(
            key: const ValueKey<String>('popup-mining-scheme-note-type'),
            options: _options(widget.target.noteTypes.keys, _noteType),
            initialOption: _noteType,
            generateLabel: (String n) =>
                n.isEmpty ? t.popup_mining_scheme_inherit : n,
            onChanged: (String? n) => setState(() => _noteType = n ?? ''),
          ),
          ..._buildCardTypePicker(text),
          const SizedBox(height: 8),
          FushiSwitchListTile(
            key: const ValueKey<String>('popup-mining-scheme-omit-audio'),
            contentPadding: EdgeInsets.zero,
            title: Text(t.popup_mining_scheme_omit_audio),
            value: _omitAudio,
            onChanged: (bool v) => setState(() => _omitAudio = v),
          ),
          FushiSwitchListTile(
            key: const ValueKey<String>('popup-mining-scheme-omit-image'),
            contentPadding: EdgeInsets.zero,
            title: Text(t.popup_mining_scheme_omit_image),
            value: _omitImage,
            onChanged: (bool v) => setState(() => _omitImage = v),
          ),
          FushiSwitchListTile(
            key: const ValueKey<String>('popup-mining-scheme-open-advanced'),
            contentPadding: EdgeInsets.zero,
            title: Text(t.popup_mining_scheme_open_advanced),
            subtitle: Text(t.popup_mining_scheme_open_advanced_hint),
            value: _openAdvanced,
            onChanged: (bool v) => setState(() => _openAdvanced = v),
          ),
          const SizedBox(height: 8),
          Text(t.popup_mining_scheme_fields, style: text.labelLarge),
          const SizedBox(height: 4),
          Text(
            fields.isEmpty
                ? t.popup_mining_scheme_no_fields
                : t.popup_mining_scheme_fields_hint,
            style: text.bodySmall,
          ),
          for (final PopupMiningSchemeField field in fields)
            Padding(
              key: ValueKey<String>(
                'popup-mining-scheme-field-row-${field.name}',
              ),
              padding: const EdgeInsets.only(top: 12),
              child: _buildFieldRow(field),
            ),
        ],
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: t.dialog_cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          key: const ValueKey<String>('popup-mining-scheme-save'),
          label: t.dialog_save,
          kind: FushiDialogActionKind.primary,
          onPressed: _canSubmit ? _submit : null,
        ),
      ],
    );
  }

  /// 卡型下拉：「跟随设置」+ 这颗按钮写入的笔记类型支持的卡型（[cardTypeChoices]）。已选的卡型
  /// 换了笔记类型后做不出来时照样留在列表里（不静默丢），下方提示它不生效。
  List<Widget> _buildCardTypePicker(TextTheme text) {
    final String? noteType = _noteType.isEmpty ? null : _noteType;
    final List<String> fieldNames = widget.target.cardTypeFieldNamesFor(
      noteType,
    );
    final CardType? current = CardType.tryParse(_cardType);
    final String? targetName = widget.target.noteTypeNameFor(noteType);
    final bool unsupported =
        targetName != null && cardTypeUnsupported(fieldNames, current);
    return <Widget>[
      const SizedBox(height: 16),
      Text(t.popup_mining_scheme_card_type, style: text.labelLarge),
      const SizedBox(height: 4),
      FushiDropdown<String>(
        key: const ValueKey<String>('popup-mining-scheme-card-type'),
        options: <String>[
          for (final CardType? type in cardTypeChoices(
            fieldNames,
            current: current,
          ))
            type?.wire ?? '',
        ],
        initialOption: _cardType,
        generateLabel: (String wire) => switch (CardType.tryParse(wire)) {
          final CardType type => cardTypeLabel(type),
          null => t.popup_mining_scheme_inherit,
        },
        onChanged: _onCardTypeChanged,
      ),
      if (unsupported)
        Padding(
          key: const ValueKey<String>(
            'popup-mining-scheme-card-type-unsupported',
          ),
          padding: const EdgeInsets.only(top: 8),
          child: FushiInlineNotice(
            severity: FushiNoticeSeverity.warning,
            message: t.anki_card_type_unsupported(noteType: targetName),
          ),
        ),
    ];
  }

  Widget _buildFieldRow(PopupMiningSchemeField field) {
    final bool blank = _blank.contains(field.name);
    return Row(
      children: <Widget>[
        Expanded(
          child: FushiTextFieldControl(
            key: ValueKey<String>('popup-mining-scheme-field-${field.name}'),
            controller: _controllerFor(field.name),
            enabled: !blank,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: field.name,
              hintText: blank
                  ? t.popup_mining_scheme_field_blank_hint
                  : field.template,
              border: const OutlineInputBorder(),
            ),
            // 选完占位符焦点回到输入框时不全选：接着再插一个会把前面的替换掉。
            selectAllOnFocus: false,
          ),
        ),
        FushiIconButton(
          key: ValueKey<String>(
            'popup-mining-scheme-field-insert-${field.name}',
          ),
          icon: FushiIcons.add,
          tooltip: t.popup_mining_scheme_field_insert,
          enabled: !blank,
          isWideTapArea: true,
          onTap: () => insertAnkiHandlebar(
            context: context,
            field: field.name,
            controller: _controllerFor(field.name),
            source: widget.target.handlebars,
          ),
        ),
        FushiIconButton(
          key: ValueKey<String>(
            'popup-mining-scheme-field-blank-${field.name}',
          ),
          icon: FushiIcons.block,
          tooltip: t.popup_mining_scheme_field_blank,
          selected: blank,
          isWideTapArea: true,
          onTap: () => setState(() {
            if (!_blank.remove(field.name)) _blank.add(field.name);
          }),
        ),
      ],
    );
  }
}
