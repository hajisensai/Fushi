/// 声音选择器：先选语言，再在这门语言里挑人；点一个人就试听，满意了才按「使用」。
///
/// 微软翻译一类的服务有上千个声音，平铺成一条单选列表既划不动也没法挑。这里：
/// - 宽窗左栏列语言（界面语言的名字 + 人数，常用的置顶），窄窗是同一份列表翻一页；
/// - 同一个人的多个模型版本合成一行，选中后在行下切版本（[TtsVoiceCatalog]）；
/// - 搜索同时认语言名、地区名、人名和模型；另可按性别 / 地区筛；
/// - 列表按需建行。
///
/// 外观交给公共组件（对话框框架、列表行、选择片、分段控件），两套设计系统共用一份
/// 布局。
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_catalog.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiDisclosureChevron;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/language_names.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 对话框内容达到这个宽度才分两栏。
const double _kTwoPaneMinWidth = 640;
const double _kLanguagePaneWidth = 232;
const double _kDialogMaxWidth = 920;

/// 选择器要的试听能力。
typedef TtsVoicePickerPreview = ({
  /// 正在合成 / 播放的声音 id。
  ValueListenable<Object?> active,
  void Function(String voiceId) play,
  VoidCallback stop,
});

/// 弹出声音选择器，返回选中的声音 id；null = 取消。[extraActions] 是列表之外的选择
/// （引擎默认、手动输入 id），选中时返回它的值。
Future<String?> showTtsVoicePicker({
  required BuildContext context,
  required String title,
  required TtsVoiceCatalog catalog,
  required String current,
  required TtsVoicePickerPreview preview,
  required String? Function(String language) defaultVoiceFor,
  List<String> commonLanguages = const <String>[],
  List<({String value, String label})> extraActions =
      const <({String value, String label})>[],
  String? message,
}) => showAppDialog<String>(
  context: context,
  builder: (_) => FushiDialogFrame(
    maxWidth: catalog.languages.length > 1 ? _kDialogMaxWidth : 560,
    maxHeightFactor: 0.86,
    scrollable: false,
    child: _TtsVoicePicker(
      title: title,
      message: message,
      catalog: catalog,
      current: current,
      preview: preview,
      defaultVoiceFor: defaultVoiceFor,
      commonLanguages: commonLanguages,
      extraActions: extraActions,
    ),
  ),
);

class _TtsVoicePicker extends StatefulWidget {
  const _TtsVoicePicker({
    required this.title,
    required this.message,
    required this.catalog,
    required this.current,
    required this.preview,
    required this.defaultVoiceFor,
    required this.commonLanguages,
    required this.extraActions,
  });

  final String title;
  final String? message;
  final TtsVoiceCatalog catalog;
  final String current;
  final TtsVoicePickerPreview preview;
  final String? Function(String language) defaultVoiceFor;
  final List<String> commonLanguages;
  final List<({String value, String label})> extraActions;

  @override
  State<_TtsVoicePicker> createState() => _TtsVoicePickerState();
}

/// 列表的一项：小标题，或一个人。
typedef _Entry = ({String? header, TtsVoicePerson? person});

class _TtsVoicePickerState extends State<_TtsVoicePicker> {
  late final TtsVoicePerson? _currentPerson = widget.catalog.personOf(
    widget.current,
  );
  late String _voiceId = _currentPerson == null ? '' : widget.current;

  /// null = 全部语言。
  late String? _language = _initialLanguage();

  /// 搜索前停在的语言：清空搜索时回到它。
  String? _languageBeforeSearch;
  String _query = '';
  TtsVoiceGender? _gender;
  String? _region;

  /// 窄窗：正在选语言那一页。
  bool _choosingLanguage = false;
  final ScrollController _voiceScroll = ScrollController();

  late List<TtsVoicePerson> _matches = widget.catalog.people;

  String get _uiTag => widget.catalog.uiTag;
  bool get _hasLanguages => widget.catalog.languages.length > 1;

