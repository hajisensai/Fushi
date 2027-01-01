import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart'
    show
        AnkiHandlebarRenderer,
        AnkiMiningContext,
        MiningRequestOverrides,
        SubtitleCueTiming,
        SubtitleTrackTexts;

/// server `/api/mine` 的扩展 body 解析（沉浸制卡：可带 timestamp + 截图字节 + netflix id
/// + clip 区间）。向后兼容：纯 `{fields, sentence}` 也能解析（timestamp/screenshot 为 null）。
class ImmersionMinePayload {
  const ImmersionMinePayload({
    required this.fields,
    required this.sentence,
    this.cueSentence,
    this.subtitleTracks,
    this.speechSubtitle = false,
    String? documentTitle,
    String? sourceUrl,
    this.privateSource = false,
    this.timestampMs,
    this.clipStartMs,
    this.clipEndMs,
    this.netflixVideoId,
    this.youtubeVideoId,
    this.clipSourceKind,
    this.clipSourceId,
    this.clipSourcePlayurlBody,
    this.clipSourcePart,
    this.screenshotBytes,
    this.pageOrigin = false,
    this.clipBytes,
    this.clipDurationMs,
    this.clipAnchorMs,
    this.clipAnchorUncertaintyMs,
    this.cueStartMs,
    this.mineAtMs,
    this.clipCrop,
    this.pageClip,
  }) : documentTitle = privateSource ? null : documentTitle,
       sourceUrl = privateSource ? null : sourceUrl;

  final Map<String, String> fields;
  final String sentence;
  final String? cueSentence;

  /// 制卡句时间窗内主 / 副字幕流各自的原文（`{primary-subtitle}` / `{secondary-subtitle}`，
  /// 拍板台 `design-di6Ket2Np7-web-queue`），原样进 [AnkiMiningContext.subtitleTracks]。
  /// wire 键 `subtitleTracks`，形状同 [SubtitleTrackTexts.toJson]（`{"primary", "secondary"}`，
  /// 两侧都可省；另有可选的逐句时间 `cues`）。可选：老扩展不发 = null，两个占位符渲染成空串。
  final SubtitleTrackTexts? subtitleTracks;

  /// [AnkiMiningContext.speechSubtitle]。只有 app 内的网页视频进程内构造时给；不上 wire，
  /// 扩展里的字幕都是站点自己的，[fromJson] 恒 false。
  final bool speechSubtitle;
  final String? documentTitle;

  /// 外部网页来源（`AnkiMiningContext.sourceUrl`，卡面 `{url}` / `{url-plain}` /
  /// `{source-link}`）。app 内浏览器进程内构造时给；浏览器扩展随 `/api/mine` 的 `sourceUrl`
  /// 发来。两边口径一致：只认 http(s)、去掉 `#片段`、无痕 / 隐身窗口不给。老扩展不发 = null。
  final String? sourceUrl;
  final int? timestampMs;
  final int? clipStartMs;
  final int? clipEndMs;
  final String? netflixVideoId;

  /// TODO-1000（批量制卡）：YouTube 视频 ID（youtube.com 扩展制卡）。非空 + [clipStartMs]/
  /// [clipEndMs]（**视频时间**窗，非段内偏移）时，服务端 resolveYoutubeSource 取真实流 ffmpeg
  /// 精确裁 GIF+音频（非 DRM，无需录屏/回放）。
  final String? youtubeVideoId;

  /// 可裁原始流的**站点身份**，通用形状（`'bilibili'` 等）。扩展的 `fushiClipSource()`
  /// 给出它。加一个新的可裁站点从此不必再往这个 payload 上加一对专用字段——
  /// [netflixVideoId] / [youtubeVideoId] 是这条通用形状出现之前的既有 wire，保持不动
  /// （老扩展仍在发它们）。
  final String? clipSourceKind;

