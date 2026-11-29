import 'ledger.dart';

/// `fushi_episode_session_threading` 的账。规则说明见
/// `lib/src/rules/episode_session_threading.dart`。
///
/// 两种命中都不吃豁免（规则里 `allowable: false`），所以没有豁免表。
abstract final class EpisodeSessionThreading {
  static const String ruleName = 'fushi_episode_session_threading';

  /// `VideoEpisodeSlot.current` 直接当实参传给形参（`session: _episodeSlot.current`）。
  static const String currentAsArgument = 'slotCurrentAsArgument';

  /// 已经拿到一程（形参里有 `VideoEpisodeSession`）的函数里又读 `VideoEpisodeSlot.current`。
  static const String currentWithSessionInScope =
      'slotCurrentWithSessionInScope';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/'],
    kinds: <String>{currentAsArgument, currentWithSessionInScope},
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
    ],
  );
}
