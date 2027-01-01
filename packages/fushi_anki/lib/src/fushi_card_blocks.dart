/// 「Fushi 卡片」背面的区块 → 字段映射：原生渲染（Fushi 复习页）与导出 HTML 模板
/// （templates/fushi_card/back.html）共用的**单一真相源**。
///
/// 顺序就是背面自上而下的显示顺序（窄屏单栏）；`definitionArea` 为 true 的区块是释义区，
/// Fushi 复习页里由 WebView 渲染（词典 HTML 原样），其余区块原生渲染。测试保证模板里各字段
/// 的首次出现顺序与这里一致，两条渲染路径不会显示不同的字段集合 / 顺序。
library;

import 'dart:convert';

import 'package:fushi_core/sha256_digest.dart';
import 'package:crypto/crypto.dart';
import 'package:fushi_core/fushi_core.dart' show InvariantError;

import 'card_type.dart';
import 'fushi_card_template_data.dart';
import 'fushi_card_template_history.dart';
import 'fushi_field_role.dart';

/// 背面的一个区块。区块用到的字段按角色登记（[FushiFieldRole]），字段名由角色派生——
/// 不手写字段名字符串。
enum FushiCardBlock {
  /// 词条（带振假名）。
  term(<FushiFieldRole>[FushiFieldRole.termFurigana, FushiFieldRole.term]),

  /// 读音 + 音调 + 单词音频 + 词频序位（标题区第二行）。
  reading(<FushiFieldRole>[
    FushiFieldRole.termReading,
    FushiFieldRole.ipa,
    FushiFieldRole.pitchPosition,
    FushiFieldRole.termAudio,
    FushiFieldRole.frequencyRank,
  ]),

  /// 图片。
  picture(<FushiFieldRole>[FushiFieldRole.media]),

  /// 例句 + 例句翻译 + 例句音频。
  sentence(<FushiFieldRole>[
    FushiFieldRole.sentence,
    FushiFieldRole.sentenceTranslation,
    FushiFieldRole.sentenceAudio,
  ]),

  /// 释义区：选中文本、释义图片、主释义、全部释义。
  definitions(<FushiFieldRole>[
    FushiFieldRole.lookupSelection,
    FushiFieldRole.definitionMedia,
    FushiFieldRole.mainDefinition,
    FushiFieldRole.glossary,
  ], definitionArea: true),

  /// 词频列表。
  frequency(<FushiFieldRole>[FushiFieldRole.frequency]),

  /// 来源。
  source(<FushiFieldRole>[FushiFieldRole.source]);

  const FushiCardBlock(this.roles, {this.definitionArea = false});

  /// 区块用到的字段角色（显示顺序）。
  final List<FushiFieldRole> roles;

  /// 区块用到的 Fushi 卡片字段名（显示顺序）。
  List<String> get fields => _fushiCardNames(roles);

  /// 是否属于释义区（Fushi 复习页里用 WebView 渲染）。
  final bool definitionArea;
}

List<String> _fushiCardNames(Iterable<FushiFieldRole> roles) =>
    List<String>.unmodifiable(<String>[
      for (final FushiFieldRole r in roles) r.fushiCardName,
    ]);

/// 背面的区块（显示顺序）。
const List<FushiCardBlock> kFushiCardBackBlocks = FushiCardBlock.values;

/// 释义区字段（WebView 渲染）。
final List<String> kFushiCardDefinitionFields = <String>[
  for (final FushiCardBlock b in kFushiCardBackBlocks)
    if (b.definitionArea) ...b.fields,
];

/// 只控制卡型、不直接显示的字段（正面用）：全部开关类角色（[FushiFieldKind.flag]）。
final List<String> kFushiCardSwitchFields = _fushiCardNames(
  FushiFieldRole.values.where(
    (FushiFieldRole r) => r.kind == FushiFieldKind.flag,
  ),
);

/// 只辅助其它区块、不单独成块的字段（音调分类给音调着色；提示只在正面）。
final List<String> kFushiCardAuxFields = _fushiCardNames(<FushiFieldRole>[
  FushiFieldRole.pitchCategories,
  FushiFieldRole.hint,
]);

/// 为与 Lapis 同名同序留在笔记类型里、但卡面不读的字段（例句注音句由所有者 2026-10-28
/// 拍板删除：例句只显示 `Sentence` 自带的注音）。
final List<String> kFushiCardUnusedFields = _fushiCardNames(<FushiFieldRole>[
  FushiFieldRole.sentenceFurigana,
]);

/// 释义区单独渲染用的背面子模板：取自背面模板（[kFushiCardBackTemplate]）的释义区与脚本，
/// 根节点多一个 `fc-defs-only` 类（样式表据此取消双栏网格）。Fushi 复习页的混合渲染里，
/// 词条 / 读音 / 例句 / 词频 / 来源由原生绘制，只有这一段进 WebView；导出给 Anki 的模板不变。
final String kFushiCardDefinitionsTemplate = fushiCardDefinitionsTemplateFor(
  FushiCardBlockItem(FushiCardBlock.definitions),
);

// ---------------------------------------------------------------- 区块布局
//
// 「区块布局」：Fushi 卡片正面 / 背面由一串区块组成，用户可以调顺序、增删、改内置区块的
// 选项，也可以加自己的「字段区块」「HTML 区块」。**模板本身就是唯一的数据来源**：每个区块
// 在模板里是一个带 `data-fc-block` 标记的元素（连同紧包着它的 `{{#字段}}…{{/字段}}`），选项
// 写成 `data-fc-opt-<名字>` 属性；不另存一份布局数据。原生卡面按 [fushiCardLayoutOf] 从模板
// 读出区块来画，Anki 照常渲染同一份 HTML。
//
// 识别规则：去掉全部区块后的「骨架」必须与默认模板的骨架一致（缩进、注释不算）；每个区块按
// 它的标记与选项重新生成一遍，与模板里那段一致就是结构化区块（原生直接画），不一致（在源码
// 里随手改了区块内部）就当成 HTML 区块，交给原生 HTML 渲染器。

/// 卡片的哪一面。
enum FushiCardSide { front, back }

/// 正面的内置区块（显示顺序）。
enum FushiCardFrontBlock {
  /// 词频序位角标（外观里开了「正面显示词频」才显示）。
  frequency,

  /// 卡型决定的题面：单词 / 例句 / 单词 + 例句 / 点击 / 听力 / 挖空。默认跟随笔记的卡型开关；
  /// 选项 [kFushiOptCard] 可把这个模板的题面固定成某一种卡型（「添加卡片模板 › 挖空」）。
  prompt,

  /// 提示。
  hint,
}

/// 内置区块选项的类型。
enum FushiCardOptionKind {
  /// 开关：`'1'` 开、`'0'` 关。
  toggle,

  /// 文字（空 = 用默认）。
  text,

  /// 从固定清单里选一个（[FushiCardBlockOption.choices]；空 = 用默认）。清单外的值按默认处理。
  choice,
}