  /// [clipSourceKind] 对应的视频 id（bilibili 是 `BVxxxxxxxxxx`；番剧是 ep_id 的数字串）。
  final String? clipSourceId;

  /// 扩展在**页面里**取回的 playurl 原始响应体（目前只有 `bilibili-pgc` 用）。
  ///
  /// 为什么不直接让服务端去取：番剧的 `pgc/player/web/playurl` 大会员内容要带 SESSDATA，而它的
  /// CORS 只放行 `https://www.bilibili.com`（实测 `Access-Control-Allow-Credentials: true`）
  /// ——服务端是匿名请求，拿不到。扩展在页面主世界里取（凭据不出浏览器），只把**响应体**回传，
  /// 挑音轨仍是服务端的事（见 `parseBilibiliPgcPlayurlResponse`）。
  final String? clipSourcePlayurlBody;

  /// 分 P / 分集号，1 基（bilibili URL 的 `?p=`）。缺省视作第 1 P。
  final int? clipSourcePart;
  final Uint8List? screenshotBytes;

  /// true = 查词来自普通网页正文（如框选区域截图），并非视频帧/录屏片段；不按视频来源
  /// 打标，也不拦例句 TTS 兜底。
  final bool pageOrigin;

  /// TODO-1000：浏览器扩展在播放中录到的字幕片段（webm/mp4 字节，DRM 需关硬件加速才非黑）。
  /// 非空时服务端用 ffmpeg 转 GIF + 抽音频 → 组卡（Netflix 唯一「不回放」的 GIF 路径）。
  final Uint8List? clipBytes;

  /// [clipBytes] 的时长（毫秒），供 ffmpeg 截取上界；null 时用默认上限。
  final int? clipDurationMs;

  /// BUG-1416 —— 片段的**时间基锚点**：[clipBytes] 的 t=0 对应的**视频时间**（毫秒）。
  ///
  /// 录制不是从字幕句首开整的：扩展 seek 到 `cueStart-200` 后要等 seek 落定、等缓冲、
  /// 等 `currentTime` 真前进（`content.js` 的 `fushiWaitForPlaying`，40ms 轮询）才发
  /// `beginClip`，再经一次 IPC 往返才真正 `recorder.start()`。这段推进量既非零也不固定，
  /// **不能假设 t=0 == cueStart-200**。故由扩展在 `beginClip` 前后各采一次 `v.currentTime`、
  /// 取中点实测下发。null = 老版扩展没发（此时无法把任何视频时间换算成片段内偏移）。
  final int? clipAnchorMs;

  /// [clipAnchorMs] 的**实测**误差上界（毫秒）= `beginClip` 前后两次采样之差的一半。
  /// `recorder.start()` 必发生在这两次采样之间，故真值必落在 `锚点 ± 本值` 内。
  /// 只进诊断日志（让偏移误差在真机上可观测，而不是靠猜），不参与取帧运算。
  final int? clipAnchorUncertaintyMs;

  /// BUG-1416 —— 本句字幕**句首**的视频时间（毫秒）。静态帧模式 `subtitleStart` 用它。
  final int? cueStartMs;

  /// BUG-1416 —— **制卡那一刻**的视频时间（毫秒）：用户在播放中按下制卡时的
  /// `video.currentTime`，入队时就地采样并随队列项持久化（不是回放录制时的时间）。
  /// 静态帧模式 `currentFrame` 用它 —— 用户拍板「按制卡时候的时间来」。
  /// 扩展只在它确实落在本句 cue 窗内时才发（面板行查词可能停在别的句上），故非 null
  /// 即保证该时刻被录进了片段。
  final int? mineAtMs;

  /// 来自隐身窗口：标题与网址不上卡（带了也丢弃），也不许按视频 id 去站点查回来补
  /// （[cardTitle]）。wire 键 `privateSource`，缺省 = 普通窗口。
  final bool privateSource;

