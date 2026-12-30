/// 图形字幕（PGS / VobSub / DVB）整轨识别出来的文字稿：外部 AI 校对识别结果时读写的那一份。
///
/// 识别产物是字幕目录里的一个 SRT，旁边放一份记录（`<字幕>.ocr.json`）：逐条文字与时间、
/// SRT 的内容哈希、改过的行最初的文字。两份一次提交（[FileSetCommit]），断在中间时下次打开
/// 接着做完。
///
/// **能读写哪些文件**：只认 app 自己的字幕目录里、名字符合 [ImageSubtitleTranscript.isId] 的
/// 文件。用户媒体目录里就算放着同名的记录与提交日志（下载的包里夹带的）也一律不读、不信。
/// 目录之内仍要有记录、且 SRT 现在的内容与记录的哈希一致才写。用户自带的字幕没有
/// 记录，用户改过的对不上哈希，两种都不碰；文件名像不像识别产物不作数。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/asr/transcript_line_edit.dart';
import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/media/video/subtitle/srt_writer.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:path/path.dart' as p;

/// 识别产物的文件名前缀（播放页整轨识别与整库补字幕共用）。
const String kImageSubtitleFilePrefix = 'graphic-ocr-';

class ImageSubtitleTranscript {
  ImageSubtitleTranscript._({
    required this.subtitlePath,
    required this.bookUid,
    required this.videoPath,
    required this.streamIndex,
    required this.cues,
    required this.originals,
    required String sha1,
  }) : _sha1 = sha1;

  final String subtitlePath;

  /// 识别时正在放的条目；清它缓存的字幕句要用。
  final String? bookUid;

  /// 图形轨所在的本机视频文件与流序号：外部 AI 想看原图时从这里取。远端视频为 null。
  final String? videoPath;
  final int? streamIndex;

  /// 行号就是下标。
  final List<SrtBlock> cues;

  /// 改过的行号 → 识别出来的原文。
  final Map<int, String> originals;
  String _sha1;

  static String _recordPath(String subtitlePath) => '$subtitlePath.ocr.json';

  static FileSetCommit _commit(String subtitlePath) => FileSetCommit(
    File('$subtitlePath.ocr.commit.json'),
    files: <String>[subtitlePath, _recordPath(subtitlePath)],
  );

  /// 对外的稿 id：字幕文件名去掉扩展名。
  String get id => p.basenameWithoutExtension(subtitlePath);

  /// [id] 是不是识别产物的 id（同时挡住路径分隔符与 `..`）。
  static bool isId(String id) => RegExp(
    '^$kImageSubtitleFilePrefix[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)*\$',
  ).hasMatch(id);

  static String _pathOf(Directory subtitlesDirectory, String id) =>
      p.join(subtitlesDirectory.path, '$id.srt');

  /// 在 app 的字幕目录里写下识别结果（`<id>.srt` 与记录）。[cues] 不能为空，也不能有空文字
  /// 的条目。
  static Future<ImageSubtitleTranscript> create({
    required Directory subtitlesDirectory,
    required String id,
    required List<SrtBlock> cues,
    required String? bookUid,
    String? videoPath,
    int? streamIndex,
  }) async {
    if (!isId(id)) throw ArgumentError.value(id, 'id');
    final ImageSubtitleTranscript transcript = ImageSubtitleTranscript._(
      subtitlePath: _pathOf(subtitlesDirectory, id),
      bookUid: bookUid,
      videoPath: videoPath,
      streamIndex: streamIndex,
      cues: List<SrtBlock>.of(cues),
      originals: <int, String>{},
      sha1: '',
    );
    await transcript._save();
    return transcript;
  }

  /// 稿 [id]；不是识别产物的 id、字幕不在了或记录坏了返回 null。
  static Future<ImageSubtitleTranscript?> openById(
    Directory subtitlesDirectory,
    String id,
  ) async {
    if (!isId(id)) return null;
    final String subtitlePath = _pathOf(subtitlesDirectory, id);
    await _commit(subtitlePath).settle();
    final File record = File(_recordPath(subtitlePath));
    if (!await record.exists() || !await File(subtitlePath).exists()) {
      return null;
    }
    try {
      final Object? json = jsonDecode(await record.readAsString());
      if (json is! Map) return null;
      final Object? rows = json['cues'];
      final Object? hash = json['sha1'];
      if (rows is! List || hash is! String) return null;
      final Object? originals = json['originals'];
      return ImageSubtitleTranscript._(
        subtitlePath: subtitlePath,
        bookUid: json['bookUid'] as String?,
        videoPath: json['videoPath'] as String?,
        streamIndex: (json['streamIndex'] as num?)?.toInt(),
        cues: <SrtBlock>[
          for (final Object? row in rows)
            if (row case <Object?>[
              final int start,
              final int end,
              final String text,
            ])
              (startMs: start, endMs: end, text: text)
            else
              throw const FormatException('bad cue'),
        ],
        originals: <int, String>{
          if (originals is Map)
            for (final MapEntry<Object?, Object?> e in originals.entries)
              int.parse('${e.key}'): '${e.value}',
        },
        sha1: hash,
      );
    } on FormatException {
      return null;
    }
  }

