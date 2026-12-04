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
/// - 只处理 `audioRoot` 非空、文件列表为空（NULL / 空串 / `[]`）的行，两张表都处理
///   （`audiobooks` 与 `srt_books`）。
/// - 文件夹不存在、或里面一个音频都没有：**不碰**这一行（没有可落的清单，留给下次——
///   可能是外接盘没插）。
/// - **`audioRoot` 保留**：它是「这份列表来自目录扫描」的标记。这类目录在旧版里常
///   多本书共用，删除确认框的「同时删除本地文件」据此一个文件都不给删
///   （[audiobookLocalFilePaths]）。
/// - 写入是条件写：只在行此刻仍是同一个目录、仍没有文件列表时才写，期间被导入 /
///   重新定位 / 转成纯字幕书改过的行不受影响。所以重复跑、并发跑都安全（幂等）。
/// - 不改内容版本：同步的内容版本按**解析出的路径**逐个签名（`audiobookContentState`），
///   落表前后解析出的是同一组路径，对端不会因此重新下载。
///
/// 这里是全仓唯一一份「按名枚举目录当播放顺序」：读路径（播放、批量制卡、同步）只认
/// 存下来的列表，没落成表的行按「本机没有音频」处理。
library;

import 'dart:convert';
import 'dart:io';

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
    required String? audioRoot,
    required String? audioPathsJson,
    required Future<bool> Function(String root, String json) write,
  }) async {
    final String? root = audioRoot;
    if (root == null || root.trim().isEmpty) return;
    if (!_hasNoAudioPaths(audioPathsJson)) return;
    try {
      final List<String>? found = await _enumerateLegacyAudioRoot(root);
      if (found == null || found.isEmpty) {
        skipped++;
        return;
      }
      if (await write(root, jsonEncode(found))) filled++;
    } on FileSystemException catch (e) {
      // 目录读不了（权限 / 盘掉线）：与「目录不在」同样留着，下次再试。
      skipped++;
      fushiDebugPrint('[fushi-audio] legacy audio folder unreadable: $e');
    }
  }

  for (final AudiobookRow r in await db.getAllAudiobooks()) {
    await repair(
      audioRoot: r.audioRoot,
      audioPathsJson: r.audioPathsJson,
      write: (String root, String json) => db.fillLegacyAudiobookAudioPaths(
        r.bookKey,
        audioRoot: root,
        audioPathsJson: json,
      ),
    );
  }
  for (final SrtBookRow r in await db.getAllSrtBooks()) {
    await repair(
      audioRoot: r.audioRoot,
      audioPathsJson: r.audioPathsJson,
      write: (String root, String json) => db.fillLegacySrtBookAudioPaths(
        r.uid,
        audioRoot: root,
        audioPathsJson: json,
      ),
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

/// 库里「没有文件列表」的写法：NULL、空串、解出来是空数组（与
/// `FushiDatabase.fillLegacyAudiobookAudioPaths` 的条件同一口径；解不出来的坏 JSON
/// 不算空，不碰）。
bool _hasNoAudioPaths(String? audioPathsJson) {
  final String? raw = audioPathsJson?.trim();
  if (raw == null || raw.isEmpty) return true;
  return raw == '[]';
}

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
