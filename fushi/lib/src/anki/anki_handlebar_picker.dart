/// 制卡字段占位符（`{expression}` 等）的选择：候选项、标签与对话框，全仓唯一一处。
///
/// Anki 字段映射、复习字段映射、卡片样式编辑器用 [pickAnkiHandlebar]（选的是整个字段
/// 的值）；查词弹窗的额外制卡按钮用 [insertAnkiHandlebar]（插进正在写的模板）。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 候选占位符的来源：内置的一份 + 每本已装词典各一个（`{single-glossary-<词典名>}` /
/// `{single-frequency-number-<频率词典名>}`）。
@immutable
class AnkiHandlebarSource {
  const AnkiHandlebarSource({
    this.dictionaryNames = const <String>[],
    this.frequencyDictionaryNames = const <String>[],
  });

  final List<String> dictionaryNames;
  final List<String> frequencyDictionaryNames;

  /// 旧别名默认不列；[currentValue] 正用着的仍列出（并标「已弃用」）。
  List<String> optionsFor(String currentValue) =>
      AnkiHandlebarOptions.optionsForField(
        dictionaryNames: dictionaryNames,
        frequencyDictionaryNames: frequencyDictionaryNames,
        currentValue: currentValue,
      );
}

/// 给字段 [field] 选一个值。返回 null = 取消，空串 = 清除映射；不落盘。
Future<String?> pickAnkiHandlebar({
  required BuildContext context,
  required String field,
  required String currentValue,
  required AnkiHandlebarSource source,
}) => _showPicker(context, field, currentValue, source, insertOnly: false);

/// 挑一个占位符插进 [controller]：光标处插入，有选区就替换选区，从没放过光标就接在
/// 末尾；其余手打内容原样保留。插入后光标停在占位符后面。
Future<void> insertAnkiHandlebar({
  required BuildContext context,
  required String field,
  required TextEditingController controller,
  required AnkiHandlebarSource source,
}) async {
  // 对话框抢走焦点前的光标。
  final TextEditingValue before = controller.value;
  final String? token = await _showPicker(
    context,
    field,
    before.text,
    source,
    insertOnly: true,
  );
  if (token == null || !context.mounted) return;
  controller.value = insertHandlebarInto(before, token);
}

/// [insertAnkiHandlebar] 的文本运算。
@visibleForTesting
TextEditingValue insertHandlebarInto(TextEditingValue value, String token) {
  final TextSelection at = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: value.text.length);
  return TextEditingValue(
    text: value.text.replaceRange(at.start, at.end, token),
    selection: TextSelection.collapsed(offset: at.start + token.length),
  );
}

Future<String?> _showPicker(
  BuildContext context,
  String field,
  String currentValue,
  AnkiHandlebarSource source, {
  required bool insertOnly,
}) => showAppDialog<String>(
  context: context,
  builder: (BuildContext context) => AnkiHandlebarPickerDialog(
    title: t.anki_select_handlebar(field: field),
    initialValue: currentValue,
    options: source.optionsFor(currentValue),
    labelFor: ankiHandlebarLabel,
    insertOnly: insertOnly,
  ),
);

/// 把 Anki 占位符字面量（如 `{book-cover}`）映射成本地化友好标签（如「Book Cover」）。
///
/// **纯展示**：只用于 picker 列表显示，绝不改变写进 `fieldMappings` 的字面量真值
/// （渲染器认的是字面量）。未识别 / 动态占位符回退原字面量，绝不返回空白：
/// - `{single-glossary-<dict>}` → 直接显示词典名 `<dict>`（零新 i18n key）。
/// - 其它未知占位符 → 原样返回 `option`（向后兼容）。
/// - [AnkiHandlebarOptions.deprecatedAliases] 里的旧别名额外套一层「已弃用」标注，
///   提示改用等价新键；标注只是展示，渲染器照旧认这些别名，行为完全不变。
String ankiHandlebarLabel(String option) {
  const String singleGlossaryPrefix = '{single-glossary-';
  if (option.startsWith(singleGlossaryPrefix) && option.endsWith('}')) {
    return option.substring(singleGlossaryPrefix.length, option.length - 1);
  }
  final String base = _ankiHandlebarBaseLabel(option);
  return AnkiHandlebarOptions.deprecatedAliases.contains(option)
      ? t.handlebar_deprecated_label(label: base)
      : base;
}

