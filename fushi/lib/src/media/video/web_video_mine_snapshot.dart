import 'package:fushi/src/media/video/video_mining_text.dart'
    show withVideoMiningSentence;
import 'package:fushi/src/media/video/web_video_session.dart'
    show webVideoDirectMineVideoId;
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show SubtitleTrackTexts;
import 'package:fushi_engine/sync/immersion_mine_payload.dart';

/// 网页视频制一句卡时，点下那一刻冻结的全部输入。
///
/// 同一份快照要么交给 YouTube 直裁（[directPayload]），要么进重放队列（[enqueueTo]）；直裁
/// 失败退回队列时已过了几秒，用户可能换了集 / 换了字幕轨，所以两条路都只读这里，不再回头
/// 问页面。原生播放器页的网页档与网页播放器页、本机弹窗与手机遥控四个入口都构造它：此前
/// 四处各抄一遍，句子取锚点字幕、时间窗漏算字幕延迟的错各处都有（BUG-6490）。
class WebVideoMineSnapshot {
  const WebVideoMineSnapshot({
    required this.bookUid,
    required this.videoKey,
    required this.href,
    required this.documentTitle,
    required this.fields,
    required this.sentence,
    required this.cueSentence,
    required this.subtitleTracks,
    required this.speechSubtitle,
    required this.sentenceStartMs,
    required this.sentenceEndMs,
    required this.clipStartMs,
    required this.clipEndMs,
    required this.pageClip,
  });

  final String bookUid;
  final String videoKey;
  final String href;
  final String? documentTitle;
  final Map<String, String> fields;

  final String sentence;
  final String? cueSentence;
  final SubtitleTrackTexts? subtitleTracks;

  /// 制卡句所在的那条字幕是不是语音识别生成的（点下时开始查，用的时候等它）。
  final Future<bool> speechSubtitle;

  /// 制卡句**未留白**的时间窗，播放器轴（已计入字幕延迟）。重放按它定位到站点播放器，首尾
  /// 余量由录制端自己加（`WebMineReplayRunner.preRollMs` / `tailMs`）。
  final int sentenceStartMs;
  final int sentenceEndMs;

  /// 含首尾留白的时间窗，播放器轴：YouTube 直裁按它裁，服务端不再加留白（BUG-3350）。
  final int clipStartMs;
  final int clipEndMs;

  /// 页面已缓冲的那一句音画（点下时开始取，直裁时等它）；null = 取不到，由直裁自己取流。
  final Future<PageMediaClip?> pageClip;

  /// 换上弹窗送回来的字段：句子、时间窗、所在视频仍是冻结那一刻的。字段自己带了句子
  /// （用户手改过）就用它。
  WebVideoMineSnapshot withFields(Map<String, String> fields) =>
      WebVideoMineSnapshot(
        bookUid: bookUid,
        videoKey: videoKey,
        href: href,
        documentTitle: documentTitle,
        fields: fields,
        sentence: withVideoMiningSentence(fields, sentence)['sentence'] ?? '',
        cueSentence: cueSentence,
        subtitleTracks: subtitleTracks,
        speechSubtitle: speechSubtitle,
        sentenceStartMs: sentenceStartMs,
        sentenceEndMs: sentenceEndMs,
        clipStartMs: clipStartMs,
        clipEndMs: clipEndMs,
        pageClip: pageClip,
      );

  /// 能直裁的 YouTube 视频 id；null = 只能入队重放。
  String? get youtubeVideoId => webVideoDirectMineVideoId(href);

  Future<ImmersionMinePayload> directPayload(String youtubeVideoId) async =>
      ImmersionMinePayload(
        fields: fields,
        sentence: sentence,
        cueSentence: cueSentence,
        subtitleTracks: subtitleTracks,
        speechSubtitle: await speechSubtitle,
        documentTitle: documentTitle,
        sourceUrl: href,
        youtubeVideoId: youtubeVideoId,
        clipStartMs: clipStartMs,
        clipEndMs: clipEndMs,
        pageClip: await pageClip,
      );

  Future<int> enqueueTo(WebMineQueueStore store) async => store.enqueue(
    bookUid: bookUid,
    videoKey: videoKey,
    href: href,
    cueStartMs: sentenceStartMs,
    cueEndMs: sentenceEndMs,
    sentence: sentence,
    cueSentence: cueSentence,
    subtitleTracks: subtitleTracks,
    speechSubtitle: await speechSubtitle,
    fields: fields,
  );
}
