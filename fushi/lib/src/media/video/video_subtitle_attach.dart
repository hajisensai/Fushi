import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:path/path.dart' as p;

/// 在**主页视频卡**上拖入外挂字幕、把它挂到那张卡所代表视频书的结果分类。
///
/// 只有三种「非成功」形态，且**字幕本身读不出/解不出的原因不在这里再造一套**——
/// 直接带出播放页那份 [SubtitleCueLoadFailure]（BUG-1490 定的四态），
/// 见 [SubtitleAttachResult.cueFailure]（BUG-1504）。
enum SubtitleAttachOutcome {
  /// 已成功挂上字幕（解析出 cue 并原子落库）。
  attached,

  /// 命中的是播放列表（多集）卡：整本播放列表没有「单一字幕」语义（各集字幕按
  /// 磁盘动态解析），拖单个字幕文件无法确定挂哪一集 → 不落库，提示进播放页按集挂。
  playlistNeedsPlayer,

  /// 落地失败：拷字幕到持久目录、或原子写源指针+cue 时抛异常（IO / DB 写入）。
  /// 用户视角同为「保存字幕失败」，真实异常进 debugPrint。
  persistFailed,

  /// 字幕 cue 读不出/解不出：具体原因见 [SubtitleAttachResult.cueFailure]。
  /// 不落库、不覆盖现有可用字幕。
  cueLoadFailed,
}

/// 把字幕挂到现有视频书的结果。[cueCount] 仅 [SubtitleAttachOutcome.attached]
/// 时有意义（解析出的句数）；[label] 是用于 UI 反馈的字幕文件名；
/// [cueFailure] 仅 [SubtitleAttachOutcome.cueLoadFailed] 时非空。
class SubtitleAttachResult {
  const SubtitleAttachResult({
    required this.outcome,
    this.cueCount = 0,
    this.label = '',
    this.cueFailure,
  }) : assert(
         (outcome == SubtitleAttachOutcome.cueLoadFailed) ==
             (cueFailure != null),
         'cueFailure ⇔ cueLoadFailed',
       );

  final SubtitleAttachOutcome outcome;
  final int cueCount;
  final String label;

  /// cue 加载失败的原因（复用播放页分类），仅 [SubtitleAttachOutcome.cueLoadFailed]。
  final SubtitleCueLoadFailure? cueFailure;
}

/// 解析字幕文本内容并把它原子挂到 [book] 代表的视频书（纯落库，无 UI/controller）。
///
/// 这是**主页拖字幕到视频卡**的核心，复刻播放页 `_importExternalSubtitle` 的
/// 「拷盘 -> 解析 -> [VideoBookRepository.saveSubtitleSelection] 原子写源指针+cue」链路，
/// 但不进播放页（拖卡时没有 VideoPlayerController）。与播放页共用：
/// - [subtitleFormatForPath] / [parseSubtitleContentAsync]（同一套格式路由 + parser）；
/// - 持久目录 `<appDocs>/video_subtitles/`（与导入/Jimaku 下载同处，BUG-132
///   恢复捷径据此按路径直接加载）；
/// - [SubtitleSource.external] 的持久化值（绝对路径）= `subtitleSource` 列。
///
/// **不重新导入**——直接对命中卡的既有 `book.bookUid` 写，避免旧实现走
/// `VideoImportDialog._doImport` 对已存在视频重算 `singleVideoBookUid` 触发同名去重、
/// 创建 `video/<name> (2)` 重复条目而字幕没挂到原视频（TODO-079 根因）。
///
/// [book] 是命中的视频卡数据；播放列表（[playlistEpisodeCount] >= 2）整本无单一字幕
/// 语义，返回 [SubtitleAttachOutcome.playlistNeedsPlayer]，不落库。
///
/// 拖放事件没有等待调用方，文件、字幕和数据库失败都进返回值供界面提示（BUG-1504）。
/// 原生库加载失败属于运行环境错误，须原样抛出，不能误报成读文件或保存失败。
///
/// [destDirOverride] / [contentReader] 仅供测试注入（默认走真实 appDocs 与
/// [readTextWithEncoding]）。
Future<SubtitleAttachResult> attachSubtitleToVideoBook({
  required VideoBookRepository repo,
  required VideoBookRow book,
  required String subtitlePath,
  bool refetchCurrentTrack = false,
  String? destDirOverride,
  Future<String> Function(File file)? contentReader,
}) async {
  // 播放列表：各集字幕动态解析，拖单文件挂哪集无定义 -> 提示进播放页按集挂。
  if (playlistEpisodeCount(book.playlistJson) >= 2) {
    return SubtitleAttachResult(
      outcome: SubtitleAttachOutcome.playlistNeedsPlayer,
      label: p.basename(subtitlePath),
    );
  }

  // 扩展名先过一遍：不受支持的文件连拷都不拷进持久目录。判据与播放页同一个
  // [subtitleFormatForPath]，失败原因也用同一个枚举值。
  if (subtitleFormatForPath(subtitlePath) == null) {
    return SubtitleAttachResult(
      outcome: SubtitleAttachOutcome.cueLoadFailed,
      cueFailure: SubtitleCueLoadFailure.unsupportedFormat,
      label: p.basename(subtitlePath),
    );
  }

  final String label = p.basename(subtitlePath);
  try {
    final ImportedVideoSubtitle imported = await importVideoSubtitleCopy(
      subtitlePath,
      book.bookUid,
      destDirOverride: destDirOverride,
      contentReader: contentReader,
      replaceCurrentPath: refetchCurrentTrack
          ? localSubtitleFileOf(book.subtitleSource)
          : null,
      bind: (String dest, SubtitleCueLoadResult loaded) =>
          repo.saveSubtitleSelection(
            bookUid: book.bookUid,
            subtitleSource: storedSubtitleSourceOf(dest),
            cues: loaded.cues,
          ),
    );
    if (imported.result.isFailure) {
      return SubtitleAttachResult(
        outcome: SubtitleAttachOutcome.cueLoadFailed,
        cueFailure: imported.result.failure,
        label: label,
      );
    }
    return SubtitleAttachResult(
      outcome: SubtitleAttachOutcome.attached,
      cueCount: imported.result.cues.length,
      label: label,
    );
  } on NativeLibraryUnavailableError {
    rethrow;
  } catch (e, stack) {
    debugPrint('[subtitle-attach] import failed: ${book.bookUid}: $e\n$stack');
    return SubtitleAttachResult(
      outcome: SubtitleAttachOutcome.persistFailed,
      label: label,
    );
  }
}

