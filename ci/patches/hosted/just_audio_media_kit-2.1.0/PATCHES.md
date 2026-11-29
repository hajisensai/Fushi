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
  `PlatformException`). A seek requested before the media is seekable waits in
  a `_DeferredSeek` whose completer the caller awaits; a newer deferred request
  supersedes it. `load()` with an initial position returns after that seek
  settles, and the position stream reports the requested position instead of
  the transient start-of-file positions while it waits.
- While an absolute seek is settling the position stream also keeps reporting
  the requested position (libmpv still reports the pre-seek `time-pos` until
  `MPV_EVENT_PLAYBACK_RESTART`), so nothing observes a pre-seek position after
  `seek()` was called, and the first position after it returns is post-seek.
- Backends without the patched `NativePlayer` fall back to awaiting the command.

Applied by `ci/apply-patches.sh` / `tool/bootstrap.ps1`, pinned to 2.1.0.
Remove when upstream exposes seek completion (and the media_kit seek-event
queue lands upstream); then re-run the audiobook / manga read-aloud seek tests.
