/// 已入库的漫画卷，来源里的内容变了（加页 / 删页 / 换图 / 换包）：用来源的新版本就地
/// 更新，保留旧版本上的 OCR 结果与一切按页记的位置（反馈 deFNprtjZ6）。
///
/// 页在两个版本之间按**图的内容**对应，不按页号、也不只按文件名：中间插一页、后面的
/// 文件顺次改名时，`005.jpg` 在新版本里是另一张图。内容相同的页才搬 OCR 结果（文字框
/// 是按那张图的像素量的）；只有文件名相同、图换过的页只当作「同一个位置」，进度 / 书签
/// 跟着走，OCR 不搬。有声漫画的台词与声音是按内容做的，只跟着内容相同的页走
/// （[MangaPageMatch]，`manga_audio_page_update.dart`）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Int32List;

import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:drift/drift.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show FavoriteSentenceRepository, kFavoriteSentenceSourceManga;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/manga/manga_page_identity.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart'
    show kMangaOcrOutDirName, kMangaOcrOutputFileName;
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart'
    show mangaPayloadOcrSignature;

/// 旧页在新版本里是什么。四种情况对「挂在这一页上的东西还算不算数」给出不同答案：
/// 位置类（进度 / 书签 / 收藏句）前三种都跟着走；按这一页的**内容**做出来的（有声漫画的
/// 台词与声音）只有 [same] 才跟着走（BUG-6339）。
enum MangaPageMatch {
  /// 同一张图，文字框也原样（个数与位置都没变，块下标仍指着同一个框）。
  same,

  /// 同一张图，但新版本带来了另一套文字框：按块下标锚定的东西对不上了。
  reboxed,

  /// 只是文件名相同，图换过。
  replaced,

  /// 新版本里没有这一页了。
  gone,
}

/// 旧版本的页 → 新版本的页。
final class MangaPageRelocation {
  MangaPageRelocation({
    required this.newIndexOfOld,
    required this.matches,
    required this.newPageCount,
  }) : assert(
         newIndexOfOld.length == matches.length,
         'every old page needs both its new index and its match kind',
       );

  /// 下标 = 旧页号；null = 那一页在新版本里没有了。
  final List<int?> newIndexOfOld;

  /// 下标 = 旧页号；与 [newIndexOfOld] 一一对应（[MangaPageMatch.gone] ⇔ null）。
  final List<MangaPageMatch> matches;
  final int newPageCount;

  int get oldPageCount => newIndexOfOld.length;

  MangaPageMatch matchOf(int page) =>
      page < 0 || page >= matches.length ? MangaPageMatch.gone : matches[page];

  /// 旧页 [page] 的内容在新版本里的页号；图换过 / 文字框变了 / 没了都是 null。
  int? sameContentPageOf(int page) =>
      matchOf(page) == MangaPageMatch.same ? newIndexOfOld[page] : null;

  /// 旧页 [page] 占的位置在新版本里的页号（图可能换过）；没了为 null。
  int? slotOf(int page) =>
      page < 0 || page >= newIndexOfOld.length ? null : newIndexOfOld[page];

  /// 页号与内容都没有任何变化。
  bool get isIdentity {
    if (newPageCount != oldPageCount) return false;
    for (int i = 0; i < oldPageCount; i++) {
      if (newIndexOfOld[i] != i || matches[i] != MangaPageMatch.same) {
        return false;
      }
    }
    return true;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'new': newIndexOfOld,
    'match': <String>[for (final MangaPageMatch m in matches) m.name],
    'count': newPageCount,
  };

  static MangaPageRelocation fromJson(Object? raw) {
    if (raw case {
      'new': final List<Object?> pages,
      'match': final List<Object?> kinds,
      'count': final int count,
    } when pages.length == kinds.length) {
      return MangaPageRelocation(
        newIndexOfOld: <int?>[for (final Object? v in pages) v as int?],
        matches: <MangaPageMatch>[
          for (final Object? k in kinds) MangaPageMatch.values.byName('$k'),
        ],
        newPageCount: count,
      );
    }
    throw const FormatException('not a manga page relocation');
  }

