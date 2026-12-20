import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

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

/// BUG-6069 / BUG-6251：主页、播放页、互联和网页档共用的字幕发布口。
///
/// 受管副本按「视频键 + 内容摘要 + 原名」寻址：发布到
/// `video_subtitles/<视频键>/<内容摘要>/<原名>`（[videoSubtitleDirectoryFor]）。
/// - 相同内容复用同一路径（受管目录不增长）；
/// - 不同内容即使原名相同也各自落盘、互不覆盖（同一集的主/副字幕同名不同语言、
///   或反复导入多个同名版本都能共存）；
/// - 原名原样保留在路径末尾，字幕轨展示名与远控 `basename` 契约不变；
/// - 先在同卷私有目录解析快照，再发布这份快照：解析失败不动任何受管文件；
/// - [source] 本来就在受管目录里（生成 / 重定时 / OCR / 变体字幕先落进受管目录、
///   互联与网页档复用已有副本）：只解析并绑定，不再发布第二份；
/// - [replaceCurrentPath] 只留给「重拉当前绑定的同一档案」（服务端重拉同一条轨）：
///   原名相同时原位替换它（解析通过后才替换，绑定失败回滚到旧内容）。
/// - [storageKey] 默认等于 [bookUid]；多集播放列表 / 远端分集 / 网页档传入带集身份的
///   键（见 [videoSubtitleStorageKey]），不同集即使 `bookUid` 相同也隔离在不同子目录。
Future<ImportedVideoSubtitle> importVideoSubtitleCopy(
  String source,
  String bookUid, {
  String? storageKey,
  String? destDirOverride,
  String? replaceCurrentPath,
  Future<String> Function(File file)? contentReader,
  Future<void> Function(String path, SubtitleCueLoadResult loaded)? bind,
}) async {
  final Directory root = Directory(
    destDirOverride ?? await _defaultSubtitleDir(),
  );
  if (p.isWithin(p.normalize(root.path), p.normalize(source))) {
    final SubtitleCueLoadResult loaded = await loadExternalSubtitleCueResult(
      source,
      bookUid,
      contentReader: contentReader,
    );
    if (loaded.isFailure) return (path: null, result: loaded);
    await bind?.call(source, loaded);
    return (path: source, result: loaded);
  }

  final String name = p.basename(source);
  await root.create(recursive: true);
  final Directory stage = await root.createTemp('.subtitle-');
  final File snapshot = File(p.join(stage.path, name));
  try {
    await File(source).copy(snapshot.path);
    final SubtitleCueLoadResult loaded = await loadExternalSubtitleCueResult(
      snapshot.path,
      bookUid,
      contentReader: contentReader,
    );
    if (loaded.isFailure) return (path: null, result: loaded);

    final bool inPlace =
        replaceCurrentPath != null &&
        p.isWithin(p.normalize(root.path), p.normalize(replaceCurrentPath)) &&
        p.basename(replaceCurrentPath) == name;
    final File target;
    if (inPlace) {
      target = File(replaceCurrentPath);
    } else {
      final String contentKey = sha256
          .convert(await snapshot.readAsBytes())
          .toString()
          .substring(0, 16);
      target = File(
        p.join(
          videoSubtitleDirectoryFor(root.path, storageKey ?? bookUid),
          contentKey,
          name,
        ),
      );
      if (await target.exists()) {
        await bind?.call(target.path, loaded);
        return (path: target.path, result: loaded);
      }
    }

    await target.parent.create(recursive: true);
    final File? backup = inPlace && await target.exists()
        ? await target.copy(p.join(stage.path, 'previous.tmp'))
        : null;
    bool createdNewTarget = false;
    try {
      await snapshot.rename(target.path);
      createdNewTarget = backup == null;
      await bind?.call(target.path, loaded);
    } catch (_) {
      if (backup != null) {
        await backup.rename(target.path);
      } else if (createdNewTarget && await target.exists()) {
        await target.delete();
      }
      rethrow;
    }
    return (path: target.path, result: loaded);
  } finally {
    try {
      await stage.delete(recursive: true);
    } on FileSystemException catch (e) {
      debugPrint('[subtitle-attach] staging cleanup failed: $e');
    }
  }
}

/// 受管字幕子目录的视频存储键：单视频 / 第 0 集直接用 [bookUid]（与既有单视频目录一致），
/// 多集播放列表 / 远端分集带 `#<episodeIndex>`，不同集各自独立目录（BUG-6251）。
String videoSubtitleStorageKey(String bookUid, {int episodeIndex = 0}) =>
    episodeIndex > 0 ? '$bookUid#$episodeIndex' : bookUid;

/// [bookUid] 那本视频书的受管字幕目录 `<root>/<视频键>`。视频键是 bookUid 的摘要：
/// bookUid 里可能有路径分隔符 / 保留字符，也不该把书名原样摊在文件系统上。
String videoSubtitleDirectoryFor(String root, String bookUid) => p.join(
  root,
  sha256.convert(utf8.encode(bookUid)).toString().substring(0, 16),
);

Future<String> _defaultSubtitleDir() async {
  // TODO-935 E0：字幕副本目录经唯一入口 [AppPaths] 派生 `<documents>/video_subtitles`。
  final Directory dir = await AppPaths.videoSubtitlesDirectory();
  return dir.path;
}