  String? _initialLanguage() {
    if (!_hasLanguages) return null;
    final String? current = _currentPerson?.language;
    if (current != null) return current;
    return widget.commonLanguages
            .where(widget.catalog.languages.contains)
            .firstOrNull ??
        widget.catalog.languages.first;
  }

  @override
  void dispose() {
    _voiceScroll.dispose();
    super.dispose();
  }

  void _refilter(VoidCallback change) {
    setState(change);
    if (_voiceScroll.hasClients) _voiceScroll.jumpTo(0);
  }

  void _onQuery(String query) => _refilter(() {
    if (_query.isEmpty && query.isNotEmpty) {
      _languageBeforeSearch = _language;
      _language = null;
      _region = null;
    } else if (_query.isNotEmpty && query.isEmpty) {
      _language ??= _languageBeforeSearch;
    }
    _query = query;
    _matches = widget.catalog.search(query);
  });

  void _pickLanguage(String? language) => _refilter(() {
    _language = language;
    _region = null;
    _choosingLanguage = false;
  });

  /// 点一个人：选中并试听；再点正在响的那个是停。
  void _tapPerson(TtsVoicePerson person) {
    final String id = person.hasVoice(_voiceId) ? _voiceId : person.key;
    _select(id);
  }

  void _select(String id) {
    final bool playing = widget.preview.active.value == id;
    if (id != _voiceId) setState(() => _voiceId = id);
    if (playing) {
      widget.preview.stop();
    } else {
      widget.preview.play(id);
    }
  }

  String _languageName(String code) => code.isEmpty
      ? t.audiobook_tts_voice_picker_no_language
      : languageDisplayName(code, uiTag: _uiTag);

  // -- 列表内容 ---------------------------------------------------------------

  List<TtsVoicePerson> get _inLanguage => _language == null
      ? _matches
      : <TtsVoicePerson>[
          for (final TtsVoicePerson p in _matches)
            if (p.language == _language) p,
        ];

  List<_Entry> _entries(List<TtsVoicePerson> inLanguage) {
    final List<TtsVoicePerson> people = <TtsVoicePerson>[
      for (final TtsVoicePerson p in inLanguage)
        if ((_gender == null || p.gender == _gender) &&
            (_region == null || p.region == _region))
          p,
    ];
    _Entry head(String text) => (header: text, person: null);
    _Entry row(TtsVoicePerson p) => (header: null, person: p);
    // 跨语言的结果按语言分段。
    if (_language == null) {
      if (!_hasLanguages) return people.map(row).toList();
      final Map<String, List<TtsVoicePerson>> byLanguage =
          <String, List<TtsVoicePerson>>{};
      for (final TtsVoicePerson p in people) {
        byLanguage.putIfAbsent(p.language, () => <TtsVoicePerson>[]).add(p);
      }
      return <_Entry>[
        for (final String code in <String>[
          ..._common.where(byLanguage.containsKey),
          ...widget.catalog.languages.where(
            (String c) => byLanguage.containsKey(c) && !_common.contains(c),
          ),
        ]) ...<_Entry>[
          head(_languageName(code)),
          ...byLanguage[code]!.map(row),
        ],
      ];
    }
    final bool browsing = _query.isEmpty;
    final TtsVoicePerson? current = browsing && people.contains(_currentPerson)
        ? _currentPerson
        : null;
    final List<TtsVoicePerson> recommended = browsing
        ? <TtsVoicePerson>[
            for (final TtsVoicePerson p in recommendedTtsVoices(
              people,
              defaultVoiceId: widget.defaultVoiceFor(_language!),
            ))
              if (!identical(p, current)) p,
          ]
        : const <TtsVoicePerson>[];
    final List<TtsVoicePerson> rest = <TtsVoicePerson>[
      for (final TtsVoicePerson p in people)
        if (!identical(p, current) && !recommended.contains(p)) p,
    ];
    return <_Entry>[
      if (current != null) ...<_Entry>[
        head(t.audiobook_tts_voice_picker_current),
        row(current),
      ],
      if (recommended.isNotEmpty) ...<_Entry>[
        head(t.audiobook_tts_voice_picker_recommended),
        ...recommended.map(row),
      ],
      if (rest.isNotEmpty && (current != null || recommended.isNotEmpty))
        head(t.audiobook_tts_voice_picker_others),
      ...rest.map(row),
    ];
  }

