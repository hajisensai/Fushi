import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart';

/// 互联「制卡到服务端」转发载体（`POST /api/mine/forward`）。
///
/// 客户端把一次**未渲染**的制卡请求（`repo.mineEntry(rawPayloadJson, context)` 的三要素）
/// 连同**所有本地媒体字节**序列化后发给已配对主机；主机用**它自己的** Anki 后端 +
/// 字段映射/牌组渲染并落卡（服务端拥有制卡配置）。这与浏览器扩展用的 `/api/mine`
/// （[ImmersionMinePayload]，携带已渲染 fields + 视频截图/clip）是**两条独立路径**，
/// 互不影响契约。
///
/// 媒体的四个来源（见 `docs` / 映射结论）：
/// * [coverBase64]      ← `context.coverPath`（EPUB 封面 / 视频 GIF·帧·截图临时文件；要遮住的走
///   `nsfwCoverBase64`，见 [nsfwCover]）
/// * [sentenceAudioBase64] ← `context.sasayakiAudioPath`（有声书裁句 / 视频音频临时文件）
/// * [wordAudioBase64]  ← `fields['audio']` 的单词发音。`http(s)` URL 也由客户端下载好带走：
///   主机不信任对端给的地址，只肯替它从公网下载（`landPeerWordAudio`）；客户端没下到时 URL
///   才留在 [rawPayloadJson] 里
/// * [dictionaryMedia]  ← 每条 `DictionaryMedia{dictionary,path}` 经 `FushiDicts.mediaFiles`
///   取到的外字/词典内嵌图字节（服务端未必装同款词典，必须由客户端搬字节）
///
/// 所有字节字段可空：缺失即降级（服务端少一样媒体，卡仍建），绝不因单个媒体坏掉整卡。
class ForwardedMinePayload {
  const ForwardedMinePayload({
    required this.rawPayloadJson,
    required this.sentence,
    this.cueSentence,
    this.subtitleTracks,
    this.documentTitle,
    this.sentenceOffset,
    this.sentenceFurigana = '',
    this.sentenceReading = '',
    this.source,
    this.sourceLink,
    this.sourceUrl,
    this.bookTitleTag,
    this.collectionTag,
    this.seriesTitle,
    this.charPositionText,
    this.clipStartMs,
    this.clipEndMs,
    this.nsfwCover = false,
    this.speechSubtitle = false,
    this.subtitleTimings = '',
    this.coverBytes,
    this.coverExt,
    this.sentenceAudioBytes,
    this.sentenceAudioExt,
    this.originalSentenceAudioMissed = false,
    this.synchronizedVideo = false,
    this.wordAudioBytes,
    this.wordAudioExt,
    this.dictionaryMedia = const <ForwardedDictMedia>[],
  });

  /// 逐字转发的 JS 制卡 fields JSON（与本地 `repo.mineEntry` 的 `rawPayloadJson` 完全一致）。
  final String rawPayloadJson;
  final String sentence;
  final String? cueSentence;

  /// [AnkiMiningContext.subtitleTracks]；wire 键 `subtitleTracks`（形状见
  /// [SubtitleTrackTexts.toJson]），空时省略——老主机不认识这个键，照旧落卡、两个字幕
  /// 原文占位符渲染成空串。
  final SubtitleTrackTexts? subtitleTracks;
  final String? documentTitle;
  final int? sentenceOffset;
  final String sentenceFurigana;
  final String sentenceReading;

  /// `AnkiMiningSource.name`（`'book'` / `'video'` / `'game'` / `'music'` / `'manga'`）；
  /// null 或接收端不认识的名字 = 不追加分类标签。
  final String? source;
  final CardSourceLink? sourceLink;

  /// `AnkiMiningContext.sourceUrl`：外部网页来源（app 内浏览器制卡）。可空 = 非网页
  /// 来源，或对端是尚未带这个键的旧版本——`{source-link}` 退回纯标题，卡照建。
  final String? sourceUrl;
  final String? bookTitleTag;
  final String? collectionTag;

  /// `AnkiMiningContext.seriesTitle`：出处的上一级（系列原名）。可空 = 不属系列，或对端是尚未带这个键的旧版本
  /// ——出处只有集这一级，卡照建。
  final String? seriesTitle;

  /// `AnkiMiningContext.charPositionText`：发送端按其界面语言格式化好的制卡位置文本，
  /// 服务端写进 MiscInfo（等价）字段。可空 = 非小说来源、开关关闭、锚点取不到，或对端是
  /// 尚未带这个键的旧版本——服务端解析成 null，不写，卡照建。
  ///
  /// wire 键是新的 `charPositionText`，不复用旧 `charPositionTag`：旧版接收端会把
  /// `charPositionTag` 的值当标签打，送一句带空格的位置文本过去会变成垃圾标签。旧版发送端
  /// 的 `charPositionTag`（`chars_12345` 标签字面量）不再读：位置不进标签了。
  final String? charPositionText;

