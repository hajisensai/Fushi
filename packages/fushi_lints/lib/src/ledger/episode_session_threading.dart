import 'ledger.dart';

/// `fushi_episode_session_threading` 的账。规则说明见
/// `lib/src/rules/episode_session_threading.dart`。
///
/// 三种命中都不吃豁免（规则里 `allowable: false`），所以没有豁免表；「await 之后可以
/// 读当前一程」的例外按函数登记在 [sameEpisodeReloadFunctions]。
abstract final class EpisodeSessionThreading {
  static const String ruleName = 'fushi_episode_session_threading';

  /// `VideoEpisodeSlot.current` 直接当实参传给形参（`session: _episodeSlot.current`）。
  static const String currentAsArgument = 'slotCurrentAsArgument';

  /// 已经拿到一程（形参里有 `VideoEpisodeSession`）的函数里又读当前一程（直接或经
  /// 读它的 getter）。
  static const String currentWithSessionInScope =
      'slotCurrentWithSessionInScope';

  /// 异步函数在 await 之后（或含 await 的循环里）读当前一程（直接或经 getter）。
  static const String currentAfterAwait = 'currentAfterAwait';

  /// await 之后可以读当前一程的「同一集重载」函数名（它们 await 之后拿到的是自己经
  /// `VideoEpisodeSlot.reload` 续上的那一程）。现在为空：唯一的重载入口
  /// `_reloadRemoteEpisode` 用 reload 返回的会话，不读当前一程。新增一项要写明为什么。
  static const Set<String> sameEpisodeReloadFunctions = <String>{};

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/'],
    kinds: <String>{
      currentAsArgument,
      currentWithSessionInScope,
      currentAfterAwait,
    },
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
    ],
  );
}
