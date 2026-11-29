// Fushi overlay for media_kit 1.2.6. See the accompanying PATCHES.md.
// Keep the original media_kit MIT license supplied with this package.

/// What became of a seek, as libmpv itself reported it on the player's event
/// queue (`NativePlayer.seekEvents`).
enum NativeSeekPhase {
  /// `MPV_EVENT_PLAYBACK_RESTART`: playback has reinitialised at the new
  /// position (the first frame there is decoded and shown, paused or not).
  landed,

  /// The seek never took place: libmpv rejected the command, or the file was
  /// replaced / closed before it ran.
  failed,
}

/// One entry of `NativePlayer.seekEvents`.
class NativeSeekEvent {
  const NativeSeekEvent(this.phase, {this.targetMs, this.positionMs});

  final NativeSeekPhase phase;

  /// The target of the absolute `seek` command this event settles. Null for a
  /// playback restart no tracked seek asked for (start of a file, a loop, a
  /// relative or frame-step seek).
  final int? targetMs;

  /// `time-pos` read right after the restart ([NativeSeekPhase.landed] only).
  /// Null when libmpv had none to give.
  final int? positionMs;

  @override
  String toString() =>
      'NativeSeekEvent(${phase.name}, target: $targetMs, position: $positionMs)';
}

/// Attributes libmpv's seek lifecycle events to the absolute `seek` commands
/// sent on the same handle.
///
/// libmpv delivers, in one queue and in order: the reply to each `seek`
/// command, `MPV_EVENT_SEEK` when the core starts executing the queued seek
/// (several queued absolute seeks collapse into one) and
/// `MPV_EVENT_PLAYBACK_RESTART` when playback has reinitialised there. A
/// restart therefore settles a command only if a `MPV_EVENT_SEEK` came after
/// that command's reply; a restart that arrives between the reply and the
/// seek event still belongs to the previous seek (the core may hold a queued
/// seek back until the previous one has shown a frame).
///
/// Pure bookkeeping, no libmpv calls: `NativePlayer` feeds it from its event
/// handler.
class NativeSeekPipeline {
  int _nextSerial = 1;

  /// Targets of the commands sent and not yet settled, by serial.
  final Map<int, int> _targets = <int, int>{};

  /// Highest serial libmpv has accepted.
  int _accepted = 0;

  /// The serial the last `MPV_EVENT_SEEK` covers.
  int _started = 0;

  /// Highest serial settled (landed, superseded or aborted).
  int _settled = 0;

  /// An absolute `seek` to [targetMs] is being handed to libmpv.
  int sent(int targetMs) {
    final int serial = _nextSerial++;
    _targets[serial] = targetMs;
    return serial;
  }

  /// libmpv replied to the command [serial] with [error] (`>= 0` accepted).
  /// Returns the event to emit when the command was rejected.
  NativeSeekEvent? replied(int serial, int error) {
    if (error < 0) {
      final int? target = _targets.remove(serial);
      return target == null
          ? null
          : NativeSeekEvent(NativeSeekPhase.failed, targetMs: target);
    }
    if (_targets.containsKey(serial) && serial > _accepted) _accepted = serial;
    return null;
  }

  /// `MPV_EVENT_SEEK`.
  void seekStarted() {
    if (_accepted > _settled) _started = _accepted;
  }

  /// `MPV_EVENT_PLAYBACK_RESTART`. Returns the target of the command it
  /// settles, or null when no tracked seek was in flight.
  int? restarted() {
    if (_started <= _settled) return null;
    _settled = _started;
    final int? target = _targets[_settled];
    _targets.removeWhere((int serial, int _) => serial <= _settled);
    return target;
  }

  /// The file was replaced or closed (`MPV_EVENT_START_FILE` /
  /// `MPV_EVENT_END_FILE`): accepted commands that have not landed never will.
  /// Returns the events to emit, oldest first.
  List<NativeSeekEvent> fileChanged() {
    final List<NativeSeekEvent> aborted = <NativeSeekEvent>[
      for (final MapEntry<int, int> entry in _targets.entries)
        if (entry.key <= _accepted)
          NativeSeekEvent(NativeSeekPhase.failed, targetMs: entry.value),
    ];
    _targets.removeWhere((int serial, int _) => serial <= _accepted);
    _settled = _accepted;
    _started = _accepted;
    return aborted;
  }

  /// The player is being disposed: every command still tracked is void.
  List<NativeSeekEvent> disposed() {
    final List<NativeSeekEvent> aborted = <NativeSeekEvent>[
      for (final int target in _targets.values)
        NativeSeekEvent(NativeSeekPhase.failed, targetMs: target),
    ];
    _targets.clear();
    return aborted;
  }

  /// The target of an absolute `seek` command in [args] (milliseconds), or
  /// null when [args] is anything else (relative, percent, frame-step, …).
  static int? absoluteSeekTargetMs(List<String> args) {
    if (args.length < 3 || args[0] != 'seek') return null;
    if (args[2].split('+').first != 'absolute') return null;
    final double? seconds = double.tryParse(args[1]);
    return seconds == null ? null : (seconds * 1000).round();
  }
}
