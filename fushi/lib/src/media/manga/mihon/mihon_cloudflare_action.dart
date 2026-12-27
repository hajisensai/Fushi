import 'package:flutter/widgets.dart';

import 'package:fushi/src/media/manga/library/online_manga_challenge_action.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_solver.dart';

/// 手上只有扩展运行时（没有书架适配器）的页面用的「去验证」按钮：源浏览、全源搜索、
/// 封面失败位、视频作品页。按钮本体是 [OnlineMangaChallengeAction]。
class MihonCloudflareAction extends StatelessWidget {
  const MihonCloudflareAction({
    required this.runtime,
    required this.error,
    required this.onVerified,
    this.compact = false,
    super.key,
  });

  final Object? runtime;
  final Object? error;
  final Future<void> Function() onVerified;
  final bool compact;

  /// [error] 里有没有可解的 Cloudflare 挑战（= 这个按钮显不显示）。与别的按钮
  /// 并排进 `Wrap` 时按它决定要不要放进去：零尺寸的子项照样占 `spacing`。
  static bool shows({required Object? runtime, required Object? error}) =>
      canSolveMihonCloudflare(runtime: runtime, error: error);

  @override
  Widget build(BuildContext context) => OnlineMangaChallengeAction(
    solver: _RuntimeChallengeSolver(runtime),
    error: error,
    onVerified: onVerified,
    compact: compact,
  );
}

class _RuntimeChallengeSolver implements OnlineMangaChallengeSolver {
  const _RuntimeChallengeSolver(this._runtime);

  final Object? _runtime;

  @override
  Object get challengeRuntime => _runtime ?? this;

  @override
  bool canSolveChallenge(Object? error) =>
      canSolveMihonCloudflare(runtime: _runtime, error: error);

  @override
  Future<bool> solveChallenge(Object? error) =>
      solveMihonCloudflare(runtime: _runtime, error: error);
}
