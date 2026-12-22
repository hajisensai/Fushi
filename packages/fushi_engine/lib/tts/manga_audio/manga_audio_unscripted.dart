/// 漫画有声里「页上有字、演出稿里却没有它」的判据与补法。
///
/// 生成只念演出稿里的句子（`manga_audio_render_plan.dart`）：AI 标注失败或从没标过
/// 的页，成品里就是静音。这里是这件事的**唯一**判据（[mangaUnscriptedPages]）与**唯一**
/// 补法（[fillMangaPagesByHand]）：复核页的单页 / 整批手工标注、制作台生成前的提醒、
/// 工作台状态、控制通道的生成回执都用这一份，不各自另算。
///
/// 「该念的块」（[mangaOpenBlocks]）：文字不是空白、不是页面印着的注音（注音跟着底本那句
/// 念，见 `manga_ruby.dart`）、还没归进该页任何一句。注音块单独剩下不算：它的底本已经
/// 进稿就会按注音念，底本没进稿时底本本身就是该念的块。
///
/// 已标注的页（[MangaAudioScript.annotatedPages]）不算没进稿，哪怕一句都没有：那是标注
/// 判过「这页没有要念的」（拟声词、空白页）或用户手工标过，不是漏了。
library;

import 'package:fushi_engine/media/manga/manga_ruby.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 一页里该念、但还没归进任何一句的块（OCR 顺序）。[claimed] 是该页已有句子占用的块，
/// [ruby] 是该页的注音（[detectMangaPageRuby]）。
List<int> mangaOpenBlocks(
  List<MokuroBlock> blocks, {
  required Set<int> claimed,
  required MangaPageRuby ruby,
}) => <int>[
  for (int b = 0; b < blocks.length; b++)
    if (!claimed.contains(b) && !ruby.isRuby(b) && _hasText(blocks[b])) b,
];

/// 一页里该念、但还没归进任何一句的块（[mangaOpenBlocks]），注音现算：判注音要两两比
/// 几何，连一个没占用的非空块都没有时不判。
List<int> mangaOpenBlocksOnPage(List<MokuroBlock> blocks, Set<int> claimed) =>
    blocks.indexed.any(
      ((int, MokuroBlock) e) => !claimed.contains(e.$1) && _hasText(e.$2),
    )
    ? mangaOpenBlocks(
        blocks,
        claimed: claimed,
        ruby: detectMangaPageRuby(blocks),
      )
    : const <int>[];

bool _hasText(MokuroBlock block) =>
    block.lines.any((String line) => line.trim().isNotEmpty);

/// 页 → 该页已有句子占用的块。
Map<int, Set<int>> mangaClaimedBlocksByPage(MangaAudioScript script) {
  final Map<int, Set<int>> out = <int, Set<int>>{};
  for (final MangaScriptLine l in script.lines) {
    (out[l.page] ??= <int>{}).addAll(l.blocks);
  }
  return out;
}

/// 有该念的块、却没标注过的页（0 起，升序）。生成时这些页是静音。
///
/// 调用方先确认演出稿没过期（OCR 重跑过时块下标对不上，整卷要重新标注，生成也会拒绝；
/// 见 `MangaAudioScript.freshness`）。
List<int> mangaUnscriptedPages(
  MangaAudioScript script,
  List<List<MokuroBlock>> pageBlocks,
) {
  final Map<int, Set<int>> claimed = mangaClaimedBlocksByPage(script);
  final List<int> out = <int>[];
  for (int p = 0; p < pageBlocks.length; p++) {
    if (script.annotatedPages.contains(p)) continue;
    if (mangaOpenBlocksOnPage(
      pageBlocks[p],
      claimed[p] ?? const <int>{},
    ).isNotEmpty) {
      out.add(p);
    }
  }
  return out;
}

/// 手工补稿的结果：每页补了几句（页 0 起，升序；补了 0 句的页也在，它同样记成已标注）。
class MangaHandFill {
  MangaHandFill(Map<int, int> linesByPage)
    : linesByPage = Map<int, int>.unmodifiable(linesByPage);

  final Map<int, int> linesByPage;

  /// 处理过的页（0 起，升序）。
  List<int> get pages => linesByPage.keys.toList()..sort();

  /// 补了句子的页（0 起，升序）。
  List<int> get filledPages => <int>[
    for (final int p in pages)
      if (linesByPage[p]! > 0) p,
  ];

  /// 一共补了几句。
  int get lines => linesByPage.values.fold<int>(0, (int sum, int n) => sum + n);
}

/// 手工标注 [pages]（0 起；越界的忽略）：每个该念的块（[mangaOpenBlocks]）一句，按 OCR
/// 顺序，说话人不明、说出口，来源记为用户（之后重标保留，在复核界面逐句改）；注音块
/// 跟进底本那句（合成时底本按它念）。补出的句子排在该页已有句子之后；该页记成已标注。
/// [engineSignature]：演出稿还没有 OCR 签名时记上当前的（第一次就手工标时）。
///
/// 这些句子不配声音指派也会念：说话人不明走作品默认声音。失败账本由调用方按
/// [MangaHandFill.pages] 清。
MangaHandFill fillMangaPagesByHand(
  MangaAudioScript script,
  List<List<MokuroBlock>> pageBlocks,
  Iterable<int> pages, {
  String? engineSignature,
}) {
  final List<int> targets = <int>{
    for (final int p in pages)
      if (p >= 0 && p < pageBlocks.length) p,
  }.toList()..sort();
  final Map<int, Set<int>> claimedByPage = mangaClaimedBlocksByPage(script);
  final Map<int, int> added = <int, int>{};
  for (final int page in targets) {
    final List<MokuroBlock> blocks = pageBlocks[page];
    final Set<int> claimed = claimedByPage[page] ?? const <int>{};
    final MangaPageRuby ruby = detectMangaPageRuby(blocks);
    final List<MangaScriptLine> lines = <MangaScriptLine>[
      for (final int b in mangaOpenBlocks(blocks, claimed: claimed, ruby: ruby))
        MangaScriptLine(
          page: page,
          blocks: <int>[
            b,
            for (final MapEntry<int, int> e in ruby.baseOfRuby.entries)
              if (e.value == b && !claimed.contains(e.key)) e.key,
          ],
          speaker: kTtsUnknown,
          kind: CastLineKind.spoken,
          source: TtsCastSource.user,
        ),
    ];
    final int at = script.lines.lastIndexWhere(
      (MangaScriptLine l) => l.page <= page,
    );
    script.lines.insertAll(at + 1, lines);
    script.annotatedPages.add(page);
    added[page] = lines.length;
  }
  if (targets.isNotEmpty && engineSignature != null) {
    script.engineSignature ??= engineSignature;
  }
  return MangaHandFill(added);
}
