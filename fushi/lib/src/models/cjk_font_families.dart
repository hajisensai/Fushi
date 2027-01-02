/// 平台书写系统字体家族名的**唯一真值**：平台 × 书写系统 × 字形风格 → 家族名列表
/// （CJK 表 [cjkFontsFor] + 复杂文字表 [complexScriptFontsFor]）。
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
  CjkScript.japanese: <String>[
    'Noto Sans CJK JP',
    'Noto Sans JP',
    'Source Han Sans JP',
    'Source Han Sans',
    'IPAexGothic',
    'TakaoGothic',
    'VL Gothic',
  ],
  CjkScript.simplifiedChinese: <String>[
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Source Han Sans SC',
    'Source Han Sans CN',
    'WenQuanYi Micro Hei',
    'WenQuanYi Zen Hei',
  ],
  CjkScript.traditionalChinese: <String>[
    'Noto Sans CJK TC',
    'Noto Sans TC',
    'Source Han Sans TC',
    'Source Han Sans TW',
  ],
  CjkScript.korean: <String>[
    'Noto Sans CJK KR',
    'Noto Sans KR',
    'Source Han Sans K',
    'Source Han Sans KR',
    'Nanum Gothic',
    'NanumGothic',
  ],
};

// ── 正文（serif）─────────────────────────────────────────────────
//
// 这几张表是「替没选过字体的用户挑一款好看的」：按好看程度排，引擎 / 浏览器跳过没装的
// 名字，第一款已装的胜出。用户装了什么事先不知道，所以候选要列得多；收录规则：
//
// 1. **一款写全**。每个候选都必须自己覆盖该语言的常用字——否则缺的字逐个掉到下一款，
//    一行里两种字体混排。Klee One 只进日文表（JIS 第一、二水准 6355 字全有，但 GB2312
//    缺 2983 字）；中文用由它补全汉字而来的霞鹜文楷（GB2312 / Big5 常用字全有）。
// 2. 手写教科书体 → Noto 宋体 / 明朝体 → 系统自带字体。系统自带的按同一把尺子排位：
//    好看的在前（ヒラギノ明朝、宋体-简），点阵时代的（中易宋体、MS 明朝、細明體）在最后，
//    排在系统黑体之后——屏幕上它们的细横笔会断。
// 3. 常被只装单一粗体的家族（思源宋体的桌面版按字重拆文件）不进 Windows 表：CSS 取最近
//    字重，只装了 Heavy 的机器会整本书变粗体。Linux 发行版按整族打包，没有这个问题。
const Map<CjkScript, List<String>> _kWindowsSerif = <CjkScript, List<String>>{
  CjkScript.japanese: <String>[
    'Klee One',
    'Noto Serif CJK JP',
    'Noto Serif JP', // Windows 11 自带
    'Yu Mincho',
    'BIZ UDMincho',
    'UD Digi Kyokasho N',
    'MS Mincho',
  ],
  CjkScript.simplifiedChinese: <String>[
    'LXGW WenKai',
    'LXGW WenKai GB',
    'LXGW WenKai Screen',
    'Noto Serif CJK SC',
    'Noto Serif SC', // Windows 11 自带
    'STZhongsong', // 随 Office 安装
    'STSong',
    'Microsoft YaHei',
    'SimSun',
    'NSimSun',
  ],
  CjkScript.traditionalChinese: <String>[
    'LXGW WenKai TC',
    'Noto Serif CJK TC',
    'Noto Serif TC', // Windows 11 自带
    'Noto Serif HK',
    'Microsoft JhengHei',
    'PMingLiU',
    'MingLiU',
  ],
  CjkScript.korean: <String>[
    'Gowun Batang',
    'Noto Serif CJK KR',
    'Noto Serif KR', // Windows 11 自带
    'Nanum Myeongjo',
    'NanumMyeongjo',
    'Malgun Gothic',
    'Batang',
  ],
};

