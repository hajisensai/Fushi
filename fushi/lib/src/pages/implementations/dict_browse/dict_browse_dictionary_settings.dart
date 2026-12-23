import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_engine.dart';
import 'package:fushi/src/settings/settings_section_container.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 词典管理详情里的「翻阅」分组（D17：隐藏前缀在每本词典的设置里，默认空；另带这本的
/// 「按竖排显示」）。只对能翻阅的词典画（`headwordStates` = ready / missing）；其余格式
/// 不画，不放灰掉的占位。
class DictBrowseDictionarySettingsSection extends StatefulWidget {
  const DictBrowseDictionarySettingsSection({
    required this.dictionaryName,
    required this.prefs,
    super.key,
    this.engine = const FushiDictsBrowseEngine(),
  });

  final String dictionaryName;
  final PreferencesRepository prefs;
  final DictBrowseEngine engine;

  /// 编辑框文本 → 前缀表：一行一个，去掉行尾回车；空行丢掉，前后空白保留（前缀本身
  /// 可能以空格开头，区分大小写，与引擎按字节比较一致）。
  static List<String> parsePrefixes(String text) => <String>[
    for (final String line in text.split('\n'))
      if (line.replaceAll('\r', '').isNotEmpty) line.replaceAll('\r', ''),
  ];

  @override
  State<DictBrowseDictionarySettingsSection> createState() =>
      _DictBrowseDictionarySettingsSectionState();
}

class _DictBrowseDictionarySettingsSectionState
    extends State<DictBrowseDictionarySettingsSection> {
  late Future<(HeadwordIndexState, HeadwordTraits)> _state = _load();

  /// 读不到状态（引擎出错）：记进错误日志，这一节不画（FutureBuilder 持有错误）——
  /// 不折成「不可翻阅」，错误日志里看得到原因。
  Future<(HeadwordIndexState, HeadwordTraits)> _load() async {
    try {
      final Map<String, HeadwordIndexState> states = await widget.engine.states(
        <String>[widget.dictionaryName],
      );
      final Map<String, HeadwordTraits> traits = await widget.engine.traits(
        <String>[widget.dictionaryName],
      );
      return (
        states[widget.dictionaryName] ?? HeadwordIndexState.unsupported,
        traits[widget.dictionaryName] ?? HeadwordTraits.none,
      );
    } on Object catch (e, stack) {
      ErrorLogService.instance.log(
        'DictBrowseDictionarySettingsSection.load',
        e,
        stack,
      );
      rethrow;
    }
  }

  @override
  void didUpdateWidget(DictBrowseDictionarySettingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dictionaryName != widget.dictionaryName) _state = _load();
  }

  Future<void> _editPrefixes() async {
    final List<String> current = widget.prefs.dictBrowseHiddenKeyPrefixesOf(
      widget.dictionaryName,
    );
    final String? text = await showFushiTextInputDialog(
      context: context,
      title: t.dict_browse_hidden_prefixes_title,
      message: t.dict_browse_hidden_prefixes_hint,
      initialValue: current.join('\n'),
      allowEmpty: true,
      trim: false,
      maxLines: 6,
      keyboardType: TextInputType.multiline,
    );
    if (text == null) return;
    await widget.prefs.setDictBrowseHiddenKeyPrefixes(
      widget.dictionaryName,
      DictBrowseDictionarySettingsSection.parsePrefixes(text),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(HeadwordIndexState, HeadwordTraits)>(
      future: _state,
      builder:
          (
            BuildContext context,
            AsyncSnapshot<(HeadwordIndexState, HeadwordTraits)> snap,
          ) {
            final (HeadwordIndexState, HeadwordTraits)? data = snap.data;
            if (data == null || data.$1 == HeadwordIndexState.unsupported) {
              return const SizedBox.shrink();
            }
            final bool declared = data.$2.vertical;
            final List<String> prefixes = widget.prefs
                .dictBrowseHiddenKeyPrefixesOf(widget.dictionaryName);
            final bool vertical = widget.prefs.dictBrowseVerticalOf(
              widget.dictionaryName,
              declared: declared,
            );
            return SettingsSectionContainer(
              id: 'dict.detail.browse.${widget.dictionaryName}',
              key: ValueKey<String>(
                'dict-detail-browse-${widget.dictionaryName}',
              ),
              title: t.dict_browse_dict_section,
              children: <Widget>[
                AdaptiveSettingsRow(
                  key: ValueKey<String>(
                    'dict-detail-browse-hidden-${widget.dictionaryName}',
                  ),
                  title: t.dict_browse_hidden_prefixes_title,
                  subtitle: prefixes.isEmpty
                      ? t.dict_browse_hidden_prefixes_none
                      : prefixes
                            .map(
                              (String p) =>
                                  t.dict_browse_prefix_quoted(prefix: p),
                            )
                            .join(' '),
                  icon: FushiIcons.visibilityOff,
                  showIcon: true,
                  trailing: const Icon(FushiIcons.chevronRight, size: 20),
                  onTap: () => unawaited(_editPrefixes()),
                ),
                AdaptiveSettingsSwitchRow(
                  key: ValueKey<String>(
                    'dict-detail-browse-vertical-${widget.dictionaryName}',
                  ),
                  title: t.dict_browse_vertical_dict,
                  subtitle: t.dict_browse_vertical_dict_hint,
                  icon: FushiIcons.textVertical,
                  showIcon: true,
                  value: vertical,
                  onChanged: (bool v) async {
                    await widget.prefs.setDictBrowseVertical(
                      widget.dictionaryName,
                      v,
                      declared: declared,
                    );
                    if (mounted) setState(() {});
                  },
                ),
              ],
            );
          },
    );
  }
}
