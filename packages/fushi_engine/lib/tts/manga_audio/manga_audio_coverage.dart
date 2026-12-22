/// 漫画有声演出稿的**覆盖**：已标注的页上，哪些 OCR 文字块没归进任何一句（生成时它们
/// 一个字都不会念，也没有任何提示）。这是这件事的**唯一**判据（[mangaScriptCoverage]）：
/// `tts script` / `tts page`、控制通道的演出稿摘要、工作台「演出稿」一步都用这一份。
///
/// 与「没进稿的页」（页上有字、整页还没标注过；`mangaUnscriptedPages`）互补
/// 不重叠：那边管整页漏标，这里只看**已标注的页**里漏掉的块。块是不是「该念」与那边同
/// 一份判据（[mangaOpenBlocksOnPage]）；不读类型的句子也算归过：标注判过它不念。
///
/// 没归进句子的块里有大量杂讯（页码、拟声词碎片、OCR 认花的外文乱码），按内容语言粗分
/// （[MangaUncoveredKind]）：只有 [MangaUncoveredKind.speech] 像台词，界面与摘要先报它；
/// 其余照样列出，免得启发式误判时用户看不见。这里只报告，不补句子。
library;

import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/models/content_language.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_unscripted.dart';

/// 没归进句子的块像什么（粗分，按文字判，不看几何）。
enum MangaUncoveredKind {
  /// 像台词：至少两个字母（哪些文字算，按这一卷的内容语言定，见 [mangaSpeechIsCjk]）。
  speech('speech'),

  /// 只有一个字母（「ッ」「あ」「A」这类拟声碎片或小字）。
  short('short'),

  /// 没有字母或数字，全是标点 / 符号（「……」「！？」「♡」）。
  symbols('symbols'),

  /// 只有数字（与标点）：页码、编号。
  digits('digits'),

  /// 只有内容语言用不到的文字（与数字、标点）：日文 / 中文 / 韩文漫画里的拉丁字母等，
  /// 多是 OCR 把拟声词 / 花纹认成的乱码。
  foreign('foreign');

  const MangaUncoveredKind(this.wire);

  /// 线上 / 命令行用的名字。
  final String wire;
}

/// 一个没归进句子的块。
class MangaUncoveredBlock {
  const MangaUncoveredBlock({
    required this.page,
    required this.block,
    required this.text,
    required this.kind,
  });

  /// 页（0 起）。
  final int page;

  /// 块在该页的 OCR 下标。
  final int block;

  /// 块的文字（各行直接拼起来，去掉首尾空白）。
  final String text;
  final MangaUncoveredKind kind;

  bool get likelySpeech => kind == MangaUncoveredKind.speech;
}

/// 一页里没归进句子的块（OCR 顺序）。
class MangaUncoveredPage {
  const MangaUncoveredPage({required this.page, required this.blocks});

  /// 页（0 起）。
  final int page;
  final List<MangaUncoveredBlock> blocks;

  /// 其中像台词的块。
  List<MangaUncoveredBlock> get speech => <MangaUncoveredBlock>[
    for (final MangaUncoveredBlock b in blocks)
      if (b.likelySpeech) b,
  ];
}

/// 一卷演出稿的覆盖：已标注、且有没归进句子的块的页（页序升序）。
class MangaScriptCoverage {
  const MangaScriptCoverage(this.pages);

  static const MangaScriptCoverage empty = MangaScriptCoverage(
    <MangaUncoveredPage>[],
  );

  final List<MangaUncoveredPage> pages;

  /// 没归进句子的块总数。
  int get blocks =>
      pages.fold<int>(0, (int n, MangaUncoveredPage p) => n + p.blocks.length);

  /// 其中像台词的块数。
  int get speechBlocks =>
      pages.fold<int>(0, (int n, MangaUncoveredPage p) => n + p.speech.length);

  /// 有像台词的块的页（0 起，升序）。
  List<int> get speechPages => <int>[
    for (final MangaUncoveredPage p in pages)
      if (p.speech.isNotEmpty) p.page,
  ];

  /// 第 [page] 页（0 起）没归进句子的块；没有时为空。
  List<MangaUncoveredBlock> blocksOn(int page) {
    for (final MangaUncoveredPage p in pages) {
      if (p.page == page) return p.blocks;
    }
    return const <MangaUncoveredBlock>[];
  }
}

/// 算 [script] 在 [pageBlocks]（逐页 OCR 块）上的覆盖：只看已标注的页
/// （[MangaAudioScript.annotatedPages]）；页码越界的标注忽略。[language] 是这一卷的内容
/// 语言（没声明时传 null，按卷里的文字判，见 [mangaSpeechIsCjk]）。
///
/// 调用方先确认演出稿没过期（OCR 重跑过时块下标对不上，整卷要重新标注；见
/// `MangaAudioScript.freshness`）——过期的稿子算出来的覆盖没有意义。
MangaScriptCoverage mangaScriptCoverage(
  MangaAudioScript script,
  List<List<MokuroBlock>> pageBlocks, {
  required String? language,
}) {
  final Map<int, Set<int>> claimed = mangaClaimedBlocksByPage(script);
  final List<int> annotated = <int>[
    for (final int p in script.annotatedPages)
      if (p >= 0 && p < pageBlocks.length) p,
  ]..sort();
  final bool cjk = mangaSpeechIsCjk(language, pageBlocks);
  final List<MangaUncoveredPage> pages = <MangaUncoveredPage>[];
  for (final int page in annotated) {
    final List<MokuroBlock> blocks = pageBlocks[page];
    final List<MangaUncoveredBlock> out = <MangaUncoveredBlock>[
      for (final int b in mangaOpenBlocksOnPage(
        blocks,
        claimed[page] ?? const <int>{},
      ))
        MangaUncoveredBlock(
          page: page,
          block: b,
          text: _textOf(blocks[b]),
          kind: mangaUncoveredKindOf(_textOf(blocks[b]), cjk: cjk),
        ),
    ];
    if (out.isNotEmpty) {
      pages.add(MangaUncoveredPage(page: page, blocks: out));
    }
  }
  return MangaScriptCoverage(pages);
}

