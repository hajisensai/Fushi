/// 漫画卷就地换了页表之后，按旧页号做的有声产物怎么换到新页号（BUG-6339）：演出稿、标注
/// 失败账本、未配音账本、成品清单与音频文件名。全是纯函数，不碰盘；落盘、崩溃续做与互斥
/// 在 `manga_audio_page_update.dart`。
///
/// 一条规则（[MangaPageMatch]）：图与文字框都没变的页，它上面的一切跟到新页号；别的页
/// （图换过 / 文字框换过一套 / 没了），台词与声音整页退下来（`manga_audio_retired.dart`），
/// 那一页记成没标过。以前退下来的页又原样回来了，那个位置上又没有新台词，就放回去。
library;

import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_renderer.dart'
    show isMangaRendererFileName, mangaFreeFileName;
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart' show TtsCastSource;
import 'package:fushi_engine/utils/archive/media_package.dart'
    show isSafeMediaPackagePath;

/// 日志里的更新 id 或文件名指到了它该在的目录之外：不是这里写的，整份不能照着做。
class MangaAudioForeignPathException extends FormatException {
  const MangaAudioForeignPathException(String path)
    : super('manga audio journal names a foreign file', path);
}

/// 日志里的音频文件名必须是成品目录内的相对路径，否则抛 [MangaAudioForeignPathException]。
String checkedMangaAudioFile(String file) => isSafeMediaPackagePath(file)
    ? file
    : throw MangaAudioForeignPathException(file);

/// 更新 id 会成为目录名与文件名的一段。
final RegExp _changeId = RegExp(r'^[A-Za-z0-9_-]+$');

/// 一次换页：[MangaVolumeCarry] 加上这次更新的身份。
final class MangaAudioPageChange {
  const MangaAudioPageChange({
    required this.id,
    required this.pages,
    required this.oldOcrSignature,
    required this.newOcrSignature,
    this.retiredPages = const <int, MangaArchivedPage>{},
    this.returned = const <String, List<int>>{},
  });

  factory MangaAudioPageChange.of(String id, MangaVolumeCarry carry) =>
      MangaAudioPageChange(
        id: id,
        pages: carry.pages,
        oldOcrSignature: carry.oldOcrSignature,
        newOcrSignature: carry.newOcrSignature,
        retiredPages: carry.retiredPages,
        returned: carry.returned,
      );

  final String id;
  final MangaPageRelocation pages;
  final String oldOcrSignature;
  final String newOcrSignature;
  final Map<int, MangaArchivedPage> retiredPages;
  final Map<String, List<int>> returned;

  /// 产物记的 OCR 签名 [recorded] 换到新版本后该是什么。
  ///
  /// 产物是按换之前那一版做的 → 就是新版本的签名：留下来的行锚在没变过的文字框上，不该
  /// 因为别的页变了而整卷判成过期（mokuro 卷的签名按全卷内容算，一定会变）。产物本来就
  /// 过期、却恰好等于新版本的签名 → 换成谁都不等的值，过期的不能因为换页变成新的。
  String? signatureOf(String? recorded) {
    if (recorded == null || recorded.isEmpty) return recorded;
    if (recorded == oldOcrSignature) return newOcrSignature;
    return recorded == newOcrSignature ? 'stale:$recorded' : recorded;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'pages': pages.toJson(),
    'old': oldOcrSignature,
    'new': newOcrSignature,
    'retired': <String, Object?>{
      for (final MapEntry<int, MangaArchivedPage> e in retiredPages.entries)
        '${e.key}': e.value.toJson(),
    },
    'returned': returned,
  };

  static MangaAudioPageChange fromJson(Object? raw) {
    if (raw case {
      'id': final String id,
      'pages': final Object pages,
      'old': final String before,
      'new': final String after,
      'retired': final Map<Object?, Object?> retired,
      'returned': final Map<Object?, Object?> returned,
    }) {
      if (!_changeId.hasMatch(id)) throw MangaAudioForeignPathException(id);
      return MangaAudioPageChange(
        id: id,
        pages: MangaPageRelocation.fromJson(pages),
        oldOcrSignature: before,
        newOcrSignature: after,
        retiredPages: <int, MangaArchivedPage>{
          for (final MapEntry<Object?, Object?> e in retired.entries)
            if (MangaArchivedPage.fromJson(e.value)
                case final MangaArchivedPage was)
              int.parse('${e.key}'): was,
        },
        returned: <String, List<int>>{
          for (final MapEntry<Object?, Object?> e in returned.entries)
            '${e.key}': (e.value! as List<Object?>).cast<int>(),
        },
      );
    }
    throw const FormatException('not a manga audio page change');
  }
}