/// [ankiHandlebarLabel] 的裸标签部分（不含「已弃用」标注）。
///
/// 按登记表 [AnkiHandlebar] 穷举分派：新加一个占位符没配标签会在编译期报错，选择器里
/// 不会出现裸字面量。登记表外（带参数的模式等）原样返回。
String _ankiHandlebarBaseLabel(String option) {
  final AnkiHandlebar? handlebar = AnkiHandlebar.fromWire(option);
  if (handlebar == null) return option;
  return switch (handlebar) {
    AnkiHandlebar.cardVideo => t.anki_video_template_title,
    AnkiHandlebar.expression => t.handlebar_expression,
    AnkiHandlebar.reading => t.handlebar_reading,
    AnkiHandlebar.furiganaPlain => t.handlebar_furigana_plain,
    AnkiHandlebar.audio => t.handlebar_audio,
    AnkiHandlebar.glossary => t.handlebar_glossary,
    AnkiHandlebar.glossaryFirst => t.handlebar_glossary_first,
    AnkiHandlebar.glossaryFirst2 => t.handlebar_glossary_first_n(count: 2),
    AnkiHandlebar.glossaryFirst3 => t.handlebar_glossary_first_n(count: 3),
    AnkiHandlebar.selectedGlossary => t.handlebar_selected_glossary,
    AnkiHandlebar.popupSelectionText => t.handlebar_popup_selection_text,
    AnkiHandlebar.popupSelectionHtml => t.handlebar_popup_selection_html,
    AnkiHandlebar.sentence => t.handlebar_sentence,
    AnkiHandlebar.sentenceFurigana => t.handlebar_sentence_furigana,
    AnkiHandlebar.sentenceReading => t.handlebar_sentence_reading,
    AnkiHandlebar.cueSentence => t.handlebar_cue_sentence,
    AnkiHandlebar.primarySubtitle => t.handlebar_primary_subtitle,
    AnkiHandlebar.secondarySubtitle => t.handlebar_secondary_subtitle,
    AnkiHandlebar.frequencies => t.handlebar_frequencies,
    AnkiHandlebar.frequencyHarmonicRank => t.handlebar_frequency_harmonic_rank,
    AnkiHandlebar.pitchAccentPositions => t.handlebar_pitch_accent_positions,
    AnkiHandlebar.pitchAccentPositionsInline =>
      t.handlebar_pitch_accent_positions_inline,
    AnkiHandlebar.pitchAccentCategories => t.handlebar_pitch_accent_categories,
    AnkiHandlebar.phoneticTranscriptions => t.handlebar_phonetic_transcriptions,
    AnkiHandlebar.documentTitle => t.handlebar_document_title,
    AnkiHandlebar.clipTimestamp => t.handlebar_clip_timestamp,
    AnkiHandlebar.subtitleTimings => t.handlebar_subtitle_timings,
    AnkiHandlebar.sourceLink => t.handlebar_source_link,
    AnkiHandlebar.url => t.handlebar_url,
    AnkiHandlebar.urlPlain => t.handlebar_url_plain,
    AnkiHandlebar.cardImage => t.handlebar_card_image,
    AnkiHandlebar.bookCover => t.handlebar_book_cover,
    AnkiHandlebar.videoClip => t.handlebar_video_clip,
    AnkiHandlebar.sentenceAudio => t.handlebar_sentence_audio,
  };
}

/// 选择器里跟在标签下面的一句补充；没有要补充的返回 null。
///
/// 主释义用哪本词典按「长按选中 → 划选文字所在 → 第一本」取（`miningDictionaryFor`，
/// 弹窗 `00-core.js`）：划选也算选中，标签放不下的后果与固定用一本的办法写在这里
/// （反馈 LEPeka3Y1s）。
String? ankiHandlebarNote(String option) =>
    switch (AnkiHandlebar.fromWire(option)) {
      AnkiHandlebar.glossaryFirst => t.handlebar_glossary_first_hint,
      AnkiHandlebar.popupSelectionText ||
      AnkiHandlebar.popupSelectionHtml => t.handlebar_popup_selection_hint,
      _ => null,
    };

/// 默认标签回调：恒等返回原字面量（const 构造器默认值需顶层函数）。
String _identityLabel(String option) => option;

/// 占位符选择对话框，经 [pickAnkiHandlebar] / [insertAnkiHandlebar] 打开。
@visibleForTesting
class AnkiHandlebarPickerDialog extends StatefulWidget {
  const AnkiHandlebarPickerDialog({
    required this.title,
    required this.initialValue,
    required this.options,
    this.labelFor = _identityLabel,
    this.insertOnly = false,
    super.key,
  });

  final String title;
  final String initialValue;
  final List<String> options;

