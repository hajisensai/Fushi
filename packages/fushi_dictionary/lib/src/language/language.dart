/// 查词结果的语言侧纯逻辑：变形标签、词头分组 key、读音补全（零 Flutter，无头服务端
/// 经 `fushi_dictionary_core.dart` 复用）。结果文档本身在 `lookup/lookup_document.dart`。
/// 依赖 material 的 `Language` 抽象类在 `language_base.dart`。
library;

import 'dart:math';

import '../engine/fushidicts_models.dart';
import 'transform_description_i18n.dart';

/// BCP-47 标签是否为中文（`zh` / `zh-Hans` / `zh_CN` / `zh-Hant-TW` / `yue`…）。
/// 查词按中文处理（简体 → 繁體回落）的唯一判据；null/空串/无法识别一律 false，
/// 宁可不回落也不去动日语等其它语言的查询。
bool isChineseLanguageTag(String? tag) {
  final String lower = (tag ?? '').trim().toLowerCase();
  if (lower.isEmpty) return false;
  final String primary = lower.split(RegExp('[-_]')).first;
  return primary == 'zh' || primary == 'yue' || primary == 'cmn';
}

/// 弹窗上的一枚词形变化标签：变形名（`-て`）+ 该变形的语法说明。
typedef DeinflectionTag = ({String name, String description});

/// 词形变化链 → 弹窗标签序列。**这是全 app 唯一一处生成变形标签的地方**
/// （`LookupSource.ofResult` 调它一次，成品存在结果文档里）。
///
/// `trace` 是唯一真相：引擎每剥掉一层变形就往里压一个 [FushiTransformGroup]，
/// 带着变形名和 `assets/transforms/<lang>.json` 里的语法说明。压栈顺序是**剥离
/// 顺序**（最外层的变形最先被剥），而用户要看的是**接续顺序**——从词典形出发依
/// 次接上了哪些变形，所以显示时整体反转：`当たっていた` 的 trace 是
/// `[-た, -いる, -て]`，显示成 `-て « -いる « -た`（与 Yomitan 一致）。
///
/// trace 为空、而 matched 又确实不等于 deinflected 时，回落成单条
/// `matched → deinflected`：那是 `lookup.cpp` 的**文本变体归一**（colour→color
/// 一类），不经过任何变形规则，所以既没有 trace 也没有语法说明。这条回落分支
/// 不能删——删了这类查询就完全不提示词形变化了。
List<DeinflectionTag> buildDeinflectionTags({
  required String matched,
  required String deinflected,
  required List<FushiTransformGroup> trace,
}) {
  if (trace.isNotEmpty) {
    return <DeinflectionTag>[
      for (final FushiTransformGroup t in trace.reversed)
        (name: t.name, description: t.description),
    ];
  }
  if (matched != deinflected && deinflected.isNotEmpty) {
    return <DeinflectionTag>[
      (name: '$matched → $deinflected', description: ''),
    ];
  }
  return const <DeinflectionTag>[];
}

/// [buildDeinflectionTags] 的结果 → 弹窗 JSON 里的 `deinflectionTrace` 数组。
List<Map<String, String>> deinflectionTagsToJson(List<DeinflectionTag> tags) {
  return <Map<String, String>>[
    for (final DeinflectionTag t in tags)
      <String, String>{'name': t.name, 'description': t.description},
  ];
}

/// 变形标签的名称和语法说明 → 当前界面语言（[TransformDescriptionCatalog]）。
///
/// **只在显示边界调用**，不要下沉进 [buildDeinflectionTags]：后者的成品同时进词条
/// extra 这条**持久化**路径，那份 extra 会被缓存复用，写进译文就等于把「写入时的
/// 界面语言」腌进数据里。存英文、显示时再翻，换语言才能整体生效。
List<DeinflectionTag> localizeDeinflectionTags(List<DeinflectionTag> tags) {
  return <DeinflectionTag>[
    for (final DeinflectionTag t in tags)
      (
        name: TransformDescriptionCatalog.localize(t.name),
        description: TransformDescriptionCatalog.localize(t.description),
      ),
  ];
}