/// [relocateMangaScript] 的结果（演出稿原地改）。
final class MangaScriptRelocation {
  const MangaScriptRelocation({required this.retired, required this.restored});

  /// 换完以后退下来的页（声音那一份还没跟着动，见 [MangaRetiredContent.withAudio]）。
  final MangaRetiredContent retired;

  /// 放回去的页（[MangaRetiredPage.key]）→ 放在第几页。
  final Map<String, int> restored;
}

/// 演出稿换到新页号。角色表、声音指派、种子、音源策略与页号无关，原样。
MangaScriptRelocation relocateMangaScript(
  MangaAudioScript script,
  MangaAudioPageChange change, {
  MangaRetiredContent retired = MangaRetiredContent.none,
}) {
  final MangaPageRelocation pages = change.pages;
  // 退下来的台词当时对不对得上那一页，看换之前这一刻。
  final bool upToDate =
      script.freshness(change.oldOcrSignature) !=
      MangaScriptFreshness.needsReannotation;
  final Set<int> annotatedBefore = Set<int>.of(script.annotatedPages);
  // 位置上现在已经有新台词的页：以前退下来的不放回去。
  final Set<int> occupied = <int>{
    for (final MangaScriptLine l in script.lines) ?pages.slotOf(l.page),
  };
  final List<MangaScriptLine> kept = <MangaScriptLine>[];
  final Map<int, List<MangaRetiredLine>> leaving =
      <int, List<MangaRetiredLine>>{};
  for (final MangaScriptLine line in script.lines) {
    if (pages.sameContentPageOf(line.page) case final int page) {
      kept.add(line.onPage(page));
      continue;
    }
    (leaving[line.page] ??= <MangaRetiredLine>[]).add(
      MangaRetiredLine(
        line: line,
        text: _retiredLineText(line, change.retiredPages[line.page]),
      ),
    );
  }

  final Map<int, MangaPageDirective> directives = <int, MangaPageDirective>{};
  final Map<int, MangaPageDirective> deletedDirectives =
      <int, MangaPageDirective>{};
  for (final MapEntry<int, MangaPageDirective> e in script.pages.entries) {
    final bool byUser = e.value.source == TtsCastSource.user;
    switch (pages.matchOf(e.key)) {
      // 停多久是看图定的：图没变就跟着走。
      case MangaPageMatch.same || MangaPageMatch.reboxed:
        directives[pages.slotOf(e.key)!] = e.value;
      // 图换过：AI 看旧图定的作废，用户定的是「这个位置停多久」，留着。
      case MangaPageMatch.replaced:
        if (byUser) directives[pages.slotOf(e.key)!] = e.value;
      case MangaPageMatch.gone:
        if (byUser) deletedDirectives[e.key] = e.value;
    }
  }

  final Set<int> annotated = <int>{
    for (final int page in annotatedBefore)
      if (pages.sameContentPageOf(page) case final int now) now,
  };

  // 演出稿有内容、但对的是另一次 OCR：它整份等着重标，重标时所有行都会清掉（
  // `resetStaleMangaScript`），放进去的旧台词会跟着没。留在待重标那一份里。
  final bool canRestore =
      upToDate || (script.lines.isEmpty && annotatedBefore.isEmpty);
  // 同一页退下来过几次时放最近的那一次。
  final Map<String, int> restored = <String, int>{};
  for (final MangaRetiredPage r in retired.pages.reversed) {
    if (!canRestore || !r.intact || r.restored) continue;
    for (final int page in change.returned[r.key] ?? const <int>[]) {
      if (!occupied.add(page)) continue;
      restored[r.key] = page;
      kept.addAll(<MangaScriptLine>[
        for (final MangaRetiredLine l in r.lines) l.line.onPage(page),
      ]);
      annotated.add(page);
      if (r.directive case final MangaPageDirective d) {
        directives.putIfAbsent(page, () => d);
      }
      break;
    }
  }
  // 整份演出稿没了（被清掉、重置过）之后放回来的第一批台词：它们对得上现在的文字框。
  if (script.lines.isEmpty && annotatedBefore.isEmpty && restored.isNotEmpty) {
    script.engineSignature = change.oldOcrSignature;
  }

  script.lines
    ..clear()
    ..addAll(_byPage(kept, (MangaScriptLine l) => l.page));
  script.pages
    ..clear()
    ..addAll(directives);
  script.annotatedPages
    ..clear()
    ..addAll(annotated);
  script.engineSignature = change.signatureOf(script.engineSignature);

  final List<int> affected = <int>{
    ...leaving.keys,
    ...deletedDirectives.keys,
  }.toList()..sort();
  return MangaScriptRelocation(
    restored: restored,
    retired: MangaRetiredContent(
      epoch: change.id,
      audio: retired.audio,
      pages: <MangaRetiredPage>[
        for (final MangaRetiredPage r in retired.pages)
          if (restored[r.key] case final int page)
            r.restoredTo(page)
          else
            r.movedTo(r.toPage == null ? null : pages.slotOf(r.toPage!)),
        for (final int page in affected)
          MangaRetiredPage(
            updateId: change.id,
            fromPage: page,
            toPage: pages.slotOf(page),
            directive: deletedDirectives[page],
            lines: leaving[page] ?? const <MangaRetiredLine>[],
            snapshot: change.retiredPages[page],
            intact: upToDate && annotatedBefore.contains(page),
          ),
      ],
    ),
  );
}

