/// 有声书包（`.fushi-audiobook`）的包清单（纯逻辑）。格式说明见
/// `docs/specs/2026-12-24-audiobook-sentence-storage-and-package.md` §3。
///
/// 包是不可信输入：清单里的字段类型不对按「不是有效的包」拒收，路径只用这里的常量，不从
/// 清单里读。
library;

import 'dart:convert';

import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/utils/archive/media_package.dart';

const String kAudiobookPackageFormat = 'fushi-audiobook';
const String kAudiobookPackageExtension = '.fushi-audiobook';
const int kAudiobookPackageVersion = 1;

/// 包内路径。
abstract final class AudiobookPackagePaths {
  static const String manifest = 'package.json';
  static const String series = 'series.json';

  /// 正文与音频所在的目录，也是进摘要的那一组。
  static const String book = 'book';
  static const String epub = '$book/book.epub';

  /// 音频、时间轴、逐字时间、封面与各章清单：同步用的有声书包原样内嵌。
  static const String audio = '$book/audio.fushiaudio';
  static const String cast = 'cast.json';
  static const String voicing = 'voicing.json';
  static const String rules = 'rules.json';

  /// 选角 / 系列档案的头像里，包里这本书的卷标。
  static const String volumeId = 'book';
}

/// 包里提到的一个声音：只有 id 与名字，不含模型。
typedef AudiobookPackageVoice = ({String id, String name});

/// 包清单读不了；[code] 是 `invalid` 或 `too_new`。
class AudiobookPackageFormatException implements Exception {
  const AudiobookPackageFormatException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'AudiobookPackageFormatException($code, $message)';
}

class AudiobookPackageManifest {
  const AudiobookPackageManifest({
    required this.createdAt,
    required this.app,
    required this.title,
    required this.epubTitle,
    required this.author,
    required this.content,
    required this.generated,
    required this.chapters,
    required this.lines,
    required this.voices,
    required this.seriesTitle,
    required this.seriesVolumes,
    required this.files,
  });

  final int createdAt;
  final String app;
  final String title;

  /// EPUB 里写的书名：导入后本机的书名取它，[title] 是导出端书架上的（可能带 ` (2)` 或改过名）。
  final String epubTitle;
  final String? author;

  /// EPUB 正文摘要：同名书是不是同一本靠它认。
  final String content;

  /// 制作出来的（可以接着改单句）；false = 导入的真人有声书等。
  final bool generated;

  /// 音频文件数（制作出来的 = 章数）与时间轴句数。
  final int chapters;
  final int lines;

  /// 用到的声音。
  final List<AudiobookPackageVoice> voices;

  /// 所属系列的名字；null = 不属于任何系列。
  final String? seriesTitle;

  /// 系列各卷的先后（含没有一起导出的卷，只记书名与内容标识）。
  final List<CastAvatarOrigin> seriesVolumes;

  final MediaPackageFiles files;

  CastAvatarOrigin get origin =>
      CastAvatarOrigin(title: title, content: content);

  AudiobookPackageManifest withFiles(MediaPackageFiles files) =>
      AudiobookPackageManifest(
        createdAt: createdAt,
        app: app,
        title: title,
        epubTitle: epubTitle,
        author: author,
        content: content,
        generated: generated,
        chapters: chapters,
        lines: lines,
        voices: voices,
        seriesTitle: seriesTitle,
        seriesVolumes: seriesVolumes,
        files: files,
      );

  String encode() => jsonEncode(<String, Object?>{
    'format': kAudiobookPackageFormat,
    'version': kAudiobookPackageVersion,
    'createdAt': createdAt,
    'app': app,
    'book': <String, Object?>{
      'title': title,
      'epubTitle': epubTitle,
      'author': ?author,
      'content': content,
    },
    'audio': <String, Object?>{
      'generated': generated,
      'chapters': chapters,
      'lines': lines,
      'voices': <Object?>[
        for (final AudiobookPackageVoice v in voices)
          <String, Object?>{'id': v.id, 'name': v.name},
      ],
    },
    if (seriesTitle != null)
      'series': <String, Object?>{
        'title': seriesTitle,
        'volumes': <Object?>[
          for (final CastAvatarOrigin v in seriesVolumes) v.toJson(),
        ],
      },
    'files': files.toJson(),
  });

  /// [text] 为 null（包里没有清单）与内容不对都抛 [AudiobookPackageFormatException]。
  static AudiobookPackageManifest decode(String? text) {
    const AudiobookPackageFormatException invalid =
        AudiobookPackageFormatException('invalid', '包清单缺失或内容不对');
    final Object? raw;
    try {
      raw = text == null ? null : jsonDecode(text);
    } on FormatException {
      throw invalid;
    }
    if (raw is! Map || raw['format'] != kAudiobookPackageFormat) throw invalid;
    final Object? version = raw['version'];
    if (version is! int || version < 1) throw invalid;
    if (version > kAudiobookPackageVersion) {
      throw AudiobookPackageFormatException('too_new', '包版本 $version');
    }
    final Object? book = raw['book'];
    final Object? audio = raw['audio'];
    final Object? series = raw['series'];
    final MediaPackageFiles? files = MediaPackageFiles.fromJson(raw['files']);
    if (book is! Map || audio is! Map || files == null) throw invalid;
    final Object? title = book['title'];
    final Object? epubTitle = book['epubTitle'];
    final Object? author = book['author'];
    final Object? content = book['content'];
    if (title is! String || title.trim().isEmpty) throw invalid;
    if (content is! String || content.isEmpty) throw invalid;
    int count(Object? v) => v is int && v > 0 ? v : 0;
    final Object? voices = audio['voices'];
    final Object? volumes = series is Map ? series['volumes'] : null;
    return AudiobookPackageManifest(
      createdAt: count(raw['createdAt']),
      app: '${raw['app'] ?? ''}',
      title: title,
      epubTitle: epubTitle is String && epubTitle.trim().isNotEmpty
          ? epubTitle
          : title,
      author: author is String && author.isNotEmpty ? author : null,
      content: content,
      generated: audio['generated'] == true,
      chapters: count(audio['chapters']),
      lines: count(audio['lines']),
      voices: <AudiobookPackageVoice>[
        if (voices is List)
          for (final Object? v in voices)
            if (v is Map && v['id'] is String && v['id'] != '')
              (
                id: v['id']! as String,
                name: v['name'] is String && v['name'] != ''
                    ? v['name']! as String
                    : v['id']! as String,
              ),
      ],
      seriesTitle: series is Map ? '${series['title'] ?? ''}' : null,
      seriesVolumes: <CastAvatarOrigin>[
        if (volumes is List)
          for (final Object? v in volumes) ?CastAvatarOrigin.fromJson(v),
      ],
      files: files,
    );
  }
}