/// 内置区块的一个选项。
class FushiCardBlockOption {
  const FushiCardBlockOption(
    this.name,
    this.kind, {
    this.defaultValue = '',
    this.choices = const <String>[],
  });

  /// 选项名（模板属性 `data-fc-opt-<name>`）。
  final String name;
  final FushiCardOptionKind kind;

  /// [FushiCardOptionKind.choice] 的可选值（不含默认的空值）。
  final List<String> choices;

  /// 默认值：等于默认值的选项不写进模板。
  final String defaultValue;
}

FushiCardBlockOption _toggle(String name, {bool on = true}) =>
    FushiCardBlockOption(
      name,
      FushiCardOptionKind.toggle,
      defaultValue: on ? '1' : '0',
    );

/// 读音行：音调图、单词发音键、词频角标。
const String kFushiOptPitch = 'pitch';
const String kFushiOptAudio = 'audio';
const String kFushiOptFreq = 'freq';

/// 例句：翻译。
const String kFushiOptTranslation = 'translation';

/// 释义：默认展开全部释义。
const String kFushiOptExpand = 'expand';

/// 词频 / 来源：标签文字。
const String kFushiOptLabel = 'label';

/// 词条：旁边画汉字笔顺格（KanjiVG，拍板台 MrB2IVwbj_）。默认关。写进模板，所以导出到
/// Anki 同样生效（Anki 里没有宿主的外观开关）；app 里与外观「汉字笔顺」任一开着就画。
const String kFushiOptStrokes = 'strokes';

/// 题面：固定卡型（[CardType.wire]；空 = 跟随笔记的卡型开关）。固定后模板里的题面区块只剩那种
/// 卡型的一段（不带 `{{#Is*Card}}` 条件），所以导出到 Anki 同样按固定卡型出题；原生卡面按
/// [FushiCardBlockItem.fixedCardType] 覆盖笔记卡型。
const String kFushiOptCard = 'card';

/// 题面固定成卡型 [type] 时，这一面「出不出卡」取决于的字段（Fushi 卡片字段名）；不需要为 null。
///
/// 例句卡 / 挖空卡的题面就是例句：例句为空时这张卡没有可考的内容，提示、词频角标、自定义区块
/// 再有内容也不该单独成卡。Anki 的出卡判据是「正面引用了非空字段」，所以 [fushiCardTemplateFor]
/// 把这一面的**每个**布局项都包进 `{{#字段}}…{{/字段}}`（布局项自己的条件段在里层），原生卡面按
/// [fushiCardFrontGate] 同一判据把正面画空。
String? fushiCardPromptGate(CardType type) => switch (type) {
  CardType.sentence || CardType.cloze => FushiFieldRole.sentence.fushiCardName,
  _ => null,
};

/// 正面布局 [items] 的出卡前提字段：题面区块固定了卡型且那种卡型有前提（[fushiCardPromptGate]）
/// 时为那个字段，否则 null。
String? fushiCardFrontGate(List<FushiCardItem> items) {
  for (final FushiCardItem x in items) {
    if (x is FushiCardBlockItem && x.block == FushiCardFrontBlock.prompt) {
      final CardType? fixed = x.fixedCardType;
      return fixed == null ? null : fushiCardPromptGate(fixed);
    }
  }
  return null;
}

/// 带区块标记的正面模板（区块切分结果 [spans]）的出卡前提字段：按题面区块上写的固定卡型。
String? _gateOfSpans(List<_Span> spans) {
  for (final _Span s in spans) {
    if (s.kind == FushiCardFrontBlock.prompt.name) {
      final CardType? fixed = CardType.tryParse(
        s.attrs['data-fc-opt-$kFushiOptCard'],
      );
      return fixed == null ? null : fushiCardPromptGate(fixed);
    }
  }
  return null;
}

/// 包上出卡前提 [gate]（null 时原样）。
String _gated(String snippet, String? gate) =>
    gate == null ? snippet : '{{#$gate}}$snippet{{/$gate}}';

/// [_gated] 的逆：原文 [raw] 最外层正好是 [gate] 的条件段时去掉它，否则原样。
String _ungated(String raw, String? gate) {
  if (gate == null) return raw;
  final String t = raw.trim();
  final String open = '{{#$gate}}';
  final String close = '{{/$gate}}';
  if (!t.startsWith(open) || !t.endsWith(close)) return raw;
  return t.substring(open.length, t.length - close.length).trim();
}

/// 内置区块 [block]（[FushiCardBlock] 或 [FushiCardFrontBlock]）可调的选项。
List<FushiCardBlockOption> fushiCardBlockOptions(Enum block) => switch (block) {
  FushiCardBlock.term => <FushiCardBlockOption>[
    _toggle(kFushiOptStrokes, on: false),
  ],
  FushiCardBlock.reading => <FushiCardBlockOption>[
    _toggle(kFushiOptPitch),
    _toggle(kFushiOptAudio),
    _toggle(kFushiOptFreq),
  ],
  FushiCardBlock.sentence => <FushiCardBlockOption>[
    _toggle(kFushiOptTranslation),
    _toggle(kFushiOptAudio),
  ],
  FushiCardBlock.definitions => <FushiCardBlockOption>[
    _toggle(kFushiOptExpand, on: false),
  ],
  FushiCardBlock.frequency ||
  FushiCardBlock.source => const <FushiCardBlockOption>[
    FushiCardBlockOption(kFushiOptLabel, FushiCardOptionKind.text),
  ],
  FushiCardFrontBlock.prompt => <FushiCardBlockOption>[
    _toggle(kFushiOptPitch),
    FushiCardBlockOption(
      kFushiOptCard,
      FushiCardOptionKind.choice,
      choices: <String>[for (final CardType t in CardType.values) t.wire],
    ),
  ],
  _ => const <FushiCardBlockOption>[],
};

FushiCardBlockOption? _optionOf(Enum block, String name) {
  for (final FushiCardBlockOption o in fushiCardBlockOptions(block)) {
    if (o.name == name) return o;
  }
  return null;
}

bool _mapEquals(Map<String, String> a, Map<String, String> b) {
  if (a.length != b.length) return false;
  for (final MapEntry<String, String> e in a.entries) {
    if (b[e.key] != e.value) return false;
  }
  return true;
}

/// 区块布局里的一项。
sealed class FushiCardItem {
  const FushiCardItem();

  /// 远端协议用的 JSON。
  Map<String, Object?> toJson();