  /// true = 只挑一个占位符交回去（由调用方插进它自己的输入框）：不带输入框、
  /// 「清除」与「确定」，也没有「当前值」可打勾。false = 选的是整个字段的映射。
  final bool insertOnly;

  /// 占位符字面量 → 显示标签的纯展示映射（默认恒等：显示原字面量，向后兼容）。
  /// 选中 / 比较 / 写入仍全程用字面量，只有列表显示走此回调。
  final String Function(String option) labelFor;

  @override
  State<AnkiHandlebarPickerDialog> createState() =>
      _AnkiHandlebarPickerDialogState();
}

class _AnkiHandlebarPickerDialogState extends State<AnkiHandlebarPickerDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    // 弹窗整体高度只由外层 [FushiDialogFrame.maxHeightFactor]（0.96）封顶：
    // sheet 不再叠加更紧的内层上限，由 [FushiModalSheetFrame] 的 [Flexible] body
    // 在 DialogFrame 给的空间里自然填满并滚动（header / 搜索框 / footer 固定，选项
    // ListView 吃掉剩余高度）。早先这里用 `(height * 0.24).clamp(56, 320)` 的内层
    // ConstrainedBox 把整个 body（搜索框 + 十几~三十个选项的 ListView）死压在屏高
    // 24% / 封顶 320px——与外层 0.96 彻底矛盾，结果无论屏多大选项区永远只有一点点高
    // （800 高的设备上仅 ~192px），用户嫌「小得可怜」。现在去掉那个封顶后，选项区在
    // 高窗口能占大半屏；小窗口（如 320×240）下 body 是 Flexible 会收缩，header+搜索框
    // +footer 在 DialogFrame 的 0.96×height 上限内，不溢出。
    //
    // 注意：不要在 sheet 上设比 0.96 更小的 maxHeightFactor——那会在小窗口把 sheet
    // 夹得连 header+footer 都装不下而溢出（实测 240 高 + 0.82 factor → 196.8px 不够，
    // RenderFlex overflowed 20px）。
    return FushiDialogFrame(
      maxWidth: 560,
      maxHeightFactor: 0.96,
      insetPadding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.card,
        vertical: tokens.spacing.gap,
      ),
      scrollable: false,
      child: FushiModalSheetFrame(
        title: widget.title,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          0,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!widget.insertOnly) ...<Widget>[
              AdaptiveSettingsTextField(
                controller: _controller,
                hintText: t.anki_field_not_mapped,
              ),
              SizedBox(height: tokens.spacing.gap),
            ],
            Flexible(
              // 选中勾对照**当前输入框值**而非打开时的旧快照（initialValue）：
              // 用户在输入框里改过映射后，勾要实时跟着走，不再指向已过时的旧值。
              // ValueListenableBuilder 只重建选项列表，键入不重建整个弹窗。
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (BuildContext context, TextEditingValue value, _) {
                  return ListView.builder(
                    shrinkWrap: true,
                    itemCount: widget.options.length,
                    itemBuilder: (_, i) {
                      final opt = widget.options[i];
                      if (opt == '-') {
                        return const FushiDividerControl(height: 1);
                      }
                      final bool isSelected =
                          !widget.insertOnly && value.text == opt;
                      // 当前映射行：M3E secondaryContainer 选中底 + 实心勾。
                      return FushiListItem(
                        title: Text(widget.labelFor(opt)),
                        titleMaxLines: 3,
                        subtitle: switch (ankiHandlebarNote(opt)) {
                          final String note => Text(note),
                          null => null,
                        },
                        selected: isSelected,
                        selectedShape: FushiListItemSelectedShape.pill,
                        trailing: isSelected
                            ? FushiIcon(FushiIcons.filled(FushiIcons.success))
                            : null,
                        onTap: () => Navigator.pop(context, opt),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: [
            // 统一走 slang t.*（MaterialLocalizations 跟系统 locale，与应用内
            // 语言切换脱节）。首按钮语义是「清空该字段映射」而非删除实体，
            // 用 dialog_clear。
            if (!widget.insertOnly)
              FushiDialogAction(
                onPressed: () => Navigator.pop(context, ''),
                label: t.dialog_clear,
              ),
            FushiDialogAction(
              onPressed: () => Navigator.pop(context),
              label: t.dialog_cancel,
            ),
            if (!widget.insertOnly)
              FushiDialogAction(
                kind: FushiDialogActionKind.primary,
                onPressed: () => Navigator.pop(context, _controller.text),
                label: t.dialog_ok,
              ),
          ],
        ),
      ),
    );
  }
}