  /// 两个版本有没有任何一页对得上。
  bool get related => newIndexOfOld.any((int? page) => page != null);

  /// 旧页 [page] 在新版本里的页号。那一页没有了就落到它后面最近一张还在的页，后面都
  /// 没有再往前找；旧页表里没有的页号（页表读不出来）只夹到新版本的范围内。
  int pageOf(int page) {
    final int last = newPageCount - 1;
    if (page < 0) return 0;
    if (page >= newIndexOfOld.length) return page > last ? last : page;
    for (int i = page; i < newIndexOfOld.length; i++) {
      if (newIndexOfOld[i] case final int found) return found;
    }
    for (int i = page - 1; i >= 0; i--) {
      if (newIndexOfOld[i] case final int found) return found;
    }
    return page > last ? last : page;
  }
}

/// 一页图的身份（字节内容）：退下来的那一页以后又回来时凭它认出来。
typedef MangaPageImage = ({int size, String sha256});

/// 旧版本里的一页（图的身份 + 文字框）：换页时只给内容不再是原来那样的页算出来，之后跟着
/// 退下来的有声内容一起存着（`manga_audio_retired.dart`）。
final class MangaArchivedPage {
  const MangaArchivedPage({required this.image, required this.page});

  /// 页图读不到为 null（那一页回来了也认不出）。
  final MangaPageImage? image;

  /// 那一页在旧 `manga.json` 里的样子。
  final MokuroImage page;

  Map<String, Object?> toJson() => <String, Object?>{
    if (image case final MangaPageImage i) ...<String, Object?>{
      'size': i.size,
      'sha256': i.sha256,
    },
    'page':
        (mangaPayloadToJson(
                  MokuroPayload(images: <MokuroImage>[page]),
                )['pages']!
                as List<Object?>)
            .single,
  };

  static MangaArchivedPage? fromJson(Object? raw) {
    if (raw is! Map || raw['page'] is! Map) return null;
    final Object? size = raw['size'];
    final Object? digest = raw['sha256'];
    final List<MokuroImage> pages = parseMangaJson(
      jsonEncode(<String, Object?>{
        'pages': <Object?>[raw['page']],
      }),
    ).images;
    return pages.isEmpty
        ? null
        : MangaArchivedPage(
            image: size is int && digest is String
                ? (size: size, sha256: digest)
                : null,
            page: pages.single,
          );
  }
}

/// [carryMangaVolumeState] 的结果：页的对应关系，加上按旧页表做出来的东西（有声漫画的
/// 演出稿与成品，见 `manga_audio_page_update.dart`）换到新页表时要用的旧版本信息。
final class MangaVolumeCarry {
  const MangaVolumeCarry({
    required this.pages,
    required this.oldOcrSignature,
    required this.newOcrSignature,
    required this.retiredPages,
    required this.returned,
  });

  final MangaPageRelocation pages;

  /// 换之前 / 换之后 `manga.json` 的 OCR 签名（`mangaPayloadOcrSignature`）。
  final String oldOcrSignature;
  final String newOcrSignature;

  /// 内容不再是原来那样的旧页（[MangaPageMatch.same] 以外）。旧的书目录换掉之后就再也
  /// 取不到了，退下来的台词靠它留住原文，那一页回来时靠它认出来。
  final Map<int, MangaArchivedPage> retiredPages;

  /// 以前退下来的页（`archived` 的键）→ 新版本里图与文字框都和它一样的页（升序）。
  final Map<String, List<int>> returned;
}