  /// 选着的字幕 [path] 是 [subtitlesDirectory] 里的识别产物时打开它，否则 null。
  static Future<ImageSubtitleTranscript?> openSelected(
    Directory subtitlesDirectory,
    String path,
  ) async {
    final String id = p.basenameWithoutExtension(path);
    return isId(id) && p.equals(path, _pathOf(subtitlesDirectory, id))
        ? openById(subtitlesDirectory, id)
        : null;
  }

  String get revision => transcriptTimelineRevision(<(int, int)>[
    for (final SrtBlock c in cues) (c.startMs, c.endMs),
  ]);

  /// 字幕文件仍是 Fushi 上次写下的样子。
  Future<bool> isOwned() async {
    final File file = File(subtitlePath);
    return await file.exists() &&
        sha1.convert(await file.readAsBytes()).toString() == _sha1;
  }

  /// 一行的文字是 [text] 时给外部 AI 的指纹（[transcriptLineRev]）。
  static String lineRev(
    String text,
    SettingMap settings,
    PrivateFingerprint fingerprint,
  ) => transcriptLineRev(
    text,
    settings: settings,
    fingerprint: fingerprint,
    normalize: _normalized,
  );

  /// 判定外部 AI 的提交。与校对生成的字幕同一套；不同的是保留换行（图形字幕一屏常有两行，
  /// 换行是原样识别出来的），也不改标点。
  TranscriptEditPlan plan(
    List<TranscriptLineEdit> edits, {
    required PrivateFingerprint fingerprint,
    SettingMap settings = SettingMap.empty,
  }) => planTranscriptEdits(
    <String>[for (final SrtBlock c in cues) c.text],
    edits,
    settings: settings,
    fingerprint: fingerprint,
    normalize: _normalized,
    accept: (String masked, String text) =>
        settings.keepsMarkers(masked, text) ? text : null,
  );

  /// SRT 用空行分隔条目，文字里不能有空行。
  static String _normalized(String text) => LineSplitter.split(text)
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .join('\n');

  /// 换掉这些行（行号 → 文字）。字幕被改过时什么都不写、返回 false。
  Future<bool> write(Map<int, String> texts) async {
    texts.forEach((int id, String text) {
      final String original = originals.putIfAbsent(id, () => cues[id].text);
      if (original == text) originals.remove(id);
      cues[id] = (startMs: cues[id].startMs, endMs: cues[id].endMs, text: text);
    });
    try {
      await _save(owned: _sha1);
      return true;
    } on FileSetConflict {
      return false;
    }
  }

  /// 撤销一次写回：每一行现在仍是那次写下的字才放回，否则返回 false、什么都不写。
  Future<bool> restore(
    List<TranscriptLineChange> changes, {
    required String revision,
  }) async {
    if (this.revision != revision ||
        changes.any(
          (TranscriptLineChange c) =>
              c.id < 0 || c.id >= cues.length || cues[c.id].text != c.after,
        )) {
      return false;
    }
    return write(<int, String>{
      for (final TranscriptLineChange c in changes) c.id: c.before,
    });
  }

  /// [owned] = 字幕现在必须仍是这个哈希，否则什么都不写、抛 [FileSetConflict]。
  Future<void> _save({String? owned}) async {
    final String srt = writeSrtBlocks(cues);
    final String hash = sha1.convert(utf8.encode(srt)).toString();
    await _commit(subtitlePath).commit(<FileSetChange>[
      FileSetChange.text(
        subtitlePath,
        srt,
        expected: owned == null
            ? null
            : (Uint8List current) => sha1.convert(current).toString() == owned,
      ),
      FileSetChange.text(
        _recordPath(subtitlePath),
        jsonEncode(<String, Object?>{
          'sha1': hash,
          if (bookUid != null) 'bookUid': bookUid,
          if (videoPath != null) 'videoPath': videoPath,
          if (streamIndex != null) 'streamIndex': streamIndex,
          if (originals.isNotEmpty)
            'originals': <String, String>{
              for (final MapEntry<int, String> e in originals.entries)
                '${e.key}': e.value,
            },
          'cues': <Object?>[
            for (final SrtBlock c in cues)
              <Object?>[c.startMs, c.endMs, c.text],
          ],
        }),
      ),
    ]);
    _sha1 = hash;
  }
}
