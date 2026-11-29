/// 「一集的一程起播」是一个对象（架构重构 H2）。
///
/// 原先视频页用一个整数 `_episodeLoadSeq` 表示「现在是第几程起播」：每个异步任务（取流、
/// 下字幕、管线回调、缩略图……）各自记下当时的序号，每个 await 之后手写
/// `if (seq != _episodeLoadSeq || !mounted) return;`；换集时再逐个字段清零本集状态。漏一行
/// 比较、漏清一个字段，作废的一程就写到新一集上（BUG-4998 / 4999 / 5105）。
///
/// 现在：
/// - 一程起播 = 一个 [VideoEpisodeSession]。它是不是仍然当前，问它自己（[isCurrent]）；
///   await 之后要不要继续，用 [guard]。没有可以拿去比较的整数，也就不会拿错计数器比。
/// - 本集的可变状态挂在会话的 [VideoEpisodeState] 上。新一程 = 新对象，旧状态随旧会话
///   一起丢掉，不存在「换集忘了清哪个字段」。新增一种本集状态：在 [VideoEpisodeState]
///   里加字段，不要加到页面 State 上再去换集处补一行复位。
/// - 页面只持有一个 [VideoEpisodeSlot]。
///
/// 守卫：`test/media/video/session/video_episode_session_guard_test.dart`。
library;

import 'dart:async';

import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show YoutubeVideoVariant;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoSidecarSubtitle;

/// 本集（一程起播）的可变状态。每个字段的初值就是「新一集刚起播」时的值。
class VideoEpisodeState {
  /// 后端默认字幕（host 下发）落到本机的路径；null = 这一集没有 / 还没下完。
  String? remoteSubtitlePath;

  /// 这一集在后端的旁挂字幕清单，与已下到本机的那几条（文件名 → 本机路径）。
  List<RemoteVideoSidecarSubtitle> remoteSidecarSubtitles =
      const <RemoteVideoSidecarSubtitle>[];
  final Map<String, String> remoteSidecarSubtitlePaths = <String, String>{};

  /// 用户在这一集手动关了字幕：后置的自动应用（YouTube 字幕晚到等）不再把它打开。
  bool remoteSubtitleUserDismissed = false;

  /// YouTube 画质档（per-video 懒解析）与当前选中 / 默认档、分离音频流地址、解析状态。
  List<YoutubeVideoVariant> youtubeVariants = const <YoutubeVideoVariant>[];
  int selectedYoutubeVariantIndex = -1;
  int youtubeVariantsDefaultIndex = -1;
  String? youtubeVariantsAudioUrl;
  bool youtubeVariantsLoading = false;
  bool youtubeVariantsResolved = false;
}

/// 一程起播。由 [VideoEpisodeSlot.open] / [VideoEpisodeSlot.renew] 建，不能自己构造。
final class VideoEpisodeSession {
  VideoEpisodeSession._(this._slot, this.state);

  final VideoEpisodeSlot _slot;

  /// 这一程的本集状态。
  final VideoEpisodeState state;

  /// 这一程仍是页面当前的一程（没被换集 / 重新起播取代，页面也没销毁）。
  bool get isCurrent => identical(_slot._current, this);

  /// 等 [future]；等完时这一程已被取代就丢弃结果（返回 null），晚到的失败也一并吞掉，
  /// 不让作废的一程改页面状态或把错误报到新一集上。仍是当前一程时原样返回 / 抛出。
  Future<T?> guard<T>(Future<T> future) async {
    try {
      final T value = await future;
      return isCurrent ? value : null;
    } catch (_) {
      if (!isCurrent) return null;
      rethrow;
    }
  }
}

/// 页面的「当前一程起播」槽位。
class VideoEpisodeSlot {
  VideoEpisodeSlot() {
    _current = VideoEpisodeSession._(this, VideoEpisodeState());
  }

  VideoEpisodeSession? _current;

  /// 当前一程。页面销毁（[close]）后返回的会话 [VideoEpisodeSession.isCurrent] 恒 false。
  VideoEpisodeSession get current =>
      _current ?? VideoEpisodeSession._(this, VideoEpisodeState());

  /// 换集 / 重新起播：旧一程作废，本集状态换成全新的。
  VideoEpisodeSession open() =>
      _current = VideoEpisodeSession._(this, VideoEpisodeState());

  /// 同一集内换了内容（光盘换标题）：旧一程的在途任务作废，本集状态留着。
  VideoEpisodeSession renew() =>
      _current = VideoEpisodeSession._(this, current.state);

  /// 页面销毁：没有哪一程还是当前的。
  void close() => _current = null;
}