  /// [toJson] 的逆；认不出时 null（新对端多出来的种类，旧端跳过）。
  static FushiCardItem? fromJson(Object? json) {
    if (json is! Map) return null;
    switch (json['t']) {
      case 'b':
        final Enum? block = json['s'] == 'front'
            ? FushiCardFrontBlock.values.asNameMap()[json['b']]
            : FushiCardBlock.values.asNameMap()[json['b']];
        if (block == null) return null;
        final Object? o = json['o'];
        return FushiCardBlockItem(
          block,
          options: <String, String>{
            if (o is Map)
              for (final MapEntry<Object?, Object?> e in o.entries)
                if (e.key is String && e.value is String)
                  e.key! as String: e.value! as String,
          },
        );
      case 'f':
        final Object? field = json['f'];
        if (field is! String) return null;
        return FushiCardFieldItem(
          field: field,
          style:
              FushiCardFieldStyle.values.asNameMap()[json['y']] ??
              FushiCardFieldStyle.body,
          title: json['n'] is String ? json['n']! as String : '',
        );
      case 'h':
        final Object? html = json['h'];
        if (html is! String) return null;
        return FushiCardHtmlItem(html, wrapped: json['w'] != false);
    }
    return null;
  }
}

/// 内置区块（[block] 是 [FushiCardBlock] 或 [FushiCardFrontBlock]）及其选项。
final class FushiCardBlockItem extends FushiCardItem {
  FushiCardBlockItem(
    this.block, {
    Map<String, String> options = const <String, String>{},
  }) : assert(block is FushiCardBlock || block is FushiCardFrontBlock),
       options = _normalizeOptions(block, options);

  /// 只留这个区块认得的、与默认值不同的选项（开关规整成 `'1'` / `'0'`）。
  static Map<String, String> _normalizeOptions(
    Enum block,
    Map<String, String> raw,
  ) {
    final Map<String, String> out = <String, String>{};
    for (final FushiCardBlockOption o in fushiCardBlockOptions(block)) {
      final String? given = raw[o.name];
      if (given == null) continue;
      final String v = switch (o.kind) {
        FushiCardOptionKind.text => _cleanText(given),
        FushiCardOptionKind.choice =>
          o.choices.contains(given) ? given : o.defaultValue,
        FushiCardOptionKind.toggle => given == '1' ? '1' : '0',
      };
      if (v != o.defaultValue) out[o.name] = v;
    }
    return Map<String, String>.unmodifiable(out);
  }

  final Enum block;

  /// 与默认值不同的选项（名字 → 值）。
  final Map<String, String> options;

  FushiCardSide get side =>
      block is FushiCardFrontBlock ? FushiCardSide.front : FushiCardSide.back;

  /// 开关选项 [name] 的当前值（不是这个区块的选项时 true）。
  bool flag(String name) {
    final FushiCardBlockOption? o = _optionOf(block, name);
    if (o == null) return true;
    return (options[name] ?? o.defaultValue) == '1';
  }

  /// 文字选项 [name] 的当前值（空 = 默认）。
  String text(String name) => options[name] ?? '';

  /// 题面区块固定的卡型（[kFushiOptCard]）；不是题面区块或跟随笔记卡型为 null。
  CardType? get fixedCardType => block == FushiCardFrontBlock.prompt
      ? CardType.tryParse(options[kFushiOptCard])
      : null;

  /// 改一个选项后的新区块。
  FushiCardBlockItem withOption(String name, String value) =>
      FushiCardBlockItem(
        block,
        options: <String, String>{...options, name: value},
      );

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    't': 'b',
    's': side.name,
    'b': block.name,
    if (options.isNotEmpty) 'o': options,
  };

  @override
  bool operator ==(Object other) =>
      other is FushiCardBlockItem &&
      other.block == block &&
      _mapEquals(other.options, options);

  @override
  int get hashCode => Object.hash(
    block,
    Object.hashAllUnordered(
      options.entries.map(
        (MapEntry<String, String> e) => Object.hash(e.key, e.value),
      ),
    ),
  );

  @override
  String toString() => 'FushiCardBlockItem(${block.name}, $options)';
}

/// 字段区块的显示样式。
enum FushiCardFieldStyle {
  /// 正文。
  body,

  /// 标签（小胶囊）。
  tag,

  /// 引用卡片（与例句卡同底色）。
  quote,

  /// 小字（次要色）。
  small,

  /// 大号发音键（听力卡正面同款）：字段里的音频画成大号发音键，模板沿用
  /// `fc-audio fc-audio--large` 样式（BUG-5297：听力预设正面与修复前一样大）。
  audio,
}

/// 字段区块：一个字段 + 显示样式 + 可选标题。字段为空时整块不显示（与模板条件段同义）。
final class FushiCardFieldItem extends FushiCardItem {
  FushiCardFieldItem({
    required this.field,
    this.style = FushiCardFieldStyle.body,
    String title = '',
  }) : title = _cleanText(title);

  /// 字段名。
  final String field;
  final FushiCardFieldStyle style;

  /// 标题（空 = 不显示标题）。
  final String title;

  FushiCardFieldItem copyWith({
    String? field,
    FushiCardFieldStyle? style,
    String? title,
  }) => FushiCardFieldItem(
    field: field ?? this.field,
    style: style ?? this.style,
    title: title ?? this.title,
  );

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    't': 'f',
    'f': field,
    'y': style.name,
    if (title.isNotEmpty) 'n': title,
  };

  @override
  bool operator ==(Object other) =>
      other is FushiCardFieldItem &&
      other.field == field &&
      other.style == style &&
      other.title == title;

  @override
  int get hashCode => Object.hash(field, style, title);

  @override
  String toString() => 'FushiCardFieldItem($field, ${style.name}, $title)';
}

/// HTML 区块：用户自己写的一段 HTML（模板里可带 `{{字段}}`）。
///
/// [wrapped] = 模板里是标准的 `<div class="fc-html" data-fc-block="html">…</div>` 包装、[html]
/// 是里面的内容；false = 认不出的区块原文（在源码里改过内部的内置 / 字段区块），[html] 是
/// 整段原文，写回模板时原样不动。
///
/// 引擎渲染卡片时（`SrsRenderedCard`）[html] 已按笔记字段展开。
final class FushiCardHtmlItem extends FushiCardItem {
  const FushiCardHtmlItem(this.html, {this.wrapped = true});

  final String html;
  final bool wrapped;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    't': 'h',
    'h': html,
    if (!wrapped) 'w': false,
  };

  @override
  bool operator ==(Object other) =>
      other is FushiCardHtmlItem &&
      other.html == html &&
      other.wrapped == wrapped;

  @override
  int get hashCode => Object.hash(html, wrapped);

  @override
  String toString() => 'FushiCardHtmlItem(wrapped: $wrapped, $html)';
}

/// 文字选项 / 标题里不许出现模板语法（花括号）与换行。
String _cleanText(String s) => s.replaceAll(RegExp(r'[{}\r\n]'), '').trim();

String _escape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _unescape(String s) => s
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

// ------------------------------------------------ 模板里找区块

/// 模板里的一个区块：`[start, end)` 是整段（含紧包着的 `{{#X}}…{{/X}}`）。
class _Span {
  _Span({
    required this.start,
    required this.end,
    required this.kind,
    required this.attrs,
    required this.inner,
    required this.condition,
  });

