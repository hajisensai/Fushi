/// 外部交回来的 OCR 文字（一页若干块）怎么落进那一页：与大模型重读同一种回复形状
/// （[parseMangaAiOcrReply]）、同一道本地校验（[checkMangaAiOcrText]）、同一种落块方式
/// （[applyMangaAiOcrText]）。纯函数，不碰盘；落盘在 app 的 `manga_block_text_store.dart`。
library;

import 'dart:convert';

import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/text/setting_map.dart';

/// 交来的一条：第几块（0 起，`blocks` 数组的下标）、新文字（多行用 `\n`）。
typedef MangaBlockTextInput = ({Object? index, Object? text});

/// 一条没落的原因：[MangaAiOcrRejection] 之外的两种是条目本身写错。
enum MangaBlockTextRejection {
  /// 下标不是这一页有的块，或文字不是字符串。
  invalidEntry,

  /// 同一块交了不止一次：只认第一条。
  duplicate,

  /// 占位标记少了、多了、写坏了，或与旁边的字连成了别的词。
  markerMismatch,
  empty,
  tooLong,
  otherBlock;

  static MangaBlockTextRejection of(MangaAiOcrRejection reason) =>
      switch (reason) {
        MangaAiOcrRejection.empty => empty,
        MangaAiOcrRejection.tooLong => tooLong,
        MangaAiOcrRejection.otherBlock => otherBlock,
      };
}

typedef MangaBlockTextChange = ({int index, String before, String after});
typedef MangaBlockTextReject = ({
  Object? index,
  Object? text,
  MangaBlockTextRejection reason,
});

/// 一页的修订结果。[page] = 落完之后的那一页（没有改动时就是原来的对象）。
class MangaPageTextEdit {
  const MangaPageTextEdit({
    required this.page,
    required this.changed,
    required this.unchanged,
    required this.rejected,
  });

  final MokuroImage page;
  final List<MangaBlockTextChange> changed;

  /// 文字与现在一样、没有动的块。
  final List<int> unchanged;
  final List<MangaBlockTextReject> rejected;
}

/// 一块的文字（各行用 `\n` 分开）。
String mangaBlockText(MokuroBlock block) => block.lines.join('\n');

/// 给外部看的一块文字：受保护的词换成占位标记。词可能跨行印，所以有命中的块按整块认、
/// 不再给分行（与大模型重读的纯文字请求相同）；没有命中的照常分行。
String maskedMangaBlockText(MokuroBlock block, SettingMap settings) {
  for (final String joint in const <String>['', ' ']) {
    final String whole = block.lines.join(joint);
    final String masked = settings.mask(whole);
    if (masked != whole) return masked;
  }
  return mangaBlockText(block);
}

/// 这一页有没有受保护的词。有就不能把页图给出去：图上印着原词。
bool mangaPageHasMaskedText(MokuroImage page, SettingMap settings) =>
    !settings.isEmpty &&
    page.blocks.any(
      (MokuroBlock b) => maskedMangaBlockText(b, settings) != mangaBlockText(b),
    );