/// 把 [oldDir]（书目录现有的版本）上的成果并进 [stagedDir]（刚备好的新版本，还没落位）：
///
/// - 内容相同的页：新版本没带文字的，搬旧的 OCR 结果；页图沿用旧文件的修改时间，按
///   「大小 + 修改时间」认页的逐页 OCR 缓存因此继续有效；
/// - 新来的页与 [archived]（以前几次更新退下来的页）里某一页是同一张图：没带文字的，把那一
///   页当时的文字框放回去，并记进 [MangaVolumeCarry.returned]；
/// - 页图与 `manga.json` 之外的附属文件（逐页 OCR 缓存、用户换的封面……）原样带过去。
///
/// 只读 [oldDir]。全是同步磁盘 IO（逐页比字节）：生产经
/// [carryMangaVolumeStateInBackground]。
MangaVolumeCarry carryMangaVolumeState({
  required String oldDir,
  required String stagedDir,
  Map<String, MangaArchivedPage> archived = const <String, MangaArchivedPage>{},
}) {
  final File stagedJson = File(
    p.join(stagedDir, MangaStorage.kMangaJsonFileName),
  );
  final MokuroPayload incoming = parseMangaJson(stagedJson.readAsStringSync());
  final MokuroPayload existing = _payloadOrEmpty(
    File(p.join(oldDir, MangaStorage.kMangaJsonFileName)),
  );
  final List<_PageFile> oldPages = _pageFiles(oldDir, existing);
  final List<_PageFile> newPages = _pageFiles(stagedDir, incoming);
  // 1. 内容相同的页，按顺序对应（见 [_matchContent]）。
  final List<int?> oldOfNew = _matchContent(oldPages, newPages);
  final List<int?> newOfOld = List<int?>.filled(oldPages.length, null);
  for (int i = 0; i < oldOfNew.length; i++) {
    if (oldOfNew[i] case final int old) newOfOld[old] = i;
  }
  final Map<String, int> oldById = <String, int>{};
  for (int i = 0; i < oldPages.length; i++) {
    oldById.putIfAbsent(oldPages[i].id, () => i);
  }
  final List<MokuroImage> images = <MokuroImage>[
    for (int i = 0; i < incoming.images.length; i++)
      if (oldOfNew[i] case final int old
          when incoming.images[i].blocks.isEmpty &&
              existing.images[old].blocks.isNotEmpty)
        _withBlocks(incoming.images[i], existing.images[old].blocks)
      else
        incoming.images[i],
  ];
  final Map<String, List<int>> returned = _findReturned(
    archived: archived,
    pages: newPages,
    images: images,
    linked: oldOfNew,
    unchanged: <bool>[
      for (int i = 0; i < images.length; i++)
        if (oldOfNew[i] case final int old)
          _sameBoxes(existing.images[old].blocks, images[i].blocks)
        else
          false,
    ],
  );
  final bool carriedAny =
      returned.isNotEmpty || oldOfNew.any((int? old) => old != null);
  final List<MangaPageMatch> matches = <MangaPageMatch>[
    for (int old = 0; old < oldPages.length; old++)
      switch (newOfOld[old]) {
        null => MangaPageMatch.gone,
        final int page =>
          _sameBoxes(existing.images[old].blocks, images[page].blocks)
              ? MangaPageMatch.same
              : MangaPageMatch.reboxed,
      },
  ];
  for (int i = 0; i < newPages.length; i++) {
    final int? old = oldOfNew[i];
    if (old != null && newPages[i].id == oldPages[old].id) {
      _keepModifiedTime(from: oldPages[old].file, to: newPages[i].file);
    }
  }
  // 逐页缓存与整卷 OCR 收尾都按「页名 + 大小 + 修改时间」认页（[MangaOcrPageKey]）。
  // 换过的图偏偏三样全同（等尺寸的无压缩图、整包同一时刻解出来的文件顺次改名）时，
  // 旧图的文字会被当成它的：这里已经逐字节比过，给它换一个修改时间。
  for (int i = 0; i < newPages.length; i++) {
    final int? sameName = oldById[newPages[i].id];
    if (sameName != null &&
        oldOfNew[i] != sameName &&
        !newPages[i].same(oldPages[sameName])) {
      _separateFrom(oldPages[sameName], newPages[i]);
    }
  }
  // 2. 同名、图换过：同一个位置，只供进度 / 书签对应。
  for (int i = 0; i < newPages.length; i++) {
    if (oldOfNew[i] != null) continue;
    final int? old = oldById[newPages[i].id];
    if (old != null && newOfOld[old] == null) {
      oldOfNew[i] = old;
      newOfOld[old] = i;
      matches[old] = MangaPageMatch.replaced;
    }
  }

  final MokuroPayload merged = MokuroPayload(
    images: images,
    ocr: incoming.ocr ?? (carriedAny ? existing.ocr : null),
    pdfTextLayerVersion:
        incoming.pdfTextLayerVersion ??
        (carriedAny ? existing.pdfTextLayerVersion : null),
  );
  stagedJson.writeAsStringSync(
    jsonEncode(mangaPayloadToJson(merged)),
    flush: true,
  );
  _carryAttachments(oldDir: oldDir, stagedDir: stagedDir);
  return MangaVolumeCarry(
    pages: MangaPageRelocation(
      newIndexOfOld: newOfOld,
      matches: matches,
      newPageCount: newPages.length,
    ),
    oldOcrSignature: mangaPayloadOcrSignature(existing),
    // 从落盘形状算：播放 / 标注核对的是读回来的 `manga.json`，不是内存里这一份。
    newOcrSignature: mangaPayloadOcrSignature(
      parseMangaJson(stagedJson.readAsStringSync()),
    ),
    retiredPages: <int, MangaArchivedPage>{
      for (int old = 0; old < matches.length; old++)
        if (matches[old] != MangaPageMatch.same)
          old: MangaArchivedPage(
            image: oldPages[old].identity,
            page: existing.images[old],
          ),
    },
    returned: returned,
  );
}

