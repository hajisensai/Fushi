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

  /// libmpv accepted the command but collapsed it into a later absolute seek
  /// queued behind it: playback restarted at the later target, never at this
  /// one. Emitted, oldest first, right before the event of the command that
  /// actually landed (or the bare restart when that one was untracked).
  superseded,
}

/// One entry of `NativePlayer.seekEvents`.
class NativeSeekEvent {
  const NativeSeekEvent(
    this.phase, {
    this.serial,
    this.tag,
    this.targetMs,
    this.positionMs,
  });

  final NativeSeekPhase phase;

  /// The serial of the absolute `seek` command this event settles (one per
  /// command sent on the handle, increasing). Null for a playback restart no
  /// tracked seek asked for.
  final int? serial;

  /// What the caller attached to that command with `NativePlayer.tagNextSeek`
  /// (identity of the request on the caller's side). Null when the command was
  /// sent untagged, or for a restart no tracked seek asked for.
  final Object? tag;

  /// The target of the absolute `seek` command this event settles. Null for a
  /// playback restart no tracked seek asked for (start of a file, a loop, a
  /// relative or frame-step seek).
  final int? targetMs;

  /// `time-pos` read right after the restart ([NativeSeekPhase.landed] only).
  /// Null when libmpv had none to give.
  final int? positionMs;

  @override
  String toString() =>
      'NativeSeekEvent(${phase.name}, #$serial, target: $targetMs, '
      'position: $positionMs)';
}

/// One absolute `seek` command handed to libmpv.
class NativeSeekCommand {
  const NativeSeekCommand(this.serial, this.targetMs, this.tag);

  final int serial;
  final int targetMs;
  final Object? tag;

  /// The event that settles this command as [phase].
  NativeSeekEvent event(NativeSeekPhase phase, {int? positionMs}) =>
      NativeSeekEvent(
        phase,
        serial: serial,
        tag: tag,
        targetMs: targetMs,
        positionMs: positionMs,
      );
}

/// What one `MPV_EVENT_PLAYBACK_RESTART` settled ([NativeSeekPipeline.restarted]).
class NativeSeekRestart {
  const NativeSeekRestart(this.superseded, this.landed);

  /// Commands libmpv collapsed into the seek that restarted, oldest first: each
  /// is settled as [NativeSeekPhase.superseded].
  final List<NativeSeekCommand> superseded;

  /// The command the restart belongs to; null when it was not a tracked
  /// absolute seek (or that command was rejected / aborted already).
  final NativeSeekCommand? landed;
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

  /// The commands sent and not yet settled, by serial.
  final Map<int, NativeSeekCommand> _commands = <int, NativeSeekCommand>{};

  /// Highest serial libmpv has accepted.
  int _accepted = 0;

  /// The serial the last `MPV_EVENT_SEEK` covers.
  int _started = 0;

  /// Highest serial settled (landed, superseded or aborted).
  int _settled = 0;

  /// An absolute `seek` to [targetMs] is being handed to libmpv. [tag] is the
  /// caller's identity for this request; every event that settles the command
  /// carries it back.
  int sent(int targetMs, {Object? tag}) {
    final int serial = _nextSerial++;
    _commands[serial] = NativeSeekCommand(serial, targetMs, tag);
    return serial;
  }

  /// libmpv replied to the command [serial] with [error] (`>= 0` accepted).
  /// Returns the event to emit when the command was rejected.
  NativeSeekEvent? replied(int serial, int error) {
    if (error < 0) {
      return _commands.remove(serial)?.event(NativeSeekPhase.failed);
    }
    if (_commands.containsKey(serial) && serial > _accepted) _accepted = serial;
    return null;
  }

  /// `MPV_EVENT_SEEK`.
  void seekStarted() {
    if (_accepted > _settled) _started = _accepted;
  }

  /// `MPV_EVENT_PLAYBACK_RESTART`. Settles every command up to the one the last
  /// `MPV_EVENT_SEEK` covered, so each command is settled exactly once:
  /// [NativeSeekRestart.superseded] holds the earlier commands libmpv collapsed
  /// into it (oldest first), [NativeSeekRestart.landed] the command the restart
  /// belongs to. Both empty / null when no tracked seek was in flight (start
  /// of a file, a loop, a relative or frame-step seek).
  NativeSeekRestart restarted() {
    if (_started <= _settled)
      return const NativeSeekRestart(<NativeSeekCommand>[], null);
    _settled = _started;
    final NativeSeekCommand? landed = _commands[_settled];
    final List<NativeSeekCommand> superseded =
        <NativeSeekCommand>[
          for (final NativeSeekCommand command in _commands.values)
            if (command.serial < _settled) command,
        ]..sort(
          (NativeSeekCommand a, NativeSeekCommand b) =>
              a.serial.compareTo(b.serial),
        );
    _commands.removeWhere((int serial, NativeSeekCommand _) {
      return serial <= _settled;
    });
    return NativeSeekRestart(superseded, landed);
  }

  /// The file was replaced or closed (`MPV_EVENT_START_FILE` /
  /// `MPV_EVENT_END_FILE`): accepted commands that have not landed never will.
  /// Returns the events to emit, oldest first.
  List<NativeSeekEvent> fileChanged() {
    final List<NativeSeekEvent> aborted = <NativeSeekEvent>[
      for (final NativeSeekCommand command in _commands.values)
        if (command.serial <= _accepted) command.event(NativeSeekPhase.failed),
    ];
    _commands.removeWhere((int serial, NativeSeekCommand _) {
      return serial <= _accepted;
    });
    _settled = _accepted;
    _started = _accepted;
    return aborted;
  }

  /// The player is being disposed: every command still tracked is void.
  List<NativeSeekEvent> disposed() {
    final List<NativeSeekEvent> aborted = <NativeSeekEvent>[
      for (final NativeSeekCommand command in _commands.values)
        command.event(NativeSeekPhase.failed),
    ];
    _commands.clear();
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
