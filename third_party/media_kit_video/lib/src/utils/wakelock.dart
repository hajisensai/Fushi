/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Julien Muret <birros@protonmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'package:flutter/foundation.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// {@template wakelock}
/// Wakelock
/// --------
///
/// One holder of "keep the screen on". The screen stays on while at least one
/// instance is enabled.
///
/// Fushi: this is the only owner of the platform wakelock, for the player and for
/// the host app alike (see PATCHES.md). The platform is told about *changes* of
/// the combined state only, one call at a time: the Linux implementation keeps a
/// single `org.freedesktop.ScreenSaver` cookie and overwrites it on every enable,
/// so a repeated or overlapping enable leaves an inhibitor nobody can release.
///
/// {@endtemplate}
class Wakelock {
  /// {@macro wakelock}
  Wakelock();

  /// Marks the wakelock as enabled for this instance.
  void enable() {
    if (_holders.add(this)) _reconcile();
  }

  /// Marks the wakelock as disabled for this instance.
  void disable() {
    if (_holders.remove(this)) _reconcile();
  }

  /// Whether the wakelock is enabled for this instance.
  bool get enabled => _holders.contains(this);

  /// Tells the platform the current state even if nothing changed since start:
  /// a previous isolate in this process may have left the screen held on.
  static void sync() => _reconcile();

  static final Set<Wakelock> _holders = Set<Wakelock>.identity();

  /// What the platform was last told; null = unknown (nothing yet, or the last
  /// call failed).
  static bool? _applied;
  static bool _reconciling = false;

  /// Never throws: a failure (e.g. a Linux session without the ScreenSaver D-Bus
  /// service) is logged and retried on the next change.
  static Future<void> _reconcile() async {
    if (_reconciling) return;
    _reconciling = true;
    try {
      while (_applied != _holders.isNotEmpty) {
        final bool target = _holders.isNotEmpty;
        try {
          await WakelockPlus.toggle(enable: target);
        } catch (e) {
          _applied = null;
          debugPrint(
            'Wakelock: ${target ? 'enable' : 'disable'} failed: $e',
          );
          return;
        }
        _applied = target;
      }
    } finally {
      _reconciling = false;
    }
  }

  /// Forgets everything, for tests that swap the platform implementation.
  @visibleForTesting
  static void debugReset() {
    _holders.clear();
    _applied = null;
    _reconciling = false;
  }
}