  final int start;
  final int end;

  /// `data-fc-block` 的值。
  final String kind;

  /// 标记元素的属性。
  final Map<String, String> attrs;

  /// 标记元素里面的内容。
  final String inner;

  /// 最里层紧包着它的条件段字段名（`{{#X}}` 的 X），没有为 null。
  final String? condition;
}

final RegExp _marker = RegExp(r'''data-fc-block\s*=\s*"([^"]*)"''');
final RegExp _tagName = RegExp(r'<([A-Za-z][A-Za-z0-9-]*)');
final RegExp _attr = RegExp(
  r'''([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*"([^"]*)"''',
);
final RegExp _openCond = RegExp(r'\{\{#([^{}]+)\}\}\s*$');
const Set<String> _voidTags = <String>{'img', 'br', 'hr', 'input', 'source'};

/// 找出模板 [t] 里的全部（顶层）区块。结构坏了（标记不在标签里、标签没闭合）返回 null。
List<_Span>? _spansOf(String t) {
  final List<_Span> out = <_Span>[];
  int pos = 0;
  for (final RegExpMatch m in _marker.allMatches(t)) {
    if (m.start < pos) continue; // 嵌在上一个区块里（HTML 区块里的内容）。
    final int open = t.lastIndexOf('<', m.start);
    if (open < pos) return null;
    final Match? name = _tagName.matchAsPrefix(t, open);
    if (name == null) return null;
    final int tagEnd = t.indexOf('>', m.end);
    if (tagEnd < 0 || t.substring(open, m.start).contains('>')) return null;
    final String tag = name.group(1)!.toLowerCase();
    final Map<String, String> attrs = <String, String>{
      for (final Match a in _attr.allMatches(t.substring(open, tagEnd)))
        a.group(1)!.toLowerCase(): _unescape(a.group(2)!),
    };
    int innerStart = tagEnd + 1;
    int innerEnd = innerStart;
    int end = innerStart;
    if (!_voidTags.contains(tag) && !t.substring(open, tagEnd).endsWith('/')) {
      final RegExp tags = RegExp(
        '<(/?)$tag(?=[\\s>/])[^>]*>',
        caseSensitive: false,
      );
      int depth = 1;
      bool closed = false;
      for (final Match x in tags.allMatches(t, innerStart)) {
        depth += x.group(1)!.isEmpty ? 1 : -1;
        if (depth == 0) {
          innerEnd = x.start;
          end = x.end;
          closed = true;
          break;
        }
      }
      if (!closed) return null;
    }
    int start = open;
    String? condition;
    while (true) {
      final Match? c = _openCond.firstMatch(t.substring(pos, start));
      if (c == null) break;
      final String f = c.group(1)!;
      final Match? close = RegExp(
        '^\\s*\\{\\{/${RegExp.escape(f)}\\}\\}',
      ).matchAsPrefix(t.substring(end));
      if (close == null) break;
      condition ??= f.trim();
      start = pos + c.start;
      end += close.end;
    }
    out.add(
      _Span(
        start: start,
        end: end,
        kind: m.group(1)!,
        attrs: attrs,
        inner: t.substring(innerStart, innerEnd),
        condition: condition,
      ),
    );
    pos = end;
  }
  return out;
}

final RegExp _comment = RegExp(r'<!--[\s\S]*?-->');
final RegExp _space = RegExp(r'\s+');
final RegExp _spaceAroundTag = RegExp(r' ?(<|>|\{\{|\}\}) ?');

/// 比较用的规范形：去掉 HTML 注释、空白折成一个空格、标签 / 花括号两侧的空白去掉
/// （缩进、换行不同不算改了模板）。
String _norm(String s) => s
    .replaceAll(_comment, '')
    .replaceAll(_space, ' ')
    .replaceAllMapped(_spaceAroundTag, (Match m) => m.group(1)!)
    .trim();

/// 一面的默认模板、默认区块（按显示顺序）及其原文。
class _SideDefaults {
  _SideDefaults(this.template, List<Enum> blocks) {
    final List<_Span> spans = _spansOf(template)!;
    if (spans.length != blocks.length) {
      throw InvariantError('Fushi Card template lost a block marker');
    }
    for (int i = 0; i < spans.length; i++) {
      if (spans[i].kind != blocks[i].name) {
        throw InvariantError(
          'Fushi Card block "${blocks[i].name}" out of place',
        );
      }
      snippets[blocks[i]] = template.substring(spans[i].start, spans[i].end);
      slots.add((start: spans[i].start, end: spans[i].end));
    }
    final StringBuffer rest = StringBuffer();
    int cursor = 0;
    for (final ({int start, int end}) s in slots) {
      rest.write(template.substring(cursor, s.start));
      cursor = s.end;
    }
    rest.write(template.substring(cursor));
    normSkeleton = _norm(rest.toString());
  }

  final String template;
  final Map<Enum, String> snippets = <Enum, String>{};
  final List<({int start, int end})> slots = <({int start, int end})>[];
  late final String normSkeleton;
}

final _SideDefaults _front = _SideDefaults(
  kFushiCardFrontTemplate,
  FushiCardFrontBlock.values,
);
final _SideDefaults _back = _SideDefaults(
  kFushiCardBackTemplate,
  FushiCardBlock.values,
);

_SideDefaults _defaults(FushiCardSide side) =>
    side == FushiCardSide.front ? _front : _back;

/// 默认背面 / 正面的区块布局。
final List<FushiCardItem> kFushiCardDefaultBackItems =
    List<FushiCardItem>.unmodifiable(<FushiCardItem>[
      for (final FushiCardBlock b in FushiCardBlock.values)
        FushiCardBlockItem(b),
    ]);
final List<FushiCardItem> kFushiCardDefaultFrontItems =
    List<FushiCardItem>.unmodifiable(<FushiCardItem>[
      for (final FushiCardFrontBlock b in FushiCardFrontBlock.values)
        FushiCardBlockItem(b),
    ]);

/// 一面的默认区块布局。
List<FushiCardItem> fushiCardDefaultItems(FushiCardSide side) =>
    side == FushiCardSide.front
    ? kFushiCardDefaultFrontItems
    : kFushiCardDefaultBackItems;