const Map<CjkScript, List<String>> _kAppleSerif = <CjkScript, List<String>>{
  CjkScript.japanese: <String>[
    'Klee One',
    'Klee', // macOS 自带
    'Hiragino Mincho ProN',
    'YuMincho',
  ],
  CjkScript.simplifiedChinese: <String>[
    'LXGW WenKai',
    'LXGW WenKai GB',
    'LXGW WenKai Screen',
    'Songti SC',
    'STSong',
  ],
  CjkScript.traditionalChinese: <String>[
    'LXGW WenKai TC',
    'Songti TC',
    'STSong',
  ],
  CjkScript.korean: <String>[
    'Gowun Batang',
    'Nanum Myeongjo',
    'NanumMyeongjo',
    'AppleMyungjo',
  ],
};

/// Android 的 WebView 不按名字匹配系统字体，这张表在那里只对用户装进字体库的同名字体
/// 有意义；正文由 generic `serif` + 内容语言落到系统的 Noto Serif CJK。
const Map<CjkScript, List<String>> _kNotoSerif = <CjkScript, List<String>>{
  CjkScript.japanese: <String>[
    'Klee One',
    'Noto Serif CJK JP',
    'Noto Serif JP',
    'Source Han Serif JP',
    'Source Han Serif',
    'IPAexMincho',
    'TakaoMincho',
  ],
  CjkScript.simplifiedChinese: <String>[
    'LXGW WenKai',
    'LXGW WenKai GB',
    'LXGW WenKai Screen',
    'Noto Serif CJK SC',
    'Noto Serif SC',
    'Source Han Serif SC',
    'Source Han Serif CN',
  ],
  CjkScript.traditionalChinese: <String>[
    'LXGW WenKai TC',
    'Noto Serif CJK TC',
    'Noto Serif TC',
    'Source Han Serif TC',
    'Source Han Serif TW',
  ],
  CjkScript.korean: <String>[
    'Gowun Batang',
    'Noto Serif CJK KR',
    'Noto Serif KR',
    'Source Han Serif K',
    'Source Han Serif KR',
    'Nanum Myeongjo',
    'NanumMyeongjo',
  ],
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

// ── 其它复杂文字（天城文 / 阿拉伯文 / 希伯来文 / 泰文）──────────────
// 与 CJK 表同源、但不并入 [CjkScript]：它们不参与汉字繁简统一回退，也不该改变仅面向
// CJK 的调用方（如界面链 / 竖排标点判定）。

/// 拉丁字体画不了、需要专门字体的非 CJK 文字。
enum ComplexScript { devanagari, arabic, hebrew, thai }

typedef _ComplexFonts = Map<ComplexScript, List<String>>;

const _ComplexFonts _kWindowsComplexSans = <ComplexScript, List<String>>{
  ComplexScript.devanagari: <String>[
    'Noto Sans Devanagari',
    'Nirmala UI',
    'Kokila',
    'Aparajita',
  ],
  ComplexScript.arabic: <String>['Noto Sans Arabic', 'Segoe UI', 'Tahoma'],
  ComplexScript.hebrew: <String>['Noto Sans Hebrew', 'Segoe UI', 'Arial'],
  ComplexScript.thai: <String>['Noto Sans Thai', 'Leelawadee UI', 'Tahoma'],
};

const _ComplexFonts _kWindowsComplexSerif = <ComplexScript, List<String>>{
  ComplexScript.devanagari: <String>[
    'Noto Serif Devanagari',
    'Kokila',
    'Aparajita',
    'Nirmala UI',
  ],
  ComplexScript.arabic: <String>[
    'Noto Naskh Arabic',
    'Amiri',
    'Sakkal Majalla',
    'Times New Roman',
  ],
  ComplexScript.hebrew: <String>[
    'Noto Serif Hebrew',
    'Frank Ruhl Libre',
    'David',
    'Times New Roman',
  ],
  ComplexScript.thai: <String>['Noto Serif Thai', 'Sarabun', 'Leelawadee UI'],
};

const _ComplexFonts _kAppleComplexSans = <ComplexScript, List<String>>{
  ComplexScript.devanagari: <String>[
    'Kohinoor Devanagari',
    'Devanagari Sangam MN',
    'Devanagari MT',
  ],
  ComplexScript.arabic: <String>['Noto Sans Arabic', 'Geeza Pro'],
  ComplexScript.hebrew: <String>['Noto Sans Hebrew', 'Arial Hebrew'],
  ComplexScript.thai: <String>['Noto Sans Thai', 'Sukhumvit Set', 'Thonburi'],
};

const _ComplexFonts _kAppleComplexSerif = <ComplexScript, List<String>>{
  ComplexScript.devanagari: <String>[
    'Noto Serif Devanagari',
    'Devanagari MT',
    'Kohinoor Devanagari',
    'Devanagari Sangam MN',
  ],
  ComplexScript.arabic: <String>['Noto Naskh Arabic', 'Amiri', 'Geeza Pro'],
  ComplexScript.hebrew: <String>[
    'Noto Serif Hebrew',
    'Frank Ruhl Libre',
    'New Peninim MT',
    'Arial Hebrew',
  ],
  ComplexScript.thai: <String>['Noto Serif Thai', 'Sarabun', 'Thonburi'],
};

const _ComplexFonts _kNotoComplexSans = <ComplexScript, List<String>>{
  ComplexScript.devanagari: <String>[
    'Noto Sans Devanagari',
    'Noto Serif Devanagari',
  ],
  ComplexScript.arabic: <String>['Noto Sans Arabic', 'Noto Naskh Arabic'],
  ComplexScript.hebrew: <String>['Noto Sans Hebrew', 'Noto Serif Hebrew'],
  ComplexScript.thai: <String>['Noto Sans Thai', 'Noto Serif Thai'],
};

const _ComplexFonts _kNotoComplexSerif = <ComplexScript, List<String>>{
  ComplexScript.devanagari: <String>[
    'Noto Serif Devanagari',
    'Noto Sans Devanagari',
  ],
  ComplexScript.arabic: <String>[
    'Noto Naskh Arabic',
    'Amiri',
    'Noto Sans Arabic',
  ],
  ComplexScript.hebrew: <String>[
    'Noto Serif Hebrew',
    'Frank Ruhl Libre',
    'Noto Sans Hebrew',
  ],
  ComplexScript.thai: <String>['Noto Serif Thai', 'Sarabun', 'Noto Sans Thai'],
};

/// 平台 + 字形风格 → 该复杂文字的系统字体家族名链（排位规则同正文表）。
List<String> complexScriptFontsFor(
  ComplexScript script,
  TargetPlatform platform,
  CjkFontStyle style,
) {
  final bool serif = style == CjkFontStyle.serif;
  final _ComplexFonts fonts = switch (platform) {
    TargetPlatform.windows =>
      serif ? _kWindowsComplexSerif : _kWindowsComplexSans,
    TargetPlatform.macOS ||
    TargetPlatform.iOS => serif ? _kAppleComplexSerif : _kAppleComplexSans,
    TargetPlatform.android ||
    TargetPlatform.linux ||
    TargetPlatform.fuchsia => serif ? _kNotoComplexSerif : _kNotoComplexSans,
  };
  return fonts[script]!;
}

final RegExp _kBcp47ScriptSubtag = RegExp(r'^[a-z]{4}$');

/// BCP-47 语言标签 → 复杂文字；拉丁 / 西里尔 / CJK / 无法识别返回 null。
///
/// 显式文字子标签优先（`sa-Deva` 是天城文，`hi-Latn` 不是）；单字母扩展 / 私有子标签
/// （如 `-x-` / `-u-`）之后的段不按文字子标签解析。
ComplexScript? complexScriptForLanguageTag(String? tag) {
  if (tag == null) return null;
  final List<String> parts = tag
      .trim()
      .toLowerCase()
      .replaceAll('_', '-')
      .split('-');
  for (final String subtag in parts.skip(1)) {
    if (subtag.length == 1) break;
    if (_kBcp47ScriptSubtag.hasMatch(subtag)) {
      return switch (subtag) {
        'deva' => ComplexScript.devanagari,
        'arab' || 'aran' => ComplexScript.arabic,
        'hebr' => ComplexScript.hebrew,
        'thai' => ComplexScript.thai,
        _ => null,
      };
    }
  }
  return switch (parts.first) {
    'hi' || 'hin' => ComplexScript.devanagari,
    'ar' ||
    'ara' ||
    'fa' ||
    'fas' ||
    'per' ||
    'ur' ||
    'urd' => ComplexScript.arabic,
    'he' || 'heb' || 'iw' || 'yi' => ComplexScript.hebrew,
    'th' || 'tha' => ComplexScript.thai,
    _ => null,
  };
}