/// 一句退下来时留住的原文：手填的念法优先，其余按块取旧文字（有修正用修正）。
String _retiredLineText(MangaScriptLine line, MangaArchivedPage? was) {
  if (line.say case final String say) return say;
  final List<MokuroBlock> blocks = was?.page.blocks ?? const <MokuroBlock>[];
  return <String>[
    for (final int b in line.blocks)
      line.textFixes[b] ??
          (b >= 0 && b < blocks.length ? blocks[b].lines.join() : ''),
  ].join();
}

/// 标注失败账本换到新页号：内容没变的页跟着走；别的页要重新标，旧的失败记录随之作废。
/// 复核那一场里只要还有内容没变的页就留着，按剩下的页重试；角色表的失败与页无关。
MangaAnnotationLedger relocateMangaAnnotationLedger(
  MangaAnnotationLedger ledger,
  MangaAudioPageChange change,
) {
  final MangaPageRelocation pages = change.pages;
  final Map<String, MangaAnnotateFailure> failures =
      <String, MangaAnnotateFailure>{};
  for (final MangaAnnotateFailure f in ledger.failures.values) {
    final MangaAnnotateFailure? moved = switch (f.stage) {
      MangaAnnotateStage.roster => f,
      MangaAnnotateStage.page => switch (pages.sameContentPageOf(f.page)) {
        final int page => MangaAnnotateFailure(
          stage: f.stage,
          page: page,
          attempts: f.attempts,
        ),
        null => null,
      },
      MangaAnnotateStage.review => _relocateReview(f, pages),
    };
    if (moved != null) failures[moved.key] = moved;
  }
  return MangaAnnotationLedger(
    failures: failures,
    rejected: <int, List<MangaRejectedNote>>{
      for (final MapEntry<int, List<MangaRejectedNote>> e
          in ledger.rejected.entries)
        if (pages.sameContentPageOf(e.key) case final int page) page: e.value,
    },
  );
}

MangaAnnotateFailure? _relocateReview(
  MangaAnnotateFailure failure,
  MangaPageRelocation pages,
) {
  final List<int> scene = <int>[
    for (final int page
        in failure.scene.isEmpty ? <int>[failure.page] : failure.scene)
      if (pages.sameContentPageOf(page) case final int now) now,
  ]..sort();
  return scene.isEmpty
      ? null
      : MangaAnnotateFailure(
          stage: failure.stage,
          page: scene.first,
          scene: scene,
          attempts: failure.attempts,
        );
}

