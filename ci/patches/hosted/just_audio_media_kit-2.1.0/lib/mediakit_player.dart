// Fushi overlay for just_audio_media_kit 2.1.0. See the accompanying PATCHES.md.
// Keep the original just_audio_media_kit license supplied with this package.
library just_audio_media_kit;

import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;

import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit/native_seek.dart';
import 'src/seek_window.dart';
import 'src/set_property.dart';

/// An [AudioPlayerPlatform] which wraps `package:media_kit`'s [Player]
class MediaKitPlayer extends AudioPlayerPlatform {
  static const kErrorCode = 1;

  /// `package:media_kit`'s [Player]
  late final Player _player;

  /// The subscriptions that have to be disposed
  late final List<StreamSubscription> _streamSubscriptions;

  final _readyCompleter = Completer<void>();

  /// Completes when the player is ready
  Future<void> ready() => _readyCompleter.future;

  static final _logger = Logger('MediaKitPlayer');

  final _eventController = StreamController<PlaybackEventMessage>.broadcast();
  final _dataController = StreamController<PlayerDataMessage>.broadcast();

  ProcessingStateMessage _processingState = ProcessingStateMessage.idle;
  Duration _bufferedPosition = Duration.zero;
  Duration _position = Duration.zero;
  Duration? _duration;
  bool _playing = false;
  bool _mediaOpened = false;
  int? _errorCode;
  String? _errorMessage;
  Completer<Duration?>? _loadCompleter;

  /// The index that's currently playing
  int _currentIndex = 0;

  /// Fushi patch (seek lifecycle): every absolute seek ([seek] and
  /// [LoadRequest.initialPosition]) goes through this window. `seek()` /
  /// `load()` return once libmpv reports the seek settled; a seek requested
  /// before the media is seekable waits for it (libmpv's `seekable`, not the
  /// duration); and every seek also ends when the media is replaced, fails to
  /// open, turns out not to be seekable, or the player is released. While a
  /// seek is pending or settling libmpv still reports the pre-seek time-pos,
  /// so the position stream keeps reporting the requested position.
  late final SeekWindow _seeks = SeekWindow(
    send: _seekUntilSettled,
    probe: _probeSeekable,
    failure: (String message) =>
        PlatformException(code: 'seek_failed', message: message),
  );

  Media? get _currentMedia {
    var medias = _player.state.playlist.medias;
    if (medias.isEmpty) return null;
    return medias[_player.state.playlist.index];
  }