/// 把 [entries] 落进 [page]。交来的文字里的占位标记（[maskedMangaBlockText] 给出去的）逐块
/// 守恒，落盘还原成原词；结果里的文字仍是遮住的样子，退回的条目照交来的原样回。任何块都能改（含 PDF 文字层的块与大模型读过的块）；没过校验
/// 的条目原样留着旧文字、列进 [MangaPageTextEdit.rejected]。
MangaPageTextEdit editMangaPageTexts(
  MokuroImage page,
  List<MangaBlockTextInput> entries, {
  SettingMap settings = SettingMap.empty,
}) {
  final int count = page.blocks.length;
  final List<MangaBlockTextReject> rejected = <MangaBlockTextReject>[];
  final Set<int> seen = <int>{};
  final Map<int, String> submitted = <int, String>{};
  final List<Map<String, Object?>> wire = <Map<String, Object?>>[];
  for (final MangaBlockTextInput e in entries) {
    final Object? raw = e.index;
    final int? index = raw is int ? raw : int.tryParse('$raw');
    if (index == null || index < 0 || index >= count || e.text is! String) {
      rejected.add((
        index: raw,
        text: e.text,
        reason: MangaBlockTextRejection.invalidEntry,
      ));
      continue;
    }
    if (!seen.add(index)) {
      rejected.add((
        index: index,
        text: e.text,
        reason: MangaBlockTextRejection.duplicate,
      ));
      continue;
    }
    final String text = e.text! as String;
    final String? restored = _restored(page.blocks[index], text, settings);
    if (restored == null) {
      rejected.add((
        index: index,
        text: text,
        reason: MangaBlockTextRejection.markerMismatch,
      ));
      continue;
    }
    submitted[index] = text;
    // 大模型回复的编号从 1 起。
    wire.add(<String, Object?>{'id': index + 1, 'text': restored});
  }
  final Map<int, String> texts = <int, String>{
    for (final MapEntry<int, String> e in parseMangaAiOcrReply(
      jsonEncode(<String, Object?>{'blocks': wire}),
      count: count,
    )!.entries)
      e.key - 1: e.value,
  };
  final List<String> untouched = <String>[
    for (int i = 0; i < count; i++)
      if (!texts.containsKey(i)) page.blocks[i].lines.join(),
  ];
  final List<MokuroBlock> blocks = List<MokuroBlock>.of(page.blocks);
  final List<MangaBlockTextChange> changed = <MangaBlockTextChange>[];
  final List<int> unchanged = <int>[];
  for (final int index in texts.keys.toList()..sort()) {
    final String text = texts[index]!;
    final MokuroBlock block = page.blocks[index];
    final MokuroBlock next = _applied(block, text);
    if (_sameText(block, next, text)) {
      unchanged.add(index);
      continue;
    }
    // 规整空白会不会把还原出来的词改得认不出来（词里本来有空格的）。
    if (!_keepsMasked(submitted[index]!, next, settings)) {
      rejected.add((
        index: index,
        text: submitted[index],
        reason: MangaBlockTextRejection.markerMismatch,
      ));
      continue;
    }
    final MangaAiOcrRejection? reason = checkMangaAiOcrText(
      text,
      block: block,
      batchmates: <String>[
        for (final int other in texts.keys)
          if (other != index) page.blocks[other].lines.join(),
      ],
      nearby: untouched,
    );
    if (reason != null) {
      rejected.add((
        index: index,
        text: submitted[index],
        reason: MangaBlockTextRejection.of(reason),
      ));
      continue;
    }
    blocks[index] = next;
    changed.add((
      index: index,
      before: maskedMangaBlockText(block, settings),
      after: maskedMangaBlockText(next, settings),
    ));
  }
  return MangaPageTextEdit(
    page: changed.isEmpty
        ? page
        : MokuroImage(url: page.url, size: page.size, blocks: blocks),
    changed: changed,
    unchanged: unchanged,
    rejected: rejected,
  );
}

/// 交来的 [text] 还原成原词；占位标记与给出去的对不上时为 null。
String? _restored(MokuroBlock block, String text, SettingMap settings) {
  if (settings.isEmpty) return text;
  final String given = maskedMangaBlockText(block, settings);
  if (!settings.keepsMarkers(settings.mask(given), text) ||
      !settings.restoresCleanly(text)) {
    return null;
  }
  return settings.restore(text, original: true);
}

bool _keepsMasked(String submitted, MokuroBlock next, SettingMap settings) =>
    settings.isEmpty ||
    settings.counts(submitted).isEmpty ||
    settings.keepsMarkers(
      settings.mask(submitted),
      maskedMangaBlockText(next, settings),
    );

/// 落一块。比大模型重读多管两件事：PDF 文字层的块改完仍是文字层的块（不带这个记号，写回
/// 时盘上旧的文字层会把它盖回去）；没有行框的块（mokuro 导入）照交来的分行存。
MokuroBlock _applied(MokuroBlock block, String text) {
  final MokuroBlock next = applyMangaAiOcrText(block, text);
  final List<String> lines = _submittedLines(text);
  final bool keepLines = next.linesCoords == null && lines.length > 1;
  if (!block.pdfTextLayer && !keepLines) return next;
  return MokuroBlock(
    rectangle: next.rectangle,
    isVertical: next.isVertical,
    fontSize: next.fontSize,
    zIndex: next.zIndex,
    lines: keepLines ? lines : next.lines,
    linesCoords: next.linesCoords,
    regions: keepLines ? null : next.regions,
    confidence: next.confidence,
    aiRecognized: next.aiRecognized,
    pdfTextLayer: block.pdfTextLayer,
  );
}

List<String> _submittedLines(String text) => <String>[
  for (final String line in text.split('\n'))
    if (normalizeMangaAiOcrLine(line) case final String l when l.isNotEmpty) l,
];

/// 字一样就是没改。没分行交来的整句不算改了分行；分了行的，行也要一样。
bool _sameText(MokuroBlock block, MokuroBlock next, String text) {
  if (next.lines.join() != block.lines.join()) return false;
  if (_submittedLines(text).length < 2) return true;
  if (next.lines.length != block.lines.length) return false;
  for (int i = 0; i < next.lines.length; i++) {
    if (next.lines[i] != block.lines[i]) return false;
  }
  return true;
}