/// 两版都改动的那一段最多按这么大的表对齐（4000 × 4000 页，64 MB）；再大就只按内容 + 同名、
/// 内容 + 页序对，那种规模的卷不值得占几百兆内存。
const int _kMaxAlignCells = 4000 * 4000;

/// 新页 → 内容相同的旧页（下标 = 新页号，对不上为 null）。
///
/// 一卷里内容完全相同的页不止一张（连续的空白页、章节隔页）时，光看内容分不清谁是谁，按
/// **顺序**对应：取两版页表按内容的最长公共子序列，删掉一张空白页就不会让后面的空白页一张
/// 顶一张地错位；同样长时要文件名也相同的那种。顺序被打乱的页（真的挪了位置）不在公共子
/// 序列里，剩下的再按内容补：先认同名，再按页序。
List<int?> _matchContent(List<_PageFile> oldPages, List<_PageFile> newPages) {
  final List<int?> out = List<int?>.filled(newPages.length, null);
  final (List<int> oldKind, List<int> newKind) = _contentKinds(
    oldPages,
    newPages,
  );
  bool same(int i, int old) => newKind[i] >= 0 && newKind[i] == oldKind[old];
  bool identical(int i, int old) =>
      same(i, old) && newPages[i].id == oldPages[old].id;

  int head = 0;
  while (head < newPages.length &&
      head < oldPages.length &&
      identical(head, head)) {
    out[head] = head;
    head++;
  }
  int newEnd = newPages.length;
  int oldEnd = oldPages.length;
  while (newEnd > head && oldEnd > head && identical(newEnd - 1, oldEnd - 1)) {
    newEnd--;
    oldEnd--;
    out[newEnd] = oldEnd;
  }
  final int rows = newEnd - head;
  final int columns = oldEnd - head;
  if (rows * columns > 0 && rows * columns <= _kMaxAlignCells) {
    // 一次对应的分量压过全部同名加分之和：先要对得最多，再要同名。
    final int weight = rows + 1;
    final int stride = columns + 1;
    final Int32List best = Int32List((rows + 1) * stride);
    for (int i = rows - 1; i >= 0; i--) {
      for (int j = columns - 1; j >= 0; j--) {
        final int skipNew = best[(i + 1) * stride + j];
        final int skipOld = best[i * stride + j + 1];
        int value = skipNew > skipOld ? skipNew : skipOld;
        if (same(head + i, head + j)) {
          final int taken =
              best[(i + 1) * stride + j + 1] +
              weight +
              (identical(head + i, head + j) ? 1 : 0);
          if (taken > value) value = taken;
        }
        best[i * stride + j] = value;
      }
    }
    int i = 0;
    int j = 0;
    while (i < rows && j < columns) {
      final int here = best[i * stride + j];
      if (same(head + i, head + j) &&
          here ==
              best[(i + 1) * stride + j + 1] +
                  weight +
                  (identical(head + i, head + j) ? 1 : 0)) {
        out[head + i] = head + j;
        i++;
        j++;
      } else if (here == best[(i + 1) * stride + j]) {
        i++;
      } else {
        j++;
      }
    }
  }

  final Set<int> used = <int>{for (final int? old in out) ?old};
  for (final bool byName in const <bool>[true, false]) {
    final Map<Object, List<int>> free = <Object, List<int>>{};
    for (int old = 0; old < oldPages.length; old++) {
      if (used.contains(old) || oldKind[old] < 0) continue;
      final Object key = byName
          ? (oldKind[old], oldPages[old].id)
          : oldKind[old];
      (free[key] ??= <int>[]).add(old);
    }
    for (int i = 0; i < newPages.length; i++) {
      if (out[i] != null) continue;
      final List<int>? candidates =
          free[byName ? (newKind[i], newPages[i].id) : newKind[i]];
      if (candidates == null || candidates.isEmpty) continue;
      final int old = candidates.removeAt(0);
      out[i] = old;
      used.add(old);
    }
  }
  return out;
}