  MediaKitPlayer(super.id) {
    _player = Player(
      configuration: PlayerConfiguration(
        pitch: JustAudioMediaKit.pitch,
        protocolWhitelist: JustAudioMediaKit.protocolWhitelist,
        title: JustAudioMediaKit.title,
        bufferSize: JustAudioMediaKit.bufferSize,
        logLevel: JustAudioMediaKit.mpvLogLevel,
        ready: () => _readyCompleter.complete(),
      ),
    );

    if (JustAudioMediaKit.prefetchPlaylist) {
      setProperty(_player, 'prefetch-playlist', 'yes');
    }

    _streamSubscriptions = [
      _player.stream.duration.listen((duration) {
        if (_currentMedia?.extras?['overrideDuration'] != null) return;

        _updateDuration(duration);
        _updatePlaybackEvent();
        // Fushi patch (seek lifecycle): the media may be seekable now.
        unawaited(_seeks.poke());
      }),
      _player.stream.position.listen((position) {
        // Fushi patch (seek lifecycle): while a deferred seek waits for the
        // media to become seekable, libmpv still reports the start of the file;
        // while an absolute seek is settling it still reports the pre-seek
        // time-pos. Keep reporting the requested position instead of either.
        if (_seeks.holdsPosition) return;
        _position = position;
        final start = _currentMedia?.start;
        if (start != null) _position -= start;
        if (_position < Duration.zero) _position = Duration.zero;
        _updatePlaybackEvent();
      }),
      _player.stream.buffering.listen((isBuffering) {
        final start = _currentMedia?.start;
        if (!isBuffering && start != null && _bufferedPosition <= start) {
          // Not ready yet, will be triggered by _player.stream.buffer
          return;
        }
        if (_processingState == ProcessingStateMessage.loading) {
          if (!isBuffering && _mediaOpened) {
            _processingState = ProcessingStateMessage.ready;
            if (_loadCompleter?.isCompleted != true) {
              _loadCompleter?.complete(_duration);
            }
          }
        } else if (_processingState != ProcessingStateMessage.completed ||
            isBuffering) {
          _processingState = isBuffering
              ? ProcessingStateMessage.buffering
              : ProcessingStateMessage.ready;
          if (_duration == null) {
            _updateDuration(_player.state.duration);
          }
        }
        _errorCode = null;
        _errorMessage = null;
        _updatePlaybackEvent();
        // Fushi patch (seek lifecycle): streams of unknown duration never report
        // one; finishing buffering is the other sign the media opened.
        if (!isBuffering) unawaited(_seeks.poke());
      }),
      _player.stream.buffer.listen((buffer) {
        _bufferedPosition = buffer;
        // Detect ready for clipping audio source
        final start = _currentMedia?.start;
        if (!_player.state.buffering &&
            _mediaOpened &&
            start != null &&
            _bufferedPosition > start) {
          _processingState = ProcessingStateMessage.ready;
          if (_loadCompleter?.isCompleted != true) {
            _loadCompleter?.complete(_duration);
          }
          unawaited(_seeks.poke());
        }
        _updatePlaybackEvent();
      }),
      _player.stream.volume.listen((volume) {
        _dataController.add(PlayerDataMessage(volume: volume / 100.0));
      }),
      _player.stream.completed.listen((completed) {
        _bufferedPosition = _position = Duration.zero;
        if (completed &&
            // is at the end of the [Playlist]
            _currentIndex == _player.state.playlist.medias.length - 1 &&
            // is not looping (technically this shouldn't be fired if the player is looping)
            _player.state.playlistMode == PlaylistMode.none) {
          _processingState = ProcessingStateMessage.completed;
        }
        _errorCode = null;
        _errorMessage = null;

        _updatePlaybackEvent();
      }),
      _player.stream.error.listen((error) {
        final errorUri = RegExp(r'Failed to open (.*)\.').firstMatch(error)?[1];
        if (errorUri == null || errorUri == _currentMedia?.uri) {
          _processingState = ProcessingStateMessage.idle;
          _errorCode = kErrorCode;
          _errorMessage = error;
          // Fushi patch (seek lifecycle): the media will never become seekable;
          // the seek waiting for it fails, and so does the load waiting for it
          // to open (upstream left both pending forever).
          _seeks.mediaFailed(error);
          final Completer<Duration?>? loading = _loadCompleter;
          if (loading != null && !loading.isCompleted) {
            loading.completeError(
              PlatformException(code: '$kErrorCode', message: error),
            );
          }
          _updatePlaybackEvent();
        }
        _logger.severe('ERROR OCCURRED: $error');
      }),
      _player.stream.playlist.listen((playlist) {
        if (_currentIndex != playlist.index) {
          _bufferedPosition = _position = Duration.zero;
          _currentIndex = playlist.index;
        }
        _duration = _currentMedia?.extras?['overrideDuration'];
        _updatePlaybackEvent();
      }),
      _player.stream.playlistMode.listen((playlistMode) {
        _dataController.add(
          PlayerDataMessage(loopMode: _playlistModeToLoopMode(playlistMode)),
        );
      }),
      _player.stream.pitch.listen((pitch) {
        _dataController.add(PlayerDataMessage(pitch: pitch));
      }),
      _player.stream.rate.listen((rate) {
        _dataController.add(PlayerDataMessage(speed: rate));
      }),
      _player.stream.log.listen((event) {
        // ignore: avoid_print
        print("MPV: [${event.level}] ${event.prefix}: ${event.text}");
      }),
    ];
  }

  void _updateDuration(Duration duration) {
    final start = _currentMedia?.start;
    final end = _currentMedia?.end;
    if (end != null) duration = end;
    if (start != null) duration -= start;
    _duration = duration;
  }

  PlaylistMode _loopModeToPlaylistMode(LoopModeMessage loopMode) {
    return switch (loopMode) {
      LoopModeMessage.off => PlaylistMode.none,
      LoopModeMessage.one => PlaylistMode.single,
      LoopModeMessage.all => PlaylistMode.loop,
    };
  }

