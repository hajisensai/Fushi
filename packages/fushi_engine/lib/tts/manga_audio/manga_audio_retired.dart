/// 漫画有声里「退下来」的内容（BUG-6339）：来源里的卷变了、就地更新之后，图换过（或文字
/// 框换过一套）的页、被删掉的页上原来的台词与声音。
///
/// 它们不再对得上现在的画面，所以**不在**演出稿的 `lines` / 成品清单的 `lines` 里：播放、
/// 生成、导出、cue、覆盖率都只认那两张表，退下来的内容天然不参与。但用户手改过的台词、
/// 花额度出的声音不能跟着扔掉，原样留在这里，标成待重标，直到用户自己决定不要。
///
/// 存在演出稿 JSON 的可选键 `retired` 与清单 JSON 的可选键 `retired` 里；没有这个键的旧
/// 文件 = 没有退下来的内容。
library;

import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart' show TtsCastSource;

/// 退下来的声音放在成品目录的这个子目录里（`<它>/<更新 id>/<文件>`）：生成端按句命名写
/// 文件、按清单清扫的都只是成品目录那一层，进了子目录就既不会被新的一句覆盖，也不会被扫掉。
const String kMangaRetiredAudioDirName = '_stale';

/// 退下来的一句：行本身（页号与块下标是**旧版本**里的）与当时的台词文字——旧的 OCR 结果
/// 已经随那一页换掉了，不留文字就再也看不出这句说的是什么。
final class MangaRetiredLine {
  const MangaRetiredLine({required this.line, required this.text});

  final MangaScriptLine line;
  final String text;

  Map<String, Object?> toJson() => <String, Object?>{
    'l': line.toJson(),
    't': text,
  };

  static MangaRetiredLine? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final MangaScriptLine? line = MangaScriptLine.fromJson(raw['l']);
    if (line == null) return null;
    final Object? text = raw['t'];
    return MangaRetiredLine(line: line, text: text is String ? text : '');
  }
}

/// 一页退下来的内容现在是什么情形。
enum MangaRetiredState {
  /// 那一页还在（图换过），还没重新标注：这一页现在没有台词、不出声。
  awaitingAnnotation,

  /// 那一页已经重新标注过，旧内容只是留着备查。
  reannotated,

  /// 那一页在新版本里没有了。
  pageDeleted,
}

/// 一次卷更新里退下来的一页。
final class MangaRetiredPage {
  const MangaRetiredPage({
    required this.updateId,
    required this.fromPage,
    required this.toPage,
    required this.lines,
    this.directive,
  });

  /// 哪一次卷更新。
  final String updateId;

  /// 在那次更新之前是第几页（0 起）。
  final int fromPage;

  /// 同一个位置现在是第几页（之后的更新继续跟着换算）；null = 那一页没有了。
  final int? toPage;

  final List<MangaRetiredLine> lines;

  /// 用户给被删掉的页写的逐页指令（页还在时指令留在新页上，这里为 null）。
  final MangaPageDirective? directive;

  /// 这一组的身份（演出稿与各份清单里的同一页用同一个）。
  String get key => mangaRetiredKey(updateId, fromPage);

  int get userEditedLines => lines
      .where((MangaRetiredLine l) => l.line.source == TtsCastSource.user)
      .length;

  MangaRetiredPage movedTo(int? page) => MangaRetiredPage(
    updateId: updateId,
    fromPage: fromPage,
    toPage: page,
    lines: lines,
    directive: directive,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'u': updateId,
    'from': fromPage,
    if (toPage != null) 'to': toPage,
    if (directive != null) 'dir': directive!.toJson(),
    'lines': <Object?>[for (final MangaRetiredLine l in lines) l.toJson()],
  };

  static MangaRetiredPage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['u'];
    final Object? from = raw['from'];
    final Object? to = raw['to'];
    final Object? lines = raw['lines'];
    if (id is! String || id.isEmpty || from is! int || from < 0) return null;
    return MangaRetiredPage(
      updateId: id,
      fromPage: from,
      toPage: to is int && to >= 0 ? to : null,
      directive: raw['dir'] is Map
          ? MangaPageDirective.fromJson(raw['dir'])
          : null,
      lines: <MangaRetiredLine>[
        if (lines is List)
          for (final Object? l in lines)
            if (MangaRetiredLine.fromJson(l) case final MangaRetiredLine line)
              line,
      ],
    );
  }
}

String mangaRetiredKey(String updateId, int fromPage) => '$updateId:$fromPage';

/// 成品清单里退下来的一句声音：清单行原样（含外部管线写的未知字段），`f` 指向它现在的
/// 位置（相对清单目录）。
final class MangaRetiredAudio {
  const MangaRetiredAudio({
    required this.updateId,
    required this.fromPage,
    required this.row,
  });

  final String updateId;
  final int fromPage;

  /// 清单行的 JSON（[MangaRenderedLine.toJson] 的形状）。
  final Map<String, Object?> row;

  String get key => mangaRetiredKey(updateId, fromPage);

  String get file => '${row['f']}';

  /// 解析后的行；手改坏了的为 null（仍原样留着）。
  MangaRenderedLine? get line => MangaRenderedLine.fromJson(row);

  Map<String, Object?> toJson() => <String, Object?>{
    'u': updateId,
    'from': fromPage,
    'row': row,
  };

  static MangaRetiredAudio? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['u'];
    final Object? from = raw['from'];
    final Object? row = raw['row'];
    if (id is! String || from is! int || row is! Map || row['f'] is! String) {
      return null;
    }
    return MangaRetiredAudio(
      updateId: id,
      fromPage: from,
      row: <String, Object?>{
        for (final MapEntry<Object?, Object?> e in row.entries)
          '${e.key}': e.value,
      },
    );
  }
}
