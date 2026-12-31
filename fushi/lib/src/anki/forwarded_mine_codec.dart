/// 一次制卡请求（`mineEntry` 的 rawPayloadJson + [AnkiMiningContext]）与
/// [ForwardedMinePayload] 之间的双向转换。
///
/// 两个方向各有一个消费方以外的第二个用户，所以抽在这里而不是各写一份：
/// * **打包**（[ForwardedMinePayloadBuilder]）：互联「制卡到已配对设备」把请求发给
///   主机前要把所有本地媒体读成字节；待发制卡队列入队时要趁调用方清理临时文件前
///   把同样的东西冻结下来。
/// * **还原**（[withMaterializedMiningContext]）：主机收到转发请求、待发队列补发时，
///   都要把字节落回本机文件、重建 context，再走本地 `mineEntry` 渲染链路。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';

// 还原方向在 fushi_engine（无头服务端当落地设备也用）；转导出，既有 import 不变。
export 'package:fushi_engine/sync/forwarded_mine_materialize.dart';

/// 加载一批词典媒体（外字/内嵌图）的字节，返回与入参等长的列表（取不到为 null）。
/// 默认走 `FushiDicts.mediaFiles`（一条引擎命令取整批）。
typedef DictMediaByteLoader =
    Future<List<Uint8List?>> Function(
      List<({String dictionary, String path})> requests,
    );

/// 读取本地文件字节（封面/音频临时文件）。默认走 `dart:io File`；文件缺失返回 null。
typedef LocalFileByteLoader = Future<Uint8List?> Function(String path);

/// 下载远程单词音频，返回本机文件路径；下不到返回 null。
typedef RemoteAudioDownloader = Future<String?> Function(String url);

/// 把一次制卡请求打包成 [ForwardedMinePayload]，媒体全部读成字节。
///
/// 媒体的四个来源：封面 ← `context.coverPath`；句子音频 ←
/// `context.sentenceAudioPath`；单词音频 ← `fields['audio']`（本地文件与
/// `data:` URI 搬字节；`http` URL 在给了 [remoteAudioDownloader] 时下载后搬字节，
/// 否则原样留在 rawPayloadJson）；词典外字 ← `FushiDicts.mediaFiles`。任何一样读不到
/// 只当缺失，不影响其余。
class ForwardedMinePayloadBuilder {
  ForwardedMinePayloadBuilder({
    DictMediaByteLoader? dictMediaLoader,
    LocalFileByteLoader? fileByteLoader,
    RemoteAudioDownloader? remoteAudioDownloader,
  }) : _dictMediaLoader = dictMediaLoader ?? _defaultDictMediaLoader,
       _fileByteLoader = fileByteLoader ?? _defaultFileByteLoader,
       _remoteAudioDownloader = remoteAudioDownloader;

  final DictMediaByteLoader _dictMediaLoader;
  final LocalFileByteLoader _fileByteLoader;
  final RemoteAudioDownloader? _remoteAudioDownloader;

  static Future<List<Uint8List?>> _defaultDictMediaLoader(
    List<({String dictionary, String path})> requests,
  ) => FushiDicts.mediaFiles(requests);

