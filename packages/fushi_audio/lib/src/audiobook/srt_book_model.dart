import 'dart:convert';
import 'package:fushi_core/fushi_core.dart'
    show StoredPath, StoredPathElement, bookKeyOfAudiobookId;

import 'audiobook_model.dart' show AudioCue;

/// 独立 SRT 有声书元数据。
///
/// 不依赖 EPUB，由 SRT 字幕文件 + 音频目录共同构成一本"书"。
/// 对应的 [AudioCue] 存放在同一数据库，[AudioCue.bookUid] = [uid]，
/// [AudioCue.chapterHref] = `srt://default`（单章节策略）。
class SrtBook {
  int? id;

  /// 书的唯一标识，格式 `srtbook_<timestamp_ms>`。
  late String uid;

  /// 书名（用户可编辑，默认取自 SRT 文件名）。
  late String title;

  /// 作者（可选）。
  String? author;

  /// 音频文件目录（本地绝对路径）。folder 模式下非 null，files 模式下为 null。
  String? audioRoot;

  /// 手动选择的音频文件路径列表。files 模式下非 null，folder 模式下为 null。
  ///
  /// 这是 [storedAudioPaths] 在本机的视图（读出时由根注册表解析，下标不变，本机解析
  /// 不了的元素是空串）；新建的书由调用方填刚落盘的本机路径。改已有书的音频列走仓库的
  /// 专门入口，**不得**把这份视图写回库。
  List<String>? audioPaths;

  /// 库里登记的音频路径（`audio_paths_json` 的原值）；读出的书才有，新建的书为 null。
  /// 认「同一组音频」（关提示、比对暂存）比它，不比本机视图。
  List<StoredPathElement>? storedAudioPaths;

  /// 库里的 `audio_root` 原值；读出的书才有，新建的书为 null。旧目录模式落表后它只当
  /// 「这份文件列表来自目录扫描」的标记（[audioFromFolderScan]），不再参与解析播放文件。
  StoredPath? storedAudioRoot;

  /// 文件列表来自目录扫描（行上带 `audio_root`）：删除本地文件一个都不给删
  /// （`audiobook_local_files.dart` 判据 2）。看库里原值，不看本机能不能解析。
  bool get audioFromFolderScan => storedAudioRoot != null;

  /// SRT 文件路径（本地绝对路径）。
  late String srtPath;

  /// 封面图片路径（可选，本地绝对路径）。
  String? coverPath;

  /// 导入时间戳（milliseconds since epoch），用于书架排序。
  late int importedAt;

  /// 关联的 EpubBooks.bookKey（空串表示 standalone SRT，不依赖 EPUB）。
  String bookKey = '';

  /// 内容语言（BCP-47）。SRT 文件本身不声明语言，只能由用户在卡菜单里指定；
  /// null = 未指定 → 跟全局默认内容语言。standalone 书开场时读它决定正文字体链
  /// （配对书的正文由 EpubBooks 行承载，语言记在那边）。
  String? language;

  /// 有声书单一身份（`audiobook_identities.audiobook_id`，v183 I1）：配对行是
  /// `bk:<bookKey>`，独立字幕书是 `srt:<uid>`。由库触发器在建行时写定，模型只读；
  /// 还没落库的新对象为空串。
  String audiobookId = '';

  /// 这条行绑定的正文书（[bookKeyOfAudiobookId]）：EPUB / 漫画有声书的配对行是正文
  /// bookKey，独立字幕书（含 BUG-4197 由 cue 生成正文的那类，[bookKey] 非空）是 null。书架
  /// 卡片、库操作判「这是有声书还是字幕书、走哪个对话框 / 任务」一律看它，不按「有没有
  /// `audiobooks` 行」猜。
  String? get textBookKey => bookKeyOfAudiobookId(audiobookId);

  /// 用户对**这一组**音频路径关掉了「音频缺失」提示（`srt_books.
  /// audio_missing_dismissed_paths_json`）；null = 没关过。路径换了提示重新出现。
  List<StoredPathElement>? audioMissingDismissedPaths;

  /// 转成纯字幕书时暂存的原音频路径（`srt_books.detached_audio_paths_json`）；
  /// null = 没有暂存。
  List<StoredPathElement>? detachedAudioPaths;

  /// 库里这组 cue 没能分到各音频文件时探不出时长的文件名（`srt_books.
  /// cues_not_split_files_json`，拍板台 pr4882b）；null = 已分好或不需要分。读出的书才有，
  /// 只读：唯一写口是 `SrtBookRepository.saveCues`（随 cue 整组重写）。
  List<String>? cuesNotSplitFiles;
}

/// `srt_books.cues_not_split_files_json` 的编码（唯一实现，仓库与同步包共用）：null / 空 →
/// NULL（这组 cue 已分好），否则文件名的 JSON 数组。
String? encodeCuesNotSplitFiles(List<String>? files) =>
    files == null || files.isEmpty ? null : jsonEncode(files);

/// [encodeCuesNotSplitFiles] 的逆：NULL、坏 JSON、空数组都读成 null（坏数据不让书架
/// 误报，也不让读取端崩）；元素只收非空字符串。
List<String>? decodeCuesNotSplitFiles(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (decoded is! List) return null;
  final List<String> files = <String>[
    for (final Object? f in decoded)
      if (f is String && f.isNotEmpty) f,
  ];
  return files.isEmpty ? null : files;
}