/// 选项关掉时从区块原文里去掉的那一段；早先几版默认模板写法不同的，旧写法列在后面（存着旧
/// 模板的卡片布局照样认得出、关得掉）。
List<String> _optionalParts(Enum block, String option) => switch ((
  block,
  option,
)) {
  (FushiCardBlock.reading, kFushiOptPitch) => <String>[
    '{{#PitchPosition}}<span class="fc-pitch-tags">{{PitchPosition}}</span>{{/PitchPosition}}',
  ],
  (FushiCardBlock.reading, kFushiOptAudio) => <String>[
    '{{#TermAudio}}<span class="fc-audio">{{TermAudio}}</span>{{/TermAudio}}',
  ],
  (FushiCardBlock.reading, kFushiOptFreq) => <String>[
    '{{#FrequencyRank}}<span class="fc-chip fc-chip--freq" data-fc-rank="{{FrequencyRank}}">{{FrequencyRank}}</span>{{/FrequencyRank}}',
    '{{#FrequencyRank}}<span class="fc-chip fc-chip--freq">{{FrequencyRank}}</span>{{/FrequencyRank}}',
  ],
  (FushiCardBlock.sentence, kFushiOptTranslation) => <String>[
    '{{#SentenceTranslation}}<div class="fc-translation" lang="">{{SentenceTranslation}}</div>{{/SentenceTranslation}}',
  ],
  (FushiCardBlock.sentence, kFushiOptAudio) => <String>[
    '{{#SentenceAudio}}<span class="fc-audio">{{SentenceAudio}}</span>{{/SentenceAudio}}',
  ],
  (FushiCardFrontBlock.prompt, kFushiOptPitch) => <String>[
    '<div class="fc-front-pitch">{{PitchPosition}}</div>',
  ],
  _ => const <String>[],
};

/// 词频 / 来源的标签元素。
String _labelElement(Enum block, String label) {
  final String kind = block == FushiCardBlock.frequency ? 'freq' : 'source';
  return label.isEmpty
      ? '<span class="fc-meta-label fc-meta-label--$kind"></span>'
      : '<span class="fc-meta-label fc-meta-label--$kind fc-meta-label--custom">'
            '${_escape(label)}</span>';
}

/// 区块 [item] 在模板里的原文。
String fushiCardItemSnippet(FushiCardItem item) {
  switch (item) {
    case FushiCardBlockItem(
      :final Enum block,
      :final Map<String, String> options,
    ):
      return _blockSnippetFrom(
        _defaults(item.side).snippets[block]!,
        block,
        options,
      );
    case FushiCardFieldItem(
      :final String field,
      :final FushiCardFieldStyle style,
      :final String title,
    ):
      final String t = _escape(title);
      return '{{#$field}}<div class="fc-field fc-field--${style.name}" '
          'data-fc-block="field" data-fc-style="${style.name}"'
          '${title.isEmpty ? '' : ' data-fc-title="$t"'}>'
          '${title.isEmpty ? '' : '<div class="fc-field-title">$t</div>'}'
          '<div class="fc-field-body'
          '${style == FushiCardFieldStyle.audio ? ' fc-audio fc-audio--large' : ''}'
          '">{{$field}}</div></div>{{/$field}}';
    case FushiCardHtmlItem(:final String html, :final bool wrapped):
      return wrapped
          ? '<div class="fc-html" data-fc-block="html">$html</div>'
          : html;
  }
}

/// 内置区块 [block] 以 [base]（某一版默认模板里这个区块的原文）为底、套上选项 [options] 后的原文。
String _blockSnippetFrom(String base, Enum block, Map<String, String> options) {
  String s = base;
  if (block == FushiCardFrontBlock.prompt) {
    final CardType? fixed = CardType.tryParse(options[kFushiOptCard]);
    if (fixed != null) s = _fixedPromptOf(s, fixed) ?? s;
  }
  final String marker = 'data-fc-block="${block.name}"';
  final StringBuffer attrs = StringBuffer();
  for (final FushiCardBlockOption o in fushiCardBlockOptions(block)) {
    final String? v = options[o.name];
    if (v == null) continue;
    attrs.write(' data-fc-opt-${o.name}="${_escape(v)}"');
    if (o.kind == FushiCardOptionKind.toggle && v == '0') {
      for (final String part in _optionalParts(block, o.name)) {
        s = s.replaceAll(part, '');
      }
    }
    if (o.name == kFushiOptLabel) {
      s = s.replaceFirst(_labelElement(block, ''), _labelElement(block, v));
    }
  }
  return s.replaceFirst(marker, '$marker$attrs');
}

final RegExp _wordPromptSection = RegExp(
  r'(?:\{\{\^Is\w+Card\}\}\s*)+([\s\S]*?)(?:\{\{/Is\w+Card\}\}\s*)+',
);

/// 题面区块原文 [base] 固定成卡型 [type] 后的原文：只留 [type] 那一段（去掉 `{{#Is*Card}}` /
/// 单词卡的 `{{^Is*Card}}…` 条件），外层题面元素不变。[base]（某一版旧模板）里没有这种卡型的
/// 一段时为 null。
String? _fixedPromptOf(String base, CardType type) {
  final int open = base.indexOf('data-fc-block="prompt"');
  final int headEnd = open < 0 ? -1 : base.indexOf('>', open);
  final int tail = base.lastIndexOf('</div>');
  if (headEnd < 0 || tail <= headEnd) return null;
  final String inner = base.substring(headEnd + 1, tail);
  final FushiFieldRole? role = type.switchRole;
  final String? section;
  if (role == null) {
    section = _wordPromptSection.firstMatch(inner)?.group(1);
  } else {
    final String f = RegExp.escape(role.fushiCardName);
    section = RegExp(
      '\\{\\{#$f\\}\\}([\\s\\S]*?)\\{\\{/$f\\}\\}',
    ).firstMatch(inner)?.group(1);
  }
  if (section == null) return null;
  return '${base.substring(0, headEnd + 1)}${section.trim()}${base.substring(tail)}';
}

/// 模板里一段区块 [s]（原文 [raw]）对应的布局项；内置区块在 [seen] 里已出现过的按 HTML 区块。
FushiCardItem _itemOf(_Span s, String raw, FushiCardSide side, Set<Enum> seen) {
  FushiCardItem? item;
  final Map<String, String> opts = <String, String>{
    for (final MapEntry<String, String> e in s.attrs.entries)
      if (e.key.startsWith('data-fc-opt-'))
        e.key.substring('data-fc-opt-'.length): e.value,
  };
  if (s.kind == 'field') {
    final FushiCardFieldStyle? style = FushiCardFieldStyle.values
        .asNameMap()[s.attrs['data-fc-style']];
    final String? field = s.condition;
    if (style != null && field != null) {
      item = FushiCardFieldItem(
        field: field,
        style: style,
        title: s.attrs['data-fc-title'] ?? '',
      );
    }
  } else if (s.kind == 'html') {
    item = FushiCardHtmlItem(s.inner);
  } else {
    final Enum? block = side == FushiCardSide.front
        ? FushiCardFrontBlock.values.asNameMap()[s.kind]
        : FushiCardBlock.values.asNameMap()[s.kind];
    if (block != null &&
        !seen.contains(block) &&
        opts.keys.every((String k) => _optionOf(block, k) != null)) {
      item = FushiCardBlockItem(block, options: opts);
    }
  }
  if (item != null &&
      (_norm(fushiCardItemSnippet(item)) == _norm(raw) ||
          (item is FushiCardBlockItem && _isHistoricBlock(item, raw)))) {
    if (item is FushiCardBlockItem) seen.add(item.block);
    return item;
  }
  return FushiCardHtmlItem(raw, wrapped: false);
}