  /// 沉浸卡的标题。[resolved] 是取流时顺带解析到的标题或站名兜底；隐身来源一律没有标题。
  String? cardTitle(String? resolved) => privateSource ? null : resolved;

  /// true = 带了媒体/时间戳，走沉浸引擎路径；false = 纯文本挖词，走现有 mineEntry 回落。
  bool get isImmersion =>
      screenshotBytes != null ||
      clipBytes != null ||
      timestampMs != null ||
      (netflixVideoId != null && clipStartMs != null && clipEndMs != null) ||
      (youtubeVideoId != null && clipStartMs != null && clipEndMs != null) ||
      (clipSourceKind != null &&
          clipSourceId != null &&
          clipStartMs != null &&
          clipEndMs != null);

  /// 不走沉浸引擎的卡（[isImmersion] 为 false）的落卡语境：除媒体外请求带来的一切。
  AnkiMiningContext get textContext => AnkiMiningContext(
    sentence: sentence,
    cueSentence: cueSentence,
    subtitleTracks: subtitleTracks?.withoutCues,
    documentTitle: documentTitle,
    sourceUrl: sourceUrl,
    clipStartMs: clipStartMs,
    clipEndMs: clipEndMs,
    subtitleTimings: switch ((clipStartMs, clipEndMs)) {
      (final int start, final int end) =>
        AnkiHandlebarRenderer.encodeSubtitleTimings(
          subtitleTracks?.cues ?? const <SubtitleCueTiming>[],
          clipStartMs: start,
          clipEndMs: end,
        ),
      _ => '',
    },
    originalSentenceAudioMissed: fromVideoCue,
  );

  /// 这句出自视频字幕行（请求带着字幕时间）：句子本来有人声，没截到原声时不拿合成音顶替
  /// （[AnkiMiningContext.originalSentenceAudioMissed]，BUG-172）。取不到解码帧、又没有可裁
  /// 原始流的站点也会带字幕时间，那种请求 [isImmersion] 为 false、走纯文本落卡，所以与它分开判。
  bool get fromVideoCue =>
      !pageOrigin &&
      (cueStartMs != null || (clipStartMs != null && clipEndMs != null));

  static ImmersionMinePayload fromJson(Map<String, dynamic> json) {
    final Object? rawFields = json['fields'];
    if (rawFields is! Map) {
      throw const FormatException('fields must be an object');
    }
    final Map<String, String> fields = <String, String>{
      for (final MapEntry<Object?, Object?> e in rawFields.entries)
        // 覆盖项是一段 JSON，不是表单文本：还原 `+` / `%xx` 会改掉用户手写的字段内容。
        '${e.key}': e.key == MiningRequestOverrides.wireKey
            ? '${e.value}'
            : _normalizeIncomingText('${e.value}'),
    };
    final String? sentence = json['sentence'] as String?;
    final String? cueSentence = json['cueSentence'] as String?;
    final String? documentTitle = json['documentTitle'] as String?;
    return ImmersionMinePayload(
      fields: fields,
      sentence: sentence == null
          ? (fields['sentence'] ?? '')
          : _normalizeIncomingText(sentence),
      cueSentence: cueSentence == null
          ? null
          : _normalizeIncomingText(cueSentence),
      subtitleTracks: _subtitleTracksFromJson(json['subtitleTracks']),
      documentTitle: documentTitle == null
          ? null
          : _stripImmersionAudioPaths(_normalizeIncomingText(documentTitle)),
      sourceUrl: _sourceUrlFromJson(json['sourceUrl']),
      privateSource: json['privateSource'] == true,
      timestampMs: (json['timestampMs'] as num?)?.round(),
      clipStartMs: (json['clipStartMs'] as num?)?.round(),
      clipEndMs: (json['clipEndMs'] as num?)?.round(),
      netflixVideoId: json['netflixVideoId'] as String?,
      youtubeVideoId: json['youtubeVideoId'] as String?,
      clipSourceKind: json['clipSourceKind'] as String?,
      clipSourceId: json['clipSourceId'] as String?,
      clipSourcePlayurlBody: json['clipSourcePlayurlBody'] as String?,
      clipSourcePart: (json['clipSourcePart'] as num?)?.round(),
      // 截图 / clip 是**可选媒体**：base64 坏了就当没这个媒体（降级到截图/文本卡），
      // 绝不 throw 把整张卡 400 掉——只有 fields 缺失才是真正的坏请求。
      screenshotBytes: _tryDecodeBase64(json['screenshotBase64']),
      pageOrigin: json['pageOrigin'] == true,
      clipBytes: _tryDecodeBase64(json['clipBase64']),
      clipDurationMs: (json['clipDurationMs'] as num?)?.round(),
      clipAnchorMs: (json['clipAnchorMs'] as num?)?.round(),
      clipAnchorUncertaintyMs: (json['clipAnchorUncertaintyMs'] as num?)
          ?.round(),
      cueStartMs: (json['cueStartMs'] as num?)?.round(),
      mineAtMs: (json['mineAtMs'] as num?)?.round(),
      clipCrop: ClipCropFraction.fromJson(json['clipCrop']),
      pageClip: PageMediaClip.fromJson(json['pageClip']),
    );
  }

