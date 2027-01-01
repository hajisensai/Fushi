/// 用户选音轨的「生效后才记住」：原生切轨成功才落库，失败退回还在放的那条，落库里从不
/// 出现没生效的选择。与界面、设计系统无关。
///
/// 切轨是异步的，这期间还有两件事会发生：
///  * 又选了另一条——前一条的结果只决定「后一条失败时退回到谁」；
///  * 页面关掉 / 进程退出——等不到结果了，按用户最后一次选择记下（[flush]），改完立刻
///    退出也记得住。
library;

final class _PendingTrackChoice {
  _PendingTrackChoice({
    required this.trackId,
    required this.fallbackTrackId,
    required this.isEpisodeCurrent,
    required this.persist,
  });

  final String trackId;

  /// 这次没选上时仍在放的那条（null = 播放器默认）。
  String? fallbackTrackId;

  /// [fallbackTrackId] 是选上了、但因为被这次顶掉而没落库的选择时，它的落库动作。
  Future<void> Function()? persistFallback;

  final bool Function() isEpisodeCurrent;
  final Future<void> Function() persist;

  /// 顶掉这次的下一次选择（同一集）。
  _PendingTrackChoice? supersededBy;
}

/// 一次选轨的结果。[effectiveTrackId] 是此刻在放的那条。
typedef AudioTrackChoiceOutcome = ({bool applied, String? effectiveTrackId});

/// 见库注释。一个播放页一份。
final class AudioTrackChoiceCommit {
  final List<_PendingTrackChoice> _inFlight = <_PendingTrackChoice>[];

  /// 有用户选的轨正在切、还不知道结果。
  bool get isChoosing => _inFlight.isNotEmpty;

  /// 选 [trackId]：下发 [apply]，成功后 [persist]。
  ///
  /// [current] 是页面此刻记着的选择。[isEpisodeCurrent] 回答选的那一集还在不在放——换了集
  /// 就不再参与后一次选择的退回。[outcomeKnown] 在 [apply] 抛错时问：播放器已被换掉 / 页面
  /// 已关，抛错说明不了这条轨能不能用，用户的选择照记（新播放器按它恢复）。
  /// 切轨真失败时把错误交给 [onFailure]，返回退回到的那条。
  Future<AudioTrackChoiceOutcome> choose({
    required String trackId,
    required String? current,
    required bool Function() isEpisodeCurrent,
    required Future<void> Function() apply,
    required Future<void> Function() persist,
    required bool Function() outcomeKnown,
    required void Function(Object error, StackTrace stack) onFailure,
  }) async {
    _PendingTrackChoice? previous;
    for (final _PendingTrackChoice choice in _inFlight) {
      if (choice.supersededBy == null && choice.isEpisodeCurrent()) {
        previous = choice;
      }
    }
    final _PendingTrackChoice choice = _PendingTrackChoice(
      trackId: trackId,
      fallbackTrackId: previous == null ? current : previous.fallbackTrackId,
      isEpisodeCurrent: isEpisodeCurrent,
      persist: persist,
    )..persistFallback = previous?.persistFallback;
    previous?.supersededBy = choice;
    _inFlight.add(choice);
    try {
      await apply();
    } catch (error, stack) {
      if (outcomeKnown()) {
        // 已经按「等不到结果」记过的不再改：记它的人已经走了。
        if (!_inFlight.remove(choice)) {
          return (applied: false, effectiveTrackId: choice.fallbackTrackId);
        }
        onFailure(error, stack);
        if (choice.supersededBy == null) await choice.persistFallback?.call();
        return (applied: false, effectiveTrackId: choice.fallbackTrackId);
      }
    }
    if (_inFlight.remove(choice)) {
      final _PendingTrackChoice? next = choice.supersededBy;
      if (next == null) {
        await persist();
      } else {
        next
          ..fallbackTrackId = trackId
          ..persistFallback = persist;
      }
    }
    return (applied: true, effectiveTrackId: trackId);
  }

  /// 页面关掉 / 进程退出：还没等到结果的选择按用户最后一次选的记下。
  Future<void> flush() async {
    final List<_PendingTrackChoice> pending = <_PendingTrackChoice>[
      for (final _PendingTrackChoice choice in _inFlight)
        if (choice.supersededBy == null) choice,
    ];
    _inFlight.clear();
    for (final _PendingTrackChoice choice in pending) {
      await choice.persist();
    }
  }
}