/// 内置区块 [item] 的原文 [raw] 是不是某一版**旧**内置模板里这个区块（套上同样的选项）。
///
/// 内置模板一有修改记录就冻成那一版全文（见 [kFushiCardTemplateHistory]），之后内置区块的内容
/// 升级（例如题面区块加了挖空卡），冻住的旧区块与当前默认逐字比不上——不认的话就落成 HTML
/// 区块、原生题面不再按卡型画。历史区块原文登记在 [kFushiCardHistoricBlockSnippets]。
bool _isHistoricBlock(FushiCardBlockItem item, String raw) {
  final List<String>? bases = _historicBlockBases[(item.side, item.block)];
  if (bases == null) return false;
  final String want = _norm(raw);
  for (final String base in bases) {
    if (_norm(_blockSnippetFrom(base, item.block, item.options)) == want) {
      return true;
    }
  }
  return false;
}

/// （面, 内置区块）→ 历史登记里这个区块的各版原文。
final Map<(FushiCardSide, Enum), List<String>> _historicBlockBases = () {
  final Map<(FushiCardSide, Enum), List<String>> out =
      <(FushiCardSide, Enum), List<String>>{};
  for (final FushiCardBlockSnippet x in kFushiCardHistoricBlockSnippets) {
    final Enum? block = _blockNamed(x.side, x.block);
    if (block == null) continue;
    (out[(x.side, block)] ??= <String>[]).add(x.snippet);
  }
  return out;
}();

/// 带区块标记的模板 [template]（[side] 面）里**内置区块**的（区块名, 原文），按出现顺序；字段 /
/// HTML 区块不算。结构坏了为 null。给历史登记的生成脚本用。
List<(String, String)>? fushiCardBuiltinBlockSnippetsOf(
  String template,
  FushiCardSide side,
) {
  final List<_Span>? spans = _spansOf(template);
  if (spans == null) return null;
  return <(String, String)>[
    for (final _Span s in spans)
      if (_blockNamed(side, s.kind) != null)
        (s.kind, template.substring(s.start, s.end)),
  ];
}

/// 一面模板读区块布局的结果：[items] 非 null = 认得出；认不出时 [mismatch] 是骨架与当前内置
/// 骨架第一处不一致附近的原文（规范形，前后约 40 字），区块结构坏了时说明结构坏了。
typedef FushiCardLayoutProbe = ({List<FushiCardItem>? items, String? mismatch});

/// 模板末尾的自证骨架标记：`<!--fushi-card-skeleton:<规范形骨架的 sha256>-->`。
///
/// 内置模板常量末尾就带着它（生成脚本按源文件算好写入）；[fushiCardTemplateFor] 只换区块、
/// 骨架原样照抄，生成的模板因此同样带着。读模板的一端（可能是更旧的代码）不认识这版骨架
/// 时，只要标记值与模板实际骨架的哈希一致，就说明骨架是代码生成、没被人手改过，照样按区块
/// 切分读布局（认不出的区块落成 [FushiCardHtmlItem]，交给原生 HTML 子集判）。手改过骨架
/// 哈希就对不上，照常回退。规范形本来就去掉 HTML 注释，标记不进哈希；Anki 里只是一段注释。
const String kFushiCardSkeletonMarker = 'fushi-card-skeleton';

final RegExp _skeletonMarker = RegExp(
  '<!--\\s*$kFushiCardSkeletonMarker:($kSha256HexPattern)\\s*-->',
);

/// 规范形文本的 sha256（十六进制）。
String _sha(String normalized) =>
    sha256.convert(utf8.encode(normalized)).toString();

/// 比较 / 登记用的模板规范形（去掉 HTML 注释、空白折叠，见历史登记
/// fushi_card_template_history.dart）。
String fushiCardNormalizeTemplate(String template) => _norm(template);

/// 样式表的规范形（空白折成一个空格）。
String fushiCardNormalizeCss(String css) => css.replaceAll(_space, ' ').trim();

/// 规范形文本的 sha256（历史登记与自证标记用）。
String fushiCardSha256(String normalized) => _sha(normalized);

/// 带 `data-fc-block` 标记的模板去掉全部区块后的规范形骨架；区块结构坏了为 null。
String? fushiCardMarkedSkeletonOf(String template) {
  final List<_Span>? spans = _spansOf(template);
  return spans == null ? null : _restOf(template, spans);
}

String _restOf(String template, List<_Span> spans) {
  final StringBuffer rest = StringBuffer();
  int cursor = 0;
  for (final _Span s in spans) {
    rest.write(template.substring(cursor, s.start));
    cursor = s.end;
  }
  rest.write(template.substring(cursor));
  return _norm(rest.toString());
}

/// 按「去掉若干原文片段后的骨架」切分（[FushiCardSideSpecKind.snippets]，区块加标记之前
/// 那一版的切法）：在规范形 [u] 里找各片段，每段至多一次、互不重叠。返回骨架与按出现顺序的
/// 区块名；片段重复或重叠返回 null。
({String rest, List<String> order})? fushiCardSnippetSkeletonOf(
  String u,
  List<(String, String)> snippets,
) {
  final List<({String block, int start, int end})> found =
      <({String block, int start, int end})>[];
  for (final (String block, String snip) in snippets) {
    final int i = u.indexOf(snip);
    if (i < 0) continue;
    if (u.indexOf(snip, i + 1) >= 0) return null;
    found.add((block: block, start: i, end: i + snip.length));
  }
  found.sort(
    (
      ({String block, int start, int end}) a,
      ({String block, int start, int end}) b,
    ) => a.start.compareTo(b.start),
  );
  final StringBuffer rest = StringBuffer();
  int cursor = 0;
  for (final ({String block, int start, int end}) f in found) {
    if (f.start < cursor) return null;
    rest.write(u.substring(cursor, f.start));
    cursor = f.end;
  }
  rest.write(u.substring(cursor));
  return (
    rest: rest.toString(),
    order: <String>[
      for (final ({String block, int start, int end}) f in found) f.block,
    ],
  );
}

/// 历史登记里 [side] 面带区块标记那几版的骨架哈希。
final Map<FushiCardSide, Set<String>> _markedSkeletons =
    <FushiCardSide, Set<String>>{
      for (final FushiCardSide side in FushiCardSide.values)
        side: <String>{
          for (final FushiCardTemplateVersion v in kFushiCardTemplateHistory)
            if (v.side(side).kind == FushiCardSideSpecKind.markers)
              v.side(side).sha256,
        },
    };

/// 区块名 → [side] 面的内置区块。
Enum? _blockNamed(FushiCardSide side, String name) =>
    side == FushiCardSide.front
    ? FushiCardFrontBlock.values.asNameMap()[name]
    : FushiCardBlock.values.asNameMap()[name];

