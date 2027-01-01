/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:image/image.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart';
import 'package:safe_local_storage/safe_local_storage.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uri_parser/uri_parser.dart';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/native_open_policy.dart';

import 'package:media_kit/src/models/audio_device.dart';
import 'package:media_kit/src/models/audio_params.dart';
import 'package:media_kit/src/models/media/media.dart';
import 'package:media_kit/src/models/playable.dart';
import 'package:media_kit/src/models/player_log.dart';
import 'package:media_kit/src/models/player_state.dart';
import 'package:media_kit/src/models/playlist_mode.dart';
import 'package:media_kit/src/models/playlist.dart';
import 'package:media_kit/src/models/track.dart';
import 'package:media_kit/src/models/video_params.dart';
import 'package:media_kit/native_seek.dart';
import 'package:media_kit/src/player/native/core/fallback_bitrate_handler.dart';
import 'package:media_kit/src/player/native/core/initializer.dart';
import 'package:media_kit/src/player/native/core/native_library.dart';
import 'package:media_kit/src/player/native/utils/android_asset_loader.dart';
import 'package:media_kit/src/player/native/utils/android_helper.dart';
import 'package:media_kit/src/player/native/utils/isolates.dart';
import 'package:media_kit/src/player/native/utils/native_reference_holder.dart';
import 'package:media_kit/src/player/native/utils/temp_file.dart';
import 'package:media_kit/src/player/platform_player.dart';

import 'package:media_kit/generated/libmpv/bindings.dart' as generated;

/// Initializes the native backend for package:media_kit.
void nativeEnsureInitialized({String? libmpv}) {
  AndroidHelper.ensureInitialized();
  NativeLibrary.ensureInitialized(libmpv: libmpv);
  NativeReferenceHolder.ensureInitialized((references) async {
    if (references.isEmpty) {
      return;
    }
    const tag = NativeReferenceHolder.kTag;
    print('$tag Found ${references.length} reference(s).');
    print('$tag Disposing:\n${references.map((e) => e.address).join('\n')}');

    // I can only get quit to work; [mpv_terminate_destroy] causes direct crash.
    final mpv = generated.MPV(DynamicLibrary.open(NativeLibrary.path));
    final cmd = 'quit'.toNativeUtf8();
    try {
      for (final reference in references) {
        mpv.mpv_command_string(reference.cast(), cmd.cast());
      }
    } finally {
      calloc.free(cmd);
    }
  });
}

/// {@template native_player}
///
/// NativePlayer
/// ------------
///
/// Native implementation of [PlatformPlayer].
///
/// {@endtemplate}
class NativePlayer extends PlatformPlayer {
  /// {@macro native_player}
  NativePlayer({required super.configuration})
      : mpv = generated.MPV(DynamicLibrary.open(NativeLibrary.path)) {
    future = _create()
      ..then((_) {
        try {
          configuration.ready?.call();
        } catch (_) {}
      });
  }

