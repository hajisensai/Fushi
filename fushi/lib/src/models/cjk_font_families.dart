/// 平台书写系统字体家族名的**唯一真值**：平台 × 书写系统 × 字形风格 → 家族名列表
/// （CJK 表 [cjkFontsFor] + 天城文表 [devanagariFontsFor]）。
///
/// 这里只有数据，没有策略。两条链共用它：
///
/// - [appUiFontChain]（`app_ui_font_chain.dart`）：**界面**文字，按显示语言
///   （`AppModel.appLocale`）建链，产出 Flutter `TextStyle` 用的家族名列表。
/// - [contentFontFamilies]（`content_font_chain.dart`）：**内容**文字，按内容
///   自身的语言建链，产出 WebView 用的 CSS `font-family` 值。
///
/// 拆出来的原因很直白：同一张表被抄成两份，就等于埋了一颗「改了一处忘了另一处」的雷。
/// 界面链和内容链的**策略**必须分开（前者跟显示语言，后者跟内容语言），但它们对
/// 「Windows 上的日文黑体叫什么」这个问题的答案必须永远一致。
///
/// 家族名按「该平台上的实际安装名」写。引擎/浏览器解析时会自动跳过当前平台不存在
/// 的名字，因此多写一两个同族别名是安全的，只影响解析时的字符串比较成本。
library;

import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart' show TargetPlatform;

/// CJK 书写系统。繁简分开：Han 统一码位下二者字形差异对读者可见（门/門、发/發），
/// 共用一条链等于放弃字形正确性。
enum CjkScript { japanese, simplifiedChinese, traditionalChinese, korean }

/// 字形风格。CJK 的黑体/明朝体差异远大于拉丁的 sans/serif——阅读器正文默认明朝体
/// （日文书的排版惯例），查词弹窗和界面用黑体。
enum CjkFontStyle { sansSerif, serif }

/// 字体用途：界面控件 vs 正文/内容。
///
/// Windows 上 `* UI` 变体专为窄界面控件设计：
/// - `Yu Gothic UI` 把假名压窄为比例字形而汉字仍为全宽，排整段日语内容时假名明显
///   窄于汉字；
/// - `Microsoft YaHei UI` / `Microsoft JhengHei UI` 把中文弯引号 `‘’“”` 压窄为
///   0.23em / 0.38em 的西文比例引号，并压低了行盒高度。
/// 因此界面链保留 `* UI`，内容链在 Windows 无衬线上统一首选正文版。
enum CjkFontRole { ui, content }

/// Windows 日语无衬线内容字体的 CSS `@font-face` 别名。
///
/// Windows 上正文版 `Yu Gothic` 假名严格 1em 全宽，但 `Regular (400)` 笔画极细，
/// `Medium (500)` 才与 `Yu Gothic UI Regular`（两者同打包在 `YuGothM.ttc`）及
/// macOS `Hiragino Sans` / Android `Noto Sans JP` 的正文粗细一致。WebView 侧
/// 用此别名把 `400` 映射到本地 `Yu Gothic Medium`、`700` 映射到本地
/// `Yu Gothic Bold`，不改全局 `font-weight`、也不劫持用户自选的 `Yu Gothic`。
const String kWindowsJaContentFontAlias = 'Yu Gothic Content';

/// [kWindowsJaContentFontAlias] 的 `@font-face` 声明（仅 Windows WebView 需要）。
///
/// Full Name 与 PostScript Name 均对应 Windows 预装 `YuGothM.ttc` / `YuGothB.ttc`
/// 的 OpenType `name` 表（NameID 4 / 6）。
const String kWindowsJaContentFontFaceCss =
    '@font-face {\n'
    '  font-family: "$kWindowsJaContentFontAlias";\n'
    '  src: local("Yu Gothic Medium"), local("YuGothic-Medium");\n'
    '  font-weight: 400;\n'
    '}\n'
    '@font-face {\n'
    '  font-family: "$kWindowsJaContentFontAlias";\n'
    '  src: local("Yu Gothic Bold"), local("YuGothic-Bold");\n'
    '  font-weight: 700;\n'
    '}';

