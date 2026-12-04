import 'dart:io';

import 'package:fushi_core/fushi_core.dart';

import 'audiobook_storage.dart';

/// 删掉有声书 / 字幕书的行之后回收它们在 app 持久根（`<documents>/audiobooks`）里的
/// 存储的**唯一**一步（BUG-5831）。删除弹窗、消费远端删除墓碑、互联 host 删除、
/// 字幕书删除、删书都走这里，不各写一份。
///
/// 两部分：
/// 1. [persistKeys]（bookKey / 字幕书 uid）的哈希持久目录（[AudiobookStorage.deletePersistDir]，
///    本机导入 / 工作室生成的落点）——与以前一样。
/// 2. 被删行**登记**的路径（[recordedPaths]，删行前取：`audioRoot` / `audioPaths` /
///    对齐 / 字幕 / 封面）落在持久根下的那些顶层目录。互联下载的有声书落在明文目录
///    `<root>/<bookKey 或 uid 的安全名>`（`SyncAssetPackageService._audioBookDir`），
///    不是哈希目录；以前只删哈希目录，几百 MB 的音频永远留在磁盘上。
///
/// 第 2 部分的边界：
/// - 只删持久根**之下**的目录（`<root>/<一段>`），持久根本身、暂存目录不删；持久根
///   之外的路径（引用导入的用户原件）一律不碰——它们只在用户勾了「同时删除本地
///   文件」时由 `deleteAudiobookLocalFiles` 按文件删。
/// - 删之前对照库里**剩下的**全部 `audiobooks` / `srt_books` 行：任何一行登记的路径
///   落在（或就是）这个目录里，目录留着。行删完才调本函数，所以「剩下的行」就是
///   仍然有人认领的存储。
Future<void> reclaimDeletedAudiobookStorage(
  FushiDatabase db, {
  required List<String> persistKeys,
  required List<String> recordedPaths,
}) async {
  for (final String key in persistKeys) {
    if (key.isEmpty) continue;
    await AudiobookStorage.deletePersistDir(key);
  }
  final List<String> owned = AudiobookStorage.appOwnedBookDirsOf(
    recordedPaths,
    audiobooksRoot: await AudiobookStorage.audiobooksRootDir(),
  );
  if (owned.isEmpty) return;
  final List<String> stillRecorded = <String>[
    for (final AudiobookRow r in await db.getAllAudiobooks())
      ...audiobookRowStoragePaths(r),
    for (final SrtBookRow r in await db.getAllSrtBooks())
      ...srtBookRowStoragePaths(r),
  ];
  for (final String dir in owned) {
    if (AudiobookStorage.anyPathTouches(dir, stillRecorded)) continue;
    final Directory d = Directory(dir);
    if (await d.exists()) await d.delete(recursive: true);
  }
}

/// 一行 `audiobooks` 登记的全部存储路径：音频（[AudiobookStorage.recordedAudioPaths]）
/// 加对齐文件。
List<String> audiobookRowStoragePaths(AudiobookRow row) => <String>[
  ...AudiobookStorage.recordedAudioPaths(
    audioRoot: row.audioRoot,
    audioPathsJson: row.audioPathsJson,
  ),
  if (row.alignmentPath.isNotEmpty) row.alignmentPath,
];

/// 一行 `srt_books` 登记的全部存储路径：音频加字幕与封面。
List<String> srtBookRowStoragePaths(SrtBookRow row) => <String>[
  ...AudiobookStorage.recordedAudioPaths(
    audioRoot: row.audioRoot,
    audioPathsJson: row.audioPathsJson,
  ),
  if (row.srtPath.isNotEmpty) row.srtPath,
  if (row.coverPath case final String cover when cover.isNotEmpty) cover,
];
