/// 旧「目录模式」有声书行的一次性落表：把目录里当下的音频清单写进 `audioPathsJson`。
///
/// ## 为什么要落表
///
/// 很早的导入只存了 `audioRoot`（一个文件夹），播放顺序在每次读取时按文件名现排。
/// 那个文件夹里加一个、删一个文件，后面每个文件的下标就挪一位——`AudioCue.audioFileIndex`
/// 是位置下标，整本书的字幕从那一处起全挂到别的音频上，且没有任何地方能发现。
/// 落表之后顺序就是存下来的那一份，与其它所有有声书一样：文件丢了是「这一格缺了」
/// （书架提示、可重新定位），不再是「整本悄悄错位」。
///
/// ## 规则
///
/// - 只处理 `audio_root` 非空、文件列表为空（NULL / 空串 / `[]`）的行，两张表都处理
///   （`audiobooks` 与 `srt_books`）。
/// - 用户转成纯字幕书的行（`srt_books.detached_audio_paths_json` 有暂存；`audiobooks`
///   行看同一身份的字幕书行）**不碰**：那是用户有意摘掉的音频，按目录填回去就把
///   「转成纯字幕书」悄悄撤销了。
/// - 目录本机解析不了、不存在、或里面一个音频都没有：**不碰**这一行（没有可落的清单，
///   留给下次——可能是外接盘没插）。
/// - **`audio_root` 保留**：它是「这份列表来自目录扫描」的标记。这类目录在旧版里常
///   多本书共用，删除确认框的「同时删除本地文件」据此一个文件都不给删
///   （[audiobookLocalFilePaths]）。
/// - 写入是条件写：只在行此刻仍是同一个目录、仍没有文件列表（且字幕书行仍没有暂存）
///   时才写，期间被导入 / 重新定位 / 转成纯字幕书改过的行不受影响。所以重复跑、并发跑
///   都安全（幂等）。
/// - 不改内容版本：同步的内容版本按**解析出的路径**逐个签名（`audiobookContentState`），
///   落表前后解析出的是同一组路径，对端不会因此重新下载。
///
/// 这里是全仓唯一一份「按名枚举目录当播放顺序」：读路径（播放、批量制卡、同步）只认
/// 存下来的列表，没落成表的行按「本机没有音频」处理。
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

import 'audio_file_sort.dart';
import 'audiobook_local_files.dart' show audiobookLocalFilePaths;
import 'audiobook_storage.dart';

/// 落表结果：[filled] 是真写了的行数，[skipped] 是目录不在 / 没有音频而留着没动的行数。
typedef LegacyAudioRootRepairResult = ({int filled, int skipped});

/// 把两张表里全部旧目录模式行的文件列表落表（见库文档）。幂等；读不了的目录记日志
/// 跳过，不影响其它行。
Future<LegacyAudioRootRepairResult> materializeLegacyAudioRoots(
  FushiDatabase db,
) async {
  int filled = 0;
  int skipped = 0;

  Future<void> repair({
    required StoredPath? audioRoot,
    required List<StoredPathElement>? audioPaths,
    required Future<bool> Function(StoredPath root, List<StoredPath> paths)
    write,
  }) async {
    final StoredPath? root = audioRoot;
    if (root == null) return;
    if (audioPaths != null && audioPaths.isNotEmpty) return;
    final String? local = rootRegistry.tryResolve(root);
    if (local == null || local.trim().isEmpty) {
      skipped++;
      return;
    }
    try {
      final List<String>? found = await _enumerateLegacyAudioRoot(local);
      if (found == null || found.isEmpty) {
        skipped++;
        return;
      }
      if (await write(root, rootRegistry.toStoredAll(found))) filled++;
    } on FileSystemException catch (e) {
      // 目录读不了（权限 / 盘掉线）：与「目录不在」同样留着，下次再试。
      skipped++;
      fushiDebugPrint('[fushi-audio] legacy audio folder unreadable: $e');
    }
  }

  final List<SrtBookRow> srtRows = await db.getAllSrtBooks();
  // 转成纯字幕书的身份：它们的 `audiobooks` 行同样不填（会话按身份读那一行）。
  final Set<String> detachedIdentities = <String>{
    for (final SrtBookRow r in srtRows)
      if (_hasDetachedAudio(r) && r.audiobookId.isNotEmpty) r.audiobookId,
  };

  for (final AudiobookRow r in await db.getAllAudiobooks()) {
    if (r.audiobookId.isNotEmpty &&
        detachedIdentities.contains(r.audiobookId)) {
      continue;
    }
    await repair(
      audioRoot: r.audioRoot,
      audioPaths: r.audioPathsJson,
      write: (StoredPath root, List<StoredPath> paths) async =>
          await (db.update(db.audiobooks)..where(
                (t) =>
                    t.bookKey.equals(r.bookKey) &
                    t.audioRoot.equalsValue(root) &
                    _noPathList(t.audioPathsJson),
              ))
              .write(
                AudiobooksCompanion(
                  audioPathsJson: Value<List<StoredPathElement>?>(paths),
                ),
              ) >
          0,
    );
  }
  for (final SrtBookRow r in srtRows) {
    if (_hasDetachedAudio(r)) continue;
    await repair(
      audioRoot: r.audioRoot,
      audioPaths: r.audioPathsJson,
      // 键是 uid（唯一列）：独立字幕书的 `bookKey` 是空串哨兵且可重复。
      write: (StoredPath root, List<StoredPath> paths) async =>
          await (db.update(db.srtBooks)..where(
                (t) =>
                    t.uid.equals(r.uid) &
                    t.audioRoot.equalsValue(root) &
                    _noPathList(t.audioPathsJson) &
                    _noPathList(t.detachedAudioPathsJson),
              ))
              .write(
                SrtBooksCompanion(
                  audioPathsJson: Value<List<StoredPathElement>?>(paths),
                ),
              ) >
          0,
    );
  }
  if (filled > 0 || skipped > 0) {
    fushiDebugPrint(
      '[fushi-audio] legacy audio folders: filled=$filled '
      'left (folder gone / no audio)=$skipped',
    );
  }
  return (filled: filled, skipped: skipped);
}

bool _hasDetachedAudio(SrtBookRow r) =>
    (r.detachedAudioPathsJson ?? const <StoredPathElement>[]).isNotEmpty;

/// 库里「没有路径清单」的三种写法：NULL、空串、空 JSON 数组（按值比，转换器写出的空
/// 清单就是它）。解不开的坏 JSON（读出也是 null）不算空，不碰——那是要如实保留的原值。
Expression<bool> _noPathList(
  GeneratedColumnWithTypeConverter<List<StoredPathElement>?, String> column,
) =>
    column.isNull() |
    column.length.equals(0) |
    column.equalsValue(const <StoredPathElement>[]);

/// 目录模式行的音频清单：[audioRoot] 的直接子音频文件（不递归、只收
/// [AudiobookStorage.isAudioFile]），按 [compareAudioFilePath] 排序——旧版读取时
/// 现排的就是这个顺序，落表必须与它逐个一致（已有 cue 的 `audioFileIndex` 按它算）。
///
/// 返回 null = 目录不存在；目录在但一个音频都没有时返回空表。
Future<List<String>?> _enumerateLegacyAudioRoot(String audioRoot) async {
  final Directory dir = Directory(audioRoot);
  if (!await dir.exists()) return null;
  final List<String> found = <String>[];
  await for (final FileSystemEntity entity in dir.list()) {
    if (entity is File && AudiobookStorage.isAudioFile(entity.path)) {
      found.add(entity.path);
    }
  }
  return found..sort(compareAudioFilePath);
}