/// 两版页图按内容分类：同一类的字节完全相同。页图不在的为 -1，与谁都不同类。
(List<int>, List<int>) _contentKinds(
  List<_PageFile> oldPages,
  List<_PageFile> newPages,
) {
  // 只在两版都有的大小里逐字节比；别的大小不可能有对应的页。
  final Set<int> oldSizes = <int>{for (final _PageFile p in oldPages) p.size};
  final Map<int, List<(_PageFile, int)>> kinds =
      <int, List<(_PageFile, int)>>{};
  int next = 0;
  int kindOf(_PageFile page) {
    if (page.size < 0) return -1;
    final List<(_PageFile, int)> known = kinds[page.size] ??=
        <(_PageFile, int)>[];
    for (final (_PageFile first, int kind) in known) {
      if (page.same(first)) return kind;
    }
    known.add((page, next));
    return next++;
  }

  final Set<int> newSizes = <int>{for (final _PageFile p in newPages) p.size};
  return (
    <int>[
      for (final _PageFile page in oldPages)
        newSizes.contains(page.size) ? kindOf(page) : -1,
    ],
    <int>[
      for (final _PageFile page in newPages)
        oldSizes.contains(page.size) ? kindOf(page) : -1,
    ],
  );
}

/// 以前退下来的页在新版本里回来了没有。这次更新里没变过的页（[unchanged]）不算：它是另一张
/// 内容碰巧相同的页（空白页、隔页），不是退下来的那一页。对不上旧版本任何一页（[linked]）又没带文字框的页，
/// 把当时的文字框放回 [images]：台词锚在那一套框上，按图重新识别出来的可能是另一套。
Map<String, List<int>> _findReturned({
  required Map<String, MangaArchivedPage> archived,
  required List<_PageFile> pages,
  required List<MokuroImage> images,
  required List<int?> linked,
  required List<bool> unchanged,
}) {
  final Map<int, List<int>> bySize = <int, List<int>>{};
  for (int i = 0; i < pages.length; i++) {
    if (pages[i].size >= 0) (bySize[pages[i].size] ??= <int>[]).add(i);
  }
  final Map<int, MangaPageImage?> identities = <int, MangaPageImage?>{};
  final Map<String, List<int>> out = <String, List<int>>{};
  // 后退下来的在后面：同一张图退下来过几次，文字框以最近那一次的为准。
  for (final MapEntry<String, MangaArchivedPage> e
      in archived.entries.toList().reversed) {
    final MangaPageImage? image = e.value.image;
    if (image == null) continue;
    for (final int i in bySize[image.size] ?? const <int>[]) {
      if (unchanged[i]) continue;
      if (identities.putIfAbsent(i, () => pages[i].identity) != image) continue;
      if (linked[i] == null && images[i].blocks.isEmpty) {
        images[i] = _withBlocks(images[i], e.value.page.blocks);
      }
      if (_sameBoxes(images[i].blocks, e.value.page.blocks)) {
        (out[e.key] ??= <int>[]).add(i);
      }
    }
  }
  return out;
}