  /// 置顶的语言：当前声音的语言在前，再是调用方给的。
  late final List<String> _common = <String>{
    ?_currentPerson?.language,
    ...widget.commonLanguages,
  }.where(widget.catalog.languages.contains).toList();

  // -- 界面 -------------------------------------------------------------------

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: FushiDesignTokens.of(context).surfaces.onVariant,
        ),
      ),
    ),
  );

  Widget _languageList() {
    final Map<String, int> counts = <String, int>{};
    for (final TtsVoicePerson p in _matches) {
      counts.update(p.language, (int n) => n + 1, ifAbsent: () => 1);
    }
    Widget tile(String? code) {
      final String? autonym = code == null ? null : languageAutonym(code);
      final String name = code == null
          ? t.audiobook_tts_voice_picker_all_languages
          : _languageName(code);
      return FushiListItem(
        key: ValueKey<String>('tts-picker-language-${code ?? 'all'}'),
        density: FushiListDensity.compact,
        title: Text(name),
        subtitle: autonym == null || autonym == name ? null : Text(autonym),
        subtitleMaxLines: 1,
        selected: code == _language,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '${code == null ? _matches.length : counts[code]}',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: FushiDesignTokens.of(context).surfaces.onVariant,
              ),
            ),
            if (code == _language) ...const <Widget>[
              SizedBox(width: 8),
              FushiIcon(FushiIcons.check, size: 18),
            ],
          ],
        ),
        onTap: () => _pickLanguage(code),
      );
    }

    final List<String> common = <String>[
      for (final String c in _common)
        if (counts.containsKey(c)) c,
    ];
    final List<String> more = <String>[
      for (final String c in widget.catalog.languages)
        if (counts.containsKey(c) && !common.contains(c)) c,
    ];
    final List<Widget Function()> rows = <Widget Function()>[
      if (_query.isNotEmpty) () => tile(null),
      if (common.isNotEmpty) ...<Widget Function()>[
        () => _header(t.audiobook_tts_voice_picker_common),
        for (final String c in common) () => tile(c),
      ],
      if (more.isNotEmpty) ...<Widget Function()>[
        if (common.isNotEmpty) () => _header(t.audiobook_tts_voice_picker_more),
        for (final String c in more) () => tile(c),
      ],
    ];
    return FocusTraversalGroup(
      child: ListView.builder(
        key: const ValueKey<String>('tts-picker-languages'),
        primary: false,
        padding: const EdgeInsets.only(bottom: 12),
        itemCount: rows.length,
        itemBuilder: (_, int i) => rows[i](),
      ),
    );
  }

  Widget _filters(List<TtsVoicePerson> inLanguage) {
    final Set<TtsVoiceGender> genders = <TtsVoiceGender>{
      for (final TtsVoicePerson p in inLanguage) p.gender,
    };
    final bool byGender =
        genders.contains(TtsVoiceGender.female) &&
        genders.contains(TtsVoiceGender.male);
    final Map<String, int> regions = <String, int>{};
    if (_language != null) {
      for (final TtsVoicePerson p in inLanguage) {
        if (p.region.isEmpty) continue;
        regions.update(p.region, (int n) => n + 1, ifAbsent: () => 1);
      }
    }
    // 人多的地区在前。
    final List<String> regionOrder = regions.keys.toList()
      ..sort((String a, String b) {
        final int byCount = regions[b]!.compareTo(regions[a]!);
        return byCount != 0 ? byCount : a.compareTo(b);
      });
    Widget regionChip(String? code) => Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: FushiChoiceChip(
        key: ValueKey<String>('tts-picker-region-${code ?? 'all'}'),
        label: Text(
          code == null
              ? t.audiobook_tts_voice_picker_all_regions
              : '${regionDisplayName(code, uiTag: _uiTag)} ${regions[code]}',
        ),
        selected: _region == code,
        onSelected: (_) => _refilter(() => _region = code),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 选着的性别在换语言后没有了也要能退回「全部」。
        if (byGender || _gender != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: adaptiveSegmentedButton<String>(
                  context: context,
                  segments: <ButtonSegment<String>>[
                    ButtonSegment<String>(
                      value: '',
                      label: Text(t.audiobook_tts_voice_picker_gender_all),
                    ),
                    ButtonSegment<String>(
                      value: TtsVoiceGender.female.name,
                      label: Text(t.audiobook_tts_voice_picker_female),
                    ),
                    ButtonSegment<String>(
                      value: TtsVoiceGender.male.name,
                      label: Text(t.audiobook_tts_voice_picker_male),
                    ),
                  ],
                  selected: <String>{_gender?.name ?? ''},
                  onSelectionChanged: (Set<String> next) => _refilter(
                    () => _gender = TtsVoiceGender.values
                        .where((TtsVoiceGender g) => g.name == next.first)
                        .firstOrNull,
                  ),
                ),
              ),
            ),
          ),
        if (regionOrder.length > 1)
          HorizontalDragScrollable(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
              child: Row(
                children: <Widget>[
                  regionChip(null),
                  for (final String code in regionOrder) regionChip(code),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _voiceList(List<_Entry> entries) {
    if (entries.isEmpty) {
      return Center(
        key: const ValueKey<String>('tts-picker-empty'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Semantics(
            liveRegion: true,
            child: Text(t.audiobook_tts_voice_search_empty),
          ),
        ),
      );
    }
    return FushiEntranceScope(
      replayKey: _language,
      child: FocusTraversalGroup(
        child: Scrollbar(
          controller: _voiceScroll,
          child: ListView.builder(
            key: const ValueKey<String>('tts-picker-voices'),
            controller: _voiceScroll,
            padding: const EdgeInsets.only(bottom: 12),
            itemCount: entries.length,
            itemBuilder: fushiStaggeredItemBuilder((_, int i) {
              final _Entry entry = entries[i];
              final TtsVoicePerson? person = entry.person;
              if (person == null) return _header(entry.header!);
              final bool selected = person.hasVoice(_voiceId);
              return _PersonRow(
                key: ValueKey<String>('tts-picker-person-${person.key}'),
                person: person,
                uiTag: _uiTag,
                voiceId: selected ? _voiceId : null,
                active: widget.preview.active,
                onTap: () => _tapPerson(person),
                onVariant: _select,
              );
            }),
          ),
        ),
      ),
    );
  }

  /// 窄窗里「当前语言」那一行：点开翻到语言页。
  Widget _languageButton() => FushiListItem(
    key: const ValueKey<String>('tts-picker-language-button'),
    leading: const FushiIcon(FushiIcons.language, size: 20),
    title: Text(
      _language == null
          ? t.audiobook_tts_voice_picker_all_languages
          : _languageName(_language!),
    ),
    trailing: FushiDisclosureChevron(
      expanded: _choosingLanguage,
      duration: FushiMotion.short,
      curve: FushiMotion.standard,
      materialSize: 22,
      materialColor: FushiDesignTokens.of(context).surfaces.onVariant,
    ),
    onTap: () => setState(() => _choosingLanguage = !_choosingLanguage),
  );

  Widget _voicePane() {
    final List<TtsVoicePerson> inLanguage = _inLanguage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _filters(inLanguage),
        Expanded(child: _voiceList(_entries(inLanguage))),
      ],
    );
  }

  Widget _body(double width) {
    final Widget panes;
    if (!_hasLanguages) {
      panes = _voicePane();
    } else if (width >= _kTwoPaneMinWidth) {
      panes = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(width: _kLanguagePaneWidth, child: _languageList()),
          const SizedBox(width: 8),
          Expanded(child: _voicePane()),
        ],
      );
    } else {
      panes = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _languageButton(),
          const SizedBox(height: 8),
          Expanded(
            child: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.short),
              child: KeyedSubtree(
                key: ValueKey<bool>(_choosingLanguage),
                child: _choosingLanguage ? _languageList() : _voicePane(),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: FushiSearchBar(
            key: const ValueKey<String>('tts-picker-search'),
            hintText: _hasLanguages
                ? t.audiobook_tts_voice_picker_search_hint
                : t.audiobook_tts_voice_search_hint,
            onQueryChanged: _onQuery,
          ),
        ),
        Expanded(child: panes),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FushiModalSheetFrame(
    title: widget.title,
    subtitle: widget.message ?? t.audiobook_tts_voice_picker_hint,
    footerPadding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
    body: LayoutBuilder(
      builder: (_, BoxConstraints box) => _body(box.maxWidth),
    ),
    footer: Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final ({String value, String label}) action in widget.extraActions)
          FushiDialogAction(
            label: action.label,
            onPressed: () => Navigator.of(context).pop(action.value),
          ),
        FushiDialogAction(
          label: t.dialog_cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          key: const ValueKey<String>('tts-picker-use'),
          label: t.audiobook_tts_voice_picker_use,
          kind: FushiDialogActionKind.primary,
          onPressed: _voiceId.isEmpty
              ? null
              : () => Navigator.of(context).pop(_voiceId),
        ),
      ],
    ),
  );
}