typedef ImportedVideoSubtitle = ({String? path, SubtitleCueLoadResult result});

/// BUG-6069：主页、播放页、互联和网页档共用。先在同卷私有目录解析快照，
/// 再发布这份快照。普通导入用排他创建认领新名字，同名不代表同一份字幕。
/// 只有按视频及轨道命名的服务端重拉，且目标就是该书当前绑定时才原位替换。
Future<ImportedVideoSubtitle> importVideoSubtitleCopy(
  String source,
  String bookUid, {
  String? destDirOverride,
  String? replaceCurrentPath,
  Future<String> Function(File file)? contentReader,
  Future<void> Function(String path, SubtitleCueLoadResult loaded)? bind,
}) async {
  final Directory dir = Directory(
    destDirOverride ?? await _defaultSubtitleDir(),
  );
  await dir.create(recursive: true);
  final Directory stage = await dir.createTemp('.subtitle-');
  final String name = p.basename(source);
  final File snapshot = File(p.join(stage.path, name));
  final File target = File(p.join(dir.path, name));
  File? backup;
  try {
    await File(source).copy(snapshot.path);
    final SubtitleCueLoadResult loaded = await loadExternalSubtitleCueResult(
      snapshot.path,
      bookUid,
      contentReader: contentReader,
    );
    if (loaded.isFailure) return (path: null, result: loaded);

    final File destination;
    if (replaceCurrentPath != null &&
        p.equals(replaceCurrentPath, target.path) &&
        await target.exists()) {
      backup = await target.copy(p.join(stage.path, 'previous.tmp'));
      destination = target;
    } else {
      destination = await _reserveSubtitleFile(target);
    }
    try {
      await snapshot.rename(destination.path);
      await bind?.call(destination.path, loaded);
    } catch (_) {
      if (backup != null) {
        await backup.rename(destination.path);
      } else {
        await destination.delete();
      }
      rethrow;
    }
    return (path: destination.path, result: loaded);
  } finally {
    try {
      await stage.delete(recursive: true);
    } on FileSystemException catch (e) {
      debugPrint('[subtitle-attach] staging cleanup failed: $e');
    }
  }
}

Future<File> _reserveSubtitleFile(File preferred) async {
  final String stem = p.withoutExtension(preferred.path);
  final String ext = p.extension(preferred.path);
  for (int n = 1; ; n++) {
    final File file = n == 1 ? preferred : File('$stem ($n)$ext');
    try {
      return await file.create(exclusive: true);
    } on PathExistsException {
      // 包括另一个并发导入刚认领的名字。
      continue;
    }
  }
}

Future<String> _defaultSubtitleDir() async {
  // TODO-935 E0：字幕副本目录经唯一入口 [AppPaths] 派生 `<documents>/video_subtitles`。
  final Directory dir = await AppPaths.videoSubtitlesDirectory();
  return dir.path;
}