  /// BUG-2192 —— 录屏片段里**可见视频画面**占整个捕获帧的比例矩形（扩展在录制那一刻按
  /// `<video>` 的 contain 几何算出）。tabCapture 录的是整个标签页视口，视频四周的播放器
  /// 黑底一起进了片段；服务端据此在抽动图/静帧时先 crop。null = 不裁（老扩展 / 画面已铺满）。
  final ClipCropFraction? clipCrop;

  /// 浏览器页面播放器自己已经拿到的那几秒音画（YouTube）。有它就不必再向站点取流。
  /// null = 老扩展，或那一句还没在页面里播过。
  final PageMediaClip? pageClip;

  /// `subtitleTracks` 的解析：两侧文本与 `cueSentence` 同样经表单编码还原
  /// （[_normalizeIncomingText]）。不是对象 / 两侧都空 = null（字幕原文是可选内容，
  /// 坏形状不 400 整张卡）。
  static SubtitleTrackTexts? _subtitleTracksFromJson(Object? json) {
    final SubtitleTrackTexts? raw = SubtitleTrackTexts.fromJson(json);
    if (raw == null) return null;
    String? norm(String? v) => v == null ? null : _normalizeIncomingText(v);
    return SubtitleTrackTexts(
      primary: norm(raw.primary),
      secondary: norm(raw.secondary),
      cues: <SubtitleCueTiming>[
        for (final SubtitleCueTiming cue in raw.cues)
          SubtitleCueTiming(
            text: _normalizeIncomingText(cue.text),
            startMs: cue.startMs,
            endMs: cue.endMs,
          ),
      ],
    );
  }

  /// 来源网址是可选内容：不是能放上卡面的网页地址（非字符串、非 http(s)）就当没有，不 400
  /// 整张卡。`#片段` 只是页内锚点，去掉。网址里的 `+` / `%xx` 是正文，不做表单还原。
  static String? _sourceUrlFromJson(Object? json) {
    if (json is! String) return null;
    final Uri? url = AnkiHandlebarRenderer.webSourceUrlOf(json);
    if (url == null) return null;
    return (url.hasFragment ? url.removeFragment() : url).toString();
  }

  /// 容错 base64 解码：非字符串/空/格式错都返回 null（媒体缺失即降级，不抛异常）。
  static Uint8List? _tryDecodeBase64(Object? value) {
    if (value is! String || value.isEmpty) return null;
    try {
      return base64Decode(value);
    } on FormatException {
      return null;
    }
  }
}