/// 一个人：行首是试听状态，选中后行下出模型版本。
class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.person,
    required this.uiTag,
    required this.voiceId,
    required this.active,
    required this.onTap,
    required this.onVariant,
    super.key,
  });

  final TtsVoicePerson person;
  final String uiTag;

  /// 选中的版本；null = 没选这个人。
  final String? voiceId;
  final ValueListenable<Object?> active;
  final VoidCallback onTap;
  final ValueChanged<String> onVariant;

  static String _modelName(TtsVoiceVariant v) =>
      v.model.isEmpty ? t.audiobook_tts_voice_picker_standard : v.model;

  @override
  Widget build(BuildContext context) {
    final bool selected = voiceId != null;
    final String detail = <String>[
      switch (person.gender) {
        TtsVoiceGender.female => t.audiobook_tts_voice_picker_female,
        TtsVoiceGender.male => t.audiobook_tts_voice_picker_male,
        TtsVoiceGender.other => '',
      },
      if (person.region.isNotEmpty)
        regionDisplayName(person.region, uiTag: uiTag),
      if (person.variants.length > 1 || person.variants.first.model.isNotEmpty)
        _modelName(person.variants.first),
    ].where((String s) => s.isNotEmpty).join(' · ');
    final Widget row = FushiListItem(
      title: Text(
        person.alias.isEmpty ? person.name : '${person.name}  ${person.alias}',
      ),
      subtitle: detail.isEmpty ? null : Text(detail),
      subtitleMaxLines: 1,
      selected: selected,
      leading: SizedBox.square(
        dimension: 24,
        child: ValueListenableBuilder<Object?>(
          valueListenable: active,
          builder: (BuildContext context, Object? id, _) => FushiIcon(
            id is String && person.hasVoice(id)
                ? FushiIcons.stop
                : FushiIcons.volumeUp,
            size: 22,
          ),
        ),
      ),
      trailing: selected ? const FushiIcon(FushiIcons.check, size: 20) : null,
      onTap: onTap,
    );
    if (!selected || person.variants.length < 2) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        row,
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(56, 8, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final TtsVoiceVariant v in person.variants)
                FushiChoiceChip(
                  key: ValueKey<String>('tts-picker-variant-${v.voice.id}'),
                  label: Text(_modelName(v)),
                  selected: v.voice.id == voiceId,
                  onSelected: (_) => onVariant(v.voice.id),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
