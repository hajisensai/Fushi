/// 用 Mihon 运行时解 Cloudflare 挑战：判据 [canSolveMihonCloudflare] 与动作
/// [solveMihonCloudflare]。
library;

import 'package:fushi/src/media/manga/library/online_manga_unavailable.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';

/// [error] 里有没有 [runtime] 能解的 Cloudflare 挑战。「验证」按钮显不显示的
/// **唯一**判据：作品页、全源搜索、源浏览、封面失败与下载中心共用。
bool canSolveMihonCloudflare({
  required Object? runtime,
  required Object? error,
}) =>
    runtime is ChallengeMihonRuntime && mihonCloudflareChallenge(error) != null;

/// 用 [runtime] 解 [error] 里的挑战（弹验证页，总是由用户点按钮触发）。
///
/// true = 解完；false = 没有可解的挑战，或用户关掉了验证页
/// （`CHALLENGE_CANCELLED`，不算失败）；其余失败照抛给调用方展示。
Future<bool> solveMihonCloudflare({
  required Object? runtime,
  required Object? error,
}) async {
  final MihonCloudflareChallengeException? challenge = mihonCloudflareChallenge(
    error,
  );
  if (runtime is! ChallengeMihonRuntime || challenge == null) return false;
  try {
    await runtime.solveCloudflare(
      challenge.url,
      userAgent: challenge.userAgent,
    );
  } on MihonRuntimeException catch (failure) {
    if (failure.code == 'CHALLENGE_CANCELLED') return false;
    rethrow;
  }
  return true;
}