  /// `AnkiMiningContext.clipStartMs|clipEndMs`：本卡截取的媒体片段起止（毫秒偏移），
  /// 服务端渲染 `{clip-timestamp}` 用。可空 = 无时间轴来源（书 / galgame），或对端是
  /// 尚未带这两个键的旧版本——服务端解析成 null，占位符渲染成空串，卡照建。
  final int? clipStartMs;
  final int? clipEndMs;

  /// [AnkiMiningContext.nsfwCover]：封面要遮住。只在 true 时上 wire，封面字节随之改走
  /// `nsfwCoverBase64`：不认识遮图标签的旧主机也就不认识这个键，落下的是没有图的卡，而不是
  /// 没遮的原图。
  final bool nsfwCover;

  /// [AnkiMiningContext.speechSubtitle]：句子来自语音识别字幕，标签由落卡那台按自己的
  /// 设置打。只在 true 时上 wire，老主机不认就照常落卡。
  final bool speechSubtitle;

  /// `AnkiMiningContext.subtitleTimings`：`{subtitle-timings}` 的成品值（发送端定下片段后算好）。
  /// 空串不上 wire；旧版本对端不发 = 空串，占位符渲染成空。
  final String subtitleTimings;

  final Uint8List? coverBytes;

  /// 封面原文件扩展名（不含点，如 `jpg`/`gif`/`png`），供服务端命名临时文件、保留容器类型。
  final String? coverExt;
  final Uint8List? sentenceAudioBytes;
  final String? sentenceAudioExt;

  /// [AnkiMiningContext.originalSentenceAudioMissed]：待发队列重放时不把没取到原声的卡当成
  /// 「来源没有原声」。只在 true 时上 wire；老对端不认识这个键，照旧落卡。
  final bool originalSentenceAudioMissed;