/// Windows 日语无衬线链中排在 `Yu Gothic` 之前的 Noto Sans 候选族名。
///
/// 本机字体清单未知时，原生自绘表面据此判断 `Yu Gothic` 之前是否只剩 Noto
/// （见 `contentUsesThinYuGothic`）。
const List<String> kWindowsJaNotoSansFamilies = <String>[
  'Noto Sans CJK JP',
  'Noto Sans JP',
];

/// 判断系统字体族名 [family] 是否命中 [kWindowsJaNotoSansFamilies]（大小写不敏感）。
bool isWindowsJaNotoSansFamily(String family) {
  final String normalized = family.trim().toLowerCase();
  return kWindowsJaNotoSansFamilies.any(
    (String candidate) => candidate.toLowerCase() == normalized,
  );
}

// ── 黑体（sans-serif）──────────────────────────────────────────────

const Map<CjkScript, List<String>> _kWindowsUiSans = <CjkScript, List<String>>{
  CjkScript.japanese: <String>[
    'Noto Sans CJK JP',
    'Noto Sans JP',
    'Yu Gothic UI',
    'Yu Gothic',
    'Meiryo',
    'MS Gothic',
  ],
  CjkScript.simplifiedChinese: <String>[
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
  ],
  CjkScript.traditionalChinese: <String>[
    'Noto Sans CJK TC',
    'Noto Sans TC',
    'Microsoft JhengHei UI',
    'Microsoft JhengHei',
  ],
  CjkScript.korean: <String>[
    'Noto Sans CJK KR',
    'Noto Sans KR',
    'Malgun Gothic',
  ],
};

const Map<CjkScript, List<String>> _kWindowsContentSans =
    <CjkScript, List<String>>{
      CjkScript.japanese: <String>[
        'Noto Sans CJK JP',
        'Noto Sans JP',
        'Yu Gothic',
        'Meiryo',
        'MS Gothic',
        'Yu Gothic UI',
      ],
      CjkScript.simplifiedChinese: <String>[
        'Noto Sans CJK SC',
        'Noto Sans SC',
        'Microsoft YaHei',
        'Microsoft YaHei UI',
      ],
      CjkScript.traditionalChinese: <String>[
        'Noto Sans CJK TC',
        'Noto Sans TC',
        'Microsoft JhengHei',
        'Microsoft JhengHei UI',
      ],
      CjkScript.korean: <String>[
        'Noto Sans CJK KR',
        'Noto Sans KR',
        'Malgun Gothic',
      ],
    };

const Map<CjkScript, List<String>> _kAppleSans = <CjkScript, List<String>>{
  CjkScript.japanese: <String>['Hiragino Sans', 'Hiragino Kaku Gothic ProN'],
  CjkScript.simplifiedChinese: <String>['PingFang SC', 'Heiti SC'],
  CjkScript.traditionalChinese: <String>['PingFang TC', 'Heiti TC'],
  CjkScript.korean: <String>['Apple SD Gothic Neo'],
};

/// Android / Linux / Fuchsia：Noto CJK 是这些平台的事实标准。
const Map<CjkScript, List<String>> _kNotoSans = <CjkScript, List<String>>{
  CjkScript.japanese: <String>['Noto Sans CJK JP', 'Noto Sans JP'],
  CjkScript.simplifiedChinese: <String>[
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Source Han Sans SC',
  ],
  CjkScript.traditionalChinese: <String>['Noto Sans CJK TC', 'Noto Sans TC'],
  CjkScript.korean: <String>['Noto Sans CJK KR', 'Noto Sans KR'],
};

// ── 明朝体 / 宋体（serif）──────────────────────────────────────────

const Map<CjkScript, List<String>> _kWindowsSerif = <CjkScript, List<String>>{
  CjkScript.japanese: <String>['Yu Mincho', 'MS Mincho'],
  CjkScript.simplifiedChinese: <String>['SimSun', 'NSimSun'],
  CjkScript.traditionalChinese: <String>['PMingLiU', 'MingLiU'],
  CjkScript.korean: <String>['Batang'],
};

const Map<CjkScript, List<String>> _kAppleSerif = <CjkScript, List<String>>{
  CjkScript.japanese: <String>['Hiragino Mincho ProN', 'YuMincho'],
  CjkScript.simplifiedChinese: <String>['Songti SC', 'STSong'],
  CjkScript.traditionalChinese: <String>['Songti TC', 'STSong'],
  CjkScript.korean: <String>['AppleMyungjo'],
};