/// 按历史版本（新的在前）认加标记之前的旧模板：整面固定的（[FushiCardSideSpecKind.fixed]）
/// 读成默认布局，片段切分的（[FushiCardSideSpecKind.snippets]）读成片段出现的顺序。都不中为
/// null。
List<FushiCardItem>? _historicLayout(String template, FushiCardSide side) {
  final String u = _norm(template);
  String? whole;
  for (final FushiCardTemplateVersion v in kFushiCardTemplateHistory.reversed) {
    final FushiCardSideSpec spec = v.side(side);
    switch (spec.kind) {
      case FushiCardSideSpecKind.markers:
        continue;
      case FushiCardSideSpecKind.fixed:
        if ((whole ??= _sha(u)) == spec.sha256) {
          return fushiCardDefaultItems(side);
        }
      case FushiCardSideSpecKind.snippets:
        final ({String rest, List<String> order})? s =
            fushiCardSnippetSkeletonOf(u, spec.snippets);
        if (s == null || _sha(s.rest) != spec.sha256) continue;
        final List<Enum?> blocks = <Enum?>[
          for (final String name in s.order) _blockNamed(side, name),
        ];
        if (blocks.contains(null)) continue;
        return List<FushiCardItem>.unmodifiable(<FushiCardItem>[
          for (final Enum? b in blocks) FushiCardBlockItem(b!),
        ]);
    }
  }
  return null;
}

/// [actual] 与 [expected] 第一处不一致附近的 [actual] 原文（前后约 40 字），带位置。
String _firstDifference(String actual, String expected) {
  int i = 0;
  final int n = actual.length < expected.length
      ? actual.length
      : expected.length;
  while (i < n && actual.codeUnitAt(i) == expected.codeUnitAt(i)) {
    i++;
  }
  final int from = i < 40 ? 0 : i - 40;
  final int to = i + 40 > actual.length ? actual.length : i + 40;
  return '@$i: ${actual.substring(from, to)}';
}

final Map<String, FushiCardLayoutProbe> _layoutMemo =
    <String, FushiCardLayoutProbe>{};

/// 从 [side] 面的模板 [template]（名字形式）读出区块布局，认不出时带原因（见
/// [FushiCardLayoutProbe]）。按内容记忆最近 32 份。
///
/// 依次认：
/// 1. 当前内置骨架（区块可调序 / 增删 / 改选项 / 加字段与 HTML 区块）；
/// 2. 历史登记里带区块标记的旧骨架，或骨架未知但自证标记与实际骨架一致
///    （[kFushiCardSkeletonMarker]）：按区块切分，认不出的区块落成 HTML 区块；
/// 3. 历史登记里加标记之前的版本（[kFushiCardTemplateHistory]）：内置模板有修改记录后就
///    冻成记录里的全文，那一版的模板没被人改过，原生照样画。
FushiCardLayoutProbe fushiCardLayoutProbe(String template, FushiCardSide side) {
  final String key = '${side.name}\u0000$template';
  final FushiCardLayoutProbe? hit = _layoutMemo.remove(key);
  if (hit != null) return _layoutMemo[key] = hit;
  final FushiCardLayoutProbe result = _layoutProbe(template, side);
  _layoutMemo[key] = result;
  if (_layoutMemo.length > 32) _layoutMemo.remove(_layoutMemo.keys.first);
  return result;
}

FushiCardLayoutProbe _layoutProbe(String template, FushiCardSide side) {
  final String current = _defaults(side).normSkeleton;
  final List<_Span>? spans = _spansOf(template);
  String? rest;
  if (spans != null) {
    final String r = rest = _restOf(template, spans);
    bool known = r == current;
    if (!known) {
      final String sha = _sha(r);
      known =
          _markedSkeletons[side]!.contains(sha) ||
          _skeletonMarker
              .allMatches(template)
              .any((RegExpMatch m) => m.group(1) == sha);
    }
    if (known) {
      final Set<Enum> seen = <Enum>{};
      // 出卡前提（[fushiCardPromptGate]）是整面的，不属于任何布局项：比对前从每段原文外层去掉。
      final String? gate = side == FushiCardSide.front
          ? _gateOfSpans(spans)
          : null;
      return (
        items: List<FushiCardItem>.unmodifiable(<FushiCardItem>[
          for (final _Span s in spans)
            _itemOf(
              s,
              _ungated(template.substring(s.start, s.end), gate),
              side,
              seen,
            ),
        ]),
        mismatch: null,
      );
    }
  }
  final List<FushiCardItem>? old =
      _historicLayout(template, side) ?? _legacyListeningLayout(template, side);
  if (old != null) return (items: old, mismatch: null);
  if (spans == null) return (items: null, mismatch: 'block markup is broken');
  return (
    items: null,
    mismatch: _firstDifference(rest ?? _norm(template), current),
  );
}

/// 「加模板 › 听力」预设在 BUG-5297 修复之前写的正面（a5d5863e50 起，规范形）：手写的一个音频
/// 字段大号发音键，没有区块标记、也不是内置骨架，区块布局认不出、整面回退 WebView。现在预设
/// 改用 [fushiCardTemplateFor] 生成；那之前加的听力模板在这里读成同一字段的大号发音键字段区块，与新预设
/// 生成的布局一致，在区块布局里一改就写回标准骨架。
final RegExp _legacyListeningFront = RegExp(
  r'^<div class="fc fc-front" lang="ja"><div class="fc-front-audio">'
  r'<div class="fc-audio fc-audio--large">\{\{([^{}#^/!:>][^{}:]*)\}\}</div>'
  r'</div></div>$',
);

/// 旧听力预设正面（[_legacyListeningFront]）的布局：那个音频字段的大号发音键字段区块；不是为 null。
List<FushiCardItem>? _legacyListeningLayout(
  String template,
  FushiCardSide side,
) {
  if (side != FushiCardSide.front) return null;
  final RegExpMatch? m = _legacyListeningFront.firstMatch(_norm(template));
  if (m == null) return null;
  return List<FushiCardItem>.unmodifiable(<FushiCardItem>[
    FushiCardFieldItem(
      field: m.group(1)!.trim(),
      style: FushiCardFieldStyle.audio,
    ),
  ]);
}

/// 从 [side] 面的模板 [template]（名字形式）读出区块布局：自上而下的布局项，删掉的区块不在
/// 里面。骨架（区块以外的标记与脚本）被改过、或区块结构坏了时返回 null（原生卡面画不了，
/// 整面 WebView）。认得哪些骨架见 [fushiCardLayoutProbe]。
List<FushiCardItem>? fushiCardLayoutOf(String template, FushiCardSide side) =>
    fushiCardLayoutProbe(template, side).items;

/// 背面的区块布局（[fushiCardLayoutOf] 的背面简写）。
List<FushiCardItem>? fushiCardBackLayoutOf(String back) =>
    fushiCardLayoutOf(back, FushiCardSide.back);

/// 正面的区块布局（[fushiCardLayoutOf] 的正面简写）。
List<FushiCardItem>? fushiCardFrontLayoutOf(String front) =>
    fushiCardLayoutOf(front, FushiCardSide.front);

