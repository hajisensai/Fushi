import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart'
    show SubtitleCueTiming, SubtitleTrackTexts;
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

/// app 内浏览器里，扩展查词交给 app 查词弹窗后，弹窗制卡向页面要「立即出卡」素材的
/// runtime 消息（扩展 subtitle-panel.js 的 `fushiLookupMineContext`）。
const String kWebBrowserLookupMineContextMessage = 'fushiLookupMineContext';

/// 页面回的「立即出卡」素材（`fushiLookupMineContext` 的回应）→ 沉浸制卡请求。
///
/// 回应形状：`{ok, body, clip, playurlBody?, pageClip?}`。`body` 与扩展页内弹窗发给 background 的
/// `mine` 消息同一份拼装（bridge-shim.js 的 `fushiImmediateMineRequest`，强制立即出卡）：
/// 例句、主字幕原文、当前解码帧、字幕时间窗、可裁原始流身份；`clip` 是页面的可裁身份
/// （`fushiClipSource`），`playurlBody` 是页面带用户会话取回的 B 站 playurl。站点分流与
/// 扩展 background.js 的 `mine` 分支、手机遥控制卡（`webBrowserRemoteMinePayload`）一致：
/// - YouTube（扩展里是批量队列站，app 内没有队列）：按视频 id + 字幕时间窗从真实视频流裁
///   画面与音频；`pageClip` 是页面播放器已缓冲的那一句，有它就不必再向 YouTube 取流；
/// - bilibili 稿件 / 番剧：当前解码帧当封面，音轨按时间窗从原始流裁；番剧取不到 playurl
///   就连 kind 一起不发（服务端落到「解码帧 + 例句」，同 background.js）；
/// - 其它站点：当前解码帧 + 字幕时间窗（没有可裁的原始流，卡上没有句子音频）。
///
/// 返回 null = 此刻没有任何素材可带（普通网页、页面没装整栈 / 超时）：调用方照常走纯文本
/// 制卡（那条路还带网页来源链接）。视频字幕行取不到媒体（DRM 画面）时仍返回载荷，
/// [ImmersionMinePayload.isImmersion] 为 false：同样走纯文本，但这句本来有原声
/// （[ImmersionMinePayload.fromVideoCue]），不配合成例句音。
///
/// [sentence] 是弹窗字段里的例句（为空时用页面算的那句）；[documentTitle] / [sourceUrl] 是
/// 卡片来源（无痕标签页两者都是 null：不把浏览痕迹写进卡片）。
ImmersionMinePayload? webBrowserLookupMinePayload({
  required Object? reply,
  required Map<String, String> fields,
  required String? documentTitle,
  required String? sourceUrl,
}) {
  if (reply is! Map || reply['ok'] != true) return null;
  final Object? rawBody = reply['body'];
  if (rawBody is! Map) return null;
  final Map<Object?, Object?> body = rawBody;
  String? str(Object? v) => v is String && v.isNotEmpty ? v : null;
  int? ms(Object? v) => v is num && v.isFinite ? v.round() : null;

  final String sentence =
      str(fields['sentence']?.trim()) ?? str(body['sentence']) ?? '';

  Uint8List? screenshot;
  final String? shot = str(body['screenshotBase64']);
  if (shot != null) {
    try {
      screenshot = base64Decode(shot);
    } on FormatException {
      screenshot = null;
    }
  }
  final int? cueStartMs = ms(body['cueStartMs']);
  final int? clipStartMs = ms(body['clipStartMs']);
  final int? clipEndMs = ms(body['clipEndMs']);
  final bool hasWindow =
      clipStartMs != null && clipEndMs != null && clipEndMs > clipStartMs;

  final Object? clip = reply['clip'];
  final String? clipKind = clip is Map ? str(clip['kind']) : null;
  final String? clipId = clip is Map ? str(clip['id']) : null;
  final String? youtubeId = clipKind == 'youtube' && hasWindow ? clipId : null;

  // 可裁原始流（body 只在 `mode:'immediate'` 的站点带它）。番剧的音轨只能由页面带会话取：
  // 没取到就连 kind 一起不发（同 background.js）。
  String? sourceKind = str(body['clipSourceKind']);
  final String? sourceId = str(body['clipSourceId']);
  final String? playurl = str(reply['playurlBody']);
  if (sourceKind == 'bilibili-pgc' && playurl == null) sourceKind = null;
  final bool clipSource = sourceKind != null && sourceId != null && hasWindow;

  final ImmersionMinePayload payload = ImmersionMinePayload(
    fields: fields,
    sentence: sentence,
    subtitleTracks: SubtitleTrackTexts.ofStored(
      primary: str(body['primarySubtitle']),
      secondary: str(body['secondarySubtitle']),
      cues: SubtitleCueTiming.listFromJson(body['subtitleCues']),
    ),
    // 页面脚本认得出的标题更准（网飞标签页的标题只有「Netflix」，脚本给剧名 + 集数）；
    // 无痕页（documentTitle 为 null）照旧什么都不带。
    documentTitle: documentTitle == null
        ? null
        : str(body['documentTitle']) ?? documentTitle,
    sourceUrl: sourceUrl,
    // 来源两样都没有 = 无痕标签页：YouTube 等也不许按视频 id 查回标题。
    privateSource: documentTitle == null && sourceUrl == null,
    // YouTube 从流里裁画面，不用页面解码帧。
    screenshotBytes: youtubeId == null ? screenshot : null,
    pageOrigin: body['pageOrigin'] == true,
    youtubeVideoId: youtubeId,
    pageClip: youtubeId == null
        ? null
        : PageMediaClip.fromJson(reply['pageClip']),
    cueStartMs: cueStartMs,
    mineAtMs: ms(body['mineAtMs']),
    clipStartMs: hasWindow ? clipStartMs : null,
    clipEndMs: hasWindow ? clipEndMs : null,
    clipSourceKind: clipSource ? sourceKind : null,
    clipSourceId: clipSource ? sourceId : null,
    clipSourcePart: clipSource ? ms(body['clipSourcePart']) : null,
    clipSourcePlayurlBody: clipSource ? playurl : null,
  );
  return payload.isImmersion || payload.fromVideoCue ? payload : null;
}
