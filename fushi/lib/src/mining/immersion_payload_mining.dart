/// 一份沉浸制卡素材（[ImmersionMinePayload]）出卡的**唯一**媒体管线：YouTube 从真实视频流裁、
/// bilibili 从原始音轨裁、Netflix / 其它网页走录到的片段或页面解码帧。
///
/// 管线本身与「谁在制卡」无关，落卡仓库与媒体偏好都由调用方按自己的角色给：
/// - 互联主机替浏览器扩展 `/api/mine`、手机遥控、网页视频页制卡：主机制卡链
///   （`hostMiningAnkiRepositoryProvider` / 所选配置视图），结局映成 wire 上的
///   `RemoteMineResult`（`_HostRemoteLookupService.mineImmersion`）；
/// - app 内浏览器扩展查词弹窗里制卡：本机制卡链（`ankiRepositoryProvider`：离线缓存、待发
///   队列、后台制卡、制卡到已配对设备），结局是 [MineOutcome]，与纯文本制卡同一套呈现
///   （`DictionaryPageMixin.mineEntryWithImmersionPayload`）。
///
/// 此前管线写在主机服务里、只认主机链，本机 UI 借它制卡就落进了替对端制卡的那条链（PR#5193 复审）。
library;

import 'package:fushi_anki/fushi_anki.dart'
    show
        AnkiErrorCode,
        AnkiMiningSource,
        BaseAnkiRepository,
        MineOutcome,
        MiningRequestOverrides;
import 'package:fushi_core/fushi_core.dart' show scratchSessionDirectory;
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioFormat;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show RemoteMineErrorKind;
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show MiningMediaCompression, isRemoteFetchNetworkFailure;

import 'package:fushi/i18n/strings.g.dart';

import 'package:fushi/src/mining/advanced_mining/video_advanced_mining.dart'
    show VideoMiningMediaChoice, resolveVideoMiningMediaChoice;
import 'package:fushi/src/mining/bilibili_clip_miner.dart';
import 'package:fushi/src/mining/immersion_capture.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart'
    show ImmersionMiningEngine;
import 'package:fushi/src/mining/mining_image_mode_target.dart';
import 'package:fushi/src/mining/youtube_clip_miner.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart'
    show writeDictionaryMediaCache;
import 'package:fushi/src/sync/remote_mine_result.dart'
    show youtubeMineAbortMessage, youtubeMineResolveErrorKind;
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 批量 YouTube 制卡的流解析器（进程级：TTL 缓存跨调用共享，一场「生成全部」同一视频只解析
/// 一次流）。
final YoutubeClipMiner _youtubeClipMiner = YoutubeClipMiner();

/// 同上，bilibili 那条的流解析器（同样是进程级 TTL 缓存）。
final BilibiliClipMiner _bilibiliClipMiner = BilibiliClipMiner();

/// 沉浸制卡读的媒体偏好。调用方按自己的设置来源取（主机按所选配置视图或激活配置，本机按
/// 当前偏好），见 [immersionMiningMediaSettingsOf]。
typedef ImmersionMiningMediaSettings = ({
  MiningAnimatedFormat animatedFormat,
  int imageQuality,
  int audioQuality,
  SentenceAudioFormat audioFormat,
  VideoMiningImageMode imageMode,
  MiningStillFormat stillFormat,
  MiningClipFormat clipFormat,
});

/// 从一份偏好读 [ImmersionMiningMediaSettings]（本机偏好与配置视图的只读偏好同一个类型）。
ImmersionMiningMediaSettings immersionMiningMediaSettingsOf(
  PreferencesRepository prefs,
) => (
  animatedFormat: prefs.videoMiningAnimatedFormat,
  imageQuality: prefs.miningImageQuality,
  audioQuality: prefs.miningAudioQuality,
  audioFormat: prefs.miningAudioFormat,
  imageMode: prefs.videoMiningImageMode,
  stillFormat: prefs.videoMiningStillFormat,
  clipFormat: prefs.videoMiningClipFormat,
);