/// 从词条 extra（`LookupSource.extraTail` 写出的那段）里读回变形标签。
///
/// extra 里存的已经是 [buildDeinflectionTags] 的成品（含回落），所以这里**只解析、
/// 不再判断**——回落语义只有一份。老 extra（没有 `deinflectionTrace` 键）才走末尾
/// 的兼容分支，靠 matched/deinflected 现算。
List<DeinflectionTag> deinflectionTagsFromExtra(Map<String, dynamic> extra) {
  final Object? raw = extra['deinflectionTrace'];
  if (raw is List) {
    // extra 里存的是英文原文（见 [localizeDeinflectionTags] 的说明），读出来给原生
    // 弹窗显示时才翻译。
    return localizeDeinflectionTags(<DeinflectionTag>[
      for (final Object? item in raw)
        if (item is Map)
          (
            name: (item['name'] ?? '').toString(),
            description: (item['description'] ?? '').toString(),
          ),
    ]);
  }
  return localizeDeinflectionTags(
    buildDeinflectionTags(
      matched: (extra['matched'] ?? '').toString(),
      deinflected: (extra['deinflected'] ?? '').toString(),
      trace: const <FushiTransformGroup>[],
    ),
  );
}

/// 词头分组 key：表记 + **有效**读音。
///
/// BUG-791：空读音按 Yomitan 约定等价于「读音同表记」，分组前必须归一，否则同一个
/// 假名词（reading 有的显式给、有的留空）会被拆成两个词头。只归一分组 key，不改
/// 存储的 display reading（空读音仍无注音）。
///
/// BUG-2753：[soleReadings] 来自 [soleExplicitReadings]，空读音行按它先补上该表记
/// 唯一的显式读音再分组（见 [resolvedLookupReading]）。
String lookupHeadwordKey(
  FushiLookupResult r, {
  Map<String, String> soleReadings = const <String, String>{},
}) {
  final String reading = resolvedLookupReading(r, soleReadings);
  final String effectiveReading = reading.isEmpty ? r.term.expression : reading;
  return '${r.term.expression}\n$effectiveReading';
}

/// 每个表记在本次结果里**唯一**的显式（非空）读音；有多个不同读音的表记不收。
///
/// BUG-2753：MDX / StarDict / DSL 这类 simple dict 只有「词头 → 释义」，导入时读音
/// 恒空（importer.cpp 写 reading_len = 0）。同一个 `取り戻す`，Yomitan 行是
/// `取り戻す／とりもどす`、MDX 行是 `取り戻す／（空）`，BUG-791 的归一只把空读音
/// 等同于表记本身，于是两者分组 key 不同、被拆成上下两张卡。
///
/// 只在读音**无歧义**时并入：同表记只有一个显式读音 → 空读音行就是它；同表记有
/// 多个读音（辛い＝つらい／からい）→ 不猜，空读音行保持自成一组（BUG-791 边界）。
Map<String, String> soleExplicitReadings(List<FushiLookupResult> results) {
  final Map<String, Set<String>> readings = <String, Set<String>>{};
  for (final FushiLookupResult r in results) {
    if (r.term.reading.isEmpty) continue;
    readings
        .putIfAbsent(r.term.expression, () => <String>{})
        .add(r.term.reading);
  }
  return <String, String>{
    for (final MapEntry<String, Set<String>> e in readings.entries)
      if (e.value.length == 1) e.key: e.value.single,
  };
}

/// 该行用于分组与展示的读音：显式读音原样返回；空读音补上 [soleReadings] 里该
/// 表记的唯一读音（没有则仍为空）。见 [soleExplicitReadings]。
String resolvedLookupReading(
  FushiLookupResult r,
  Map<String, String> soleReadings,
) {
  if (r.term.reading.isNotEmpty) return r.term.reading;
  return soleReadings[r.term.expression] ?? '';
}

/// `Language.wordFromIndex` 的长文本截窗：以 [index] 为中心、左右各取至多
/// [maxDistance] 个字符拼出新文本，并给出原 [index] 在新文本里的位置（取不到为 -1）。
/// 原样抽自 `wordFromIndex`，让这段码点遍历留在本（零 Flutter）文件里。
({String text, int index}) windowTextAroundIndex({
  required String text,
  required int index,
  required int maxDistance,
}) {
  List<int> originalIndexTape = [];
  List<int> indexTape = [];

  int rangeStart = max(0, index - maxDistance);
  int rangeEnd = min(text.length - 1, index + maxDistance + 1);

  for (int i = 0; i < text.length; i++) {
    originalIndexTape.add(i);
  }

  StringBuffer buffer = StringBuffer();
  int newIndex = -1;

  for (int i = 0; i < text.runes.length; i++) {
    if (i >= rangeStart && i < rangeEnd) {
      final String character = String.fromCharCode(text.runes.elementAt(i));
      buffer.write(character);

      indexTape.add(i);
      if (index == i) {
        newIndex = indexTape.indexOf(i);
      }
    }
  }

  final String newText = buffer.toString();

  return (text: newText, index: newIndex);
}
