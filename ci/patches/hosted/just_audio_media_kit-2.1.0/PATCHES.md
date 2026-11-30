# just_audio_media_kit 2.1.0

## Seek lifecycle (architecture redesign H4)

`lib/mediakit_player.dart` makes `seek()` and `load(initialPosition:)` return
only once libmpv reports that the seek **settled**, using the patched media_kit
seek-event queue (`NativePlayer.seekEvents` / `tagNextSeek`, see
`ci/patches/hosted/media_kit-1.2.6/PATCHES.md`):

- Upstream `seek()` awaited `Player.seek` only when the media already reported
  a duration. Before that it stored the position and returned at once; the
  duration listener later fired the seek with `unawaited`. Callers that treat
  the returned future as "landed" (the audiobook controller's `SeekTracker`, the
  manga read-aloud driver) were told the seek had landed while playback was
  still at 0.
- Now every absolute seek is tagged and awaited until the matching
  `NativeSeekEvent` arrives (landed / superseded return normally, failed throws a
  `PlatformException`). `load()` with an initial position returns after that
  seek settles, and the position stream reports the requested position instead
  of the transient start-of-file positions while it waits.
- The seek lifecycle lives in `lib/src/seek_window.dart` (`SeekWindow`, pure
  `dart:async`, unit-tested by
  `fushi/test/third_party/just_audio_media_kit_seek_window_test.dart`). Its
  invariant: every seek ends on every path, and the position stream is held
  only while a seek is pending or settling.
  - Whether a seek can be sent is asked of libmpv (`seekable`, then
    `partially-seekable`), not inferred from the duration: media shorter than
    1 s and streams of unknown length seek as soon as libmpv says so. The window
    re-asks on every "may be seekable now" sign (duration event, buffering
    finished, buffer ready). `seekable == no` fails the seek.
  - A newer seek supersedes a pending one (the older caller returns at once).
  - `load()` (with or without an initial position) and a playlist `jump` end
    the previous media's seeks (`mediaReplaced`); an answer to a probe that was
    in flight across the replacement is dropped, so an old seek is never sent
    into the new media.
  - An open failure (`stream.error` for the current media) fails the pending /
    settling seek and the pending `load()` (upstream left both waiting forever).
    A seek requested after the failure, while libmpv cannot say whether the
    failed media is seekable, fails at once with the same error instead of
    waiting for the next `load()`.
  - `release()` / `dispose()` ends every seek (`close`); later seeks return at
    once.
- While an absolute seek is settling the position stream also keeps reporting
  the requested position (libmpv still reports the pre-seek `time-pos` until
  `MPV_EVENT_PLAYBACK_RESTART`), so nothing observes a pre-seek position after
  `seek()` was called, and the first position after it returns is post-seek.
- Backends without the patched `NativePlayer` fall back to awaiting the command.

Applied by `ci/apply-patches.sh` / `tool/bootstrap.ps1`, pinned to 2.1.0.
Remove when upstream exposes seek completion (and the media_kit seek-event
queue lands upstream); then re-run the audiobook / manga read-aloud seek tests.