MokuroImage _withBlocks(MokuroImage page, List<MokuroBlock> blocks) =>
    MokuroImage(url: page.url, size: page.size, blocks: blocks);

/// 两组文字框是不是同一套（个数、顺序、位置都相同）：块下标在两边指着同一个框。文字
/// 不比——同一个框里改过错字，锚在它上面的台词照样是那一句。
bool _sameBoxes(List<MokuroBlock> a, List<MokuroBlock> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    final MokuroRect x = a[i].rectangle;
    final MokuroRect y = b[i].rectangle;
    if (x.left != y.left ||
        x.top != y.top ||
        x.right != y.right ||
        x.bottom != y.bottom) {
      return false;
    }
  }
  return true;
}

/// [carryMangaVolumeState] 放进后台 isolate 跑。
Future<MangaVolumeCarry> carryMangaVolumeStateInBackground({
  required String oldDir,
  required String stagedDir,
  Map<String, MangaArchivedPage> archived = const <String, MangaArchivedPage>{},
}) => runIsolateWithRoots<MangaVolumeCarry>(
  () => carryMangaVolumeState(
    oldDir: oldDir,
    stagedDir: stagedDir,
    archived: archived,
  ),
  debugName: 'manga-volume-update',
);

/// 卷 [bookUid] / [bookKey] 换了页表之后，把按页号记的位置迁到新页号：阅读进度、本地
/// 书签、收藏句。时间戳都不动（换坐标不是一次阅读）。
Future<void> relocateMangaPageAnchors({
  required FushiDatabase db,
  required String bookUid,
  required String bookKey,
  required MangaPageRelocation pages,
}) async {
  if (bookUid.isNotEmpty) {
    await MangaProgressStore(db).relocateVolumePages(
      bookUid: bookUid,
      pageOf: pages.pageOf,
      pageCount: pages.newPageCount,
    );
    final List<BookmarkRow> bookmarks = await (db.select(
      db.bookmarks,
    )..where((t) => t.bookUid.equals(bookUid) & t.chapterKey.isNull())).get();
    for (final BookmarkRow row in bookmarks) {
      final int page = pages.pageOf(row.sectionIndex);
      if (page == row.sectionIndex) continue;
      await (db.update(db.bookmarks)..where(
            (t) =>
                t.id.equals(row.id) & t.sectionIndex.equals(row.sectionIndex),
          ))
          .write(BookmarksCompanion(sectionIndex: Value<int>(page)));
    }
  }
  final FavoriteSentenceRepository favorites = FavoriteSentenceRepository(db);
  for (final FavoriteSentenceRow row
      in await db.getFavoriteSentenceRowsAnchoredInBook(
        bookKey,
        sources: const <String>{kFavoriteSentenceSourceManga},
      )) {
    final int page = pages.pageOf(row.sectionIndex!);
    if (page == row.sectionIndex) continue;
    await favorites.relocateAnchor(
      row,
      sectionIndex: page,
      normCharOffset: row.normCharOffset!,
      normCharLength: row.normCharLength,
    );
  }
}

/// 旧 `manga.json`；读不出 / 坏了按没有旧页表处理（内容照新版本落，没有成果可搬）。
MokuroPayload _payloadOrEmpty(File json) {
  try {
    return parseMangaJson(json.readAsStringSync());
  } on FileSystemException {
    return const MokuroPayload(images: <MokuroImage>[]);
  } on FormatException {
    return const MokuroPayload(images: <MokuroImage>[]);
  }
}