/// 样式表是否与**当前**内置样式一致（空白差异不算改）。
bool fushiCardCssIsDefault(String css) =>
    fushiCardNormalizeCss(css) == _normDefaultCss;

/// 样式表是否是某一版内置样式（当前或历史登记里的任一版，空白差异不算改）：内置模板有
/// 修改记录后就冻成记录里的全文，旧版本的样式没被人改过。
bool fushiCardCssIsBuiltin(String css) {
  final String n = fushiCardNormalizeCss(css);
  return n == _normDefaultCss || _historicCss.contains(_sha(n));
}

final Set<String> _historicCss = <String>{
  for (final FushiCardTemplateVersion v in kFushiCardTemplateHistory)
    v.cssSha256,
};

final String _normDefaultCss = fushiCardNormalizeCss(kFushiCardStylingCss);

/// 历史版本里一面模板的切分规格。
enum FushiCardSideSpecKind {
  /// 那一版这一面不能调布局：整面规范形的哈希一致即为默认布局。
  fixed,

  /// 区块布局按原文片段切（加 `data-fc-block` 标记之前）：去掉片段后的骨架哈希一致即可，
  /// 布局是片段出现的顺序。
  snippets,

  /// 区块带 `data-fc-block` 标记：去掉区块后的骨架哈希一致即可。
  markers,
}

/// 历史版本里一面模板的切分规格（见 [FushiCardSideSpecKind]）。
class FushiCardSideSpec {
  const FushiCardSideSpec.fixed(this.sha256)
    : kind = FushiCardSideSpecKind.fixed,
      snippets = const <(String, String)>[];

  const FushiCardSideSpec.snippets(this.sha256, this.snippets)
    : kind = FushiCardSideSpecKind.snippets;

  const FushiCardSideSpec.markers(this.sha256)
    : kind = FushiCardSideSpecKind.markers,
      snippets = const <(String, String)>[];

  final FushiCardSideSpecKind kind;

  /// [FushiCardSideSpecKind.fixed]：整面规范形的 sha256；其余：规范形骨架的 sha256。
  final String sha256;

  /// [FushiCardSideSpecKind.snippets] 的（区块名, 规范形片段），按默认显示顺序。
  final List<(String, String)> snippets;
}

/// 某一版内置 Fushi 卡片模板里一个内置区块的原文（[kFushiCardHistoricBlockSnippets]）。
class FushiCardBlockSnippet {
  const FushiCardBlockSnippet(this.side, this.block, this.snippet);

  final FushiCardSide side;

  /// 区块名（`data-fc-block` 的值，[FushiCardFrontBlock] / [FushiCardBlock] 的 name）。
  final String block;

  /// 那一版默认模板里这个区块的原文（未规范化，连同紧包着它的条件段）。
  final String snippet;
}

/// 内置 Fushi 卡片模板的一个历史版本（[kFushiCardTemplateHistory]）。
class FushiCardTemplateVersion {
  const FushiCardTemplateVersion({
    required this.commit,
    required this.cssSha256,
    required this.front,
    required this.back,
  });

  /// 引入这一版的提交（短哈希，只作说明）。
  final String commit;

  /// 规范形样式表（[fushiCardNormalizeCss]）的 sha256。
  final String cssSha256;

  final FushiCardSideSpec front;
  final FushiCardSideSpec back;

  /// [side] 面的切分规格。
  FushiCardSideSpec side(FushiCardSide side) =>
      side == FushiCardSide.front ? front : back;
}

/// 按区块布局 [items] 生成 [side] 面的模板：骨架、脚本不变，区块依次放进默认模板里区块
/// 原本的位置（槽）——背面释义区之前的放进左栏（多出的都落在左栏最后一个槽）、释义区放回
/// 原位、之后的放进页脚；正面依次放、多出的落在最后一个槽。生成的模板一定被
/// [fushiCardLayoutOf] 认回同一布局，Anki 里也照常可用。
String fushiCardTemplateFor(FushiCardSide side, List<FushiCardItem> items) {
  final _SideDefaults d = _defaults(side);
  final List<List<FushiCardItem>> slots = <List<FushiCardItem>>[
    for (int i = 0; i < d.slots.length; i++) <FushiCardItem>[],
  ];
  void fill(List<FushiCardItem> list, List<int> slotIds) {
    for (int i = 0; i < list.length; i++) {
      slots[slotIds[i < slotIds.length ? i : slotIds.length - 1]].add(list[i]);
    }
  }

  if (side == FushiCardSide.front) {
    fill(items, <int>[for (int i = 0; i < d.slots.length; i++) i]);
  } else {
    final int defs = FushiCardBlock.values.indexOf(FushiCardBlock.definitions);
    final int at = items.indexWhere(
      (FushiCardItem x) =>
          x is FushiCardBlockItem && x.block == FushiCardBlock.definitions,
    );
    final List<FushiCardItem> before = at < 0 ? items : items.sublist(0, at);
    fill(before, <int>[for (int i = 0; i < defs; i++) i]);
    if (at >= 0) {
      slots[defs].add(items[at]);
      fill(items.sublist(at + 1), <int>[
        for (int i = defs + 1; i < d.slots.length; i++) i,
      ]);
    }
  }
  // 正面题面固定成例句 / 挖空卡时，每个布局项都以例句非空为前提（[fushiCardPromptGate]）。
  final String? gate = side == FushiCardSide.front
      ? fushiCardFrontGate(items)
      : null;
  final StringBuffer out = StringBuffer();
  int cursor = 0;
  for (int i = 0; i < d.slots.length; i++) {
    out.write(d.template.substring(cursor, d.slots[i].start));
    out.write(
      slots[i]
          .map((FushiCardItem x) => _gated(fushiCardItemSnippet(x), gate))
          .join('\n'),
    );
    cursor = d.slots[i].end;
  }
  out.write(d.template.substring(cursor));
  return out.toString();
}

/// 背面模板（[fushiCardTemplateFor] 的背面简写）。
String fushiCardBackTemplateFor(List<FushiCardItem> items) =>
    fushiCardTemplateFor(FushiCardSide.back, items);

/// 释义区单独渲染用的背面子模板（见 [kFushiCardDefinitionsTemplate]），按释义区块 [defs]
/// 的选项（「默认展开全部释义」）生成。
String fushiCardDefinitionsTemplateFor(FushiCardBlockItem defs) {
  const String t = kFushiCardBackTemplate;
  final int script = t.indexOf('<script>');
  if (script < 0) {
    // 模板是本库的常量：缺了 <script> 是常量被改坏，编程错误。
    throw InvariantError('Fushi Card back template lost its script');
  }
  return '<div class="fc fc-back fc-defs-only" lang="ja">\n'
      '  ${fushiCardItemSnippet(defs)}\n'
      '</div>\n\n'
      '${t.substring(script)}';
}
