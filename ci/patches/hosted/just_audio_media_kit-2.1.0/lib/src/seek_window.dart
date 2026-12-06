// Fushi overlay for just_audio_media_kit 2.1.0. See the accompanying PATCHES.md.
// Keep the original just_audio_media_kit license supplied with this package.
//
// Pure Dart (only dart:async): the seek lifecycle of `MediaKitPlayer` is kept
// here so it can be unit-tested without libmpv
// (fushi/test/third_party/just_audio_media_kit_seek_window_test.dart).
import 'dart:async';

/// The life of the absolute seeks of one `MediaKitPlayer` (Fushi patch, seek
/// lifecycle).
///
/// Every seek ends — its future completes and the position stream is released
/// again — on every path:
///
/// - it lands / fails / is superseded as libmpv reports it ([send]);
/// - it waited for the media to become seekable and the media turned out not
///   to be seekable ([poke] gets `false` from [probe]): it fails;
/// - a newer seek replaced it while it waited: it completes (superseded);
/// - the media was replaced ([mediaReplaced], `load()`): it completes
///   (superseded), also when libmpv was still settling it;
/// - opening the media failed ([mediaFailed]): it fails; a seek requested
///   after that, while libmpv still cannot say whether the failed media is
///   seekable, fails at once with the same error instead of waiting for the
///   next `load()` (a media that failed to open never becomes seekable);
/// - the player was released ([close]): it completes.
///
/// Whether the media can be seeked is asked from the backend ([probe]: libmpv's
/// `seekable` / `partially-seekable`), not guessed from the duration, so media
/// shorter than one second and streams of unknown duration seek too.
class SeekWindow {
  SeekWindow({
    required Future<void> Function(Duration position) send,
    required Future<bool?> Function() probe,
    required Object Function(String message) failure,
  }) : _send = send,
       _probe = probe,
       _failure = failure;

  /// Sends one absolute seek and completes when the backend settles it
  /// (throws when the backend reports it failed).
  final Future<void> Function(Duration position) _send;

  /// Whether the current media can be seeked: `true` / `false`, or `null`
  /// while that is not known yet (nothing opened, still loading).
  final Future<bool?> Function() _probe;

  /// The error a seek fails with when it cannot be performed.
  final Object Function(String message) _failure;

  DeferredSeek? _deferred;
  Object? _settling;
  Completer<void>? _abort;
  int _generation = 0;
  bool _probing = false;
  bool _pokedWhileProbing = false;
  bool _closed = false;

  /// Opening the current media failed ([mediaFailed]); cleared when the media
  /// is replaced.
  Object? _mediaError;

  /// A seek is pending or settling: the backend still reports positions from
  /// before it, so the player keeps reporting the requested position.
  bool get holdsPosition => _deferred != null || _settling != null;

  /// Requests an absolute seek to [position]. The future completes when the
  /// seek ends (see the class documentation); it throws when the seek failed.
  Future<void> seek(Duration position) {
    if (_closed) return Future<void>.value();
    _deferred?.supersede();
    final DeferredSeek request = _deferred = DeferredSeek(position);
    unawaited(poke());
    return request.done;
  }

  /// The media may have become seekable (it opened, reported a duration,
  /// finished buffering): ask [probe] and run, fail or keep waiting with the
  /// pending seek.
  Future<void> poke() async {
    if (_deferred == null || _closed) return;
    if (_probing) {
      _pokedWhileProbing = true;
      return;
    }
    final int generation = _generation;
    bool? seekable;
    _probing = true;
    try {
      seekable = await _probe();
    } catch (_) {
      // The backend could not answer (disposed mid-call): treat as not known
      // yet; mediaReplaced / close end the pending seek.
      seekable = null;
    } finally {
      _probing = false;
    }
    final bool again = _pokedWhileProbing;
    _pokedWhileProbing = false;
    if (generation != _generation || _closed) return;
    final DeferredSeek? request = _deferred;
    if (request == null) return;
    if (seekable == null) {
      final Object? failed = _mediaError;
      if (failed != null) {
        // The media failed to open: its seekability will never become known.
        _deferred = null;
        request.fail(failed);
        return;
      }
      if (again) unawaited(poke());
      return;
    }
    _deferred = null;
    if (seekable) {
      unawaited(request.run(_settle));
    } else {
      request.fail(_failure('the media is not seekable'));
    }
  }

  Future<void> _settle(Duration position) async {
    final Object token = Object();
    _settling = token;
    final Completer<void> abort = _abort ??= Completer<void>();
    // Nobody may be listening when it is completed with an error.
    abort.future.ignore();
    try {
      await Future.any<void>(<Future<void>>[_send(position), abort.future]);
    } finally {
      // A newer seek owns the window now; only the latest one closes it.
      if (identical(_settling, token)) _settling = null;
    }
  }

  /// The media is being replaced (`load()`): the pending seek and the one
  /// libmpv may still be settling belong to the old media; both end as
  /// superseded, and seekability is unknown again.
  void mediaReplaced() {
    _mediaError = null;
    _end(null);
  }

  /// Opening the current media failed: the pending / settling seek fails, and
  /// so does a later one libmpv cannot answer for (see the class
  /// documentation), until the media is replaced.
  void mediaFailed(String message) {
    final Object error = _mediaError = _failure(message);
    _end(error);
  }

  /// The player is released: every seek ends, later ones return at once.
  void close() {
    _mediaError = null;
    _end(null);
    _closed = true;
  }

  void _end(Object? error) {
    _generation++;
    final DeferredSeek? request = _deferred;
    _deferred = null;
    final Completer<void>? abort = _abort;
    _abort = null;
    _settling = null;
    if (error == null) {
      request?.supersede();
      if (abort != null && !abort.isCompleted) abort.complete();
    } else {
      request?.fail(error);
      if (abort != null && !abort.isCompleted) abort.completeError(error);
    }
  }
}

/// A seek waiting for the media to become seekable, and the completer its
/// `seek()` / `load()` caller awaits.
class DeferredSeek {
  DeferredSeek(this.position);

  final Duration position;
  final Completer<void> _done = Completer<void>();

  Future<void> get done => _done.future;

  /// A newer request (or new media) replaced this one before it ran.
  void supersede() {
    if (!_done.isCompleted) _done.complete();
  }

  /// The seek cannot be performed.
  void fail(Object error) {
    if (!_done.isCompleted) _done.completeError(error);
  }

  Future<void> run(Future<void> Function(Duration) seek) async {
    try {
      await seek(position);
      if (!_done.isCompleted) _done.complete();
    } catch (error, stack) {
      if (!_done.isCompleted) _done.completeError(error, stack);
    }
  }
}