  LoopModeMessage _playlistModeToLoopMode(PlaylistMode playlistMode) {
    return switch (playlistMode) {
      PlaylistMode.none => LoopModeMessage.off,
      PlaylistMode.single => LoopModeMessage.one,
      PlaylistMode.loop => LoopModeMessage.all,
    };
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream =>
      _eventController.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream =>
      _dataController.stream;

  /// Updates the playback event
  void _updatePlaybackEvent() {
    _eventController.add(
      PlaybackEventMessage(
        processingState: _processingState,
        updateTime: DateTime.now(),
        updatePosition: _position,
        bufferedPosition: _bufferedPosition,
        duration: _duration,
        icyMetadata: null,
        currentIndex: _currentIndex,
        androidAudioSessionId: null,
        errorCode: _errorCode,
        errorMessage: _errorMessage,
      ),
    );
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _logger.finest('load(${request.toMap()})');
    // Fushi patch (seek lifecycle): seeks of the previous media end here.
    _seeks.mediaReplaced();
    _mediaOpened = false;
    _loadCompleter = Completer();
    _currentIndex = request.initialIndex ?? 0;
    _bufferedPosition = Duration.zero;
    _position = Duration.zero;
    _duration = null;
    _processingState = ProcessingStateMessage.loading;
    _errorCode = null;
    _errorMessage = null;
    _updatePlaybackEvent();

    if (request.audioSourceMessage is ConcatenatingAudioSourceMessage) {
      final audioSource =
          request.audioSourceMessage as ConcatenatingAudioSourceMessage;
      final playable = Playlist(
        audioSource.children.map(_convertAudioSourceIntoMediaKit).toList(),
        index: _currentIndex,
      );

      await _player.open(playable, play: _playing);
    } else {
      final playable = _convertAudioSourceIntoMediaKit(
        request.audioSourceMessage,
      );
      _logger.finest('playable is ${playable.toString()}');
      await _player.open(playable, play: _playing);
    }
    _mediaOpened = true;

    Future<void>? initialSeek;
    if (request.initialPosition != null) {
      _position = request.initialPosition!;
      initialSeek = _seeks.seek(request.initialPosition!);
    }

    _updatePlaybackEvent();
    final Duration? duration;
    try {
      duration = await _loadCompleter?.future;
    } catch (_) {
      // The open failed: the initial seek ended with it (mediaFailed); its
      // error is the same failure, reported once through this rethrow.
      await initialSeek?.catchError((Object _) {});
      rethrow;
    }
    // Fushi patch (seek lifecycle): the load is done when playback is at the
    // initial position, not when the file merely opened at 0.
    await initialSeek;
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _playing = true;
    if (_mediaOpened) {
      await _player.play();
    }
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _playing = false;
    if (_mediaOpened) {
      await _player.pause();
    }
    return PauseResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) {
    return _player
        .setVolume(request.volume * 100.0)
        .then((value) => SetVolumeResponse());
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) {
    return _player.setRate(request.speed).then((_) => SetSpeedResponse());
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) =>
      _player.setPitch(request.pitch).then((_) => SetPitchResponse());

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    await _player.setPlaylistMode(_loopModeToPlaylistMode(request.loopMode));
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async {
    bool shuffling = request.shuffleMode != ShuffleModeMessage.none;
    await _player.setShuffle(shuffling);

    _dataController.add(
      PlayerDataMessage(
        shuffleMode: shuffling
            ? ShuffleModeMessage.all
            : ShuffleModeMessage.none,
      ),
    );
    return SetShuffleModeResponse();
  }

  /// Fushi patch (seek lifecycle): whether libmpv can seek in the current
  /// media — `seekable`, or `partially-seekable` (a stream libmpv can seek
  /// within its cache). `null` while nothing is opened or libmpv has no answer
  /// yet (the file is still loading). Backends without libmpv properties (not
  /// the NativePlayer) can seek once the media opened.
  Future<bool?> _probeSeekable() async {
    if (!_mediaOpened) return null;
    final Object? platform = _player.platform;
    if (platform is! NativePlayer) return true;
    final String seekable = await platform.getPropertyAsync('seekable');
    if (seekable == 'yes') return true;
    final String partially = await platform.getPropertyAsync(
      'partially-seekable',
    );
    if (partially == 'yes') return true;
    if (seekable == 'no') return false;
    return null;
  }

  /// Fushi patch (seek lifecycle): send an absolute seek and wait until libmpv
  /// settles that very command (landed / failed / superseded), matched by tag.
  /// Backends without seek events (not the patched NativePlayer) fall back to
  /// awaiting the command.
  Future<void> _seekUntilSettled(Duration position) async {
    final Object? platform = _player.platform;
    if (platform is! NativePlayer) {
      await _player.seek(position);
      return;
    }
    final Object tag = Object();
    final Future<NativeSeekEvent> settled = platform.seekEvents.firstWhere(
      (NativeSeekEvent e) => identical(e.tag, tag),
    );
    // The window may end this seek first (new media / release); the event
    // then arrives with nobody waiting for it.
    settled.ignore();
    platform.tagNextSeek(tag);
    await _player.seek(position);
    final NativeSeekEvent event = await settled;
    if (event.phase == NativeSeekPhase.failed) {
      throw PlatformException(
        code: 'seek_failed',
        message: 'libmpv did not perform the seek to $position',
      );
    }
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _logger.finest('seek(${request.toMap()})');
    if (request.index != null) {
      // Fushi patch (seek lifecycle): another playlist item is another media;
      // seeks still pending for the current one end here.
      _seeks.mediaReplaced();
      await _player.jump(request.index!);
      if (!_playing) await _player.pause();
    }

    final position = request.position;
    if (position != null) {
      _position = position;

      final start = _currentMedia?.start;
      var nativePosition = position;
      if (start != null) nativePosition += start;
      // Fushi patch (seek lifecycle): return only once the seek ended (libmpv
      // reported MPV_EVENT_PLAYBACK_RESTART for this command, or the window
      // ended it: see [SeekWindow]), also when it had to wait for the media to
      // become seekable.
      await _seeks.seek(nativePosition);
    } else {
      _position = Duration.zero;
    }

    // reset position on seek
    _updatePlaybackEvent();
    return SeekResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest request,
  ) async {
    // _logger.fine('concatenatingInsertAll(${request.toMap()})');
    for (final source in request.children) {
      await _player.add(_convertAudioSourceIntoMediaKit(source));

      final length = _player.state.playlist.medias.length;

      if (length == 0 || length == 1) continue;

      if (request.index < (length - 1) && request.index >= 0) {
        await _player.move(length, request.index);
      }
    }

    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
    ConcatenatingRemoveRangeRequest request,
  ) async {
    for (var i = request.startIndex; i < request.endIndex; i++) {
      await _player.remove(request.startIndex);
    }

    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
    ConcatenatingMoveRequest request,
  ) {
    return _player
        .move(
          request.currentIndex,
          // not sure why, but apparently there's an underlying difference between just_audio's move implementation
          // and media_kit, so let's fix it
          request.currentIndex > request.newIndex
              ? request.newIndex
              : request.newIndex + 1,
        )
        .then((_) => ConcatenatingMoveResponse());
  }

  /// Release the resources used by this player.
  Future<void> release() async {
    _logger.info('releasing player resources');
    // Fushi patch (seek lifecycle): no seek outlives the player.
    _seeks.close();
    _mediaOpened = false;
    await _player.dispose();
    // cancel all stream subscriptions
    for (final StreamSubscription subscription in _streamSubscriptions) {
      unawaited(subscription.cancel());
    }
    _streamSubscriptions.clear();
  }

  /// Converts an [AudioSourceMessage] into a [Media] for playback
  Media _convertAudioSourceIntoMediaKit(AudioSourceMessage audioSource) {
    switch (audioSource) {
      case final UriAudioSourceMessage uriSource:
        return Media(uriSource.uri, httpHeaders: audioSource.headers);

      // removed because it doesn't seem to be actually working.
      // Related media-kit issue: https://github.com/media-kit/media-kit/issues/28
      // case final SilenceAudioSourceMessage silenceSource:
      //   // from https://github.com/bleonard252/just_audio_mpv/blob/main/lib/src/mpv_player.dart#L137
      //   return Media(
      //     'av://lavfi:anullsrc=d=${silenceSource.duration.inMilliseconds}ms',
      //     extras: {'overrideDuration': silenceSource.duration},
      //   );

      case final ClippingAudioSourceMessage clippingSource:
        return Media(
          clippingSource.child.uri,
          start: clippingSource.start,
          end: clippingSource.end,
        );

      default:
        throw UnsupportedError(
          '${audioSource.runtimeType} is currently not supported',
        );
    }
  }
}