final RegExp _pageLineId = RegExp(r'^p(\d+)(b[\d.]+)$');

/// 行身份（[MangaScriptLine.lineId]）换到新页号；那一页内容变了 / 没了为 null。
String? relocateMangaLineId(String lineId, MangaPageRelocation pages) {
  final RegExpMatch? m = _pageLineId.firstMatch(lineId);
  if (m == null) return lineId;
  final int? page = pages.sameContentPageOf(int.parse(m[1]!));
  return page == null ? null : mangaLineIdOnPage(lineId, page);
}

/// 同一句放在第 [page] 页时的行身份。不是按页命名的身份（外部清单自己的编号、广播剧的段）
/// 与页号无关，原样。
String mangaLineIdOnPage(String lineId, int page) {
  final RegExpMatch? m = _pageLineId.firstMatch(lineId);
  return m == null ? lineId : 'p$page${m[2]}';
}

/// 未配音账本换行身份；退下来的句子不再等着补回。
CastVoicingLedger relocateMangaVoicingLedger(
  CastVoicingLedger ledger,
  MangaAudioPageChange change,
) => CastVoicingLedger(
  entries: <String, CastVoicingEntry>{
    for (final CastVoicingEntry e in ledger.entries.values)
      if (relocateMangaLineId(e.lineId, change.pages) case final String id)
        id: e.withLineId(id),
  },
);

/// 一次改名 / 拷贝（各自相对哪里见 [MangaManifestRelocation]）。
typedef MangaAudioFileMove = ({String from, String to});

/// 清单换到新页号的结果。
final class MangaManifestRelocation {
  const MangaManifestRelocation({
    required this.manifest,
    required this.renames,
    required this.retiring,
    required this.restoring,
    required this.retired,
    required this.restoredFiles,
    required this.newIndexOfOldLine,
  });

  final MangaRenderManifest manifest;

  /// 要改名的音频（两边都相对清单目录）。app 自己的目录里两两之间会互相占用对方的旧名
  /// （插一页，后面整串顺移），执行时要先全部挪开再落到新名。
  final List<MangaAudioFileMove> renames;

  /// 要留住的音频：清单目录 → 退下来的目录。
  final List<MangaAudioFileMove> retiring;

  /// 要放回去的音频：退下来的目录 → 清单目录。
  final List<MangaAudioFileMove> restoring;

  /// 新退下来的声音（`f` 已经是在退下来的目录里的位置）。
  final List<MangaRetiredAudio> retired;

  /// 放回去了的声音（[MangaRetiredAudio.file]）。
  final Set<String> restoredFiles;

  /// 下标 = 旧清单的第几句；null = 退下来了。
  final List<int?> newIndexOfOldLine;

  /// 旧清单上按全书毫秒记的续听位置 [globalMs] 在新清单里是多少：还在同一句、句内偏移
  /// 不变；那一句退下来了就从它后面最近一句还在的开头接着听（后面没有就到最后一句）。
  int positionOf(int globalMs, MangaRenderManifest before) {
    if (globalMs <= 0 || before.lines.isEmpty || manifest.lines.isEmpty) {
      return manifest.lines.isEmpty ? 0 : globalMs;
    }
    int index = 0;
    int offset = globalMs;
    for (; index < before.lines.length - 1; index++) {
      final int d = before.lines[index].durationMs;
      if (offset < d) break;
      offset -= d;
    }
    int? target = newIndexOfOldLine[index];
    if (target == null) {
      offset = 0;
      for (int i = index + 1; i < newIndexOfOldLine.length; i++) {
        target = newIndexOfOldLine[i];
        if (target != null) break;
      }
      target ??= manifest.lines.length - 1;
    }
    int base = 0;
    for (int i = 0; i < target; i++) {
      base += manifest.lines[i].durationMs;
    }
    return base + offset;
  }
}