  /// Disposes the [Player] instance & releases the resources.
  @override
  Future<void> dispose({bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      await NativeReferenceHolder.instance.remove(ctx);
      await stop(notify: false, synchronized: false);

      disposed = true;
      _completePendingAsyncRequests();

      await super.dispose();

      Initializer(mpv).dispose(ctx);

      Future.delayed(const Duration(seconds: 5), () async {
        // Fushi patch (BUG-3507): hook continuations run on a helper isolate
        // ([_hookContinueOffThread]); never destroy the handle under one.
        await Future.wait(_offThreadNativeCalls.toList());
        // Fushi patch (BUG-4941): `mpv_terminate_destroy` waits for the core
        // thread to stop (`mp_dispatch_lock` + `mp_thread_join` in
        // `player/client.c`). A core stuck in a demuxer/stream open blocks the
        // caller; on Android the UI isolate shares the platform main thread,
        // so calling it here produced ANRs. Run it on a helper isolate.
        await compute(
          _terminateDestroy,
          _TerminateDestroyData(ctx.address, NativeLibrary.path),
        );
      });
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Opens a [Media] or [Playlist] into the [Player].
  /// Passing [play] as `true` starts the playback immediately.
  ///
  /// ```dart
  /// await player.open(Media('asset:///assets/videos/sample.mp4'));
  /// await player.open(Media('file:///C:/Users/Hitesh/Music/Sample.mp3'));
  /// await player.open(
  ///   Playlist(
  ///     [
  ///       Media('file:///C:/Users/Hitesh/Music/Sample.mp3'),
  ///       Media('file:///C:/Users/Hitesh/Video/Sample.mkv'),
  ///       Media('https://www.example.com/sample.mp4'),
  ///       Media('rtsp://www.example.com/live'),
  ///     ],
  ///   ),
  /// );
  /// ```
  ///
  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      final int index;
      final List<Media> playlist = <Media>[];
      if (playable is Media) {
        index = 0;
        playlist.add(playable);
      } else if (playable is Playlist) {
        index = playable.index;
        playlist.addAll(playable.medias);
      } else {
        index = -1;
      }

      // Keep these [Media] objects in memory.
      current = playlist;

      // External List<Media>:
      // ---------------------------------------------
      state = state.copyWith(playlist: Playlist(playlist, index: index));
      if (!playlistController.isClosed) {
        playlistController.add(Playlist(playlist, index: index));
      }
      // ---------------------------------------------

      // Restore original state & reset public [PlayerState] & [PlayerStream] values e.g. width=null, height=null, subtitle=['', ''] etc.
      await stop(
        open: true,
        synchronized: false,
      );

      // Enter paused state.
      await _setPropertyFlag('pause', true);

      if (nativeOpenUsesDirectLoad(playable)) {
        // The fd:// scheme is used to reference content:// URIs on Android.
        // The loadlist command does not support this by default, yielding "Refusing to load potentially unsafe URL from a playlist."
        // An explicitly opened single bd:// or bluray:// Media has the same
        // origin restriction. Keep that application request as loadfile; disc
        // Playlists still go through mpv's safe loadlist path. See the policy.
        // So, we fallback to loading each file individually.
        for (int i = 0; i < playlist.length; i++) {
          await _command(
            [
              'loadfile',
              _sanitizeUri(playlist[i].uri),
              'append',
            ],
          );
        }
      } else {
        final file = await TempFile.create();
        final buffer = StringBuffer();
        for (final media in playlist) {
          buffer.writeln(_sanitizeUri(media.uri));
        }
        final list = buffer.toString();

        await file.write_(list);

        await _command(
          [
            'loadlist',
            file.path,
            'append',
          ],
        );

        Future.delayed(const Duration(seconds: 5), () {
          file.delete_();
        });
      }

      // If [play] is `true`, then exit paused state.
      if (play) {
        isPlayingStateChangeAllowed = true;
        await _setPropertyFlag('pause', false);
        state = state.copyWith(playing: true);
        if (!playingController.isClosed) {
          playingController.add(true);
        }
      }

      // Jump to the specified [index] (in both cases either [play] is `true` or `false`).
      await _setPropertyInt64('playlist-pos', index);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Stops the [Player].
  /// Unloads the current [Media] or [Playlist] from the [Player]. This method is similar to [dispose] but does not release the resources & [Player] is still usable.
  @override
  Future<void> stop({
    bool open = false,
    bool notify = true,
    bool synchronized = true,
  }) async {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      isShuffleEnabled = false;
      isPlayingStateChangeAllowed = false;
      isBufferingStateChangeAllowed = false;

      final commands = [
        ['stop'],
        ['playlist-clear'],
        ['playlist-play-index', 'none'],
      ];
      for (final command in commands) {
        await _command(command);
      }

      // Reset the remaining attributes.
      state = PlayerState().copyWith(
        volume: state.volume,
        rate: state.rate,
        pitch: state.pitch,
        playlistMode: state.playlistMode,
        shuffle: isShuffleEnabled,
        audioDevice: state.audioDevice,
        audioDevices: state.audioDevices,
      );
      if (notify) {
        if (!open) {
          // Do not emit PlayerStream.playlist if invoked from [open].
          if (!playlistController.isClosed) {
            playlistController.add(Playlist([]));
          }
        }
        if (!playingController.isClosed) {
          playingController.add(false);
        }
        if (!completedController.isClosed) {
          completedController.add(false);
        }
        if (!positionController.isClosed) {
          positionController.add(Duration.zero);
        }
        if (!durationController.isClosed) {
          durationController.add(Duration.zero);
        }
        // if (!volumeController.isClosed) {
        //   volumeController.add(0.0);
        // }
        // if (!rateController.isClosed) {
        //   rateController.add(0.0);
        // }
        // if (!pitchController.isClosed) {
        //   pitchController.add(0.0);
        // }
        if (!bufferingController.isClosed) {
          bufferingController.add(false);
        }
        if (!bufferController.isClosed) {
          bufferController.add(Duration.zero);
        }
        // if (!playlistModeController.isClosed) {
        //   playlistModeController.add(PlaylistMode.none);
        // }
        if (!shuffleController.isClosed) {
          shuffleController.add(isShuffleEnabled);
        }
        // if (!audioParamsController.isClosed) {
        //   audioParamsController.add(const AudioParams());
        // }
        if (!videoParamsController.isClosed) {
          videoParamsController.add(const VideoParams());
        }
        // if (!audioBitrateController.isClosed) {
        //   audioBitrateController.add(null);
        // }
        // if (!audioDeviceController.isClosed) {
        //   audioDeviceController.add(AudioDevice.auto());
        // }
        // if (!audioDevicesController.isClosed) {
        //   audioDevicesController.add([AudioDevice.auto()]);
        // }
        if (!trackController.isClosed) {
          trackController.add(Track());
        }
        if (!tracksController.isClosed) {
          tracksController.add(Tracks());
        }
        if (!widthController.isClosed) {
          widthController.add(null);
        }
        if (!heightController.isClosed) {
          heightController.add(null);
        }
        if (!subtitleController.isClosed) {
          subtitleController.add(['', '']);
        }
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Starts playing the [Player].
  @override
  Future<void> play({bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      state = state.copyWith(playing: true);
      if (!playingController.isClosed) {
        playingController.add(true);
      }

      isPlayingStateChangeAllowed = true;

      // This condition is specifically for the case when the internal playlist is ended (with [PlaylistLoopMode.none]), and we want to play the playlist again if play/pause is pressed.
      if (state.completed) {
        await seek(Duration.zero, synchronized: false);
        await _setPropertyInt64('playlist-pos', 0);
      }
      await _setPropertyFlag('pause', false);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Pauses the [Player].
  @override
  Future<void> pause({bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      state = state.copyWith(playing: false);
      if (!playingController.isClosed) {
        playingController.add(false);
      }

      isPlayingStateChangeAllowed = state.playing;
      isBufferingStateChangeAllowed = false;
      await _setPropertyFlag('pause', true);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Cycles between [play] & [pause] states of the [Player].
  @override
  Future<void> playOrPause({
    bool notify = true,
    bool synchronized = true,
  }) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      if (notify) {
        // Do not change the [state.playing] value if [playOrPause] was called from [play] or [pause]; where the [state.playing] value is already changed.
        state = state.copyWith(
          playing: !state.playing,
        );
        if (!playingController.isClosed) {
          playingController.add(state.playing);
        }
      }

      isPlayingStateChangeAllowed = state.playing;
      isBufferingStateChangeAllowed = false;

      // This condition is specifically for the case when the internal playlist is ended (with [PlaylistLoopMode.none]), and we want to play the playlist again if play/pause is pressed.
      if (state.completed) {
        await seek(Duration.zero, synchronized: false);
        await _setPropertyInt64('playlist-pos', 0);
      }
      await _command(['cycle', 'pause']);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Appends a [Media] to the [Player]'s playlist.
  @override
  Future<void> add(Media media, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      // External List<Media>:
      // ---------------------------------------------
      // Force a new List<T> object.
      current = [...current, media];
      final playlist = state.playlist.copyWith(medias: current);
      state = state.copyWith(playlist: playlist);
      if (!playlistController.isClosed) {
        playlistController.add(playlist);
      }
      // ---------------------------------------------

      await _command(['loadfile', _sanitizeUri(media.uri), 'append']);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Removes the [Media] at specified index from the [Player]'s playlist.
  @override
  Future<void> remove(int index, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      int currentIndex = state.playlist.index;

      // If we remove the last item in the playlist while playlist mode is none or single, then playback will stop.
      // In this situation, the playlist doesn't seem to be updated, so we manually update it.
      if (currentIndex == index &&
          current.length - 1 == index &&
          [
            PlaylistMode.none,
            PlaylistMode.single,
          ].contains(state.playlistMode)) {
        currentIndex = current.length - 2 < 0 ? 0 : current.length - 2;
        current = current.sublist(0, current.length - 1);
        state = state.copyWith(
          // Allow playOrPause /w state.completed code-path to play the playlist again.
          completed: true,
          playing: false,
          playlist: state.playlist.copyWith(
            medias: current,
            index: currentIndex,
          ),
        );
        if (!playingController.isClosed) {
          playingController.add(false);
        }
        if (!completedController.isClosed) {
          completedController.add(true);
        }
        if (!playlistController.isClosed) {
          playlistController.add(state.playlist);
        }
      }
      // If we remove the last item in the playlist while playlist mode is loop, jump to the index 0.
      else if (state.playlist.index == index &&
          current.length - 1 == index &&
          state.playlistMode == PlaylistMode.loop) {
        currentIndex = 0;
        current = current.sublist(0, current.length - 1);
        state = state.copyWith(
          // Allow playOrPause /w state.completed code-path to play the playlist again.
          completed: true,
          playlist: state.playlist.copyWith(
            medias: current,
            index: 0,
          ),
        );
        if (!completedController.isClosed) {
          completedController.add(true);
        }
        if (!playlistController.isClosed) {
          playlistController.add(state.playlist);
        }
      }

      // Default
      else {
        current = [...current]; // Force a new List<T> object.
        current.removeAt(index);

        // If the current index is greater than the removed index, then the current index should be reduced by 1.
        // If the current index is equal or less than the removed index, then the current index should not be changed.
        if (state.playlist.index > index) {
          currentIndex--;
        }

        state = state.copyWith(
          playlist: state.playlist.copyWith(
            medias: current,
            index: currentIndex,
          ),
        );
        if (!playlistController.isClosed) {
          playlistController.add(state.playlist);
        }
      }

      await _command(['playlist-remove', index.toString()]);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Jumps to next [Media] in the [Player]'s playlist.
  @override
  Future<void> next({bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      // Do nothing if currently present at the first or last index & playlist mode is [PlaylistMode.none] or [PlaylistMode.single].
      if ([
            PlaylistMode.none,
            PlaylistMode.single,
          ].contains(state.playlistMode) &&
          state.playlist.index == state.playlist.medias.length - 1) {
        return;
      }

      await play(synchronized: false);
      await _command(['playlist-next']);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Jumps to previous [Media] in the [Player]'s playlist.
  @override
  Future<void> previous({bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      // Do nothing if currently present at the first or last index & playlist mode is [PlaylistMode.none] or [PlaylistMode.single].
      if ([
            PlaylistMode.none,
            PlaylistMode.single,
          ].contains(state.playlistMode) &&
          state.playlist.index == 0) {
        return;
      }

      await play(synchronized: false);
      await _command(['playlist-prev']);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Jumps to specified [Media]'s index in the [Player]'s playlist.
  @override
  Future<void> jump(int index, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      await play(synchronized: false);
      await _setPropertyInt64('playlist-pos', index);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Moves the playlist [Media] at [from], so that it takes the place of the [Media] [to].
  @override
  Future<void> move(int from, int to, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      // External List<Media>:
      // ---------------------------------------------
      final map = SplayTreeMap<double, Media>.from(
        current.asMap().map((key, value) => MapEntry(key * 1.0, value)),
      );
      final item = map.remove(from * 1.0);
      if (item != null) {
        map[to - 0.5] = item;
      }
      final values = map.values.toList();
      current = values;
      final playlist = state.playlist.copyWith(medias: current);
      state = state.copyWith(playlist: playlist);
      if (!playlistController.isClosed) {
        playlistController.add(playlist);
      }

      // ---------------------------------------------

      await _command(['playlist-move', from.toString(), to.toString()]);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Seeks the currently playing [Media] in the [Player] by specified [Duration].
  @override
  Future<void> seek(Duration duration, {bool synchronized = true}) {
    // Fushi patch (seek lifecycle): the tag is claimed synchronously, before
    // the lock, so it stays with the call that followed [tagNextSeek].
    final seekTag = _nextSeekTag;
    _nextSeekTag = null;
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }

      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      await _command(
        [
          'seek',
          (duration.inMilliseconds / 1000).toStringAsFixed(4),
          'absolute'
        ],
        seekTag: seekTag,
      );

      // It is self explanatory that PlayerState.completed & PlayerStream.completed must enter the false state if seek is called. Typically after EOF.
      // https://github.com/media-kit/media-kit/issues/221
      state = state.copyWith(completed: false);
      if (!completedController.isClosed) {
        completedController.add(false);
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets playlist mode.
  @override
  Future<void> setPlaylistMode(PlaylistMode playlistMode,
      {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      switch (playlistMode) {
        case PlaylistMode.none:
          {
            await _setPropertyString('loop-file', 'no');
            await _setPropertyString('loop-playlist', 'no');
            break;
          }
        case PlaylistMode.single:
          {
            await _setPropertyString('loop-file', 'yes');
            await _setPropertyString('loop-playlist', 'no');
            break;
          }
        case PlaylistMode.loop:
          {
            await _setPropertyString('loop-file', 'no');
            await _setPropertyString('loop-playlist', 'yes');
            break;
          }
      }

      state = state.copyWith(playlistMode: playlistMode);
      if (!playlistModeController.isClosed) {
        playlistModeController.add(playlistMode);
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets the playback volume of the [Player]. Defaults to `100.0`.
  @override
  Future<void> setVolume(double volume, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      await _setPropertyDouble('volume', volume);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets the playback rate of the [Player]. Defaults to `1.0`.
  @override
  Future<void> setRate(double rate, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      if (rate <= 0.0) {
        throw ArgumentError.value(
          rate,
          'rate',
          'Must be greater than 0.0',
        );
      }

      if (configuration.pitch) {
        // Pitch shift control is enabled.

        state = state.copyWith(rate: rate);
        if (!rateController.isClosed) {
          rateController.add(state.rate);
        }
        // Apparently, using scaletempo:scale actually controls the playback rate as intended after setting audio-pitch-correction as FALSE.
        // speed on the other hand, changes the pitch when audio-pitch-correction is set to FALSE.
        // Since, it also alters the actual [speed], the scaletempo:scale is divided by the same value of [pitch] to compensate the speed change.
        await _setPropertyFlag('audio-pitch-correction', false);
        // Divide by [state.pitch] to compensate the speed change caused by pitch shift.
        await _setPropertyString('af',
            'scaletempo:scale=${(state.rate / state.pitch).toStringAsFixed(8)}');
      } else {
        // Pitch shift control is disabled.

        state = state.copyWith(rate: rate);
        if (!rateController.isClosed) {
          rateController.add(state.rate);
        }
        await _setPropertyDouble('speed', rate);
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets the relative pitch of the [Player]. Defaults to `1.0`.
  @override
  Future<void> setPitch(double pitch, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      if (configuration.pitch) {
        if (pitch <= 0.0) {
          throw ArgumentError.value(
            pitch,
            'pitch',
            'Must be greater than 0.0',
          );
        }

        // Pitch shift control is enabled.

        state = state.copyWith(pitch: pitch);
        if (!pitchController.isClosed) {
          pitchController.add(state.pitch);
        }
        // Apparently, using scaletempo:scale actually controls the playback rate as intended after setting audio-pitch-correction as FALSE.
        // speed on the other hand, changes the pitch when audio-pitch-correction is set to FALSE.
        // Since, it also alters the actual [speed], the scaletempo:scale is divided by the same value of [pitch] to compensate the speed change.
        await _setPropertyFlag('audio-pitch-correction', false);
        await _setPropertyDouble('speed', pitch);
        // Divide by [state.pitch] to compensate the speed change caused by pitch shift.
        await _setPropertyString('af',
            'scaletempo:scale=${(state.rate / state.pitch).toStringAsFixed(8)}');
      } else {
        // Pitch shift control is disabled.
        throw ArgumentError('[PlayerConfiguration.pitch] is false');
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Enables or disables shuffle for [Player]. Default is `false`.
  @override
  Future<void> setShuffle(bool shuffle, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      if (shuffle == isShuffleEnabled) {
        return;
      }

      isShuffleEnabled = shuffle;

      // The playlist-(un)shuffle command causes the playlist-playing-pos event to be fired (with still unchanged playlist).
      // This flag is used to prevent an incorrect update to the public state/stream values.
      isPlaylistStateChangeAllowed = false;

      await _command(
        [
          shuffle ? 'playlist-shuffle' : 'playlist-unshuffle',
        ],
      );

      final getPlaylistResult = await compute(
        _getPlaylist,
        _GetPlaylistData(
          ctx.address,
          NativeLibrary.path,
        ),
      );
      final index = getPlaylistResult.index;
      final medias = getPlaylistResult.playlist.map(Media.new).toList();
      final playlist = Playlist(medias, index: index);
      state = state.copyWith(playlist: playlist, shuffle: isShuffleEnabled);
      if (!playlistController.isClosed) {
        playlistController.add(playlist);
      }
      if (!shuffleController.isClosed) {
        shuffleController.add(isShuffleEnabled);
      }

      current = medias;

      isPlaylistStateChangeAllowed = true;
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets the current [AudioDevice] for audio output.
  ///
  /// * Currently selected [AudioDevice] can be accessed using [state.audioDevice] or [stream.audioDevice].
  /// * The list of currently available [AudioDevice]s can be obtained accessed using [state.audioDevices] or [stream.audioDevices].
  @override
  Future<void> setAudioDevice(AudioDevice audioDevice,
      {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      await _setPropertyString('audio-device', audioDevice.name);
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets the current [VideoTrack] for video output.
  ///
  /// * Currently selected [VideoTrack] can be accessed using [state.track.video] or [stream.track.video].
  /// * The list of currently available [VideoTrack]s can be obtained accessed using [state.tracks.video] or [stream.tracks.video].
  @override
  Future<void> setVideoTrack(VideoTrack track, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      await _setPropertyString('vid', track.id);
      state = state.copyWith(
        track: state.track.copyWith(
          video: track,
        ),
      );
      if (!trackController.isClosed) {
        trackController.add(state.track);
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets the current [AudioTrack] for audio output.
  ///
  /// * Currently selected [AudioTrack] can be accessed using [state.track.audio] or [stream.track.audio].
  /// * The list of currently available [AudioTrack]s can be obtained accessed using [state.tracks.audio] or [stream.tracks.audio].
  /// * External audio track can be loaded using [AudioTrack.uri] constructor.
  ///
  /// ```dart
  /// player.setAudioTrack(
  ///   AudioTrack.uri(
  ///     'https://www.iandevlin.com/html5test/webvtt/v/upc-tobymanley.mp4',
  ///     title: 'English',
  ///     language: 'en',
  ///   ),
  /// );
  /// ```
  ///
  @override
  Future<void> setAudioTrack(AudioTrack track, {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      if (track.uri) {
        await _command(
          [
            'audio-add',
            track.id,
            'select',
            track.title ?? 'external',
            track.language ?? 'auto',
          ],
        );
        state = state.copyWith(
          track: state.track.copyWith(
            audio: track,
          ),
        );
        if (!trackController.isClosed) {
          trackController.add(state.track);
        }
      } else {
        await _setPropertyString('aid', track.id);
        state = state.copyWith(
          track: state.track.copyWith(
            audio: track,
          ),
        );
        if (!trackController.isClosed) {
          trackController.add(state.track);
        }
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Sets the current [SubtitleTrack] for subtitle output.
  ///
  /// * Currently selected [SubtitleTrack] can be accessed using [state.track.subtitle] or [stream.track.subtitle].
  /// * The list of currently available [SubtitleTrack]s can be obtained accessed using [state.tracks.subtitle] or [stream.tracks.subtitle].
  /// * External subtitle track can be loaded using [SubtitleTrack.uri] or [SubtitleTrack.data] constructor.
  ///
  /// ```dart
  /// player.setSubtitleTrack(
  ///   SubtitleTrack.uri(
  ///     'https://www.iandevlin.com/html5test/webvtt/upc-video-subtitles-en.vtt',
  ///     title: 'English',
  ///     language: 'en',
  ///   ),
  /// );
  /// ```
  ///
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track,
      {bool synchronized = true}) {
    Future<void> function() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;

      // Reset existing Player.state.subtitle & Player.stream.subtitle.
      state = state.copyWith(
        subtitle: const PlayerState().subtitle,
      );
      if (!subtitleController.isClosed) {
        subtitleController.add(state.subtitle);
      }

      if (track.uri || track.data) {
        final String uri;
        if (track.uri) {
          uri = track.id;
        } else if (track.data) {
          // Save the subtitle data to a temporary [File].
          final temp = await TempFile.create();
          await temp.write_(track.id);
          // Delete the temporary [File] upon [dispose].
          release.add(temp.delete_);
          uri = temp.uri.toString();
        } else {
          return;
        }

        await _command(
          [
            'sub-add',
            uri,
            'select',
            track.title ?? 'external',
            track.language ?? 'auto',
          ],
        );
        state = state.copyWith(
          track: state.track.copyWith(
            subtitle: track,
          ),
        );
        if (!trackController.isClosed) {
          trackController.add(state.track);
        }
      } else {
        await _setPropertyString('sid', track.id);
        state = state.copyWith(
          track: state.track.copyWith(
            subtitle: track,
          ),
        );
        if (!trackController.isClosed) {
          trackController.add(state.track);
        }
      }
    }

    if (synchronized) {
      return lock.synchronized(function);
    } else {
      return function();
    }
  }

  /// Takes the snapshot of the current video frame & returns encoded image bytes as [Uint8List].
  ///
  /// The [format] parameter specifies the format of the image to be returned. Supported values are:
  /// * `image/jpeg`: Returns a JPEG encoded image.
  /// * `image/png`: Returns a PNG encoded image.
  /// * `null`: Returns BGRA pixel buffer.
  ///
  /// If [includeLibassSubtitles] is `true` *and* [PlayerConfiguration.libass] is `true`, then the
  /// screenshot will include the on-screen subtitles.
  ///
  /// Errors stay silent, as upstream: `null` when libmpv produced no frame.
  /// Callers that must know why use [screenshotWithResult].
  @override
  Future<Uint8List?> screenshot(
      {String? format = 'image/jpeg',
      bool synchronized = true,
      bool includeLibassSubtitles = false,
      // Fushi patch: required with `image/x-fushi-bgra`, see [_ScreenshotData].
      Uint8List? Function(int width, int height, int stride, Uint8List bgra)?
          fushiRawTransform}) async {
    final result = await screenshotWithResult(
      format: format,
      synchronized: synchronized,
      includeLibassSubtitles: includeLibassSubtitles,
      fushiRawTransform: fushiRawTransform,
    );
    return result.bytes;
  }

  /// Fushi patch: [screenshot] that also returns libmpv's result code for
  /// `screenshot-raw` ([NativeScreenshotResult.error]). Upstream drops the
  /// code, so "libmpv refused" (no video output configured, a hardware frame
  /// it could not download, ...) and "no frame" were the same silent `null`.
  /// Same parameters, locking and dispose contract as [screenshot].
  Future<NativeScreenshotResult> screenshotWithResult(
      {String? format = 'image/jpeg',
      bool synchronized = true,
      bool includeLibassSubtitles = false,
      Uint8List? Function(int width, int height, int stride, Uint8List bgra)?
          fushiRawTransform}) async {
    if (![
      'image/jpeg',
      'image/png',
      // Fushi patch: hand the raw BGRA pixels to [fushiRawTransform] on the
      // capture isolate and return its bytes — callers that sample frames
      // continuously (smart subtitle mask) cannot afford the pure-Dart
      // PNG/JPEG encode, nor shipping whole frames between isolates when they
      // only need a crop.
      'image/x-fushi-bgra',
      null,
    ].contains(format)) {
      throw ArgumentError.value(
        format,
        'format',
        'Supported values are: image/jpeg, image/png, image/x-fushi-bgra, null',
      );
    }
    if (format == 'image/x-fushi-bgra' && fushiRawTransform == null) {
      throw ArgumentError.notNull('fushiRawTransform');
    }
    // Fushi patch (#3722 video-4): only the raw capture (`screenshot-raw`, the
    // part that touches the handle and decides which frame is taken) runs under
    // [lock]. Encoding to JPEG / PNG is pure Dart, takes hundreds of ms for a
    // 1080p frame and needs no player state, so it runs after the lock is
    // released: a `play()` queued right behind a screenshot (mining a card,
    // then resuming) waits for the capture only, not for the encode. The frame
    // is still the one current when the request reached the lock.
    //
    // `image/x-fushi-bgra` is the exception: its transform reads a view of the
    // mpv node, so it has to run inside the capture call, before the node is
    // freed — and therefore inside the locked section when [synchronized] is
    // true. It never touches the handle and only copies the part of the frame
    // it needs (a small crop), so it adds little to the locked section.
    Future<_CapturedScreenshot?> capture() async {
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }

      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
      // Fushi patch: an unsynchronized screenshot may race [dispose].
      if (disposed) {
        throw AssertionError('[Player] has been disposed');
      }

      final call = compute(
        _screenshotRaw,
        _ScreenshotData(
          ctx.address,
          NativeLibrary.path,
          includeLibassSubtitles,
          format == 'image/x-fushi-bgra' ? fushiRawTransform : null,
        ),
      );
      // Fushi patch: the capture runs on a helper isolate against the raw
      // handle, so [dispose] must wait for it before `mpv_terminate_destroy` —
      // same contract as the hook continuations. The registered future never
      // errors: a failed capture must not keep the handle from being destroyed.
      final Future<void> tracked = call.then<void>((_) {}, onError: (_) {});
      _offThreadNativeCalls.add(tracked);
      try {
        return await call;
      } finally {
        _offThreadNativeCalls.remove(tracked);
      }
    }

    final captured =
        synchronized ? await lock.synchronized(capture) : await capture();
    switch (captured) {
      case null:
        return const NativeScreenshotResult(null, 0);
      case _FailedScreenshot(:final error):
        return NativeScreenshotResult(
          null,
          error,
          errorMessage: mpv.mpv_error_string(error).cast<Utf8>().toDartString(),
        );
      // Fushi patch (`image/x-fushi-bgra`): the transform already ran on the
      // capture isolate; its bytes come back as the isolate's result as is.
      case _TransformedScreenshot(:final bytes):
        return NativeScreenshotResult(bytes, 0);
      case _RawScreenshot():
        break;
    }
    final raw = captured;
    if (format == null) {
      return NativeScreenshotResult(raw.bytes.materialize().asUint8List(), 0);
    }
    // The encode never touches the handle, so [dispose] need not wait for it.
    return NativeScreenshotResult(
      await compute(_encodeScreenshot, _ScreenshotEncodeData(raw, format)),
      0,
    );
  }

  /// Internal platform specific identifier for this [Player] instance.
  ///
  /// Since, [int] is a primitive type, it can be used to pass this [Player] instance to native code without directly depending upon this library.
  ///
  @override
  Future<int> get handle async {
    await waitForPlayerInitialization;
    return ctx.address;
  }

  /// Sets property for the internal libmpv instance of this [Player].
  /// Please use this method only if you know what you are doing, existing methods in [Player] implementation are suited for the most use cases.
  ///
  /// See:
  /// * https://mpv.io/manual/master/#options
  /// * https://mpv.io/manual/master/#properties
  ///
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    // Errors stay silent, as with upstream's synchronous call; callers that
    // must know whether libmpv accepted the write use [setPropertyWithResult].
    await setPropertyWithResult(
      property,
      value,
      waitForInitialization: waitForInitialization,
    );
  }

  /// Fushi patch (#3722 video-36m): [setProperty] that returns libmpv's result
  /// code (`>= 0` accepted, negative `mpv_error` rejected: unknown property,
  /// bad value, not settable at runtime ...). Upstream's write drops the code,
  /// so a rejected write left no trace at all.
  ///
  /// Throws once disposed, like [setProperty]. If the player gets disposed
  /// while waiting for initialization the result is `MPV_ERROR_UNINITIALIZED`;
  /// a write still pending when [dispose] runs resolves to `0` (see
  /// [_completePendingAsyncRequests]).
  Future<int> setPropertyWithResult(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) {
      throw AssertionError('[Player] has been disposed');
    }

    if (waitForInitialization) {
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
    }
    // Fushi patch (BUG-3507): [dispose] may have run during the awaits above and
    // already completed every pending request; a request queued now could wait
    // forever for a reply that never reaches Dart.
    if (disposed) {
      return generated.mpv_error.MPV_ERROR_UNINITIALIZED;
    }

    final name = property.toNativeUtf8();
    final data = value.toNativeUtf8();
    if (!configuration.async) {
      final result = mpv.mpv_set_property_string(
        ctx,
        name.cast(),
        data.cast(),
      );
      calloc.free(name);
      calloc.free(data);
      return result;
    }
    // Fushi patch (BUG-3507): `mpv_set_property_string` waits for the mpv core
    // lock on the calling (UI) thread, see [getPropertyAsync]. Queue the write
    // instead. libmpv's contract does not order async calls against each other
    // (client.h: "Asynchronous calls may be reordered"), so a caller that needs
    // ordering must await this before its next request. libmpv copies
    // the name and the value, so both are freed right away. The reply's error
    // is the result.
    final ptr = calloc<Pointer<Utf8>>(1)..value = data;
    final requestNumber = _asyncRequestNumber++;
    final completer = _setPropertyRequests[requestNumber] = Completer<int>();
    final immediate = mpv.mpv_set_property_async(
      ctx,
      requestNumber,
      name.cast(),
      generated.mpv_format.MPV_FORMAT_STRING,
      ptr.cast(),
    );
    calloc.free(ptr);
    calloc.free(name);
    calloc.free(data);
    if (immediate < 0) {
      _setPropertyRequests.remove(requestNumber);
      return immediate;
    }
    return completer.future;
  }

  /// Retrieves the value of a property from the internal libmpv instance of this [Player].
  /// Please use this method only if you know what you are doing, existing methods in [Player] implementation are suited for the most use cases.
  ///
  /// See:
  /// * https://mpv.io/manual/master/#options
  /// * https://mpv.io/manual/master/#properties
  ///
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) {
      throw AssertionError('[Player] has been disposed');
    }

    if (waitForInitialization) {
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
    }

    final name = property.toNativeUtf8();
    final value = mpv.mpv_get_property_string(ctx, name.cast());
    if (value != nullptr) {
      final result = value.cast<Utf8>().toDartString();
      calloc.free(name);
      mpv.mpv_free(value.cast());

      return result;
    }

    return "";
  }

  /// Fushi patch (BUG-3507): same contract as [getProperty] (`''` when the
  /// property is unavailable, throws once disposed), but never blocks the
  /// calling thread.
  ///
  /// [getProperty] is a synchronous `mpv_get_property_string`, which waits for
  /// the mpv core lock on the caller's thread — the Flutter UI thread. While the
  /// core is busy each read stalls the event loop; a batch of reads froze the
  /// video for 0.4–0.6 s at a time because new texture frames could not be
  /// composited (audio, on mpv's own thread, kept playing).
  ///
  /// This queues `mpv_get_property_async` (`MPV_FORMAT_STRING`) instead; the
  /// value arrives with `MPV_EVENT_GET_PROPERTY_REPLY` on the event loop. Pending
  /// requests complete with `''` on [dispose].
  Future<String> getPropertyAsync(
    String property, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) {
      throw AssertionError('[Player] has been disposed');
    }

    if (waitForInitialization) {
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
    }
    if (disposed) {
      return '';
    }

    return (await _queuePropertyRead(property)) ?? '';
  }

  /// Queues `mpv_get_property_async` (`MPV_FORMAT_STRING`) and resolves with the
  /// value, or `null` when the property is unavailable, the request is rejected
  /// or the player is disposed. Callers check [disposed] first.
  Future<String?> _queuePropertyRead(String property) {
    final requestNumber = _asyncRequestNumber++;
    final completer =
        _getPropertyRequests[requestNumber] = Completer<String?>();
    final name = property.toNativeUtf8();
    // libmpv copies the name into the request; it can be freed right away.
    final immediate = mpv.mpv_get_property_async(
      ctx,
      requestNumber,
      name.cast(),
      generated.mpv_format.MPV_FORMAT_STRING,
    );
    calloc.free(name);
    if (immediate < 0) {
      _getPropertyRequests.remove(requestNumber);
      return Future<String?>.value(null);
    }
    return completer.future;
  }

  /// Fushi patch (BUG-3507): runs an mpv command without blocking the calling
  /// thread and returns libmpv's result code (`>= 0` success). Unlike the
  /// internal `_command`, a negative result is returned, not logged, so callers
  /// that must tell a rejected command from a successful one can (Blu-ray menu
  /// navigation). `mpv_command` would wait for the core lock on the UI thread.
  /// Resolves to `MPV_ERROR_UNINITIALIZED` when the player is (or gets) disposed.
  Future<int> commandWithResult(List<String> args) async {
    if (disposed) {
      return generated.mpv_error.MPV_ERROR_UNINITIALIZED;
    }
    final pointers = args.map<Pointer<Utf8>>((e) => e.toNativeUtf8()).toList();
    final arr = calloc<Pointer<Utf8>>(args.length + 1);
    for (int i = 0; i < args.length; i++) {
      arr[i] = pointers[i];
    }
    final requestNumber = _asyncRequestNumber++;
    final completer =
        _commandResultRequests[requestNumber] = Completer<int>();
    // libmpv copies the arguments into the request before returning.
    final immediate = mpv.mpv_command_async(ctx, requestNumber, arr.cast());
    calloc.free(arr);
    pointers.forEach(calloc.free);
    if (immediate < 0) {
      _commandResultRequests.remove(requestNumber);
      return immediate;
    }
    return completer.future;
  }

  /// Completes every pending async request once the player is disposed: reads
  /// with `''`, writes and commands with success. Without this a caller awaiting
  /// a reply that libmpv will never send (the handle is torn down) hangs forever.
  void _completePendingAsyncRequests() {
    final gets = _getPropertyRequests.values.toList();
    final others = <Completer<int>>[
      ..._setPropertyRequests.values,
      ..._commandRequests.values,
    ];
    final results = _commandResultRequests.values.toList();
    _getPropertyRequests.clear();
    _setPropertyRequests.clear();
    _commandRequests.clear();
    _commandResultRequests.clear();
    // Fushi patch (seek lifecycle): no reply or restart will come any more.
    _seekSerialByRequest.clear();
    _seekPipeline.disposed().forEach(_emitSeekEvent);
    _seekEventController.close();
    for (final completer in gets) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    }
    for (final completer in others) {
      if (!completer.isCompleted) {
        completer.complete(0);
      }
    }
    for (final completer in results) {
      if (!completer.isCompleted) {
        completer.complete(generated.mpv_error.MPV_ERROR_UNINITIALIZED);
      }
    }
  }

  /// Observes property for the internal libmpv instance of this [Player].
  /// Please use this method only if you know what you are doing, existing methods in [Player] implementation are suited for the most use cases.
  ///
  /// See:
  /// * https://mpv.io/manual/master/#options
  /// * https://mpv.io/manual/master/#properties
  ///
  Future<void> observeProperty(
    String property,
    Future<void> Function(String) listener, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) {
      throw AssertionError('[Player] has been disposed');
    }

    if (waitForInitialization) {
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
    }

    if (observed.containsKey(property)) {
      throw ArgumentError.value(
        property,
        'property',
        'Already observed',
      );
    }
    final reply = property.hashCode;
    observed[property] = listener;
    final name = property.toNativeUtf8();
    mpv.mpv_observe_property(
      ctx,
      reply,
      name.cast(),
      generated.mpv_format.MPV_FORMAT_NONE,
    );
    calloc.free(name);
  }

  /// Fushi patch (BUG-3315): observes [property] with `MPV_FORMAT_STRING`, so libmpv
  /// compares values in its core and only emits an event when the formatted value
  /// actually changes; the new value travels with the event.
  ///
  /// [observeProperty] uses `MPV_FORMAT_NONE`, which mpv reports as changed on every
  /// notification (`player/client.c`: `prop->format == 0` → `changed = true`). For
  /// properties notified on `MPV_EVENT_TICK` (`sub-start`, `sub-end`, `time-pos`, …)
  /// that is one event per video frame, each answered by a synchronous
  /// `mpv_get_property_string` (core lock) on the event isolate before the listener
  /// can even de-duplicate.
  ///
  /// Shares the listener table with [observeProperty]; [unobserveProperty] removes
  /// either kind.
  ///
  /// Fushi patch (BUG-6223): listeners of both kinds run one at a time in event
  /// order, off the event loop, so a listener may await [getPropertyAsync],
  /// [setProperty] or [command]; a slow listener only delays later listener
  /// calls of this player.
  Future<void> observePropertyChanges(
    String property,
    Future<void> Function(String) listener, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) {
      throw AssertionError('[Player] has been disposed');
    }

    if (waitForInitialization) {
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
    }

    if (observed.containsKey(property)) {
      throw ArgumentError.value(
        property,
        'property',
        'Already observed',
      );
    }
    final reply = property.hashCode;
    observed[property] = listener;
    _valueObserved.add(property);
    final name = property.toNativeUtf8();
    mpv.mpv_observe_property(
      ctx,
      reply,
      name.cast(),
      generated.mpv_format.MPV_FORMAT_STRING,
    );
    calloc.free(name);
  }

  /// Unobserves property for the internal libmpv instance of this [Player].
  /// Please use this method only if you know what you are doing, existing methods in [Player] implementation are suited for the most use cases.
  ///
  /// See:
  /// * https://mpv.io/manual/master/#options
  /// * https://mpv.io/manual/master/#properties
  ///
  Future<void> unobserveProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) {
      throw AssertionError('[Player] has been disposed');
    }

    if (waitForInitialization) {
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
    }

    if (!observed.containsKey(property)) {
      throw ArgumentError.value(
        property,
        'property',
        'Not observed',
      );
    }
    final reply = property.hashCode;
    observed.remove(property);
    _valueObserved.remove(property);
    mpv.mpv_unobserve_property(ctx, reply);
  }

  /// Invokes command for the internal libmpv instance of this [Player].
  /// Please use this method only if you know what you are doing, existing methods in [Player] implementation are suited for the most use cases.
  ///
  /// See:
  /// * https://mpv.io/manual/master/#list-of-input-commands
  ///
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    if (disposed) {
      throw AssertionError('[Player] has been disposed');
    }

    if (waitForInitialization) {
      await waitForPlayerInitialization;
      await waitForVideoControllerInitializationIfAttached;
    }

    await _command(command);
  }

  Future<void> _handler(Pointer<generated.mpv_event> event) async {
    if (event.ref.event_id ==
        generated.mpv_event_id.MPV_EVENT_PROPERTY_CHANGE) {
      final prop = event.ref.data.cast<generated.mpv_event_property>();
      if (prop.ref.name.cast<Utf8>().toDartString() == 'idle-active' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_FLAG) {
        // Fushi patch (BUG-6223): the only await on the event loop. [future]
        // is [_create]: by the time `idle-active` can be observed it has
        // received every reply it waits for, and what remains (registering the
        // hooks on a helper isolate, [NativeReferenceHolder]) never waits for
        // this loop or for user code. Holding the loop here keeps the events
        // that follow from being dropped as "before initialization".
        await future;
        // The [Player] has entered the idle state; initialization is complete.
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
      // Following properties are unrelated to the playback lifecycle. Thus, these can be accessed before initialization is complete.
      // e.g. audio-device & audio-device-list seem to be emitted before idle-active.
      if (prop.ref.name.cast<Utf8>().toDartString() == 'audio-device' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_NODE) {
        final value = prop.ref.data.cast<generated.mpv_node>();
        if (value.ref.format == generated.mpv_format.MPV_FORMAT_STRING) {
          final name = value.ref.u.string.cast<Utf8>().toDartString();
          final audioDevice = AudioDevice(name, '');
          state = state.copyWith(audioDevice: audioDevice);
          if (!audioDeviceController.isClosed) {
            audioDeviceController.add(audioDevice);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'audio-device-list' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_NODE) {
        final value = prop.ref.data.cast<generated.mpv_node>();
        final audioDevices = <AudioDevice>[];
        if (value.ref.format == generated.mpv_format.MPV_FORMAT_NODE_ARRAY) {
          final list = value.ref.u.list.ref;
          for (int i = 0; i < list.num; i++) {
            if (list.values[i].format ==
                generated.mpv_format.MPV_FORMAT_NODE_MAP) {
              String name = '', description = '';
              final device = list.values[i].u.list.ref;
              for (int j = 0; j < device.num; j++) {
                if (device.values[j].format ==
                    generated.mpv_format.MPV_FORMAT_STRING) {
                  final property = device.keys[j].cast<Utf8>().toDartString();
                  final value =
                      device.values[j].u.string.cast<Utf8>().toDartString();
                  switch (property) {
                    case 'name':
                      name = value;
                      break;
                    case 'description':
                      description = value;
                      break;
                  }
                }
              }
              audioDevices.add(AudioDevice(name, description));
            }
          }
          state = state.copyWith(audioDevices: audioDevices);
          if (!audioDevicesController.isClosed) {
            audioDevicesController.add(audioDevices);
          }
        }
      }
    }
    if (event.ref.event_id ==
        generated.mpv_event_id.MPV_EVENT_SET_PROPERTY_REPLY) {
      final completer = _setPropertyRequests.remove(event.ref.reply_userdata);
      if (completer == null) {
        // After [dispose] the pending table is already drained; a late reply is
        // expected, not a protocol error.
        if (!disposed) {
          print(
              'Warning: Received MPV_EVENT_SET_PROPERTY_REPLY with unregistered ID ${event.ref.reply_userdata}');
        }
      } else {
        completer.complete(event.ref.error);
      }
    }
    if (event.ref.event_id ==
        generated.mpv_event_id.MPV_EVENT_GET_PROPERTY_REPLY) {
      // Fushi patch (BUG-3507): reply to [getPropertyAsync]. The event (and the
      // string it points to) stays valid until the event loop fetches the next
      // one, which happens only after this handler returns. A missing ID means
      // the request was already completed by [dispose].
      final completer = _getPropertyRequests.remove(event.ref.reply_userdata);
      if (completer != null && !completer.isCompleted) {
        String? value;
        final prop = event.ref.data.cast<generated.mpv_event_property>();
        if (event.ref.error >= 0 &&
            prop != nullptr &&
            prop.ref.format == generated.mpv_format.MPV_FORMAT_STRING) {
          final data = prop.ref.data.cast<Pointer<Utf8>>();
          if (data != nullptr && data.value != nullptr) {
            value = data.value.toDartString();
          }
        }
        completer.complete(value);
      }
    }
    if (event.ref.event_id == generated.mpv_event_id.MPV_EVENT_COMMAND_REPLY) {
      // Fushi patch (seek lifecycle): the reply to an absolute seek.
      final seekSerial = _seekSerialByRequest.remove(event.ref.reply_userdata);
      if (seekSerial != null) {
        _emitSeekEvent(_seekPipeline.replied(seekSerial, event.ref.error));
      }
      // Fushi patch (BUG-3507): [commandWithResult] shares the request counter,
      // so its IDs never collide with `_command`'s.
      final resultCompleter =
          _commandResultRequests.remove(event.ref.reply_userdata);
      if (resultCompleter != null && !resultCompleter.isCompleted) {
        resultCompleter.complete(event.ref.error);
      }
      final completer = resultCompleter != null
          ? null
          : _commandRequests.remove(event.ref.reply_userdata);
      if (completer == null) {
        if (resultCompleter != null) {
          return;
        }
        if (!disposed) {
          print(
              'Warning: Received MPV_EVENT_COMMAND_REPLY with unregistered ID ${event.ref.reply_userdata}');
        }
      } else {
        completer.complete(event.ref.error);
      }
    }

    if (!completer.isCompleted) {
      // Ignore the events which are fired before the initialization.
      return;
    }

    _logError(
      event.ref.error,
      'event:${event.ref.event_id} ${event.ref.data.cast<Uint8>()}',
    );

    // Fushi patch (seek lifecycle): see [seekEvents].
    if (event.ref.event_id == generated.mpv_event_id.MPV_EVENT_SEEK) {
      _seekPipeline.seekStarted();
    }
    if (event.ref.event_id ==
        generated.mpv_event_id.MPV_EVENT_PLAYBACK_RESTART) {
      _onPlaybackRestart();
    }
    if (event.ref.event_id == generated.mpv_event_id.MPV_EVENT_START_FILE ||
        event.ref.event_id == generated.mpv_event_id.MPV_EVENT_END_FILE) {
      _seekPipeline.fileChanged().forEach(_emitSeekEvent);
    }

    if (event.ref.event_id == generated.mpv_event_id.MPV_EVENT_START_FILE) {
      if (isPlayingStateChangeAllowed) {
        state = state.copyWith(
          playing: true,
          completed: false,
        );
        if (!playingController.isClosed) {
          playingController.add(true);
        }
        if (!completedController.isClosed) {
          completedController.add(false);
        }
      }
      state = state.copyWith(buffering: true);
      if (!bufferingController.isClosed) {
        bufferingController.add(true);
      }
    }
    // NOTE: Now, --keep-open=yes is used. Thus, eof-reached property is used instead of this.
    // if (event.ref.event_id == generated.mpv_event_id.MPV_EVENT_END_FILE) {
    //   // Check for mpv_end_file_reason.MPV_END_FILE_REASON_EOF before modifying state.completed.
    //   if (event.ref.data.cast<generated.mpv_event_end_file>().ref.reason == generated.mpv_end_file_reason.MPV_END_FILE_REASON_EOF) {
    //     if (isPlayingStateChangeAllowed) {
    //       state = state.copyWith(
    //         playing: false,
    //         completed: true,
    //       );
    //       if (!playingController.isClosed) {
    //         playingController.add(false);
    //       }
    //       if (!completedController.isClosed) {
    //         completedController.add(true);
    //       }
    //     }
    //   }
    // }
    if (event.ref.event_id ==
        generated.mpv_event_id.MPV_EVENT_PROPERTY_CHANGE) {
      final prop = event.ref.data.cast<generated.mpv_event_property>();
      if (prop.ref.name.cast<Utf8>().toDartString() == 'pause' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_FLAG) {
        final playing = prop.ref.data.cast<Int8>().value == 0;
        _corePaused = !playing;
        if (isPlayingStateChangeAllowed) {
          state = state.copyWith(playing: playing);
          if (!playingController.isClosed) {
            playingController.add(playing);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'core-idle' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_FLAG) {
        // Check for [isBufferingStateChangeAllowed] because `pause` causes `core-idle` to be fired.
        final buffering = prop.ref.data.cast<Int8>().value == 1;
        if (buffering) {
          if (isBufferingStateChangeAllowed) {
            state = state.copyWith(buffering: true);
            if (!bufferingController.isClosed) {
              bufferingController.add(true);
            }
          }
        } else {
          state = state.copyWith(buffering: false);
          if (!bufferingController.isClosed) {
            bufferingController.add(false);
          }
        }
        isBufferingStateChangeAllowed = true;
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'paused-for-cache' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_FLAG) {
        final buffering = prop.ref.data.cast<Int8>().value == 1;
        state = state.copyWith(buffering: buffering);
        if (!bufferingController.isClosed) {
          bufferingController.add(buffering);
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'demuxer-cache-time' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_DOUBLE) {
        final buffer = Duration(
          microseconds: prop.ref.data.cast<Double>().value * 1e6 ~/ 1,
        );
        state = state.copyWith(buffer: buffer);
        if (!bufferController.isClosed) {
          bufferController.add(buffer);
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() ==
              'cache-buffering-state' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_DOUBLE) {
        final bufferingPercentage = prop.ref.data.cast<Double>().value;

        state = state.copyWith(bufferingPercentage: bufferingPercentage);
        if (!bufferingPercentageController.isClosed) {
          bufferingPercentageController.add(bufferingPercentage);
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'time-pos' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_DOUBLE) {
        final position = Duration(
          microseconds: prop.ref.data.cast<Double>().value * 1e6 ~/ 1,
        );
        state = state.copyWith(position: position);
        if (!positionController.isClosed) {
          positionController.add(position);
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'duration' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_DOUBLE) {
        final duration = Duration(
          microseconds: prop.ref.data.cast<Double>().value * 1e6 ~/ 1,
        );
        state = state.copyWith(duration: duration);
        if (!durationController.isClosed) {
          durationController.add(duration);
        }
        if (state.playlist.index >= 0 &&
            state.playlist.index < state.playlist.medias.length) {
          final uri = state.playlist.medias[state.playlist.index].uri;
          if (FallbackBitrateHandler.supported(uri)) {
            // Fushi patch (BUG-6223): file I/O, never awaited on the loop.
            _resolveFallbackBitrate(uri, duration);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'playlist-playing-pos' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_INT64 &&
          prop.ref.data != nullptr &&
          isPlaylistStateChangeAllowed) {
        final index = prop.ref.data.cast<Int64>().value;
        final medias = current;

        if (index >= 0) {
          final playlist = Playlist(medias, index: index);
          state = state.copyWith(playlist: playlist);
          if (!playlistController.isClosed) {
            playlistController.add(playlist);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'volume' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_DOUBLE) {
        final volume = prop.ref.data.cast<Double>().value;
        state = state.copyWith(volume: volume);
        if (!volumeController.isClosed) {
          volumeController.add(volume);
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'audio-params' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_NODE) {
        final data = prop.ref.data.cast<generated.mpv_node>();
        final list = data.ref.u.list.ref;
        final params = <String, dynamic>{};
        for (int i = 0; i < list.num; i++) {
          final key = list.keys[i].cast<Utf8>().toDartString();

          switch (key) {
            case 'format':
              {
                params[key] =
                    list.values[i].u.string.cast<Utf8>().toDartString();
                break;
              }
            case 'samplerate':
              {
                params[key] = list.values[i].u.int64;
                break;
              }
            case 'channels':
              {
                params[key] =
                    list.values[i].u.string.cast<Utf8>().toDartString();
                break;
              }
            case 'channel-count':
              {
                params[key] = list.values[i].u.int64;
                break;
              }
            case 'hr-channels':
              {
                params[key] =
                    list.values[i].u.string.cast<Utf8>().toDartString();
                break;
              }
            default:
              {
                break;
              }
          }
        }
        state = state.copyWith(
          audioParams: AudioParams(
            format: params['format'],
            sampleRate: params['samplerate'],
            channels: params['channels'],
            channelCount: params['channel-count'],
            hrChannels: params['hr-channels'],
          ),
        );
        if (!audioParamsController.isClosed) {
          audioParamsController.add(state.audioParams);
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'audio-bitrate' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_DOUBLE) {
        if (state.playlist.index < state.playlist.medias.length &&
            state.playlist.index >= 0) {
          final data = prop.ref.data.cast<Double>().value;
          final uri = state.playlist.medias[state.playlist.index].uri;
          if (!FallbackBitrateHandler.supported(uri)) {
            if (!audioBitrateCache.containsKey(Media.normalizeURI(uri))) {
              audioBitrateCache[Media.normalizeURI(uri)] = data;
            }
            final bitrate = audioBitrateCache[Media.normalizeURI(uri)];
            if (!audioBitrateController.isClosed &&
                bitrate != state.audioBitrate) {
              audioBitrateController.add(bitrate);
              state = state.copyWith(audioBitrate: bitrate);
            }
          }
        } else {
          if (!audioBitrateController.isClosed) {
            audioBitrateController.add(null);
            state = state.copyWith(audioBitrate: null);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'track-list' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_NODE) {
        final value = prop.ref.data.cast<generated.mpv_node>();
        if (value.ref.format == generated.mpv_format.MPV_FORMAT_NODE_ARRAY) {
          final video = [VideoTrack.auto(), VideoTrack.no()];
          final audio = [AudioTrack.auto(), AudioTrack.no()];
          final subtitle = [SubtitleTrack.auto(), SubtitleTrack.no()];

          final tracks = value.ref.u.list.ref;

          for (int i = 0; i < tracks.num; i++) {
            if (tracks.values[i].format ==
                generated.mpv_format.MPV_FORMAT_NODE_MAP) {
              final map = tracks.values[i].u.list.ref;
              String id = '';
              String type = '';
              String? title;
              String? language;
              bool? image;
              bool? albumart;
              bool? isDefault;
              String? codec;
              String? decoder;
              int? w;
              int? h;
              int? channelscount;
              String? channels;
              int? samplerate;
              double? fps;
              int? bitrate;
              int? rotate;
              double? par;
              int? audiochannels;
              for (int j = 0; j < map.num; j++) {
                final property = map.keys[j].cast<Utf8>().toDartString();
                if (map.values[j].format ==
                    generated.mpv_format.MPV_FORMAT_INT64) {
                  switch (property) {
                    case 'id':
                      id = map.values[j].u.int64.toString();
                      break;
                    case 'demux-w':
                      w = map.values[j].u.int64;
                      break;
                    case 'demux-h':
                      h = map.values[j].u.int64;
                      break;
                    case 'demux-channel-count':
                      channelscount = map.values[j].u.int64;
                      break;
                    case 'demux-samplerate':
                      samplerate = map.values[j].u.int64;
                      break;
                    case 'demux-bitrate':
                      bitrate = map.values[j].u.int64;
                      break;
                    case 'demux-rotate':
                      rotate = map.values[j].u.int64;
                      break;
                    case 'audio-channels':
                      audiochannels = map.values[j].u.int64;
                      break;
                  }
                }
                if (map.values[j].format ==
                    generated.mpv_format.MPV_FORMAT_FLAG) {
                  switch (property) {
                    case 'image':
                      image = map.values[j].u.flag > 0;
                      break;
                    case 'albumart':
                      albumart = map.values[j].u.flag > 0;
                      break;
                    case 'default':
                      isDefault = map.values[j].u.flag > 0;
                      break;
                  }
                }
                if (map.values[j].format ==
                    generated.mpv_format.MPV_FORMAT_DOUBLE) {
                  switch (property) {
                    case 'demux-fps':
                      fps = map.values[j].u.double_;
                      break;
                    case 'demux-par':
                      par = map.values[j].u.double_;
                      break;
                  }
                }
                if (map.values[j].format ==
                    generated.mpv_format.MPV_FORMAT_STRING) {
                  final value =
                      map.values[j].u.string.cast<Utf8>().toDartString();
                  switch (property) {
                    case 'type':
                      type = value;
                      break;
                    case 'title':
                      title = value;
                      break;
                    case 'lang':
                      language = value;
                      break;
                    case 'codec':
                      codec = value;
                      break;
                    case 'decoder-desc':
                      decoder = value;
                      break;
                    case 'demux-channels':
                      channels = value;
                      break;
                  }
                }
              }
              switch (type) {
                case 'video':
                  video.add(
                    VideoTrack(
                      id,
                      title,
                      language,
                      image: image,
                      albumart: albumart,
                      isDefault: isDefault,
                      codec: codec,
                      decoder: decoder,
                      w: w,
                      h: h,
                      channelscount: channelscount,
                      channels: channels,
                      samplerate: samplerate,
                      fps: fps,
                      bitrate: bitrate,
                      rotate: rotate,
                      par: par,
                      audiochannels: audiochannels,
                    ),
                  );
                  break;
                case 'audio':
                  audio.add(
                    AudioTrack(
                      id,
                      title,
                      language,
                      image: image,
                      albumart: albumart,
                      isDefault: isDefault,
                      codec: codec,
                      decoder: decoder,
                      w: w,
                      h: h,
                      channelscount: channelscount,
                      channels: channels,
                      samplerate: samplerate,
                      fps: fps,
                      bitrate: bitrate,
                      rotate: rotate,
                      par: par,
                      audiochannels: audiochannels,
                    ),
                  );
                  break;
                case 'sub':
                  subtitle.add(
                    SubtitleTrack(
                      id,
                      title,
                      language,
                      image: image,
                      albumart: albumart,
                      isDefault: isDefault,
                      codec: codec,
                      decoder: decoder,
                      w: w,
                      h: h,
                      channelscount: channelscount,
                      channels: channels,
                      samplerate: samplerate,
                      fps: fps,
                      bitrate: bitrate,
                      rotate: rotate,
                      par: par,
                      audiochannels: audiochannels,
                    ),
                  );
                  break;
              }
            }
          }

          state = state.copyWith(
            tracks: Tracks(
              video: video,
              audio: audio,
              subtitle: subtitle,
            ),
          );
          if (!tracksController.isClosed) {
            tracksController.add(state.tracks);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'sub-text' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_NODE) {
        final value = prop.ref.data.cast<generated.mpv_node>();
        if (value.ref.format == generated.mpv_format.MPV_FORMAT_STRING) {
          final text = value.ref.u.string.cast<Utf8>().toDartString();
          state = state.copyWith(
            subtitle: [
              text,
              state.subtitle[1],
            ],
          );
          if (!subtitleController.isClosed) {
            subtitleController.add(state.subtitle);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'secondary-sub-text' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_NODE) {
        final value = prop.ref.data.cast<generated.mpv_node>();
        if (value.ref.format == generated.mpv_format.MPV_FORMAT_STRING) {
          final text = value.ref.u.string.cast<Utf8>().toDartString();
          state = state.copyWith(
            subtitle: [
              state.subtitle[0],
              text,
            ],
          );
          if (!subtitleController.isClosed) {
            subtitleController.add(state.subtitle);
          }
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'eof-reached' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_FLAG) {
        final value = prop.ref.data.cast<Bool>().value;
        if (value) {
          if (isPlayingStateChangeAllowed) {
            state = state.copyWith(
              playing: false,
              completed: true,
            );
            if (!playingController.isClosed) {
              playingController.add(false);
            }
            if (!completedController.isClosed) {
              completedController.add(true);
            }
          }

          state = state.copyWith(
            buffering: false,
            tracks: Tracks(),
            track: Track(),
          );
          if (!bufferingController.isClosed) {
            bufferingController.add(false);
          }
          if (!tracksController.isClosed) {
            tracksController.add(Tracks());
          }
          if (!trackController.isClosed) {
            trackController.add(Track());
          }
        } else {
          _onEndOfFileLeft();
        }
      }
      if (prop.ref.name.cast<Utf8>().toDartString() == 'video-params' &&
          prop.ref.format == generated.mpv_format.MPV_FORMAT_NODE) {
        final node = prop.ref.data.cast<generated.mpv_node>().ref;
        final data = <String, dynamic>{};
        for (int i = 0; i < node.u.list.ref.num; i++) {
          final key = node.u.list.ref.keys[i].cast<Utf8>().toDartString();
          final value = node.u.list.ref.values[i];
          switch (value.format) {
            case generated.mpv_format.MPV_FORMAT_INT64:
              data[key] = value.u.int64;
              break;
            case generated.mpv_format.MPV_FORMAT_DOUBLE:
              data[key] = value.u.double_;
              break;
            case generated.mpv_format.MPV_FORMAT_STRING:
              data[key] = value.u.string.cast<Utf8>().toDartString();
              break;
          }
        }

        final params = VideoParams(
          pixelformat: data['pixelformat'],
          hwPixelformat: data['hw-pixelformat'],
          w: data['w'],
          h: data['h'],
          dw: data['dw'],
          dh: data['dh'],
          aspect: data['aspect'],
          par: data['par'],
          colormatrix: data['colormatrix'],
          colorlevels: data['colorlevels'],
          primaries: data['primaries'],
          gamma: data['gamma'],
          sigPeak: data['sig-peak'],
          light: data['light'],
          chromaLocation: data['chroma-location'],
          rotate: data['rotate'],
          stereoIn: data['stereo-in'],
          averageBpp: data['average-bpp'],
          alpha: data['alpha'],
        );

        state = state.copyWith(
          videoParams: params,
        );
        if (!videoParamsController.isClosed) {
          videoParamsController.add(params);
        }

        final dw = params.dw;
        final dh = params.dh;
        final rotate = params.rotate ?? 0;
        if (dw is int && dh is int) {
          final int width;
          final int height;
          if (rotate == 0 || rotate == 180) {
            width = dw;
            height = dh;
          } else {
            // width & height are swapped for 90 or 270 degrees rotation.
            width = dh;
            height = dw;
          }
          state = state.copyWith(
            width: width,
            height: height,
          );
          if (!widthController.isClosed) {
            widthController.add(width);
          }
          if (!heightController.isClosed) {
            heightController.add(height);
          }
        }
      }
      if (observed.containsKey(prop.ref.name.cast<Utf8>().toDartString())) {
        if (prop.ref.format == generated.mpv_format.MPV_FORMAT_NONE) {
          // Fushi patch (BUG-3507): upstream answered every FORMAT_NONE event
          // with a synchronous `mpv_get_property_string`, i.e. the mpv core lock
          // on the event loop (the UI thread). For a value-observed property the
          // event only means "unavailable" (that read returned NULL and no
          // listener ran), so nothing is read. A plain [observeProperty]
          // subscription queues an async read now (FIFO with the event) and runs
          // the listener when the reply arrives; the chain keeps listener calls
          // in event order. The handler must not await the reply itself: it
          // would queue behind this very event (see PATCHES.md).
          final name = prop.ref.name.cast<Utf8>().toDartString();
          final fn = observed[name];
          if (fn != null && !_valueObserved.contains(name) && !disposed) {
            _enqueueObserverCall(name, fn, _queuePropertyRead(name));
          }
        } else if (prop.ref.format == generated.mpv_format.MPV_FORMAT_STRING) {
          // Fushi patch (BUG-3315): value-compared observation from
          // [observePropertyChanges]; the string arrives with the event, no
          // synchronous property read. It is copied now (the event is only
          // valid until the loop fetches the next one) and the listener runs
          // on the observer chain, never on the event loop (BUG-6223).
          final name = prop.ref.name.cast<Utf8>().toDartString();
          final fn = observed[name];
          final data = prop.ref.data.cast<Pointer<Utf8>>();
          if (fn != null && data != nullptr && data.value != nullptr) {
            _enqueueObserverCall(
              name,
              fn,
              Future<String?>.value(data.value.toDartString()),
            );
          }
        }
      }
    }
    if (event.ref.event_id == generated.mpv_event_id.MPV_EVENT_LOG_MESSAGE) {
      final eventLogMessage =
          event.ref.data.cast<generated.mpv_event_log_message>().ref;
      final prefix = eventLogMessage.prefix.cast<Utf8>().toDartString().trim();
      final level = eventLogMessage.level.cast<Utf8>().toDartString().trim();
      final text = eventLogMessage.text.cast<Utf8>().toDartString().trim();
      if (!logController.isClosed) {
        logController.add(
          PlayerLog(
            prefix: prefix,
            level: level,
            text: text,
          ),
        );
        // --------------------------------------------------
        // Emit error(s) based on the log messages.
        if (level == 'error') {
          if (prefix == 'file') {
            // file:// not found.
            if (!errorController.isClosed) {
              errorController.add(text);
            }
          }
          if (prefix == 'ffmpeg') {
            if (text.startsWith('tcp:')) {
              // http:// error of any kind.
              if (!errorController.isClosed) {
                errorController.add(text);
              }
            }
          }
          if (prefix == 'vd') {
            if (!errorController.isClosed) {
              errorController.add(text);
            }
          }
          if (prefix == 'ad') {
            if (!errorController.isClosed) {
              errorController.add(text);
            }
          }
          if (prefix == 'cplayer') {
            if (!errorController.isClosed) {
              errorController.add(text);
            }
          }
          if (prefix == 'stream') {
            if (!errorController.isClosed) {
              errorController.add(text);
            }
          }
        }
        // --------------------------------------------------
      }
    }
    if (event.ref.event_id == generated.mpv_event_id.MPV_EVENT_HOOK) {
      // Fushi patch (BUG-3507): upstream ran the hook body on the event loop
      // with synchronous `mpv_get_property*` / `mpv_set_property*` (core lock
      // on the UI thread) and finished with a synchronous `mpv_hook_continue`.
      // The body now runs off the event loop ([_runHook]) so it can await async
      // requests, whose replies arrive on this same loop; the chain keeps hooks
      // in order. mpv waits at the hook until [_hookContinueOffThread].
      final prop = event.ref.data.cast<generated.mpv_event_hook>();
      final name = prop.ref.name.cast<Utf8>().toDartString();
      final id = prop.ref.id;
      if (name == 'on_load' || name == 'on_unload') {
        _hookChain = _hookChain.then((_) => _runHook(name, id));
      }
    }
  }

  /// Fushi patch (BUG-3507): body of the `on_load` / `on_unload` hooks. Every
  /// property access is an async request awaited before the next one (libmpv
  /// may reorder async calls), so the hook is released only after all of them
  /// were applied. Nothing here takes the mpv core lock on the calling thread;
  /// the release itself runs on a helper isolate.
  Future<void> _runHook(String name, int id) async {
    try {
      if (name == 'on_load') {
        await _runOnLoadHook();
      } else {
        await _runOnUnloadHook();
      }
    } catch (exception, stacktrace) {
      print(exception);
      print(stacktrace);
    }
    if (disposed) {
      // A destroyed client's hooks are dropped by mpv itself
      // (`mp_hook_test_completion`: "client removed during hook handling").
      return;
    }
    try {
      await _hookContinueOffThread(id);
    } catch (exception, stacktrace) {
      // Keep [_hookChain] alive: an errored link would skip every later hook.
      print(exception);
      print(stacktrace);
    }
  }

  Future<void> _runOnLoadHook() async {
    for (final hook in onLoadHooks) {
      try {
        await hook.call();
      } catch (exception, stacktrace) {
        print(exception);
        print(stacktrace);
      }
    }
    if (disposed) return;
    // Handle HTTP headers specified in the [Media].
    try {
      final uri = await _queuePropertyRead('path');
      if (uri != null && !disposed) {
        // Get the headers for current [Media] by looking up [uri] in the [HashMap].
        final headers = Media(uri).httpHeaders;
        if (headers != null) {
          // Allocate & fill the [mpv_node] with the headers. libmpv copies the
          // value inside `mpv_set_property_async`, so it is freed right after.
          final value = calloc<generated.mpv_node>();
          value.ref.format = generated.mpv_format.MPV_FORMAT_NODE_ARRAY;
          value.ref.u.list = calloc<generated.mpv_node_list>();
          value.ref.u.list.ref.num = headers.length;
          value.ref.u.list.ref.values = calloc<generated.mpv_node>(
            headers.length,
          );
          final entries = headers.entries.toList();
          for (int i = 0; i < entries.length; i++) {
            final k = entries[i].key;
            final v = entries[i].value;
            final data = '$k: $v'.toNativeUtf8();
            value.ref.u.list.ref.values[i].format =
                generated.mpv_format.MPV_FORMAT_STRING;
            value.ref.u.list.ref.values[i].u.string = data.cast();
          }
          final reply = _queueHookPropertyWrite(
            'http-header-fields',
            generated.mpv_format.MPV_FORMAT_NODE,
            value.cast(),
          );
          for (int i = 0; i < value.ref.u.list.ref.num; i++) {
            calloc.free(value.ref.u.list.ref.values[i].u.string);
          }
          calloc.free(value.ref.u.list.ref.values);
          calloc.free(value.ref.u.list);
          calloc.free(value);
          await reply;
        }
      }
    } catch (exception, stacktrace) {
      print(exception);
      print(stacktrace);
    }
    // Handle start & end position specified in the [Media].
    try {
      if (disposed) return;
      final index =
          int.tryParse(await _queuePropertyRead('playlist-pos') ?? '');
      if (index != null && index >= 0 && index < current.length) {
        final start = current[index].start;
        final end = current[index].end;
        if (start != null) {
          await _hookPropertyWriteString(
            'start',
            (start.inMilliseconds / 1000).toStringAsFixed(3),
          );
        }
        if (end != null) {
          await _hookPropertyWriteString(
            'end',
            (end.inMilliseconds / 1000).toStringAsFixed(3),
          );
        }
      }
    } catch (exception, stacktrace) {
      print(exception);
      print(stacktrace);
    }
  }

  Future<void> _runOnUnloadHook() async {
    for (final hook in onUnloadHooks) {
      try {
        await hook.call();
      } catch (exception, stacktrace) {
        print(exception);
        print(stacktrace);
      }
    }
    if (disposed) return;
    // Set http-header-fields as [generated.mpv_format.MPV_FORMAT_NONE] [generated.mpv_node].
    try {
      final value = calloc<generated.mpv_node>();
      value.ref.format = generated.mpv_format.MPV_FORMAT_NONE;
      final reply = _queueHookPropertyWrite(
        'http-header-fields',
        generated.mpv_format.MPV_FORMAT_NODE,
        value.cast(),
      );
      calloc.free(value);
      await reply;
    } catch (exception, stacktrace) {
      print(exception);
      print(stacktrace);
    }
    // Reset start & end position.
    try {
      await _hookPropertyWriteString('start', 'none');
      await _hookPropertyWriteString('end', 'none');
    } catch (exception, stacktrace) {
      print(exception);
      print(stacktrace);
    }
  }

  /// Queues `mpv_set_property_async` regardless of [PlayerConfiguration.async]
  /// (the hook body must never take the core lock on the calling thread) and
  /// resolves with libmpv's result code. libmpv copies [data] before
  /// returning, so the caller may free it as soon as this returns.
  Future<int> _queueHookPropertyWrite(
    String name,
    int format,
    Pointer<Void> data,
  ) {
    if (disposed) {
      return Future<int>.value(generated.mpv_error.MPV_ERROR_UNINITIALIZED);
    }
    final requestNumber = _asyncRequestNumber++;
    final completer = _setPropertyRequests[requestNumber] = Completer<int>();
    final namePtr = name.toNativeUtf8();
    final immediate = mpv.mpv_set_property_async(
      ctx,
      requestNumber,
      namePtr.cast(),
      format,
      data,
    );
    calloc.free(namePtr);
    if (immediate < 0) {
      _setPropertyRequests.remove(requestNumber);
      return Future<int>.value(immediate);
    }
    return completer.future;
  }

  Future<void> _hookPropertyWriteString(String name, String value) async {
    if (disposed) return;
    final string = value.toNativeUtf8();
    final ptr = calloc<Pointer<Utf8>>(1)..value = string;
    final reply = _queueHookPropertyWrite(
      name,
      generated.mpv_format.MPV_FORMAT_STRING,
      ptr.cast(),
    );
    calloc.free(ptr);
    calloc.free(string);
    await reply;
  }

  /// Releases hook [id]. libmpv has no async `mpv_hook_continue` (it takes the
  /// core lock, `lock_core` in `player/client.c`), so the call runs on a helper
  /// isolate instead of the UI thread. [dispose] waits for it before
  /// `mpv_terminate_destroy`.
  Future<void> _hookContinueOffThread(int id) async {
    if (disposed) return;
    final call = compute(
      _hookContinue,
      _HookContinueData(ctx.address, NativeLibrary.path, id),
    );
    _offThreadNativeCalls.add(call);
    try {
      await call;
    } finally {
      _offThreadNativeCalls.remove(call);
    }
  }

  Future<void> _create() {
    return lock.synchronized(() async {
      // The options which must be set before [MPV.mpv_initialize].
      final options = <String, String>{
        // Set --vid=no by default to prevent redundant video decoding.
        // [VideoController] internally sets --vid=auto upon attachment to enable video rendering & decoding.
        if (!test) 'vid': 'no',
        // FUSHI BUG-3325: mpv's built-in Lua scripts. The `libmpv` profile only
        // turns off the OSC, so a Lua-enabled build would otherwise keep
        // stats/console/select/... interpreters alive in every player. Only
        // user scripts (`load-script`) should run. These options are read once
        // by mpv_initialize, so they cannot move to the per-open baseline
        // (`ytdl=no` lives there: buildLuaHostBaselineProperties). Builds
        // without Lua reject the names; mpv_set_option_string's error is ignored.
        'load-stats-overlay': 'no',
        'load-console': 'no',
        'load-auto-profiles': 'no',
        'load-select': 'no',
        'load-positioning': 'no',
        'load-commands': 'no',
        'load-context-menu': 'no',
      };

      if (Platform.isAndroid &&
          configuration.libass &&
          configuration.libassAndroidFont != null &&
          configuration.libassAndroidFontName != null) {
        try {
          // On Android, the system fonts cannot be picked up by libass/fontconfig. This makes libass subtitle rendering fail.
          // We save the subtitle font to the application's cache directory and set `config` & `config-dir` to use it.
          final subfont = await AndroidAssetLoader.load(
            join(
              'flutter_assets',
              configuration.libassAndroidFont,
            ),
          );
          if (subfont.isNotEmpty) {
            final directory = dirname(subfont);
            // This asset is bundled as part of `package:media_kit_libs_android_video`.
            // Use it if located inside the application bundle, otherwise no worries.
            options.addAll(
              {
                'config': 'yes',
                'sub-fonts-dir': directory,
                'sub-font': configuration.libassAndroidFontName ?? '',
              },
            );
            print(subfont);
            print(directory);
          }
        } catch (exception, stacktrace) {
          print(exception);
          print(stacktrace);
        }
      }

      ctx = await Initializer(mpv).create(
        _handler,
        options: options,
      );

      // ALL:
      //
      // idle = yes
      // pause = yes
      // keep-open = yes
      // audio-display = no
      // sub-auto = no (FUSHI)
      // cover-art-auto = no (FUSHI)
      // network-timeout = 5
      // scale=bilinear
      // dscale=bilinear
      // dither=no
      // correct-downscaling=no
      // linear-downscaling=no
      // sigmoid-upscaling=no
      // hdr-compute-peak=no
      //
      // ANDROID (Physical Device OR API Level > 25):
      //
      // ao = opensles
      //
      // ANDROID (Emulator AND API Level <= 25):
      //
      // ao = null
      //
      final properties = <String, String>{
        'idle': 'yes',
        'pause': 'yes',
        'keep-open': 'yes',
        'audio-display': 'no',
        'network-timeout': '5',
        // https://github.com/mpv-player/mpv/commit/703f1588803eaa428e09c0e5547b26c0fff476a7
        // https://github.com/mpv-android/mpv-android/commit/9e5c3d8a630290fc41edb8b03aeafa3bc4c45955
        'scale': 'bilinear',
        'dscale': 'bilinear',
        'dither': 'no',
        'cache': 'yes',
        'cache-on-disk': 'yes',
        'hr-seek': 'yes',
        'hr-seek-framedrop': 'no',
        'correct-downscaling': 'no',
        'linear-downscaling': 'no',
        'sigmoid-upscaling': 'no',
        'hdr-compute-peak': 'no',
        if (AndroidHelper.isPhysicalDevice || AndroidHelper.APILevel > 25)
          'ao': 'opensles'
        // Disable audio output on older Android emulators with API Level < 25.
        // OpenSL ES audio output seems to be broken on some of these.
        else if (AndroidHelper.isEmulator && AndroidHelper.APILevel <= 25)
          'ao': 'null',
        'subs-fallback': 'yes',
        'subs-with-matching-audio': 'yes',
        // FUSHI BUG-6302: libmpv attaches files lying next to the media by
        // default (`<name>.srt/.lrc/.ass`, `<name>.jpg`, `cover.jpg`). A sidecar
        // FFmpeg cannot parse logs an error-level "Can not open external file",
        // which the error stream reports like a failed media. Every external
        // track in Fushi is attached explicitly (`sub-add` / `audio-add` /
        // `video-add`), so no player auto-attaches one.
        'sub-auto': 'no',
        'cover-art-auto': 'no',
      };
      // Other properties based on [PlayerConfiguration].
      properties.addAll(
        {
          if (!configuration.osc) ...{
            'osc': 'no',
            'osd-level': '0',
          },
          'title': configuration.title,
          'demuxer-max-bytes': configuration.bufferSize.toString(),
          'demuxer-max-back-bytes': configuration.bufferSize.toString(),
          if (configuration.vo != null) 'vo': '${configuration.vo}',
          'demuxer-lavf-o': [
            'seg_max_retry=5',
            'strict=experimental',
            'allowed_extensions=ALL',
            'protocol_whitelist=[${configuration.protocolWhitelist.join(',')}]'
          ].join(','),
          'sub-ass': configuration.libass ? 'yes' : 'no',
          'sub-visibility': configuration.libass ? 'yes' : 'no',
          'secondary-sub-visibility': configuration.libass ? 'yes' : 'no',
        },
      );

      if (test) {
        properties['vo'] = 'null';
        properties['ao'] = 'null';
      }

      await Future.wait(properties.entries
          .map((entry) => _setPropertyString(entry.key, entry.value)));

      if (configuration.muted) {
        await _setPropertyDouble('volume', 0);

        state = state.copyWith(volume: 0.0);
        if (!volumeController.isClosed) {
          volumeController.add(0.0);
        }
      }

      // Observe the properties to update the state & feed event stream.
      <String, int>{
        'pause': generated.mpv_format.MPV_FORMAT_FLAG,
        'time-pos': generated.mpv_format.MPV_FORMAT_DOUBLE,
        'duration': generated.mpv_format.MPV_FORMAT_DOUBLE,
        'playlist-playing-pos': generated.mpv_format.MPV_FORMAT_INT64,
        'volume': generated.mpv_format.MPV_FORMAT_DOUBLE,
        'speed': generated.mpv_format.MPV_FORMAT_DOUBLE,
        'core-idle': generated.mpv_format.MPV_FORMAT_FLAG,
        'paused-for-cache': generated.mpv_format.MPV_FORMAT_FLAG,
        'demuxer-cache-time': generated.mpv_format.MPV_FORMAT_DOUBLE,
        'cache-buffering-state': generated.mpv_format.MPV_FORMAT_DOUBLE,
        'audio-params': generated.mpv_format.MPV_FORMAT_NODE,
        'audio-bitrate': generated.mpv_format.MPV_FORMAT_DOUBLE,
        'audio-device': generated.mpv_format.MPV_FORMAT_NODE,
        'audio-device-list': generated.mpv_format.MPV_FORMAT_NODE,
        'video-params': generated.mpv_format.MPV_FORMAT_NODE,
        'track-list': generated.mpv_format.MPV_FORMAT_NODE,
        'eof-reached': generated.mpv_format.MPV_FORMAT_FLAG,
        'idle-active': generated.mpv_format.MPV_FORMAT_FLAG,
        'sub-text': generated.mpv_format.MPV_FORMAT_NODE,
        'secondary-sub-text': generated.mpv_format.MPV_FORMAT_NODE,
      }.forEach(
        (property, format) {
          final reply = property.hashCode;
          final name = property.toNativeUtf8();
          mpv.mpv_observe_property(
            ctx,
            reply,
            name.cast(),
            format,
          );
          calloc.free(name);
        },
      );

      // https://github.com/mpv-player/mpv/blob/e1727553f164181265f71a20106fbd5e34fa08b0/libmpv/client.h#L1410-L1419
      final levels = {
        MPVLogLevel.error: 'error',
        MPVLogLevel.warn: 'warn',
        MPVLogLevel.info: 'info',
        MPVLogLevel.v: 'v',
        MPVLogLevel.debug: 'debug',
        MPVLogLevel.trace: 'trace',
      };
      final level = levels[configuration.logLevel];
      if (level != null) {
        final min = level.toNativeUtf8();
        mpv.mpv_request_log_messages(ctx, min.cast());
        calloc.free(min);
      }

      // Add libmpv hooks for supporting custom HTTP headers in [Media].
      // Fushi patch (BUG-3507): `mpv_hook_add` takes the core lock and has no
      // async variant; register on a helper isolate, not the UI thread.
      await compute(
        _hookAddLoadUnload,
        _HookAddData(ctx.address, NativeLibrary.path),
      );

      await NativeReferenceHolder.instance.add(ctx);
    });
  }

  /// Adds an error to the [Player.stream.error].
  void _logError(int code, String? text) {
    if (code < 0 && !logController.isClosed) {
      final message = mpv.mpv_error_string(code).cast<Utf8>().toDartString();
      logController.add(
        PlayerLog(
          prefix: 'media_kit',
          level: 'error',
          text: 'error: $message $text',
        ),
      );
    }
  }

  int _asyncRequestNumber = 0;
  final Map<int, Completer<int>> _setPropertyRequests = {};
  final Map<int, Completer<int>> _commandRequests = {};
  final Map<int, Completer<String?>> _getPropertyRequests = {};

  /// Properties subscribed through [observePropertyChanges] (`MPV_FORMAT_STRING`).
  /// For these a `MPV_FORMAT_NONE` event only means "became unavailable".
  final Set<String> _valueObserved = <String>{};

  /// Serializes [observeProperty] / [observePropertyChanges] listener calls in
  /// event order, off the event loop (BUG-3507, BUG-6223).
  Future<void> _observerChain = Future<void>.value();

  /// Fushi patch (BUG-6223): queues one call of the observer [fn] for [name]
  /// on [_observerChain]. The event loop never awaits a listener: it awaits
  /// [_handler] before fetching the next event, so a listener that awaits an
  /// async read, write or command (whose reply is a later event) would wait
  /// for itself and every later event, hook and reply of this player would
  /// stall forever. The chain keeps listener calls in event order; a listener
  /// may await replies (they arrive on the free event loop), it only delays
  /// later listener calls. A listener removed or replaced before its turn is
  /// skipped, and nothing runs once the player is disposed. A failing read or
  /// listener is reported and does not break the chain.
  void _enqueueObserverCall(
    String name,
    Future<void> Function(String) fn,
    Future<String?> value,
  ) {
    _observerChain = _observerChain.then((_) async {
      try {
        final text = await value;
        if (text == null || disposed || !identical(observed[name], fn)) {
          return;
        }
        await fn.call(text);
      } catch (exception, stacktrace) {
        print(exception);
        print(stacktrace);
      }
    });
  }

  /// Fushi patch (BUG-6223): fallback bitrate computations in flight, by
  /// [Media.normalizeURI] key.
  final HashMap<String, Future<double>> _fallbackBitrateRequests =
      HashMap<String, Future<double>>();

  /// Fushi patch (BUG-6223): publishes the file-size based bitrate of the
  /// current local [uri] once known. Upstream awaited
  /// [FallbackBitrateHandler.calculateBitrate] (file I/O) inside [_handler], so
  /// the event loop stopped for every `duration` event; and it looked the
  /// cache up by [Media.normalizeURI] but stored by the raw uri, so the cache
  /// never hit and the I/O ran again for every file. Now the computation runs
  /// beside the loop, keyed by the normalized uri, and the result is
  /// published only if that media is still the current one.
  void _resolveFallbackBitrate(String uri, Duration duration) {
    final key = Media.normalizeURI(uri);
    final cached = audioBitrateCache[key];
    if (cached != null) {
      _publishFallbackBitrate(key, cached);
      return;
    }
    if (_fallbackBitrateRequests.containsKey(key)) return;
    final request = FallbackBitrateHandler.calculateBitrate(uri, duration);
    _fallbackBitrateRequests[key] = request;
    request.then((bitrate) {
      _fallbackBitrateRequests.remove(key);
      audioBitrateCache[key] = bitrate;
      _publishFallbackBitrate(key, bitrate);
    });
  }

  void _publishFallbackBitrate(String key, double bitrate) {
    if (disposed) return;
    final index = state.playlist.index;
    final medias = state.playlist.medias;
    if (index < 0 || index >= medias.length) return;
    if (Media.normalizeURI(medias[index].uri) != key) return;
    state = state.copyWith(audioBitrate: bitrate);
    if (!audioBitrateController.isClosed) {
      audioBitrateController.add(bitrate);
    }
  }

  /// Serializes `on_load` / `on_unload` hook processing, which runs off the
  /// event loop so it can await async replies (BUG-3507).
  Future<void> _hookChain = Future<void>.value();

  /// Native calls running on helper isolates; [dispose] waits for them before
  /// `mpv_terminate_destroy`.
  final Set<Future<void>> _offThreadNativeCalls = <Future<void>>{};
  final Map<int, Completer<int>> _commandResultRequests = {};

  Future<void> _setProperty(String name, int format, Pointer<Void> data) async {
    final requestNumber = _asyncRequestNumber++;
    final completer = _setPropertyRequests[requestNumber] = Completer<int>();
    final namePtr = name.toNativeUtf8();
    if (configuration.async) {
      final immediate = mpv.mpv_set_property_async(
        ctx,
        requestNumber,
        namePtr.cast(),
        format,
        data,
      );
      final text = '_setProperty($name, $format)';
      if (immediate < 0) {
        // Sending failed.
        _logError(immediate, text);
        return;
      }
      _logError(await completer.future, text);
    } else {
      mpv.mpv_set_property(
        ctx,
        namePtr.cast(),
        format,
        data,
      );
    }
    calloc.free(namePtr);
  }

  Future<void> _setPropertyFlag(String name, bool value) async {
    final ptr = calloc<Bool>(1)..value = value;
    await _setProperty(
      name,
      generated.mpv_format.MPV_FORMAT_FLAG,
      ptr.cast(),
    );
    calloc.free(ptr);
  }

  Future<void> _setPropertyDouble(String name, double value) async {
    final ptr = calloc<Double>(1)..value = value;
    await _setProperty(
      name,
      generated.mpv_format.MPV_FORMAT_DOUBLE,
      ptr.cast(),
    );
    calloc.free(ptr);
  }

  Future<void> _setPropertyInt64(String name, int value) async {
    final ptr = calloc<Int64>(1)..value = value;
    await _setProperty(
      name,
      generated.mpv_format.MPV_FORMAT_INT64,
      ptr.cast(),
    );
    calloc.free(ptr);
  }

  Future<void> _setPropertyString(String name, String value) async {
    final string = value.toNativeUtf8();
    // API requires char**.
    final ptr = calloc<Pointer<Void>>(1);
    ptr.value = Pointer.fromAddress(string.address);
    await _setProperty(
      name,
      generated.mpv_format.MPV_FORMAT_STRING,
      ptr.cast(),
    );
    calloc.free(ptr);
    calloc.free(string);
  }

  Future<void> _command(List<String> args, {Object? seekTag}) async {
    final pointers = args.map<Pointer<Utf8>>((e) => e.toNativeUtf8()).toList();
    final arr = calloc<Pointer<Utf8>>(128);
    for (int i = 0; i < args.length; i++) {
      (arr + i).value = pointers[i];
    }

    // Fushi patch (seek lifecycle): an absolute seek is registered with the
    // pipeline before libmpv sees it, so its reply and the seek / restart
    // events that follow in the same queue are attributed to it ([seekEvents]).
    final seekTargetMs = NativeSeekPipeline.absoluteSeekTargetMs(args);
    final seekSerial =
        seekTargetMs == null
            ? null
            : _seekPipeline.sent(seekTargetMs, tag: seekTag);

    if (configuration.async) {
      final requestNumber = _asyncRequestNumber++;
      final completer = _commandRequests[requestNumber] = Completer<int>();
      if (seekSerial != null) {
        _seekSerialByRequest[requestNumber] = seekSerial;
      }
      final immediate = mpv.mpv_command_async(ctx, requestNumber, arr.cast());
      final text = '_command(${args.join(', ')})';
      if (immediate < 0) {
        // Sending failed.
        if (seekSerial != null) {
          _seekSerialByRequest.remove(requestNumber);
          _emitSeekEvent(_seekPipeline.replied(seekSerial, immediate));
        }
        _logError(immediate, text);
        return;
      }
      _logError(await completer.future, text);
    } else {
      final result = mpv.mpv_command(ctx, arr.cast());
      if (seekSerial != null) {
        _emitSeekEvent(_seekPipeline.replied(seekSerial, result));
      }
    }

    calloc.free(arr);
    pointers.forEach(calloc.free);
  }

  String _sanitizeUri(String uri) {
    // Append \\?\ prefix on Windows to support long file paths.
    final parser = URIParser(uri);
    switch (parser.type) {
      case URIType.file:
        return addPrefix(parser.file!.path);
      case URIType.directory:
        return addPrefix(parser.directory!.path);
      case URIType.network:
        return parser.uri!.toString();
      default:
        return uri;
    }
  }

  /// Fushi patch (seek lifecycle): what became of each absolute `seek`, as
  /// libmpv reported it on this handle's event queue. Synchronous, so listeners
  /// see the events in queue order.
  ///
  /// * [NativeSeekPhase.landed] with a `serial`: `MPV_EVENT_PLAYBACK_RESTART`
  ///   for that command (playback has reinitialised there, paused or not);
  ///   `positionMs` is `time-pos` read right after it.
  /// * [NativeSeekPhase.landed] without a serial: a restart no tracked seek
  ///   asked for (start of a file, a loop, a relative or frame-step seek, a
  ///   track switch): a new frame is on screen all the same.
  ///
  /// Every event of a command carries its `serial` and the `tag` the caller
  /// attached with [tagNextSeek]: listeners match events to their own request
  /// by identity, never by comparing target positions (two requests may ask
  /// for the same position).
  /// * [NativeSeekPhase.failed]: the command was rejected, or the file was
  ///   replaced / closed before it ran.
  /// * [NativeSeekPhase.superseded]: libmpv collapsed the command into a later
  ///   seek queued behind it (tagged or not); emitted right before that later
  ///   seek's restart is reported. Every absolute seek command is settled by
  ///   exactly one event.
  Stream<NativeSeekEvent> get seekEvents => _seekEventController.stream;

  final StreamController<NativeSeekEvent> _seekEventController =
      StreamController<NativeSeekEvent>.broadcast(sync: true);
  final NativeSeekPipeline _seekPipeline = NativeSeekPipeline();

  /// Async request number of each absolute seek command -> pipeline serial.
  final Map<int, int> _seekSerialByRequest = <int, int>{};

  /// Attaches [tag] to the next [seek] call on this player: every
  /// [seekEvents] entry that settles that command carries it back. Claimed
  /// synchronously when [seek] is entered, so call it right before.
  void tagNextSeek(Object tag) => _nextSeekTag = tag;
  Object? _nextSeekTag;

  void _emitSeekEvent(NativeSeekEvent? event) {
    if (event == null || _seekEventController.isClosed) return;
    _seekEventController.add(event);
  }

  /// `MPV_EVENT_PLAYBACK_RESTART`: settles the seek it belongs to. The position
  /// is read with a queued request (never a blocking `mpv_get_property`, see
  /// [getPropertyAsync]); the handler must not await it, the reply arrives on
  /// the very event loop it runs on.
  void _onPlaybackRestart() {
    final restart = _seekPipeline.restarted();
    // Every command is settled exactly once: the ones libmpv collapsed into
    // this restart are void right now, before the landing below (which waits
    // for a queued time-pos read).
    for (final superseded in restart.superseded) {
      _emitSeekEvent(superseded.event(NativeSeekPhase.superseded));
    }
    final command = restart.landed;
    if (disposed) return;
    _queuePropertyRead('time-pos').then((value) {
      final seconds = value == null ? null : double.tryParse(value);
      final positionMs = seconds == null ? null : (seconds * 1000).round();
      _emitSeekEvent(
        command == null
            ? NativeSeekEvent(NativeSeekPhase.landed, positionMs: positionMs)
            : command.event(NativeSeekPhase.landed, positionMs: positionMs),
      );
    });
  }

  /// Generated libmpv C API bindings.
  final generated.MPV mpv;

  /// [Pointer] to [generated.mpv_handle] of this instance.
  Pointer<generated.mpv_handle> ctx = nullptr;

  /// The [Future] to wait for [_create] completion.
  /// This is used to prevent signaling [completer] (from [PlatformPlayer]) before [_create] completes in any hypothetical situation (because `idle-active` may fire before it).
  Future<void>? future;

  /// Whether the [Player] has been disposed. This is used to prevent accessing dangling [ctx] after [dispose].
  bool disposed = false;

  /// A flag to keep track of [setShuffle] calls.
  bool isShuffleEnabled = false;

  /// A flag to prevent changes to [state.playing] due to `loadfile` commands in [open].
  ///
  /// By default, `MPV_EVENT_START_FILE` is fired when a new media source is loaded.
  /// This event modifies the [state.playing] & [stream.playing] to `true`.
  ///
  /// However, the [Player] is in paused state before the media source is loaded.
  /// Thus, [state.playing] should not be changed, unless the user explicitly calls [play] or [playOrPause].
  ///
  /// We set [isPlayingStateChangeAllowed] to `false` at the start of [open] to prevent this unwanted change & set it to `true` at the end of [open].
  /// While [isPlayingStateChangeAllowed] is `false`, any change to [state.playing] & [stream.playing] is ignored.
  bool isPlayingStateChangeAllowed = false;

  /// Fushi patch (BUG-7044): mpv's own `pause`, tracked even while
  /// [isPlayingStateChangeAllowed] is `false`. Starts `true` like the `pause`
  /// property every player is created with.
  bool _corePaused = true;

  /// Fushi patch (BUG-7044): mpv reports `eof-reached` = false, i.e. playback
  /// left the end without [seek] / [open] (a disc menu starting the movie, a
  /// raw `seek` / `frame-back-step` command). [PlayerState.completed] must
  /// follow, or the next [play] / [playOrPause] restarts from zero.
  void _onEndOfFileLeft() {
    if (!state.completed) return;
    state = state.copyWith(completed: false);
    if (!completedController.isClosed) {
      completedController.add(false);
    }
    // Reaching the end reported `playing: false`. If mpv never paused there, it
    // is playing again now and no `pause` change will arrive to say so.
    if (!_corePaused && isPlayingStateChangeAllowed && !state.playing) {
      state = state.copyWith(playing: true);
      if (!playingController.isClosed) {
        playingController.add(true);
      }
    }
  }

  /// A flag to prevent changes to [state.buffering] due to `pause` causing `core-idle` to be `true`.
  ///
  /// This is used to prevent [state.buffering] being set to `true` when [pause] or [playOrPause] is called.
  bool isBufferingStateChangeAllowed = true;

  /// A flag to prevent changes to the [state.playlist] due to `playlist-shuffle` or `playlist-unshuffle` in [setShuffle].
  ///
  /// This is used to prevent a duplicate update by the `playlist-playing-pos` event.
  bool isPlaylistStateChangeAllowed = true;

  /// Current loaded [Media] queue.
  List<Media> current = <Media>[];

  /// Currently observed properties through [observeProperty].
  final HashMap<String, Future<void> Function(String)> observed =
      HashMap<String, Future<void> Function(String)>();

  /// The methods which must execute synchronously before playback of a source can begin.
  final List<Future<void> Function()> onLoadHooks = [];

  /// The methods which must execute synchronously before playback of a source can end.
  final List<Future<void> Function()> onUnloadHooks = [];

  /// Synchronization & mutual exclusion between methods of this class.
  static final Lock lock = Lock();

  /// [HashMap] for retrieving previously fetched audio-bitrate(s).
  static final HashMap<String, double> audioBitrateCache =
      HashMap<String, double>();

  /// Whether the [NativePlayer] is initialized for unit-testing.
  @visibleForTesting
  static bool test = false;
}

// --------------------------------------------------

class _ScreenshotData {
  final int ctx;
  final String lib;
  final bool includeLibassSubtitles;

  /// Fushi patch (`image/x-fushi-bgra`): runs on the capture isolate inside
  /// [_screenshotRaw] with the frame size, row stride and a view of mpv's BGRA
  /// buffer. The view is only valid during the call (the node is freed right
  /// after), so the transform must copy what it keeps. Its result replaces the
  /// whole-frame copy and the encode. Sent to the capture isolate, so it must
  /// only close over sendable values. `null` for every other format.
  final Uint8List? Function(int width, int height, int stride, Uint8List bgra)?
      rawTransform;

  const _ScreenshotData(
    this.ctx,
    this.lib,
    this.includeLibassSubtitles,
    this.rawTransform,
  );
}

/// Fushi patch: result of [NativePlayer.screenshotWithResult].
final class NativeScreenshotResult {
  /// The screenshot in the requested format. `null` when libmpv refused
  /// ([error] < 0), returned no frame, or the raw transform declined it.
  final Uint8List? bytes;

  /// libmpv's result code for `screenshot-raw`: `0` when it ran, a negative
  /// `mpv_error` when it refused (for example no configured video output, or
  /// a hardware-decoded frame it could not download).
  final int error;

  /// libmpv's text for [error] (`mpv_error_string`); `null` when [error] is 0.
  final String? errorMessage;

  const NativeScreenshotResult(this.bytes, this.error, {this.errorMessage});
}

/// Fushi patch: what [_screenshotRaw] hands back to the calling isolate.
sealed class _CapturedScreenshot {
  const _CapturedScreenshot();
}

/// Fushi patch: `screenshot-raw` failed; [error] is libmpv's `mpv_error`.
final class _FailedScreenshot extends _CapturedScreenshot {
  final int error;

  const _FailedScreenshot(this.error);
}

/// Fushi patch (#3722 video-4): a captured BGRA frame. [bytes] is created on
/// the capture isolate, so handing it to the encode isolate and materializing
/// it there copies nothing.
final class _RawScreenshot extends _CapturedScreenshot {
  final int w;
  final int h;
  final int stride;
  final TransferableTypedData bytes;

  const _RawScreenshot(this.w, this.h, this.stride, this.bytes);
}

/// Fushi patch (`image/x-fushi-bgra`): the bytes [_ScreenshotData.rawTransform]
/// returned on the capture isolate (`null` if it declined the frame).
final class _TransformedScreenshot extends _CapturedScreenshot {
  final Uint8List? bytes;

  const _TransformedScreenshot(this.bytes);
}

class _ScreenshotEncodeData {
  final _RawScreenshot raw;
  final String format;

  const _ScreenshotEncodeData(this.raw, this.format);
}

/// Takes the current frame (`screenshot-raw`) and copies it out of the mpv
/// node — or, with [_ScreenshotData.rawTransform], hands the node's buffer to
/// the transform and returns its bytes. Runs on a helper isolate (the command
/// takes the mpv core lock).
_CapturedScreenshot? _screenshotRaw(_ScreenshotData data) {
  // ---------
  final mpv = generated.MPV(DynamicLibrary.open(data.lib));
  final ctx = Pointer<generated.mpv_handle>.fromAddress(data.ctx);
  // ---------
  final includeLibassSubtitles = data.includeLibassSubtitles;
  // ---------

  // https://mpv.io/manual/stable/#command-interface-screenshot-raw
  final args = [
    'screenshot-raw',
    includeLibassSubtitles ? 'subtitles' : 'video',
  ];

  final result = calloc<generated.mpv_node>();

  final pointers = args.map<Pointer<Utf8>>((e) {
    return e.toNativeUtf8();
  }).toList();
  // Fushi patch: `mpv_command_ret` reads a NULL-terminated pointer array.
  // Upstream sized it by the arguments' text length (`args.join().length`
  // bytes), which left the terminator partly outside the allocation.
  final arr = calloc<Pointer<Utf8>>(args.length + 1);
  for (int i = 0; i < args.length; i++) {
    arr[i] = pointers[i];
  }
  arr[args.length] = nullptr;
  // Fushi patch: keep libmpv's result; upstream dropped it.
  final error = mpv.mpv_command_ret(
    ctx,
    arr.cast(),
    result.cast(),
  );

  _CapturedScreenshot? raw =
      error < 0 ? _FailedScreenshot(error) : null;
  // Fushi patch (`image/x-fushi-bgra`): a throwing transform is rethrown only
  // after the node and the argument buffers are freed below.
  Object? transformError;
  StackTrace? transformStack;

  if (result.ref.format == generated.mpv_format.MPV_FORMAT_NODE_MAP) {
    int? w, h, stride;
    Uint8List? bytes;

    final map = result.ref.u.list;
    for (int i = 0; i < map.ref.num; i++) {
      final key = map.ref.keys[i].cast<Utf8>().toDartString();
      final value = map.ref.values[i];
      switch (value.format) {
        case generated.mpv_format.MPV_FORMAT_INT64:
          switch (key) {
            case 'w':
              w = value.u.int64;
              break;
            case 'h':
              h = value.u.int64;
              break;
            case 'stride':
              stride = value.u.int64;
              break;
          }
          break;
        case generated.mpv_format.MPV_FORMAT_BYTE_ARRAY:
          switch (key) {
            case 'data':
              final data = value.u.ba.ref.data.cast<Uint8>();
              bytes = data.asTypedList(value.u.ba.ref.size);
              break;
          }
          break;
      }
    }

    final rawTransform = data.rawTransform;
    if (w != null &&
        h != null &&
        stride != null &&
        bytes != null &&
        rawTransform != null) {
      // Fushi patch (`image/x-fushi-bgra`): must run here, before the node
      // (which owns [bytes]) is freed below; the transform copies what it
      // keeps, so the whole frame is never copied.
      try {
        raw = _TransformedScreenshot(rawTransform(w, h, stride, bytes));
      } catch (error, stack) {
        transformError = error;
        transformStack = stack;
      }
    } else if (w != null && h != null && stride != null && bytes != null) {
      // The only copy: the node is freed below.
      raw = _RawScreenshot(
        w,
        h,
        stride,
        TransferableTypedData.fromList(<TypedData>[bytes]),
      );
    }
  }

  pointers.forEach(calloc.free);
  mpv.mpv_free_node_contents(result.cast());

  calloc.free(arr);
  calloc.free(result.cast());

  if (transformError != null) {
    Error.throwWithStackTrace(transformError, transformStack!);
  }
  return raw;
}

/// Encodes a [_RawScreenshot] as JPEG / PNG. Pure Dart, no player state.
Uint8List _encodeScreenshot(_ScreenshotEncodeData data) {
  final raw = data.raw;
  final w = raw.w;
  final h = raw.h;
  final stride = raw.stride;
  final bytes = raw.bytes.materialize().asUint8List();
  final pixels = Image(
    width: w,
    height: h,
    numChannels: 3,
  );
  for (final pixel in pixels) {
    final x = pixel.x;
    final y = pixel.y;
    final i = (y * stride) + (x * 4);
    pixel.b = bytes[i];
    pixel.g = bytes[i + 1];
    pixel.r = bytes[i + 2];
  }
  return data.format == 'image/png' ? encodePng(pixels) : encodeJpg(pixels);
}

/// Fushi patch (BUG-3507): arguments of [_hookAddLoadUnload].
class _HookAddData {
  final int ctx;
  final String lib;

  const _HookAddData(this.ctx, this.lib);
}

/// Registers the `on_load` / `on_unload` hooks (`mpv_hook_add` takes the mpv
/// core lock) on a helper isolate.
void _hookAddLoadUnload(_HookAddData data) {
  final mpv = generated.MPV(DynamicLibrary.open(data.lib));
  final ctx = Pointer<generated.mpv_handle>.fromAddress(data.ctx);
  final load = 'on_load'.toNativeUtf8();
  final unload = 'on_unload'.toNativeUtf8();
  mpv.mpv_hook_add(ctx, 0, load.cast(), 0);
  mpv.mpv_hook_add(ctx, 0, unload.cast(), 0);
  calloc.free(load);
  calloc.free(unload);
}

/// Fushi patch (BUG-3507): arguments of [_hookContinue].
class _HookContinueData {
  final int ctx;
  final String lib;
  final int id;

  const _HookContinueData(this.ctx, this.lib, this.id);
}

/// Releases a hook (`mpv_hook_continue` takes the mpv core lock) on a helper
/// isolate.
void _hookContinue(_HookContinueData data) {
  final mpv = generated.MPV(DynamicLibrary.open(data.lib));
  final ctx = Pointer<generated.mpv_handle>.fromAddress(data.ctx);
  mpv.mpv_hook_continue(ctx, data.id);
}

/// Fushi patch (BUG-4941): arguments of [_terminateDestroy].
class _TerminateDestroyData {
  final int ctx;
  final String lib;

  const _TerminateDestroyData(this.ctx, this.lib);
}

/// Destroys the handle on a helper isolate: `mpv_terminate_destroy` blocks
/// until the mpv core thread has exited, which must never happen on the UI
/// (on Android: platform main) thread.
void _terminateDestroy(_TerminateDestroyData data) {
  final mpv = generated.MPV(DynamicLibrary.open(data.lib));
  final ctx = Pointer<generated.mpv_handle>.fromAddress(data.ctx);
  mpv.mpv_terminate_destroy(ctx);
}

class _GetPlaylistData {
  final int ctx;
  final String lib;

  const _GetPlaylistData(
    this.ctx,
    this.lib,
  );
}

class _GetPlaylistResult {
  final int index;
  final List<String> playlist;

  const _GetPlaylistResult(
    this.index,
    this.playlist,
  );
}

_GetPlaylistResult _getPlaylist(_GetPlaylistData data) {
  // ---------
  final mpv = generated.MPV(DynamicLibrary.open(data.lib));
  final ctx = Pointer<generated.mpv_handle>.fromAddress(data.ctx);
  // ---------

  final name = 'playlist'.toNativeUtf8();
  final value = calloc<generated.mpv_node>();

  mpv.mpv_get_property(
    ctx,
    name.cast(),
    generated.mpv_format.MPV_FORMAT_NODE,
    value.cast(),
  );

  int index = -1;
  List<String> playlist = [];

  final list = value.ref.u.list.ref;

  for (int i = 0; i < list.num; i++) {
    if (list.values[i].format == generated.mpv_format.MPV_FORMAT_NODE_MAP) {
      final map = list.values[i].u.list.ref;
      for (int j = 0; j < map.num; j++) {
        final property = map.keys[j].cast<Utf8>().toDartString();
        if (map.values[j].format == generated.mpv_format.MPV_FORMAT_FLAG) {
          if (property == 'playing') {
            final value = map.values[j].u.flag;
            if (value == 1) {
              index = i;
            }
          }
        }
        if (map.values[j].format == generated.mpv_format.MPV_FORMAT_STRING) {
          if (property == 'filename') {
            final value = map.values[j].u.string.cast<Utf8>().toDartString();
            playlist.add(value);
          }
        }
      }
    }
  }

  mpv.mpv_free_node_contents(value.cast());

  calloc.free(name.cast());
  calloc.free(value.cast());

  return _GetPlaylistResult(index, playlist);
}

// --------------------------------------------------