/// 一次沉浸制卡的结局。
sealed class ImmersionMineAttempt {
  const ImmersionMineAttempt();
}

/// 卡交给了调用方给的仓库，[outcome] 是仓库的结局（成功 / 重复 / 未配置 / 进待发队列 / 失败）。
final class ImmersionMineLanded extends ImmersionMineAttempt {
  const ImmersionMineLanded(this.outcome);

  final MineOutcome outcome;
}

/// 沉浸制卡中止的分类码：映射到稳定的 [AnkiErrorCode] 与本地化文案（BUG-6267）。
enum ImmersionMineAbortCode {
  invalidClipWindow(AnkiErrorCode.immersionInvalidClipWindow),
  streamResolveFailed(AnkiErrorCode.immersionStreamResolveFailed),
  bilibiliRateLimited(AnkiErrorCode.immersionBilibiliRateLimited),
  youtubeNetworkFailed(AnkiErrorCode.immersionYoutubeNetworkFailed),
  mediaExtractFailed(AnkiErrorCode.immersionMediaExtractFailed),
  syncVideoExportFailed(AnkiErrorCode.immersionSyncVideoExportFailed);

  const ImmersionMineAbortCode(this.ankiErrorCode);

  final String ankiErrorCode;
}

/// 沉浸制卡的来源标签，用于按当前 locale 拼出带来源名的失败说明。
enum ImmersionMineSourceKind {
  youtube,
  bilibili,
  netflix,
  webVideo,
  syncedVideo;

  String get displayName => switch (this) {
    ImmersionMineSourceKind.youtube => 'YouTube',
    ImmersionMineSourceKind.bilibili => 'bilibili',
    ImmersionMineSourceKind.netflix => 'Netflix',
    ImmersionMineSourceKind.webVideo => t.mining_immersion_source_web_video,
    ImmersionMineSourceKind.syncedVideo => t.mining_immersion_source_web_video,
  };
}

/// 还没交给仓库就中止了（流解析失败、时间窗无效、必需的媒体抽不出来）。
///
/// [logSource] 是错误日志的来源标签，[abortCode] / [sourceKind] 决定本地化的用户提示
/// 与稳定 [AnkiErrorCode]，[detail] 是技术细节；[errorKind] / [mediaUnavailable] 供扩展
/// 判断这一项能否重试、要不要退回队列。
final class ImmersionMineAborted extends ImmersionMineAttempt {
  const ImmersionMineAborted(
    this.logSource,
    this.abortCode, {
    required this.sourceKind,
    this.detail,
    this.error,
    this.stackTrace,
    this.errorKind = RemoteMineErrorKind.transient,
    this.mediaUnavailable = false,
  });

  final String logSource;
  final ImmersionMineAbortCode abortCode;
  final ImmersionMineSourceKind sourceKind;
  final String? detail;
  final Object? error;
  final StackTrace? stackTrace;
  final RemoteMineErrorKind errorKind;
  final bool mediaUnavailable;

  /// 给用户 / 浏览器扩展看的本地化简短原因（按当前 locale 动态计算）。
  String get reason => switch (abortCode) {
    ImmersionMineAbortCode.invalidClipWindow =>
      t.mining_immersion_invalid_clip_window_source(
        source: sourceKind.displayName,
      ),
    ImmersionMineAbortCode.streamResolveFailed =>
      t.mining_immersion_stream_resolve_failed_source(
        source: sourceKind.displayName,
      ),
    ImmersionMineAbortCode.bilibiliRateLimited =>
      t.mining_immersion_bilibili_rate_limited,
    ImmersionMineAbortCode.youtubeNetworkFailed =>
      detail == null
          ? t.mining_immersion_youtube_network_failed
          : t.mining_immersion_youtube_network_failed_detail(reason: detail!),
    ImmersionMineAbortCode.mediaExtractFailed =>
      sourceKind == ImmersionMineSourceKind.youtube
          ? youtubeMineAbortMessage(detail)
          : t.mining_immersion_source_failed(
              source: sourceKind.displayName,
              reason: detail ?? t.mining_immersion_media_extract_failed,
            ),
    ImmersionMineAbortCode.syncVideoExportFailed =>
      t.mining_immersion_sync_video_export_failed,
  };

