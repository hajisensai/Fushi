/// 漫画卷就地换了页表之后，按旧页号做的有声产物怎么换到新页号（BUG-6339）：演出稿、标注
/// 失败账本、未配音账本、成品清单与音频文件名。全是纯函数，不碰盘；落盘、崩溃续做与互斥
/// 在 `manga_audio_page_update.dart`。
///
/// 一条规则（[MangaPageMatch]）：图与文字框都没变的页，它上面的一切跟到新页号；别的页
/// （图换过 / 文字框换过一套 / 没了），台词与声音整页退到 `retired`（见
/// `manga_audio_retired.dart`），那一页记成没标过。
library;

import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_renderer.dart'
    show isMangaRendererFileName;
import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart' show TtsCastSource;

/// 一次换页：[MangaVolumeCarry] 加上这次更新的身份。
final class MangaAudioPageChange {
  const MangaAudioPageChange({
    required this.id,
    required this.pages,
    required this.oldOcrSignature,
    required this.newOcrSignature,
    required this.retiredPageBlocks,
  });

  factory MangaAudioPageChange.of(String id, MangaVolumeCarry carry) =>
      MangaAudioPageChange(
        id: id,
        pages: carry.pages,
        oldOcrSignature: carry.oldOcrSignature,
        newOcrSignature: carry.newOcrSignature,
        retiredPageBlocks: carry.retiredPageBlocks,
      );

  final String id;
  final MangaPageRelocation pages;
  final String oldOcrSignature;
  final String newOcrSignature;
  final Map<int, List<String>> retiredPageBlocks;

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

  /// 先 [this] 再 [next] 的合成（外部清单所在的盘不在时，几次更新攒在一起补做）。
  MangaAudioPageChange followedBy(MangaAudioPageChange next) =>
      MangaAudioPageChange(
        id: next.id,
        pages: pages.followedBy(next.pages),
        oldOcrSignature: oldOcrSignature,
        newOcrSignature: next.newOcrSignature,
        retiredPageBlocks: const <int, List<String>>{},
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'pages': pages.toJson(),
    'old': oldOcrSignature,
    'new': newOcrSignature,
    'blocks': <String, Object?>{
      for (final MapEntry<int, List<String>> e in retiredPageBlocks.entries)
        '${e.key}': e.value,
    },
  };

  static MangaAudioPageChange fromJson(Object? raw) {
    if (raw case {
      'id': final String id,
      'pages': final Object pages,
      'old': final String before,
      'new': final String after,
      'blocks': final Map<Object?, Object?> blocks,
    }) {
      return MangaAudioPageChange(
        id: id,
        pages: MangaPageRelocation.fromJson(pages),
        oldOcrSignature: before,
        newOcrSignature: after,
        retiredPageBlocks: <int, List<String>>{
          for (final MapEntry<Object?, Object?> e in blocks.entries)
            int.parse('${e.key}'): <String>[
              for (final Object? t in e.value! as List<Object?>) '$t',
            ],
        },
      );
    }
    throw const FormatException('not a manga audio page change');
  }
}