const Map<CjkScript, List<String>> _kNotoSerif = <CjkScript, List<String>>{
  CjkScript.japanese: <String>['Noto Serif CJK JP', 'Noto Serif JP'],
  CjkScript.simplifiedChinese: <String>['Noto Serif CJK SC', 'Noto Serif SC'],
  CjkScript.traditionalChinese: <String>['Noto Serif CJK TC', 'Noto Serif TC'],
  CjkScript.korean: <String>['Noto Serif CJK KR', 'Noto Serif KR'],
};

/// [family] 是否是 Windows 无衬线表里的受控系统族（大小写不敏感）。
bool isWindowsCjkSansFamily(String family) {
  final String normalized = family.trim().toLowerCase();
  return <Map<CjkScript, List<String>>>[_kWindowsUiSans, _kWindowsContentSans]
      .expand((Map<CjkScript, List<String>> fonts) => fonts.values)
      .expand((List<String> families) => families)
      .any((String candidate) => candidate.toLowerCase() == normalized);
}

/// 平台 + 字形风格 + 用途 → 该平台每个书写系统的家族名。
Map<CjkScript, List<String>> cjkFontsFor(
  TargetPlatform platform,
  CjkFontStyle style, {
  CjkFontRole role = CjkFontRole.ui,
}) {
  switch (platform) {
    case TargetPlatform.windows:
      if (style == CjkFontStyle.serif) return _kWindowsSerif;
      return role == CjkFontRole.content
          ? _kWindowsContentSans
          : _kWindowsUiSans;
    case TargetPlatform.macOS:
    case TargetPlatform.iOS:
      return style == CjkFontStyle.serif ? _kAppleSerif : _kAppleSans;
    case TargetPlatform.android:
    case TargetPlatform.linux:
    case TargetPlatform.fuchsia:
      return style == CjkFontStyle.serif ? _kNotoSerif : _kNotoSans;
  }
}

/// BCP-47 语言标签 → CJK 书写系统；非 CJK（或无法识别）返回 null。
///
/// 接受 `ja`、`ja-JP`、`zh`、`zh-Hant`、`zh-TW`、`cmn`、`yue`、`ko` 等形态——
/// 这些值来自**内容**（EPUB `dc:language`、词典 `index.json`、字幕轨），
/// 上游写法五花八门，不能假设规范化过。
CjkScript? cjkScriptForLanguageTag(String? tag) {
  if (tag == null) return null;
  final String normalized = tag.trim().toLowerCase().replaceAll('_', '-');
  if (normalized.isEmpty) return null;

  final List<String> parts = normalized.split('-');
  final String base = parts.first;

  switch (base) {
    case 'ja':
    case 'jpn':
      return CjkScript.japanese;
    case 'ko':
    case 'kor':
      return CjkScript.korean;
    case 'zh':
    case 'zho':
    case 'cmn':
    case 'yue':
      // 粤语（yue）书面语以繁体为主，但 `yue-Hans` 等显式写法要尊重，所以仍走
      // 下面的通用繁简判定，只是默认值不同。
      return _declaredChineseScript(parts.skip(1)) ??
          (base == 'yue'
              ? CjkScript.traditionalChinese
              : CjkScript.simplifiedChinese);
    default:
      return null;
  }
}

/// 标签**写明**的繁简；不是中文、或只写了语言没写繁简（`zh` / `zho` / `cmn`）时返回 null。
///
/// [cjkScriptForLanguageTag] 对后者给默认值（简体），选字体够用；但繁体电子书很多只标
/// `zh`，繁简不同、画出来的东西就不同的地方要用本函数把「没写明」单独处理。
CjkScript? declaredChineseScriptForLanguageTag(String? tag) {
  switch (cjkScriptForLanguageTag(tag)) {
    case CjkScript.traditionalChinese:
    case CjkScript.simplifiedChinese:
      return _declaredChineseScript(
        tag!.trim().toLowerCase().replaceAll('_', '-').split('-').skip(1),
      );
    case CjkScript.japanese:
    case CjkScript.korean:
    case null:
      return null;
  }
}