final RegExp _percentEscape = RegExp(r'%[0-9A-Fa-f]{2}');
final RegExp _japaneseOrCjk = RegExp(r'[\u3040-\u30ff\u3400-\u9fff]');
final RegExp _immersionAudioPath = RegExp(
  r'''(^|\s)(?:/var/mobile/[^\s<>"']*|[^\s<>"']*[/\\])immersion_audio\.(?:aac|m4a|mp3|wav)\b''',
);

String _normalizeIncomingText(String value) {
  // BUG-2573：`data:` URI 是**机器生成的自包含载荷**，不是被 x-www-form-urlencoded
  // 弄坏的用户文本，必须整体原样透传。
  //
  // 标准 base64 字母表含 `+`（与 `/`），而下面的「`+` → 空格」还原只看加号个数：
  // 一个 4KB 单词音频的 base64 里通常有几十个孤立 `+` → `separatorPlusCount >= 2`
  // → 每个 `+` 被换成空格 → 落卡侧 `UriData.parse` 抛 `Invalid base64 data`
  // → `AnkiAudioRef.decodeDataUri` 返回 null → `_storeRemoteAudio` 返回
  // `AudioFetchOutcome.none()` → `processedAudio` 空串 → 卡片 ExpressionAudio 没音频。
  //
  // 2.2.4 时 `fields.audio` 是 http token URL（id 由 `base64UrlEncode` 生成，字母表
  // 是 `-` / `_`，**不含 `+`**）所以从未触发；3007ff272 起制卡时把短命 token 换成
  // `data:` 自包含 URI，才让同一个归一化函数把音频字节打坏（几乎每张卡都中）。
  //
  // 判据只看 `data:` 前缀而不是白名单字段名：Anki 字段名是用户在模板里配的，
  // 硬编码 `audio` 认不全，而 `data:` 是载荷形态的可靠标识（外字图片同理受益）。
  if (value.startsWith('data:')) return value;
  final hasPercentEscape = _percentEscape.hasMatch(value);
  final separatorPlusCount = _separatorPlusCount(value);
  final shouldTreatPlusAsSpace =
      hasPercentEscape ||
      separatorPlusCount >= 2 ||
      (separatorPlusCount == 1 && _japaneseOrCjk.hasMatch(value));
  if (!hasPercentEscape && !shouldTreatPlusAsSpace) return value;

  final candidate = shouldTreatPlusAsSpace
      ? _replaceSeparatorPluses(value)
      : value;
  if (!hasPercentEscape) return candidate;
  return _decodePercentEscapes(candidate);
}

int _separatorPlusCount(String value) {
  var count = 0;
  for (var i = 0; i < value.length; i++) {
    if (value.codeUnitAt(i) != 0x2b) continue;
    final prevIsPlus = i > 0 && value.codeUnitAt(i - 1) == 0x2b;
    final nextIsPlus = i + 1 < value.length && value.codeUnitAt(i + 1) == 0x2b;
    if (!prevIsPlus && !nextIsPlus) count++;
  }
  return count;
}

String _replaceSeparatorPluses(String value) {
  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final codeUnit = value.codeUnitAt(i);
    if (codeUnit != 0x2b) {
      buffer.writeCharCode(codeUnit);
      continue;
    }
    final prevIsPlus = i > 0 && value.codeUnitAt(i - 1) == 0x2b;
    final nextIsPlus = i + 1 < value.length && value.codeUnitAt(i + 1) == 0x2b;
    buffer.write(prevIsPlus || nextIsPlus ? '+' : ' ');
  }
  return buffer.toString();
}