String _textOf(MokuroBlock block) => block.lines.join().trim();

/// 台词用假名 / 汉字 / 韩文写的内容语言（主语言子标签，见 [contentLanguageKey]）。
const Set<String> _kCjkLanguages = <String>{
  'ja',
  'zh',
  'ko',
  'cmn',
  'yue',
  'wuu',
  'nan',
  'hak',
  'lzh',
};

/// 有标签但没说是哪种语言：和没声明一样按文字判。
const Set<String> _kUndeterminedLanguages = <String>{'mul', 'mis', 'zxx'};

/// 这一卷的台词是不是用假名 / 汉字 / 韩文写的。[language] 声明了就按它；没声明
/// （本地导入的卷大多没有）时看全卷 OCR 文字里哪一类字母多——日文漫画里零星的拉丁
/// 字母乱码、英文漫画里没翻译的日文拟声词都改不了多数。
bool mangaSpeechIsCjk(String? language, List<List<MokuroBlock>> pageBlocks) {
  final String key = contentLanguageKey(language);
  if (key.isNotEmpty && !_kUndeterminedLanguages.contains(key)) {
    return _kCjkLanguages.contains(key);
  }
  int cjk = 0, other = 0;
  for (final List<MokuroBlock> blocks in pageBlocks) {
    for (final MokuroBlock block in blocks) {
      final ({int cjk, int other, int digits}) n = _count(_textOf(block));
      cjk += n.cjk;
      other += n.other;
    }
  }
  return cjk >= other;
}

/// 按文字粗分一个没归进句子的块（见 [MangaUncoveredKind]）。[cjk]：这一卷的台词用
/// 假名 / 汉字 / 韩文写（[mangaSpeechIsCjk]）——这时别的文字多是认花了的拟声词，算
/// 杂讯；否则任何文字的字母都算台词（英文、俄文、泰文、阿拉伯文……，以及没翻译的原文）。
MangaUncoveredKind mangaUncoveredKindOf(String text, {required bool cjk}) {
  final ({int cjk, int other, int digits}) n = _count(text);
  final int speech = cjk ? n.cjk : n.cjk + n.other;
  if (speech >= 2) return MangaUncoveredKind.speech;
  if (speech == 1) return MangaUncoveredKind.short;
  if (n.other > 0) return MangaUncoveredKind.foreign;
  if (n.digits > 0) return MangaUncoveredKind.digits;
  return MangaUncoveredKind.symbols;
}

({int cjk, int other, int digits}) _count(String text) {
  int cjk = 0, other = 0, digits = 0;
  for (final int rune in text.runes) {
    if (_isCjkLetter(rune)) {
      cjk++;
    } else if (_isDigit(rune)) {
      digits++;
    } else if (_letter.hasMatch(String.fromCharCode(rune))) {
      other++;
    }
  }
  return (cjk: cjk, other: other, digits: digits);
}

/// 字母（任何文字），不含 \p{Lm}：长音符「ー」单独出现是拟声 / 符号。
final RegExp _letter = RegExp(r'[\p{Lu}\p{Ll}\p{Lt}\p{Lo}]', unicode: true);

/// 假名（含半角片假名）、汉字（含扩展区与兼容汉字）、韩文音节 / 字母。长音符「ー」与
/// 中点不算（它们单独出现是拟声 / 符号）。
bool _isCjkLetter(int r) =>
    (r >= 0x3041 && r <= 0x3096) || // 平假名
    (r >= 0x30A1 && r <= 0x30FA) || // 片假名
    (r >= 0x31F0 && r <= 0x31FF) || // 片假名音标扩展
    (r >= 0xFF66 && r <= 0xFF9D) || // 半角片假名
    (r >= 0x3400 && r <= 0x4DBF) || // CJK 扩展 A
    (r >= 0x4E00 && r <= 0x9FFF) || // CJK 统一汉字
    (r >= 0xF900 && r <= 0xFAFF) || // CJK 兼容汉字
    (r >= 0x20000 && r <= 0x323AF) || // CJK 扩展 B 及以后
    r == 0x3005 || // 々
    (r >= 0xAC00 && r <= 0xD7A3) || // 韩文音节
    (r >= 0x1100 && r <= 0x11FF) || // 韩文字母
    (r >= 0x3131 && r <= 0x318E); // 韩文兼容字母

bool _isDigit(int r) =>
    (r >= 0x30 && r <= 0x39) ||
    (r >= 0xFF10 && r <= 0xFF19) || // 全角数字
    (r >= 0x2460 && r <= 0x2473); // ①..⑳