  /// 本机制卡的呈现口只认 [MineOutcome]：折成带稳定 [AnkiErrorCode] 的失败结局
  /// （主 app 据码映射本地化文案，完整诊断进错误日志）。
  MineOutcome toMineOutcome() => MineOutcome.failure(
    reason,
    errorCode: abortCode.ankiErrorCode,
    error: error ?? detail ?? reason,
    stackTrace: stackTrace,
  );
}

/// 按 [payload] 出一张沉浸卡，落进 [repo]（调用方按自己的制卡角色给）。媒体偏好取
/// [settings]，本次覆盖项（「高级制卡」/ 制卡按钮方案）随 `payload.fields` 来。
Future<ImmersionMineAttempt> mineImmersionPayload(
  ImmersionMinePayload payload, {
  required BaseAnkiRepository repo,
  required ImmersionMiningMediaSettings settings,
}) async {
  // BUG-2190：同 [mineEntry]——外字字节先落缓存，三条沉浸分支最终都走 repo 渲染。
  await writeDictionaryMediaCache(payload.fields['dictionaryMedia'] ?? '');
  // 远端制卡（浏览器扩展的 YouTube / Netflix）语义上就是视频制卡，读同一条动图格式
  // 偏好。BUG-1330：这里过去既不传 format 给 resolve、也不传 animatedFormat 给引擎，
  // 用户拍板的 AVIF 默认在扩展这条链路上完全没落地（恒出 GIF）。
  final MiningAnimatedFormat animatedFormat = settings.animatedFormat;
  final MiningMediaCompression compression = MiningMediaCompression.resolve(
    imageTier: settings.imageQuality,
    audioTier: settings.audioQuality,
    audioFormat: settings.audioFormat,
    // 顶格档的动图参数随格式变（AVIF 24fps/1440px、GIF/WebP 12fps/960px）。format 与
    // 下面透传给编码侧的格式**必须是同一个值**：只传其一就是「格式与参数不成对」——
    // 把 AVIF 的顶格档参数喂给 GIF 编码器正是 BUG-1039。
    format: animatedFormat,
  );
  // 本次覆盖项（「高级制卡」/ 制卡按钮方案：不要音频、不要图片、打码、图片方式），三条
  // 分支都按它出卡。与本机视频页同一个解析口；此前这里从不读，「不要图片 / 不要音频」
  // 在扩展、手机遥控、网页视频、app 内浏览器上一律不生效。
  final VideoMiningMediaChoice media = resolveVideoMiningMediaChoice(
    preferred: settings.imageMode,
    overrides: MiningRequestOverrides.readFrom(payload.fields),
  );
  // 优先级 0（YouTube，非 DRM）：有 videoId + 视频时间窗 → 从真实视频流精确裁，不录屏/不回放。
  // 复用应用内播放器已验证的引擎（mediaSource=挖矿流，audioSource=分离音频流或 null）。
  if (payload.youtubeVideoId != null &&
      payload.clipStartMs != null &&
      payload.clipEndMs != null) {
    // 零/负长度窗（字幕时间异常）→ 直接失败，不出无声/无 GIF 的静帧卡：服务端 YouTube 路径无
    // stillFallback，且 requireAudio 在 hasRange=false 时不会中止 → 否则静默降级成坏卡。
    if (payload.clipEndMs! <= payload.clipStartMs!) {
      return ImmersionMineAborted(
        'Anki.mineImmersion.youtube',
        ImmersionMineAbortCode.invalidClipWindow,
        sourceKind: ImmersionMineSourceKind.youtube,
        detail:
            'clip window <= 0 '
            '(${payload.clipStartMs}..${payload.clipEndMs})',
        // 同一请求重发仍是同一个无效时间窗。
        errorKind: RemoteMineErrorKind.permanent,
      );
    }
    final YoutubeClipRequest yt;
    try {
      yt = await _youtubeClipMiner.buildRequest(
        videoId: payload.youtubeVideoId!,
        startMs: payload.clipStartMs!,
        endMs: payload.clipEndMs!,
        fields: payload.fields,
        sentence: payload.sentence,
        cueSentence: payload.cueSentence,
        documentTitle: payload.documentTitle,
      );
    } catch (e, st) {
      // resolveYoutubeSource 会抛 TimeoutException / 视频不可用等；两个 server 的 /api/mine
      // 只 catch FormatException，这里不兜住会 500 整张卡。收敛成干净的 MineResult.error。
      // TODO-1303：不再只 debugPrint 进黑洞——写进错误日志并回带诊断。
      return ImmersionMineAborted(
        'Anki.mineImmersion.youtube',
        ImmersionMineAbortCode.streamResolveFailed,
        sourceKind: ImmersionMineSourceKind.youtube,
        detail: 'resolve failed: $e',
        error: e,
        stackTrace: st,
        errorKind: youtubeMineResolveErrorKind(e),
        mediaUnavailable: true,
      );
    }
    final ImmersionMiningResult ytRes = await ImmersionMiningEngine().mine(
      ImmersionMiningRequest(
        fields: yt.fields,
        mediaSource: yt.mediaSource,
        audioSource: yt.audioSource,
        clipStartMs: yt.clipStartMs,
        clipEndMs: yt.clipEndMs,
        sentence: yt.sentence,
        cueSentence: yt.cueSentence,
        subtitleTracks: payload.subtitleTracks,
        documentTitle: yt.documentTitle ?? 'YouTube',
        sourceUrl: payload.sourceUrl,
        source: AnkiMiningSource.video,
        // YouTube 有音频源 → 缺音频即失败（与应用内一致），不出无声卡。
        requireAudio: true,
        // 与上面 resolve 的 format 同值：引擎按它选编码器 + 输出扩展名 + 降级链。
        animatedFormat: animatedFormat,
        // TODO-2519(2a)：动图 vs 静态帧偏好与格式偏好同源同链路，过去只透传了格式，
        // 用户选「字幕开头截图 / 制卡时截图」在 YouTube 这条路上恒被吞成动图。
        // 服务端路径无 stillFallback（拿不到当前解码帧），两种静态模式都落到引擎的
        // tryStartFrame（immersion_mining_engine.dart:311-318 的排列本就互为兜底）
        // → 静态模式根本不进 extractAnimatedClipWithFallback，不存在 BUG-1039 那种
        // 「格式与编码参数不成对」的风险：静态帧压根不吃 gifFps/gifWidth。
        imageMode: media.imageMode,
        omitAudio: media.omitAudio,
        omitCover: media.omitCover,
        coverMosaic: media.coverMosaic,
        // 静图编码格式（默认 JPG）：服务端路径的两种静态档都落到引擎
        // tryStartFrame，抽帧按它选编码器与扩展名，失败退回 JPG。
        stillFormat: settings.stillFormat,
        // 音画同步片段格式：远端画面流 + 本地裁好的句子音频合成一个片段。
        clipFormat: settings.clipFormat,
      ),
      compression: compression,
      tempDir: scratchSessionDirectory().path,
      repo: repo,
      // GIF/音频抽取失败摘要写日志，便于排查「没 gif / 只有图片」。
      // TODO-1303：GIF/音频抽取摘要进诊断日志（可导出、不计入用户错误计数）。
      onFailure: (String s) => ErrorLogService.instance.logDiagnostic(
        'Anki.mineImmersion.youtube.extract',
        s,
      ),
    );
    if (ytRes.aborted) {
      final String? abortReason = ytRes.abortReason;
      final bool isNet =
          abortReason != null && isRemoteFetchNetworkFailure(abortReason);
      return ImmersionMineAborted(
        'Anki.mineImmersion.youtube',
        isNet
            ? ImmersionMineAbortCode.youtubeNetworkFailed
            : ImmersionMineAbortCode.mediaExtractFailed,
        sourceKind: ImmersionMineSourceKind.youtube,
        detail: ytRes.abortReason,
        mediaUnavailable: true,
      );
    }
    return ImmersionMineLanded(ytRes.outcome! as MineOutcome);
  }
  // 优先级 0'（通用可裁流，目前 bilibili）：非 DRM 站点，句子音频从**原始音轨**按时间窗裁，
  // 不录屏、不录音、不回放。与上面 YouTube 那条同一范式，两点不同都已实测：
  //   · 封面不从流里抽——扩展已经在页面里取到了**当前解码帧**（原始分辨率、无弹幕/UI/字幕层，
  //     见 `frame-capture.js`），比服务端再解析一路视频轨更准（那还会撞上「未登录只拿得到
  //     480P 视频轨」），所以这里 mediaSource 留空，只解析音轨。
  //   · 不需要 range 物化（那是 googlevideo 限速的专属绕行），见
  //     `audioSourceNeedsRangeMaterialization`。
  //
  // 番剧（PGC，`/bangumi/play/ep<id>`）与稿件同一范式，只是**音轨直链由扩展在页面主世界里
  // 解析**后随请求回传：番剧的 `pgc/player/web/playurl` 大会员内容必须带 SESSDATA，服务端是
  // 匿名请求拿不到（扩展侧 `fushiResolveBilibiliPgcPlayurl` 有 CORS 实测）。解析不到时扩展连
  // kind 都不发 → 根本进不到这个分支，行为与改动前逐字一致（照常出卡，无句子音频）。
  final bool isBilibiliPgc =
      payload.clipSourceKind == 'bilibili-pgc' &&
      payload.clipSourcePlayurlBody != null;
  // 反馈 Atbl_kOuZK：稿件的 playurl 也由扩展在页面主世界里取回（带用户自己的会话，
  // 服务端匿名请求会被 B 站风控 HTTP 412）。带了响应体就只挑流、不发网络请求；没带
  // （旧扩展 / 页面里没取到）才由服务端自己解析。
  final bool usePagePlayurl =
      isBilibiliPgc ||
      (payload.clipSourceKind == 'bilibili' &&
          payload.clipSourcePlayurlBody != null);
  if ((payload.clipSourceKind == 'bilibili' || isBilibiliPgc) &&
      payload.clipSourceId != null &&
      payload.clipStartMs != null &&
      payload.clipEndMs != null) {
    // 片段模式（videoClip，默认）在这里拿不到视频轨：浏览器解析器只给音轨、画面是扩展
    // 截的帧。照常出「截图 + 句子音频」卡，不声称同步——videoClip 成了默认值之后，
    // 这里若还像过去那样直接报错，bilibili 网页制卡会对所有没改过设置的人全挂。
    // 零/负长度窗（字幕时间异常）→ 直接失败，不出无声卡：这条路 requireAudio=true，
    // 而 requireAudio 在 hasRange=false 时不会中止 → 否则静默降级成一张只有图的卡。
    if (payload.clipEndMs! <= payload.clipStartMs!) {
      return ImmersionMineAborted(
        'Anki.mineImmersion.bilibili',
        ImmersionMineAbortCode.invalidClipWindow,
        sourceKind: ImmersionMineSourceKind.bilibili,
        detail:
            'clip window <= 0 '
            '(${payload.clipStartMs}..${payload.clipEndMs})',
        // 同一请求重发仍是同一个无效时间窗（与 YouTube 那条同一分型）。
        errorKind: RemoteMineErrorKind.permanent,
      );
    }
    final BilibiliClipRequest bi;
    try {
      // 番剧：音轨是扩展在页面里解析好回传的，这里不发任何网络请求（见 buildPgcRequest）。
      // 稿件：服务端自己用 bvid 查 cid 再取 playurl（未登录也拿得到最高档音轨）。
      bi = usePagePlayurl
          ? _bilibiliClipMiner.buildPgcRequest(
              playurlBody: payload.clipSourcePlayurlBody!,
              startMs: payload.clipStartMs!,
              endMs: payload.clipEndMs!,
              fields: payload.fields,
              sentence: payload.sentence,
              cueSentence: payload.cueSentence,
              documentTitle: payload.documentTitle,
            )
          : await _bilibiliClipMiner.buildRequest(
              bvid: payload.clipSourceId!,
              page: payload.clipSourcePart ?? 1,
              startMs: payload.clipStartMs!,
              endMs: payload.clipEndMs!,
              fields: payload.fields,
              sentence: payload.sentence,
              cueSentence: payload.cueSentence,
              documentTitle: payload.documentTitle,
            );
    } catch (e, st) {
      // 视频不可用 / 无 DASH 音轨 / 网络失败都抛 StateError 或 IO 异常；两个 server 的
      // /api/mine 只 catch FormatException，这里不兜住会 500 整张卡。
      return ImmersionMineAborted(
        'Anki.mineImmersion.bilibili',
        // 反馈 Atbl_kOuZK：412 = B 站风控拦了服务端的匿名请求。走到这里说明扩展没在页面
        // 里取到 playurl（旧扩展 / 页面注入失败），单独说清楚，别和「视频不可用」混在一起。
        e is BilibiliApiHttpException && e.statusCode == 412
            ? ImmersionMineAbortCode.bilibiliRateLimited
            : ImmersionMineAbortCode.streamResolveFailed,
        sourceKind: ImmersionMineSourceKind.bilibili,
        detail: 'resolve failed: $e',
        error: e,
        stackTrace: st,
        mediaUnavailable: true,
      );
    }
    final ImmersionMiningResult biRes = await ImmersionMiningEngine().mine(
      ImmersionMiningRequest(
        fields: bi.fields,
        // 只解析音轨：封面走 providedCoverBytes（扩展的解码帧）。
        mediaSource: null,
        audioSource: bi.audioSource,
        // B 站 CDN 防盗链：流解析层声明的 Referer 随请求下发给 ffmpeg，不靠按 host 猜
        // （PCDN 域名会轮换，白名单漏一个就 403 → required audio missing）。
        mediaSourceHttpHeaders: bi.httpHeaders,
        clipStartMs: bi.clipStartMs,
        clipEndMs: bi.clipEndMs,
        sentence: bi.sentence,
        cueSentence: bi.cueSentence,
        subtitleTracks: payload.subtitleTracks,
        documentTitle: bi.documentTitle,
        sourceUrl: payload.sourceUrl,
        source: AnkiMiningSource.video,
        providedCoverBytes: payload.screenshotBytes,
        // 与 buildImmersionRequest 的非 Netflix 来源同名：媒体库里一眼看得出这张图
        // 是网页解码帧那条路来的。字节由扩展直接给、不经我们编码，恒 JPEG。
        providedCoverName: payload.screenshotBytes == null
            ? null
            : 'web_shot.jpg',
        // 有真实音频源 → 缺音频即失败（与 YouTube、app 内一致），不出无声卡。
        requireAudio: true,
        omitAudio: media.omitAudio,
        omitCover: media.omitCover,
        coverMosaic: media.coverMosaic,
        // 这里**不**下发动图格式与「动图 vs 静态帧」偏好，不是漏了：这条路
        // mediaSource 恒为 null（封面走扩展的解码帧字节），于是引擎里那三个封面来源
        // 闭包全部前置守卫失败——抽动图与抽起点帧都要求有 src，抽当前帧要求
        // stillFallback（服务端路径没有前台播放器）。加上 providedCoverBytes 非空时
        // 引擎在 `if (coverPath == null)` 之前就已把封面写好，那段阶梯整段不被求值。
        // 两个参数无论传什么都到不了任何求值点，传了只会稀释按段切片的源码守卫
        // （守卫用「YouTube 段 → Netflix 锚点」切窗，本段夹在中间，多一份同名字面量
        // 会让「删掉 YouTube 那份真正生效的」照样绿）。
        //
        // stillFormat 相反，**必须**留着：providedCoverBytes 那条短路会按它
        // 归一化编码（immersion_mining_engine.dart 的 cardScreenshotEncodingFor），
        // 用户选的静图格式在这条路上是真生效的。
        stillFormat: settings.stillFormat,
      ),
      compression: compression,
      tempDir: scratchSessionDirectory().path,
      repo: repo,
      onFailure: (String s) => ErrorLogService.instance.logDiagnostic(
        'Anki.mineImmersion.bilibili.extract',
        s,
      ),
    );
    if (biRes.aborted) {
      return ImmersionMineAborted(
        'Anki.mineImmersion.bilibili',
        ImmersionMineAbortCode.mediaExtractFailed,
        sourceKind: ImmersionMineSourceKind.bilibili,
        detail: biRes.abortReason,
        mediaUnavailable: true,
      );
    }
    return ImmersionMineLanded(biRes.outcome! as MineOutcome);
  }
  // 捕获来源优先级（Netflix GIF）：① 扩展在播放中录到的字幕片段 webm → ffmpeg 转 GIF+音频
  // （唯一不回放的 Netflix GIF 路径，需用户关硬件加速才非黑）；② 没录到
  // 片段 → 用扩展给的截图字节组卡（buildImmersionRequest 内降级）。
  // 录片段还是录动图由**目标模板**决定（[resolveTargetMiningImageMode]）：模板不原样
  // 渲染图片字段时同步片段卡什么都显示不出来。必须在下面的转码之前求值；没录到
  // 片段的来源出不了同步片段，不必问模板。
  final VideoMiningImageMode imageMode = payload.clipBytes == null
      ? media.imageMode
      : await resolveTargetMiningImageMode(media.imageMode, repo: repo);
  ImmersionCaptureResult cap = const ImmersionCaptureResult(error: 'skip');
  if (payload.clipBytes != null) {
    // Netflix 批量录制的片段边界即句子边界（seek 到句首 → 录到字幕变化停），整段转码 [0,时长]。
    // 扩展 mineClip 不发段内窗/gifEnd（批量回放全自动、无查词交互、无鼠标/弹窗）→ 无从也无须裁段内窗（V16#4）。
    final int clipDurationMs = payload.clipDurationMs ?? 6000;
    // BUG-1416：动图 vs 静态帧偏好在 Netflix 这条路上过去被结构性吞掉——buildImmersionRequest
    // 恒给 providedCoverBytes，引擎的 imageMode 阶梯（immersion_mining_engine.dart 的
    // `if (coverPath == null)`）根本不会被求值。故必须在**产字节这一层**就按偏好分流。
    final ClipStillTarget? stillTarget = resolveClipStillTarget(
      imageMode: imageMode,
      clipAnchorMs: payload.clipAnchorMs,
      cueStartMs: payload.cueStartMs,
      mineAtMs: payload.mineAtMs,
      durationMs: clipDurationMs,
    );
    if (stillTarget != null) {
      // 偏移误差在真机上可观测，而不是靠猜：锚点不确定度由扩展在 beginClip 前后实测下发。
      ErrorLogService.instance.logDiagnostic(
        'Anki.mineImmersion.netflix.still',
        'imageMode=${imageMode.wireName} '
            'offsetMs=${stillTarget.offsetMs} exact=${stillTarget.exact} '
            'anchorMs=${payload.clipAnchorMs} '
            'anchorUncertaintyMs=${payload.clipAnchorUncertaintyMs} '
            'mineAtMs=${payload.mineAtMs} cueStartMs=${payload.cueStartMs}',
      );
    }
    cap = await transcodeClipToCapture(
      payload.clipBytes!,
      imageMode: imageMode,
      durationMs: clipDurationMs,
      compression: compression,
      tempDir: scratchSessionDirectory().path,
      // 与上面 resolve 的 format 同值：转码按它选编码器 + 输出扩展名 + 降级链，
      // 实际产出格式经 ImmersionCaptureResult.animatedFormat 回传给封面文件名。
      format: animatedFormat,
      // 静帧档的编码格式（默认 JPG）：同样选编码器 + 输出扩展名 + 降级链，
      // 实际产出格式经 ImmersionCaptureResult.stillFormat 回传给封面文件名。
      stillFormat: settings.stillFormat,
      // 音画同步片段格式（片段模式时）：实际产出格式经 ImmersionCaptureResult.clipFormat
      // 回传给封面文件名，扩展名决定卡片上内嵌还是原生播放。
      clipFormat: settings.clipFormat,
      stillTarget: stillTarget,
      // BUG-2192：裁掉录屏片段四周的播放器黑底（扩展按 <video> 几何给的比例矩形）。
      crop: payload.clipCrop,
    );
  }
  // 片段模式下**录到了**片段却没导出同步视频，才是真失败（录制有声、导出坏了），
  // 报错而不是悄悄降级成动图。没录到片段的来源（只有截图）没有视频可
  // 同步，由 buildImmersionRequest 照常用手上的封面出卡——片段模式是默认值，不能让
  // 这些来源整体报错。
  if (imageMode == VideoMiningImageMode.videoClip &&
      payload.clipBytes != null &&
      (!cap.ok || !cap.coverIsVideo || cap.gifBytes == null)) {
    return ImmersionMineAborted(
      'Anki.mineImmersion.video',
      ImmersionMineAbortCode.syncVideoExportFailed,
      sourceKind: ImmersionMineSourceKind.syncedVideo,
      detail: cap.error ?? 'capture did not provide synchronized video',
    );
  }
  // TODO-1303：录制片段（clipBytes）来源本应带音频（Netflix 播放必有音轨）→ audioExpected，
  // 引擎在最终无音频（转码丢音轨）时中止而非静默出无声卡；没录到片段（只有截图）→ 不强求
  // （截图卡本就无音频不算失败）。
  final bool audioExpected = payload.clipBytes != null;
  final ImmersionMiningResult res = await ImmersionMiningEngine().mine(
    buildImmersionRequest(
      payload,
      cap,
      audioExpected: audioExpected,
      imageMode: imageMode,
      omitAudio: media.omitAudio,
      omitCover: media.omitCover,
      coverMosaic: media.coverMosaic,
    ),
    compression: compression,
    tempDir: scratchSessionDirectory().path,
    repo: repo,
  );
  if (res.aborted) {
    // 来源标签取与封面命名同一个判据（[immersionPayloadFromNetflix]），不再硬编码
    // Netflix：这条兜底路同时服务 primevideo / hulu.jp / tver.jp / bilibili.tv 等
    // （manifest 已纳入、无 clipSource → 立即出卡），它们失败时看到「Netflix 制卡失败」
    // 是错的事实。
    final bool fromNetflix = immersionPayloadFromNetflix(payload);
    return ImmersionMineAborted(
      fromNetflix ? 'Anki.mineImmersion.netflix' : 'Anki.mineImmersion.web',
      ImmersionMineAbortCode.mediaExtractFailed,
      sourceKind: fromNetflix
          ? ImmersionMineSourceKind.netflix
          : ImmersionMineSourceKind.webVideo,
      detail: res.abortReason,
    );
  }
  return ImmersionMineLanded(res.outcome! as MineOutcome);
}