/// [Locale] 版本：显示语言用。与 [cjkScriptForLanguageTag] 共用同一套繁简判据。
CjkScript? cjkScriptForLocale(Locale locale) {
  final String? script = locale.scriptCode;
  final String? country = locale.countryCode;
  final StringBuffer tag = StringBuffer(locale.languageCode);
  if (script != null && script.isNotEmpty) tag.write('-$script');
  if (country != null && country.isNotEmpty) tag.write('-$country');
  return cjkScriptForLanguageTag(tag.toString());
}

/// 繁简判定：显式 script 子标签优先（`Hant` / `Hans`），否则按地区推断；都没有返回 null。
/// 本 app 出货的 `zh-HK` 走繁体、`zh-CN` 走简体。
CjkScript? _declaredChineseScript(Iterable<String> subtags) {
  for (final String subtag in subtags) {
    switch (subtag) {
      case 'hant':
        return CjkScript.traditionalChinese;
      case 'hans':
        return CjkScript.simplifiedChinese;
      case 'tw':
      case 'hk':
      case 'mo':
        return CjkScript.traditionalChinese;
      case 'cn':
      case 'sg':
        return CjkScript.simplifiedChinese;
    }
  }
  return null;
}

// ── 天城文（Devanagari / Hindi）─────────────────────────────────────
// 与 CJK 表同源、但不并入 [CjkScript]：天城文不是 CJK 书写系统，不参与
// 汉字繁简统一回退，也不该改变仅面向 CJK 的调用方（如界面链 / 竖排标点判定）。

const List<String> _kWindowsDevanagariSans = <String>[
  'Nirmala UI',
  'Kokila',
  'Aparajita',
];

const List<String> _kWindowsDevanagariSerif = <String>[
  'Kokila',
  'Aparajita',
  'Nirmala UI',
];

const List<String> _kAppleDevanagariSans = <String>[
  'Kohinoor Devanagari',
  'Devanagari Sangam MN',
  'Devanagari MT',
];

const List<String> _kAppleDevanagariSerif = <String>[
  'Devanagari MT',
  'Kohinoor Devanagari',
  'Devanagari Sangam MN',
];

const List<String> _kNotoDevanagariSans = <String>[
  'Noto Sans Devanagari',
  'Noto Serif Devanagari',
];

const List<String> _kNotoDevanagariSerif = <String>[
  'Noto Serif Devanagari',
  'Noto Sans Devanagari',
];

/// 平台 + 字形风格 → 天城文（印地语）系统字体家族名链。
List<String> devanagariFontsFor(TargetPlatform platform, CjkFontStyle style) {
  switch (platform) {
    case TargetPlatform.windows:
      return style == CjkFontStyle.serif
          ? _kWindowsDevanagariSerif
          : _kWindowsDevanagariSans;
    case TargetPlatform.macOS:
    case TargetPlatform.iOS:
      return style == CjkFontStyle.serif
          ? _kAppleDevanagariSerif
          : _kAppleDevanagariSans;
    case TargetPlatform.android:
    case TargetPlatform.linux:
    case TargetPlatform.fuchsia:
      return style == CjkFontStyle.serif
          ? _kNotoDevanagariSerif
          : _kNotoDevanagariSans;
  }
}

final RegExp _kBcp47ScriptSubtag = RegExp(r'^[a-z]{4}$');

/// BCP-47 语言标签是否使用天城文（印地语 `hi` / `hin`，或显式 `Deva` 文字子标签，
/// 如 `hi-IN` / `hi-Deva` / `sa-Deva`）。显式指定非天城文文字子标签（如 `hi-Latn`）
/// 返回 false；单字母扩展/私有子标签（如 `-x-` / `-u-`）之后的段不按文字子标签解析。
bool isDevanagariLanguageTag(String? tag) {
  if (tag == null) return false;
  final String normalized = tag.trim().toLowerCase().replaceAll('_', '-');
  if (normalized.isEmpty) return false;

  final List<String> parts = normalized.split('-');
  final String base = parts.first;
  for (final String subtag in parts.skip(1)) {
    if (subtag.length == 1) break;
    if (subtag == 'deva') return true;
    if (subtag.length == 4 && _kBcp47ScriptSubtag.hasMatch(subtag)) {
      return false;
    }
  }
  return base == 'hi' || base == 'hin';
}