/// 演出稿换到新页号。角色表、声音指派、种子、音源策略与页号无关，原样。
void relocateMangaScript(MangaAudioScript script, MangaAudioPageChange change) {
  final MangaPageRelocation pages = change.pages;
  final List<MangaScriptLine> kept = <MangaScriptLine>[];
  final Map<int, List<MangaRetiredLine>> retired =
      <int, List<MangaRetiredLine>>{};
  for (final MangaScriptLine line in script.lines) {
    if (pages.sameContentPageOf(line.page) case final int page) {
      kept.add(line.onPage(page));
      continue;
    }
    (retired[line.page] ??= <MangaRetiredLine>[]).add(
      MangaRetiredLine(
        line: line,
        text: _retiredLineText(line, change.retiredPageBlocks[line.page]),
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

  script.lines
    ..clear()
    ..addAll(_byPage(kept, (MangaScriptLine l) => l.page));
  script.pages
    ..clear()
    ..addAll(directives);
  final Set<int> annotated = <int>{
    for (final int page in script.annotatedPages)
      if (pages.sameContentPageOf(page) case final int now) now,
  };
  script.annotatedPages
    ..clear()
    ..addAll(annotated);
  final List<MangaRetiredPage> earlier = <MangaRetiredPage>[
    for (final MangaRetiredPage r in script.retired)
      r.movedTo(r.toPage == null ? null : pages.slotOf(r.toPage!)),
  ];
  final List<int> affected = <int>{
    ...retired.keys,
    ...deletedDirectives.keys,
  }.toList()..sort();
  script.retired
    ..clear()
    ..addAll(earlier)
    ..addAll(<MangaRetiredPage>[
      for (final int page in affected)
        MangaRetiredPage(
          updateId: change.id,
          fromPage: page,
          toPage: pages.slotOf(page),
          directive: deletedDirectives[page],
          lines: retired[page] ?? const <MangaRetiredLine>[],
        ),
    ]);
  script.engineSignature = change.signatureOf(script.engineSignature);
}

/// 一句退下来时留住的原文：手填的念法优先，其余按块取旧文字（有修正用修正）。
String _retiredLineText(MangaScriptLine line, List<String>? blocks) {
  if (line.say case final String say) return say;
  return <String>[
    for (final int b in line.blocks)
      line.textFixes[b] ??
          (blocks != null && b >= 0 && b < blocks.length ? blocks[b] : ''),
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

/// 行身份（[MangaScriptLine.lineId]）换到新页号；那一页内容变了 / 没了为 null。不是按页
/// 命名的身份（外部清单自己的编号、广播剧的段）与页号无关，原样。
String? relocateMangaLineId(String lineId, MangaPageRelocation pages) {
  final RegExpMatch? m = _pageLineId.firstMatch(lineId);
  if (m == null) return lineId;
  final int? page = pages.sameContentPageOf(int.parse(m[1]!));
  return page == null ? null : 'p$page${m[2]}';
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

/// 成品目录里的一次改名（都相对清单目录）。
typedef MangaAudioFileMove = ({String from, String to});

/// 清单换到新页号的结果。
final class MangaManifestRelocation {
  const MangaManifestRelocation({
    required this.manifest,
    required this.moves,
    required this.newIndexOfOldLine,
  });

  final MangaRenderManifest manifest;

  /// 要改名的音频。两两之间会互相占用对方的旧名（插一页，后面整串顺移），执行时要先
  /// 全部挪开再落到新名。
  final List<MangaAudioFileMove> moves;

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

/// 成品清单换到新页号。[ownsDirectory] = 成品目录归 app 管（外部导入的清单在用户自己的
/// 目录里，只动 app 按句命名写出来的文件，用户自己起的名字不改）。
///
/// 清单的页数对不上旧版本（它早就不是这一卷的成品了）时不去猜页号，只确保它不会因为新
/// 版本的页数恰好一样而又被当成有效的。
MangaManifestRelocation relocateMangaManifest(
  MangaRenderManifest manifest,
  MangaAudioPageChange change, {
  required bool ownsDirectory,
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
        retired: manifest.retired,
      ),
      moves: const <MangaAudioFileMove>[],
      newIndexOfOldLine: <int?>[
        for (int i = 0; i < manifest.lines.length; i++) i,
      ],
    );
  }

  final List<int?> newPages = <int?>[
    for (final MangaRenderedLine l in manifest.lines)
      pages.sameContentPageOf(l.page),
  ];
  final List<String> newIds = <String>[
    for (final MangaRenderedLine l in manifest.lines)
      relocateMangaLineId(l.lineId, pages) ?? l.lineId,
  ];
  String? wantedName(int i) {
    final MangaRenderedLine line = manifest.lines[i];
    final bool rendererNamed = isMangaRendererFileName(line.file, <String>{
      line.lineId,
    });
    if (newPages[i] == null) {
      // 占位静音没有声音可留，文件由之后的清扫收走。
      if (line.placeholder || !(ownsDirectory || rendererNamed)) return null;
      return p.posix.join(
        kMangaRetiredAudioDirName,
        change.id,
        p.basename(line.file),
      );
    }
    return rendererNamed && newIds[i] != line.lineId
        ? '${newIds[i]}${line.file.substring(line.lineId.length)}'
        : null;
  }

  final List<String> files = _planFileNames(manifest, <String?>[
    for (int i = 0; i < manifest.lines.length; i++) wantedName(i),
  ]);
  final List<(int, MangaRenderedLine)> kept = <(int, MangaRenderedLine)>[];
  final Map<String, Map<String, Object?>> lineExtras =
      <String, Map<String, Object?>>{};
  final List<MangaRetiredAudio> retired = <MangaRetiredAudio>[];
  for (int i = 0; i < manifest.lines.length; i++) {
    final MangaRenderedLine line = manifest.lines[i];
    if (newPages[i] case final int page) {
      kept.add((
        i,
        line.relocated(lineId: newIds[i], page: page, file: files[i]),
      ));
      if (manifest.lineExtras[line.lineId] case final Map<String, Object?> e) {
        lineExtras[newIds[i]] = e;
      }
    } else if (!line.placeholder) {
      retired.add(
        MangaRetiredAudio(
          updateId: change.id,
          fromPage: line.page,
          row: <String, Object?>{...manifest.rowJson(i), 'f': files[i]},
        ),
      );
    }
  }
  final List<(int, MangaRenderedLine)> ordered = _byPage(
    kept,
    ((int, MangaRenderedLine) e) => e.$2.page,
  );
  final List<int?> newIndex = List<int?>.filled(manifest.lines.length, null);
  for (int i = 0; i < ordered.length; i++) {
    newIndex[ordered[i].$1] = i;
  }
  int? slotIfImageKept(int page) => switch (pages.matchOf(page)) {
    MangaPageMatch.same || MangaPageMatch.reboxed => pages.slotOf(page),
    MangaPageMatch.replaced || MangaPageMatch.gone => null,
  };
  return MangaManifestRelocation(
    manifest: MangaRenderManifest(
      pageCount: pages.newPageCount,
      lines: <MangaRenderedLine>[
        for (final (int, MangaRenderedLine) e in ordered) e.$2,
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
      retired: <MangaRetiredAudio>[...manifest.retired, ...retired],
    ),
    moves: <MangaAudioFileMove>[
      for (int i = 0; i < files.length; i++)
        if (files[i] != manifest.lines[i].file)
          (from: manifest.lines[i].file, to: files[i]),
    ],
    newIndexOfOldLine: newIndex,
  );
}

/// 每句音频挪完之后叫什么（下标 = 旧清单的第几句）。[wanted] = 想改成的名字，null = 不动。
/// 几句共用的文件不动；想要的名字被不动的文件占着就换一个，绝不让两句指到同一个文件上。
List<String> _planFileNames(
  MangaRenderManifest manifest,
  List<String?> wanted,
) {
  final Map<String, int> uses = <String, int>{};
  for (final MangaRenderedLine l in manifest.lines) {
    uses[l.file] = (uses[l.file] ?? 0) + 1;
  }
  final Set<String> taken = <String>{
    for (final MangaRetiredAudio r in manifest.retired) r.file,
  };
  bool stays(int i) {
    final String file = manifest.lines[i].file;
    return wanted[i] == null || uses[file]! > 1 || taken.contains(file);
  }

  final List<bool> staying = <bool>[
    for (int i = 0; i < wanted.length; i++) stays(i),
  ];
  for (int i = 0; i < staying.length; i++) {
    if (staying[i]) taken.add(manifest.lines[i].file);
  }
  final List<String> out = <String>[];
  for (int i = 0; i < wanted.length; i++) {
    if (staying[i]) {
      out.add(manifest.lines[i].file);
      continue;
    }
    String target = wanted[i]!;
    final String ext = p.posix.extension(target);
    final String stem = p.posix.withoutExtension(target);
    for (int n = 1; !taken.add(target); n++) {
      target = '$stem.moved$n$ext';
    }
    out.add(target);
  }
  return out;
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