List<_PageFile> _pageFiles(String bookDir, MokuroPayload payload) =>
    <_PageFile>[
      for (final MokuroImage page in payload.images)
        _PageFile.of(bookDir, mangaPageId(page.url)),
    ];

final class _PageFile {
  _PageFile._(this.id, this.file, this.size);

  factory _PageFile.of(String bookDir, String id) {
    final File file = MangaStorage.destFile(bookDir, id);
    final FileStat stat = file.statSync();
    return _PageFile._(
      id,
      file,
      stat.type == FileSystemEntityType.file ? stat.size : -1,
    );
  }

  final String id;
  final File file;

  /// 字节数；页图不在为 -1（与谁都不同）。
  final int size;

  static const int _chunk = 1 << 20;

  MangaPageImage? get identity {
    if (size < 0) return null;
    Digest? digest;
    final ByteConversionSink hash = sha256.startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback(
        (List<Digest> done) => digest = done.single,
      ),
    );
    final RandomAccessFile input = file.openSync();
    try {
      for (int read = 0; read < size; read += _chunk) {
        hash.add(input.readSync(_chunk));
      }
    } finally {
      input.closeSync();
    }
    hash.close();
    return (size: size, sha256: '$digest');
  }

  bool same(_PageFile other) {
    if (size < 0 || size != other.size) return false;
    final RandomAccessFile a = file.openSync();
    try {
      final RandomAccessFile b = other.file.openSync();
      try {
        for (int read = 0; read < size; read += _chunk) {
          final Uint8List x = a.readSync(_chunk);
          final Uint8List y = b.readSync(_chunk);
          if (x.length != y.length) return false;
          for (int i = 0; i < x.length; i++) {
            if (x[i] != y[i]) return false;
          }
        }
        return true;
      } finally {
        b.closeSync();
      }
    } finally {
      a.closeSync();
    }
  }
}

/// [to] 与同名旧页 [from] 不是同一张图：大小、修改时间也都相同时把 [to] 的修改时间
/// 往后挪一点。挪不动就抛（这次更新作罢、书保持旧版本），不放一张会被认错的图进去。
void _separateFrom(_PageFile from, _PageFile to) {
  if (to.size < 0 || to.size != from.size) return;
  final DateTime modified = to.file.lastModifiedSync();
  if (modified.millisecondsSinceEpoch !=
      from.file.lastModifiedSync().millisecondsSinceEpoch) {
    return;
  }
  to.file.setLastModifiedSync(modified.add(const Duration(seconds: 2)));
}

/// 改不了修改时间只是逐页缓存不命中（那一页要重认），不影响内容。
void _keepModifiedTime({required File from, required File to}) {
  try {
    to.setLastModifiedSync(from.lastModifiedSync());
  } on FileSystemException {
    return;
  }
}

/// 书目录里页图与 `manga.json` 之外的东西。整卷 OCR 产物（`manga_ocr_out/manga.json`）
/// 不带：它是旧页表的一份快照，成果已经并进新的 `manga.json`。
void _carryAttachments({required String oldDir, required String stagedDir}) {
  final Directory root = Directory(oldDir);
  if (!root.existsSync()) return;
  for (final FileSystemEntity entity in root.listSync(followLinks: false)) {
    final String name = p.basename(entity.path);
    if (name == MangaStorage.kImagesDirName ||
        name == MangaStorage.kMangaJsonFileName) {
      continue;
    }
    _copyTree(
      entity,
      p.join(stagedDir, name),
      skip: p.join(oldDir, kMangaOcrOutDirName, kMangaOcrOutputFileName),
    );
  }
}

void _copyTree(FileSystemEntity from, String to, {required String skip}) {
  if (p.equals(from.path, skip)) return;
  if (from is File) {
    Directory(p.dirname(to)).createSync(recursive: true);
    from.copySync(to);
  } else if (from is Directory) {
    Directory(to).createSync(recursive: true);
    for (final FileSystemEntity child in from.listSync(followLinks: false)) {
      _copyTree(child, p.join(to, p.basename(child.path)), skip: skip);
    }
  }
}