String _decodePercentEscapes(String value) {
  final buffer = StringBuffer();
  final bytes = <int>[];

  void flushBytes() {
    if (bytes.isEmpty) return;
    buffer.write(utf8.decode(bytes, allowMalformed: true));
    bytes.clear();
  }

  for (var i = 0; i < value.length; i++) {
    final codeUnit = value.codeUnitAt(i);
    if (codeUnit == 0x25 && i + 2 < value.length) {
      final byte = _hexByte(value.codeUnitAt(i + 1), value.codeUnitAt(i + 2));
      if (byte != null) {
        bytes.add(byte);
        i += 2;
        continue;
      }
    }
    flushBytes();
    buffer.writeCharCode(codeUnit);
  }
  flushBytes();
  return buffer.toString();
}

int? _hexByte(int high, int low) {
  final highNibble = _hexNibble(high);
  final lowNibble = _hexNibble(low);
  if (highNibble == null || lowNibble == null) return null;
  return (highNibble << 4) | lowNibble;
}

int? _hexNibble(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
  if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
  if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
  return null;
}

String _stripImmersionAudioPaths(String value) => value
    .replaceAll(_immersionAudioPath, ' ')
    .replaceAll(RegExp(r'[ \t]+\n'), '\n')
    .replaceAll(RegExp(r'\n{2,}'), '\n')
    .trim();

/// 页面播放器缓冲里取出的一段媒体：音轨、画面轨各是一个完整的小文件（初始化段 + 连续分片）。
/// 两条轨的分片边界不同，时间戳都是视频时间；[mediaStartMs] 是其中最早的一个。
class PageMediaClip {
  const PageMediaClip({
    required this.audio,
    required this.video,
    required this.mediaStartMs,
  });

  final Uint8List audio;
  final Uint8List video;
  final int mediaStartMs;

  /// 容错解析：缺任何一份都返回 null（当没带，照旧由服务端取流），不 400 整张卡。
  static PageMediaClip? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Uint8List? audio = ImmersionMinePayload._tryDecodeBase64(
      raw['audioBase64'],
    );
    final Uint8List? video = ImmersionMinePayload._tryDecodeBase64(
      raw['videoBase64'],
    );
    final Object? start = raw['mediaStartMs'];
    if (audio == null || video == null) return null;
    if (start is! num || !start.isFinite || start < 0) return null;
    return PageMediaClip(
      audio: audio,
      video: video,
      mediaStartMs: start.round(),
    );
  }
}

/// BUG-2192：捕获帧里可见视频画面的**比例**矩形（各分量 ∈ [0,1]，相对整帧宽/高）。
///
/// 用比例而不用像素：tabCapture 会把视口等比缩到 ≤1920×1080，扩展只知道 CSS 视口尺寸，
/// 不知道最终帧的像素尺寸；比例在两边都成立。
class ClipCropFraction {
  const ClipCropFraction({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
  });

  final double x;
  final double y;
  final double w;
  final double h;

  /// 容错解析：非对象 / 分量缺失或非数 / 越界（x,y<0、w,h≤0、超出 1）都返回 null——
  /// 裁切是可选优化，坏输入就当没有，绝不让整张卡 400。
  static ClipCropFraction? fromJson(Object? raw) {
    if (raw is! Map) return null;
    double? d(String k) {
      final Object? v = raw[k];
      if (v is! num || !v.isFinite) return null;
      return v.toDouble();
    }

    final double? x = d('x');
    final double? y = d('y');
    final double? w = d('w');
    final double? h = d('h');
    if (x == null || y == null || w == null || h == null) return null;
    if (x < 0 || y < 0 || w <= 0 || h <= 0) return null;
    if (x + w > 1.0001 || y + h > 1.0001) return null;
    return ClipCropFraction(x: x, y: y, w: w, h: h);
  }

  /// ffmpeg `crop` 滤镜段。宽高截成偶数（yuv420 / AVIF、WebP 编码器要求），起点向下取整。
  String get ffmpegFilter =>
      'crop=trunc(iw*${_f(w)}/2)*2:trunc(ih*${_f(h)}/2)*2'
      ':trunc(iw*${_f(x)}):trunc(ih*${_f(y)})';

  static String _f(double v) => v.toStringAsFixed(4);
}