/// 成品清单换到新页号。
///
/// [external] = 外部导入的清单（库里的逻辑路径文本），在用户自己的目录里；app 自己的成品为
/// null。用户的目录里只改 app 按句命名写出来的文件，用户自己起的名字不改；[occupied] 是那里
/// 现有的文件名，新名字一律避开——同名的可能是用户的另一段音频。
///
/// [returning] 是台词已经放回去的页的声音（连同放在第几页）：放得回这一份的放回来。
///
/// 清单的页数对不上旧版本（它早就不是这一卷的成品了）时不去猜页号，只确保它不会因为新
/// 版本的页数恰好一样而又被当成有效的。
MangaManifestRelocation relocateMangaManifest(
  MangaRenderManifest manifest,
  MangaAudioPageChange change, {
  required MangaAudioProduct product,
  String? external,
  Set<String> occupied = const <String>{},
  List<(int page, MangaRetiredAudio audio)> returning =
      const <(int, MangaRetiredAudio)>[],
}) {
  final MangaPageRelocation pages = change.pages;
  if (pages.oldPageCount != 0 && manifest.pageCount != pages.oldPageCount) {
    return MangaManifestRelocation(
      manifest: MangaRenderManifest(
        pageCount: manifest.pageCount,
        lines: List<MangaRenderedLine>.of(manifest.lines),
        pages: manifest.pages,
        engineSignature: 'stale:${manifest.engineSignature ?? ''}',
        continuous: manifest.continuous,
        extras: manifest.extras,
        lineExtras: manifest.lineExtras,
        pageExtras: manifest.pageExtras,
      ),
      renames: const <MangaAudioFileMove>[],
      retiring: const <MangaAudioFileMove>[],
      restoring: const <MangaAudioFileMove>[],
      retired: const <MangaRetiredAudio>[],
      restoredFiles: const <String>{},
      newIndexOfOldLine: <int?>[
        for (int i = 0; i < manifest.lines.length; i++) i,
      ],
    );
  }

  final List<MangaRenderedLine> lines = manifest.lines;
  final List<int?> newPages = <int?>[
    for (final MangaRenderedLine l in lines) pages.sameContentPageOf(l.page),
  ];
  final List<String> newIds = <String>[
    for (final MangaRenderedLine l in lines)
      relocateMangaLineId(l.lineId, pages) ?? l.lineId,
  ];
  // 想换的名字；null = 不动。几句共用的文件不动。
  final Map<String, int> uses = <String, int>{};
  for (int i = 0; i < lines.length; i++) {
    if (newPages[i] == null) continue;
    uses[lines[i].file] = (uses[lines[i].file] ?? 0) + 1;
  }
  String? wantedName(int i) {
    final MangaRenderedLine line = lines[i];
    return newIds[i] != line.lineId &&
            isSafeMediaPackagePath(line.file) &&
            uses[line.file] == 1 &&
            isMangaRendererFileName(line.file, <String>{line.lineId})
        ? '${newIds[i]}${line.file.substring(line.lineId.length)}'
        : null;
  }

  final Set<String> taken = <String>{
    for (final String name in occupied) name.toLowerCase(),
    for (int i = 0; i < lines.length; i++)
      if (newPages[i] != null && wantedName(i) == null)
        lines[i].file.toLowerCase(),
  };
  final Set<String> takenRetired = <String>{};
  final List<(int?, MangaRenderedLine)> kept = <(int?, MangaRenderedLine)>[];
  final Map<String, Map<String, Object?>> lineExtras =
      <String, Map<String, Object?>>{};
  final List<MangaAudioFileMove> renames = <MangaAudioFileMove>[];
  final List<MangaAudioFileMove> retiring = <MangaAudioFileMove>[];
  final List<MangaRetiredAudio> retired = <MangaRetiredAudio>[];
  for (int i = 0; i < lines.length; i++) {
    final MangaRenderedLine line = lines[i];
    if (newPages[i] case final int page) {
      String file = line.file;
      if (wantedName(i) case final String wanted) {
        file = mangaFreeFileName(wanted, taken);
        renames.add((from: line.file, to: file));
      }
      kept.add((i, line.relocated(lineId: newIds[i], page: page, file: file)));
      if (manifest.lineExtras[line.lineId] case final Map<String, Object?> e) {
        lineExtras[newIds[i]] = e;
      }
    } else if (!line.placeholder && isSafeMediaPackagePath(line.file)) {
      // 占位静音没有声音可留；清单引用到成品目录外的（外来清单）不是这里的文件，不拷也不删。
      final String file = mangaFreeFileName(
        p.posix.join(change.id, product.name, p.basename(line.file)),
        takenRetired,
      );
      retiring.add((from: line.file, to: file));
      retired.add(
        MangaRetiredAudio(
          updateId: change.id,
          fromPage: line.page,
          product: product,
          manifest: external,
          row: <String, Object?>{...manifest.rowJson(i), 'f': file},
        ),
      );
    }
  }

  final Set<String> ids = <String>{
    for (final (int?, MangaRenderedLine) e in kept) e.$2.lineId,
  };
  final List<MangaAudioFileMove> restoring = <MangaAudioFileMove>[];
  final Set<String> restoredFiles = <String>{};
  for (final (int page, MangaRetiredAudio audio) in returning) {
    // 行按清单的读法解析，外部管线写的未知字段一起回来。
    final MangaRenderManifest? parsed = MangaRenderManifest.fromJson(
      <String, Object?>{
        'pageCount': audio.fromPage + 1,
        'lines': <Object?>[audio.row],
      },
    );
    if (parsed == null || parsed.lines.isEmpty) continue;
    final MangaRenderedLine line = parsed.lines.single;
    final String id = mangaLineIdOnPage(line.lineId, page);
    if (!ids.add(id)) continue;
    final String name = p.posix.basename(audio.file);
    final String file = mangaFreeFileName(
      isMangaRendererFileName(name, <String>{line.lineId})
          ? '$id${name.substring(line.lineId.length)}'
          : name,
      taken,
    );
    restoring.add((from: audio.file, to: file));
    restoredFiles.add(audio.file);
    kept.add((null, line.relocated(lineId: id, page: page, file: file)));
    if (parsed.lineExtras[line.lineId] case final Map<String, Object?> e) {
      lineExtras[id] = e;
    }
  }

  final List<(int?, MangaRenderedLine)> ordered = _byPage(
    kept,
    ((int?, MangaRenderedLine) e) => e.$2.page,
  );
  final List<int?> newIndex = List<int?>.filled(lines.length, null);
  for (int i = 0; i < ordered.length; i++) {
    if (ordered[i].$1 case final int old) newIndex[old] = i;
  }
  int? slotIfImageKept(int page) => switch (pages.matchOf(page)) {
    MangaPageMatch.same || MangaPageMatch.reboxed => pages.slotOf(page),
    MangaPageMatch.replaced || MangaPageMatch.gone => null,
  };
  return MangaManifestRelocation(
    manifest: MangaRenderManifest(
      pageCount: pages.newPageCount,
      lines: <MangaRenderedLine>[
        for (final (int?, MangaRenderedLine) e in ordered) e.$2,
      ],
      pages: <int, MangaPageDirective>{
        for (final MapEntry<int, MangaPageDirective> e
            in manifest.pages.entries)
          if (e.value.source == TtsCastSource.user
                  ? pages.slotOf(e.key)
                  : slotIfImageKept(e.key)
              case final int page)
            page: e.value,
      },
      engineSignature: change.signatureOf(manifest.engineSignature),
      continuous: manifest.continuous,
      extras: manifest.extras,
      lineExtras: lineExtras,
      pageExtras: <int, Map<String, Object?>>{
        for (final MapEntry<int, Map<String, Object?>> e
            in manifest.pageExtras.entries)
          if (pages.slotOf(e.key) case final int page) page: e.value,
      },
    ),
    renames: renames,
    retiring: retiring,
    restoring: restoring,
    retired: retired,
    restoredFiles: restoredFiles,
    newIndexOfOldLine: newIndex,
  );
}

List<T> _byPage<T>(List<T> items, int Function(T) pageOf) {
  final List<(int, T)> indexed = <(int, T)>[
    for (int i = 0; i < items.length; i++) (i, items[i]),
  ];
  indexed.sort(((int, T) a, (int, T) b) {
    final int byPage = pageOf(a.$2).compareTo(pageOf(b.$2));
    return byPage != 0 ? byPage : a.$1.compareTo(b.$1);
  });
  return <T>[for (final (int, T) e in indexed) e.$2];
}
