/// 「这份内容是什么语言」的选择器——词典与书共用同一份。
///
/// 内容语言决定用哪条字体链渲染（见 `content_font_chain.dart`）。多数内容自带
/// 声明（EPUB OPF 的 `dc:language`、yomitan `index.json` 的 sourceLanguage），
/// 但旧包 / 本地导入包 / 自制 EPUB 常常不带，这时只有用户知道答案——没有这个入口
/// 就只能靠字符检测猜，而中日共用汉字，纯汉字文本任何检测都是赌。
///
/// 词典和书是两套持久化（`Dictionary.languageOverride` / `EpubBooks.language`），
/// 但「选哪个语言」这件事完全一样，所以 UI 只有这一份。
library;

import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_localisations.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';

/// 可选的内容语言。`null` = 自动（用内容自己声明的语言）。
///
/// 语言名用**各语言的自称**而不是按界面语言翻译：用户要认的是「这本是哪国语言
/// 的」，自称在任何界面语言下都认得，也免掉 17 份翻译。BCP-47 标签一并显示，
/// 让手动指定的结果可验证。
const List<({String? tag, String label})> kContentLanguageOptions =
    <({String? tag, String label})>[
      (tag: 'ja', label: '日本語 (ja)'),
      (tag: 'zh-Hans', label: '简体中文 (zh-Hans)'),
      (tag: 'zh-Hant', label: '繁體中文 (zh-Hant)'),
      (tag: 'ko', label: '한국어 (ko)'),
      (tag: 'en', label: 'English (en)'),
      (tag: 'hi', label: 'हिन्दी (hi)'),
    ];

/// BCP-47 标签 -> 显示名：「语言自称 (完整标签)」。
///
/// 选择器里的候选原样返回它们的标签；其它标签（host 报的 `ko-KR`、用户手动写的
/// `fr` 等）按主语言子标签查自称表——App 界面语言表（[FushiLocalisations.localeNames]）
/// 加上它没有单列的主语言（`en` / `zh` / `pt` 在那张表里只以带地区的形式出现）——
/// 再接上完整标签，如 `한국어 (ko-KR)`。`zh` 带文字子标签时用简体 / 繁體的自称。
/// 主语言不认识的标签原样返回（用户可能手动写了别的语言）。
String contentLanguageLabelOf(String tag) {
  for (final ({String? tag, String label}) option in kContentLanguageOptions) {
    if (option.tag == tag) return option.label;
  }
  final List<String> parts = tag
      .split(RegExp('[-_]'))
      .where((String part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) return tag;
  final String base = parts.first.toLowerCase();
  final String? native = base == 'zh'
      ? _chineseNativeName(parts.skip(1))
      : (_kBaseLanguageNativeNames[base] ??
            FushiLocalisations.localeNames[base]);
  return native == null ? tag : '$native ($tag)';
}

/// [FushiLocalisations.localeNames] 未以裸主语言形式列出的常用语言的自称。
const Map<String, String> _kBaseLanguageNativeNames = <String, String>{
  'en': 'English',
  'pt': 'Português',
  'hi': 'हिन्दी',
  'mr': 'मराठी',
  'ne': 'नेपाली',
  'sa': 'संस्कृतम्',
};

/// `zh-*` 的自称：带 `Hans` / `Hant` 文字子标签时用简体 / 繁體，否则「中文」
/// （地区不等于文字：`zh-SG` 用简体、`zh-HK` 多用繁体，但不替用户猜）。
String _chineseNativeName(Iterable<String> subtags) {
  for (final String subtag in subtags) {
    switch (subtag.toLowerCase()) {
      case 'hans':
        return '简体中文';
      case 'hant':
        return '繁體中文';
    }
  }
  return '中文';
}

/// 弹出内容语言选择框。
///
/// - [current]：当前的**手动指定**值，null = 跟随自动。
/// - [autoDetected]：内容自己声明的语言，显示在「自动」项下面。空串 = 这份内容
///   没有声明（用户由此知道「自动」在这里等于没有信息，需要手动指定）。
/// - [onSelected]：选中回调，参数 null 表示恢复自动。
Future<void> showContentLanguagePicker({
  required BuildContext context,
  required String title,
  required String description,
  required String? current,
  required String autoDetected,
  required ValueChanged<String?> onSelected,

  /// 「跟随自动」那一项的文案。资源级设置里它是「自动」（= 用内容自己声明的
  /// 语言）；全局设置里没有可自动的东西，那一项的语义是「未设置」。
  String? autoLabel,
}) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final List<({String? tag, String label})> options =
      <({String? tag, String label})>[
        (tag: null, label: autoLabel ?? t.dict_language_auto),
        ...kContentLanguageOptions,
      ];

  return showAppDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) => FushiDialogFrame(
      maxWidth: 440,
      maxHeightFactor: 0.78,
      child: FushiModalSheetFrame(
        // 标题与说明交给框架头部：两套设计系统各按对话框规范排（MD3 图标居中
        // 在标题上方，Apple 标题靠左、不画图标）。
        title: title,
        subtitle: description,
        leadingIcon: Icons.translate,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final ({String? tag, String label}) option in options)
              FushiListItem(
                title: Text(option.label),
                // 「自动」项显示内容自己声明了什么，让用户看得见自动值到底对不对；
                // 空白就说明这份内容没声明，只能手动指定。
                subtitle: option.tag == null && autoDetected.isNotEmpty
                    ? Text(autoDetected)
                    : null,
                selected: current == option.tag,
                trailing: current == option.tag
                    ? const FushiIcon(FushiIcons.check)
                    : null,
                onTap: () {
                  onSelected(option.tag);
                  Navigator.pop(dialogContext);
                },
              ),
          ],
        ),
        footer: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            adaptiveDialogAction(
              context: dialogContext,
              child: Text(t.dialog_cancel),
              onPressed: () => Navigator.pop(dialogContext),
            ),
          ],
        ),
      ),
    ),
  );
}
