// 远端制卡（互联对端 / 浏览器扩展 / 桌面控制通道）的结果映射与失败留痕：把 [MineOutcome]
// 映成 wire 上的 [RemoteMineResult]，失败一律写错误日志。原在 `app_model.dart` 顶层。
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show YoutubeManifestException;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show isRemoteFetchNetworkFailure;

/// TODO-1303：把一次 [MineOutcome] 映射成 [RemoteMineResult]，并**把失败写进错误日志**。
/// 远端挖词（浏览器扩展）此前只回结果名、失败既不回传原因也不记日志 → 「制卡失败报成功 +
/// 诊断黑洞」。这里复用 app 内同一 [logMineFailure]（写 error+stack 进 [ErrorLogService]、
/// 返回简短本地化文案）与 [MineOutcome.audioWarning]（部分成功：卡建了但单词音频落空）语义，
/// 让远端与应用内的失败处理走同一条真相路径。
RemoteMineResult remoteMineResultFromOutcome(MineOutcome outcome) {
  switch (outcome.result) {
    case MineResult.error:
      // logMineFailure：把完整诊断写进错误日志（用户可查/可导出），返回简短本地化文案。
      final String reason = logMineFailure(outcome);
      // 落卡阶段的失败（AnkiConnect 不可达 / 牌组·笔记类型缺失等）是环境问题，与这一项本身无关：
      // 显式标 transient，扩展据此不计该项尝试次数——否则 AnkiConnect 没开时连点几次生成，
      // 整条待生成队列都会被移进失败分组。
      return RemoteMineResult(
        result: outcome.result.name,
        message: reason,
        detail: outcome.errorDetail,
        errorKind: RemoteMineErrorKind.transient,
        errorCode: outcome.errorCode,
      );
    case MineResult.success:
      final String? warn = outcome.audioWarning;
      // 部分成功：卡建好了但单词远程音频落空 → 回传警告让扩展区分「真成功 / 没音频」。
      // BUG-1549：实际落卡的牌组名一并回传，供互联客户端的成功 toast 显示。
      return RemoteMineResult(
        result: outcome.result.name,
        message: warn != null && warn.isNotEmpty ? warn : null,
        deckName: outcome.deckName,
      );
    case MineResult.duplicate:
    case MineResult.notConfigured:
    // 主机端落卡用本机原始仓库（不套待发队列），不会产生 queued；列出只为穷尽。
    case MineResult.queued:
      return RemoteMineResult(result: outcome.result.name);
  }
}

/// TODO-1303：远端制卡在**未产出 [MineOutcome]** 就失败（引擎中止：缺音频/空壳卡；
/// YouTube 流解析超时；零长度窗）时的错误结果。把原因写进 [ErrorLogService]（不再只
/// `debugPrint` 进黑洞）并回带诊断。[reason]=给用户的简短文案，[detail]=技术细节。
RemoteMineResult remoteMineError(
  String source,
  String reason, {
  String? detail,
  Object? error,
  StackTrace? stackTrace,
  RemoteMineErrorKind errorKind = RemoteMineErrorKind.transient,
  bool mediaUnavailable = false,
}) {
  ErrorLogService.instance.log(source, error ?? detail ?? reason, stackTrace);
  return RemoteMineResult(
    result: MineResult.error.name,
    message: reason,
    detail: detail,
    errorKind: errorKind,
    mediaUnavailable: mediaUnavailable,
  );
}

/// EMI05fe8RJ：YouTube 制卡解析失败的分型。全部 client 都明确回答「视频放不了」（需购买 /
/// 已删除 / 不可用）是永久失败——扩展据此把该项移出待生成队列，不再每次生成都重跑 5 个
/// client 的网络请求；其余（网络、超时、判 bot、限流）按可重试。
RemoteMineErrorKind youtubeMineResolveErrorKind(Object error) =>
    error is YoutubeManifestException && error.isPermanentlyUnavailable
    ? RemoteMineErrorKind.permanent
    : RemoteMineErrorKind.transient;

/// 浏览器扩展 YouTube 制卡中止时回给扩展 toast 的那句话。
///
/// 反馈 vhW6OpRy2H：原样回的是 `YouTube 制卡失败：required audio missing
/// (HandshakeException: Connection terminated during handshake)`——扩展照样弹出来了，
/// 但普通用户读不出这是「app 连不上 YouTube 的视频服务器」，更不知道该去查代理。
/// 中止根因是网络类失败（[isRemoteFetchNetworkFailure]）时先说人话、指出能做什么，
/// 技术原因仍附在后面供排查；其它中止原因（缺 ffmpeg 等）保持原样。
String youtubeMineAbortMessage(String? abortReason) {
  final String reason = abortReason ?? '媒体抽取失败';
  if (abortReason != null && isRemoteFetchNetworkFailure(abortReason)) {
    return 'YouTube 制卡失败：Fushi 连不上 YouTube 的视频服务器，取不到句子音频'
        '（网络或代理问题）。请在 Fushi 设置的网络代理里配置能访问 YouTube 的代理后重试。'
        '\n原因：$reason';
  }
  return 'YouTube 制卡失败：$reason';
}