  /// The cover already contains sentence audio; transfer and materialize it once.
  /// Missing on older peers means independent cover/audio, preserving their contract.
  final bool synchronizedVideo;
  final Uint8List? wordAudioBytes;
  final String? wordAudioExt;
  final List<ForwardedDictMedia> dictionaryMedia;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'rawPayloadJson': rawPayloadJson,
    'sentence': sentence,
    if (cueSentence != null) 'cueSentence': cueSentence,
    if (subtitleTracks case final SubtitleTrackTexts tracks
        when !tracks.isEmpty)
      'subtitleTracks': tracks.toJson(),
    if (documentTitle != null) 'documentTitle': documentTitle,
    if (sentenceOffset != null) 'sentenceOffset': sentenceOffset,
    if (sentenceFurigana.isNotEmpty) 'sentenceFurigana': sentenceFurigana,
    if (sentenceReading.isNotEmpty) 'sentenceReading': sentenceReading,
    if (source != null) 'source': source,
    if (sourceLink != null) 'sourceLink': sourceLink!.toUri().toString(),
    if (sourceUrl != null) 'sourceUrl': sourceUrl,
    if (bookTitleTag != null) 'bookTitleTag': bookTitleTag,
    if (collectionTag != null) 'collectionTag': collectionTag,
    if (seriesTitle != null) 'seriesTitle': seriesTitle,
    if (charPositionText != null) 'charPositionText': charPositionText,
    if (clipStartMs != null) 'clipStartMs': clipStartMs,
    if (clipEndMs != null) 'clipEndMs': clipEndMs,
    if (subtitleTimings.isNotEmpty) 'subtitleTimings': subtitleTimings,
    if (nsfwCover) 'nsfwCover': true,
    if (speechSubtitle) 'speechSubtitle': true,
    if (coverBytes case final Uint8List cover)
      (nsfwCover ? 'nsfwCoverBase64' : 'coverBase64'): base64Encode(cover),
    if (coverExt != null) 'coverExt': coverExt,
    if (synchronizedVideo) 'synchronizedVideo': true,
    if (originalSentenceAudioMissed) 'originalSentenceAudioMissed': true,
    if (sentenceAudioBytes != null && !synchronizedVideo)
      'sentenceAudioBase64': base64Encode(sentenceAudioBytes!),
    if (sentenceAudioExt != null && !synchronizedVideo)
      'sentenceAudioExt': sentenceAudioExt,
    if (wordAudioBytes != null)
      'wordAudioBase64': base64Encode(wordAudioBytes!),
    if (wordAudioExt != null) 'wordAudioExt': wordAudioExt,
    if (dictionaryMedia.isNotEmpty)
      'dictionaryMedia': dictionaryMedia
          .map((ForwardedDictMedia m) => m.toJson())
          .toList(),
  };

  /// `fields` 缺失/非法（[rawPayloadJson] 不是字符串）→ 抛 [FormatException]（真正的坏请求，
  /// 由调用方转 400）。媒体字节 base64 坏了只当该媒体缺失（降级），不抛。
  static ForwardedMinePayload fromJson(Map<String, dynamic> json) {
    final Object? raw = json['rawPayloadJson'];
    if (raw is! String || raw.isEmpty) {
      throw const FormatException('rawPayloadJson must be a non-empty string');
    }
    final Object? dmRaw = json['dictionaryMedia'];
    final List<ForwardedDictMedia> media = dmRaw is List
        ? dmRaw
              .whereType<Map>()
              .map(
                (Map e) =>
                    ForwardedDictMedia.fromJson(Map<String, dynamic>.from(e)),
              )
              .where((ForwardedDictMedia m) => m.bytes != null)
              .toList(growable: false)
        : const <ForwardedDictMedia>[];
    return ForwardedMinePayload(
      rawPayloadJson: raw,
      sentence: json['sentence'] as String? ?? '',
      cueSentence: json['cueSentence'] as String?,
      subtitleTracks: SubtitleTrackTexts.fromJson(json['subtitleTracks']),
      documentTitle: json['documentTitle'] as String?,
      sentenceOffset: (json['sentenceOffset'] as num?)?.toInt(),
      sentenceFurigana: json['sentenceFurigana'] as String? ?? '',
      sentenceReading: json['sentenceReading'] as String? ?? '',
      source: json['source'] as String?,
      sourceLink: json['sourceLink'] == null
          ? null
          : CardSourceLink.parse(json['sourceLink'] as String),
      sourceUrl: json['sourceUrl'] as String?,
      bookTitleTag: json['bookTitleTag'] as String?,
      collectionTag: json['collectionTag'] as String?,
      seriesTitle: json['seriesTitle'] as String?,
      charPositionText: json['charPositionText'] as String?,
      clipStartMs: (json['clipStartMs'] as num?)?.toInt(),
      clipEndMs: (json['clipEndMs'] as num?)?.toInt(),
      subtitleTimings: json['subtitleTimings'] as String? ?? '',
      nsfwCover: json['nsfwCover'] == true,
      speechSubtitle: json['speechSubtitle'] == true,
      coverBytes: tryDecodeBase64(
        json['nsfwCoverBase64'] ?? json['coverBase64'],
      ),
      coverExt: sanitizeExt(json['coverExt']),
      sentenceAudioBytes: tryDecodeBase64(json['sentenceAudioBase64']),
      sentenceAudioExt: sanitizeExt(json['sentenceAudioExt']),
      originalSentenceAudioMissed: json['originalSentenceAudioMissed'] == true,
      synchronizedVideo: json['synchronizedVideo'] == true,
      wordAudioBytes: tryDecodeBase64(json['wordAudioBase64']),
      wordAudioExt: sanitizeExt(json['wordAudioExt']),
      dictionaryMedia: media,
    );
  }

  /// 容错 base64 解码：非字符串/空/格式错都返回 null（媒体缺失即降级，不抛）。
  static Uint8List? tryDecodeBase64(Object? value) {
    if (value is! String || value.isEmpty) return null;
    try {
      return base64Decode(value);
    } on FormatException {
      return null;
    }
  }

  /// 规范化扩展名：只保留字母数字，截断到 8 字符，空则返回 null。防止客户端塞入路径分隔符
  /// 或过长串影响服务端临时文件命名。
  static String? sanitizeExt(Object? value) {
    if (value is! String) return null;
    final String cleaned = value
        .replaceAll(RegExp(r'[^A-Za-z0-9]'), '')
        .toLowerCase();
    if (cleaned.isEmpty) return null;
    return cleaned.length > 8 ? cleaned.substring(0, 8) : cleaned;
  }
}

/// 转发的单条词典媒体：词典名 `dictionary` + 原 `path`（服务端据此按
/// `ankiDictionaryMediaCacheFilename(dictionary, path)` 落缓存，与 repo 读取命名对齐——
/// BUG-904 起缓存文件名同时取词典名+路径以避免跨词典同 path 串味，故必须一并转发）+ 字节。
class ForwardedDictMedia {
  const ForwardedDictMedia({
    this.dictionary = '',
    required this.path,
    required this.bytes,
  });

  final String dictionary;
  final String path;
  final Uint8List? bytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (dictionary.isNotEmpty) 'dictionary': dictionary,
    'path': path,
    if (bytes != null) 'base64': base64Encode(bytes!),
  };

  static ForwardedDictMedia fromJson(Map<String, dynamic> json) =>
      ForwardedDictMedia(
        dictionary: json['dictionary'] as String? ?? '',
        path: json['path'] as String? ?? '',
        bytes: ForwardedMinePayload.tryDecodeBase64(json['base64']),
      );
}