  static Future<Uint8List?> _defaultFileByteLoader(String path) async {
    final File file = File(path);
    if (!file.existsSync()) return null;
    try {
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<ForwardedMinePayload> build({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    // 封面 + 句子音频：context 里是本地文件路径，读成字节。
    final Uint8List? coverBytes = await _readPath(context.coverPath);
    final Uint8List? sentenceAudioBytes = context.synchronizedVideo
        ? null
        : await _readPath(context.sentenceAudioPath);

    // 单词音频 + 词典外字：从 rawPayloadJson 解析。解析失败不致命——仍保留文本卡。
    Uint8List? wordAudioBytes;
    String? wordAudioExt;
    List<ForwardedDictMedia> dictMedia = const <ForwardedDictMedia>[];
    try {
      final AnkiMiningPayload parsed = AnkiMiningPayload.fromJson(
        jsonDecode(rawPayloadJson) as Map<String, dynamic>,
      );
      final AnkiAudioRefKind audioKind = AnkiAudioRef.classify(parsed.audio);
      final String? localPath = switch (audioKind) {
        AnkiAudioRefKind.localFile => AnkiAudioRef.localPath(parsed.audio),
        AnkiAudioRefKind.remoteUrl => await _remoteAudioDownloader?.call(
          parsed.audio,
        ),
        _ => null,
      };
      if (localPath != null) {
        wordAudioBytes = await _readPath(localPath);
        wordAudioExt = fileExtensionOf(localPath);
      } else if (audioKind == AnkiAudioRefKind.dataUri) {
        // BUG-1050：`data:` 内联单词发音（本地音频库命中）——解码成字节带走，
        // 否则转发 / 补发的卡丢单词音频（与本地落卡同一根因）。
        final AnkiAudioData? data = AnkiAudioRef.decodeDataUri(parsed.audio);
        if (data != null) {
          wordAudioBytes = data.bytes;
          wordAudioExt = data.extension;
        }
      }
      dictMedia = await _collectDictionaryMedia(parsed.dictionaryMedia);
    } catch (_) {
      // 非结构化 payload（视频等直接传 fields）——无词典外字/本地音频要搬。
    }

    return ForwardedMinePayload(
      rawPayloadJson: rawPayloadJson,
      sentence: context.sentence,
      cueSentence: context.cueSentence,
      subtitleTracks: context.subtitleTracks,
      documentTitle: context.documentTitle,
      sentenceOffset: context.sentenceOffset,
      sentenceFurigana: context.sentenceFurigana,
      sentenceReading: context.sentenceReading,
      source: context.source?.name,
      sourceLink: context.sourceLink,
      sourceUrl: context.sourceUrl,
      bookTitleTag: context.bookTitleTag,
      collectionTag: context.collectionTag,
      seriesTitle: context.seriesTitle,
      charPositionText: context.charPositionText,
      clipStartMs: context.clipStartMs,
      clipEndMs: context.clipEndMs,
      nsfwCover: context.nsfwCover,
      speechSubtitle: context.speechSubtitle,
      subtitleTimings: context.subtitleTimings,
      coverBytes: coverBytes,
      coverExt: fileExtensionOf(context.coverPath),
      sentenceAudioBytes: sentenceAudioBytes,
      sentenceAudioExt: fileExtensionOf(context.sentenceAudioPath),
      originalSentenceAudioMissed: context.originalSentenceAudioMissed,
      synchronizedVideo: context.synchronizedVideo,
      wordAudioBytes: wordAudioBytes,
      wordAudioExt: wordAudioExt,
      dictionaryMedia: dictMedia,
    );
  }

  Future<List<ForwardedDictMedia>> _collectDictionaryMedia(
    List<DictionaryMedia> media,
  ) async {
    final List<({String dictionary, String path})> wanted =
        <({String dictionary, String path})>[
          for (final DictionaryMedia m in media)
            if (m.dictionary.isNotEmpty && m.path.isNotEmpty)
              (dictionary: m.dictionary, path: m.path),
        ];
    if (wanted.isEmpty) return const <ForwardedDictMedia>[];
    final List<Uint8List?> loaded = await _dictMediaLoader(wanted);
    final List<ForwardedDictMedia> out = <ForwardedDictMedia>[];
    for (int i = 0; i < wanted.length; i++) {
      final Uint8List? bytes = loaded[i];
      if (bytes == null || bytes.isEmpty) continue;
      out.add(
        ForwardedDictMedia(
          dictionary: wanted[i].dictionary,
          path: wanted[i].path,
          bytes: bytes,
        ),
      );
    }
    return out;
  }

  Future<Uint8List?> _readPath(String? path) async {
    if (path == null || path.isEmpty) return null;
    return _fileByteLoader(path);
  }
}

/// 路径的扩展名（不含点）；没有扩展名返回 null。
String? fileExtensionOf(String? path) {
  if (path == null || path.isEmpty) return null;
  final String base = path.split(RegExp(r'[/\\]')).last;
  final int dot = base.lastIndexOf('.');
  if (dot < 0 || dot == base.length - 1) return null;
  return base.substring(dot + 1);
}
