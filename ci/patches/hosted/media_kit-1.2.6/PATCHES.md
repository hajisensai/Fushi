# media_kit 1.2.6

## BUG-3003: Windows debug hot restart

`lib/src/player/native/core/initializer.dart` uses the existing
`InitializerIsolate` backend on Windows debug builds, for both creation and
disposal. libmpv survives Flutter hot restart; a `NativeCallable.listener`
registered by the old isolate does not. Native playback events or reclamation
of the retained player can therefore invoke a deleted Dart callback, including
before the new isolate starts. Clearing the callback only during reclamation
would leave this interval unsafe.

The isolate backend consumes events with `mpv_wait_event` and SendPorts without
giving libmpv a Dart function pointer. Profile/release and other platforms keep
the upstream backend choice. This does not change video rendering or disable
hot restart.

Applied by `ci/apply-patches.sh` / `tool/bootstrap.ps1`, pinned to 1.2.6.
After applying it, cold-start the development app once so all players use the
new backend; hot-reloading into a process with existing NativeCallable players
does not migrate their registrations. Subsequent hot restarts remain supported.
Remove when upstream provides a callback lifetime that remains safe across
Flutter hot restart, then rerun the native isolate-exit regression and the real
Windows video hot-restart reproduction. The separate Windows render-context
teardown risks are not claimed fixed by this patch.

## BUG-3315: value-compared property observation

`lib/src/player/native/player/real.dart` adds
`NativePlayer.observePropertyChanges(property, listener)`. It subscribes with
`MPV_FORMAT_STRING`, so libmpv compares the formatted value in its core and only
emits `MPV_EVENT_PROPERTY_CHANGE` when it actually changes; the string arrives
with the event and the listener runs without any synchronous property read.

Upstream `observeProperty` subscribes with `MPV_FORMAT_NONE`. mpv reports such
subscriptions as changed on every notification (`player/client.c`:
`prop->format == 0` sets `changed = true`), and properties notified on
`MPV_EVENT_TICK` (`sub-start`, `sub-end`, `time-pos`, the frame counters, ...)
are notified once per video frame. Each of those events is answered by a
synchronous `mpv_get_property_string` (it takes the mpv core lock) on the event
isolate before the Dart listener can de-duplicate anything. The graphic
subtitle timing observer hit exactly this: two core-locked reads per frame for
the rest of the player's life.

`observeProperty` is unchanged byte for byte; both methods share the listener
table, so `unobserveProperty` removes either kind. When a value-observed
property becomes unavailable mpv sends one `MPV_FORMAT_NONE` event; the
existing branch handles it (the read returns null and no listener runs).

Regression test: `fushi/test/third_party/media_kit_observe_changes_test.dart`
(real libmpv; `FUSHI_TEST_LIBMPV` or a Windows Debug build). It counts
callbacks for `frame-drop-count` under `vo=null`: the `FORMAT_NONE` control
fires every frame, the value-compared subscription at most twice. Remove when
upstream exposes a typed `observeProperty`.

## BUG-3325: built-in Lua scripts stay off

`lib/src/player/native/player/real.dart` passes
`load-{stats-overlay,console,auto-profiles,select,positioning,commands,context-menu}=no`
as pre-`mpv_initialize` options. The bundled libmpv is built with Lua on Windows
(LuaJIT) and Android (Lua 5.2) so the user mpv script feature (`load-script`,
BUG-2032) works; mpv's `libmpv` profile only disables the OSC, so without these
options every player would also start mpv's own scripts. mpv reads them only
during `mpv_initialize`, which is why they live here and not in Fushi's per-open
properties (`ytdl=no` is set per open by `buildLuaHostBaselineProperties`).
Builds without Lua reject the option names; `Initializer.create` ignores
`mpv_set_option_string` results, so this is a no-op there. Remove only together
with a decision to ship mpv's built-in scripts.

## BUG-3507: property access and commands never block the calling thread

`lib/src/player/native/player/real.dart` adds
`NativePlayer.getPropertyAsync(property)` (same contract as `getProperty`: `''`
when unavailable, throws once disposed) and `NativePlayer.commandWithResult(args)`
(returns libmpv's result code instead of logging it), and routes the public
`setProperty` through `mpv_set_property_async` when `configuration.async` is on
(the default).

Upstream `getProperty` / `setProperty` call `mpv_get_property_string` /
`mpv_set_property_string` synchronously. Both wait for the mpv core lock on the
caller's thread, which in a Flutter app is the UI thread; the `await`s in front
of them are completed futures, so a batch of reads never yields to the event
loop. A user's diagnostic log showed the event loop held for 0.4–0.6 s per
sampling round while the core was busy: Windows could not composite new video
texture frames, so the picture froze while audio kept playing.

The async variants queue `mpv_*_async`; replies arrive as
`MPV_EVENT_GET_PROPERTY_REPLY` / `MPV_EVENT_SET_PROPERTY_REPLY` /
`MPV_EVENT_COMMAND_REPLY` on the event loop. libmpv's contract lets async calls
be reordered against each other (current mpv happens to dispatch them FIFO), so
callers that need ordering await each request before the next. `setProperty`
re-checks `disposed` after its initialization await, and late replies after
`dispose` are not reported as unregistered IDs. `dispose` completes every
pending async request (reads with `''`, writes and `_command` with success,
`commandWithResult` with `MPV_ERROR_UNINITIALIZED`) so no caller waits for a
reply that will never come.

The event loop is serial: it awaits `_handler` before fetching the next event
(the event memory is valid only until then). `_handler` therefore never awaits
an observer listener, a hook body or anything else that can wait for a later
event; listeners run on `_observerChain` and hooks on `_hookChain`, so they may
await async reads, writes and commands (BUG-6223 below).

The event loop itself no longer takes the core lock either:

- `observeProperty` (`MPV_FORMAT_NONE`) answered every event with a synchronous
  `mpv_get_property_string`. A value-observed property (`observePropertyChanges`)
  gets a `FORMAT_NONE` event only when it becomes unavailable, so nothing is read
  (upstream's read returned NULL and no listener ran). A plain `observeProperty`
  subscription queues an async read at event time and runs the listener when the
  reply arrives; a chain keeps listener calls in event order.
- The `on_load` / `on_unload` hook body (`Media.httpHeaders` →
  `http-header-fields`, `Media.start` / `end`, `onLoadHooks` / `onUnloadHooks`)
  read and wrote properties synchronously. It now runs off the event loop
  (`_runHook`, chained) with `mpv_get_property_async` / `mpv_set_property_async`,
  awaiting each reply before the next request, so the hook is released only after
  every write was applied.
- `mpv_hook_add` and `mpv_hook_continue` take the core lock (`lock_core` in
  `player/client.c`) and libmpv has no async variant (mpv 0.39 has no `hook-ack`
  command either), so they run on a helper isolate via `compute`, like upstream's
  `screenshot` / playlist reads. `dispose` waits for in-flight hook releases
  before `mpv_terminate_destroy`; once disposed a pending hook is not released
  (mpv drops a destroyed client's hooks itself).
- `mpv_observe_property` / `mpv_unobserve_property` stay on the calling thread:
  they take only the client's own `ctx->lock`, never the core lock.

Regression tests: `fushi/test/third_party/media_kit_async_property_test.dart`,
`fushi/test/third_party/media_kit_async_hooks_test.dart` (real libmpv;
`FUSHI_TEST_LIBMPV`; the hook test serves a WAV over local HTTP and checks the
header and `Media.start` still reach mpv) and the source guard
`fushi/test/media/video/video_mpv_ui_thread_native_calls_guard_test.dart`.
Remove when upstream stops reading and writing properties synchronously on the
caller's thread.

## BUG-6223: the event loop never awaits listeners or file I/O

`lib/src/player/native/player/real.dart`. `_handler` runs every
`observePropertyChanges` (`MPV_FORMAT_STRING`) listener through the same
ordered `_observerChain` (`_enqueueObserverCall`) that BUG-3507 introduced for
`observeProperty`: the string is copied while the event is valid, the call is
queued in event order, a listener unobserved or replaced before its turn is
skipped, nothing runs after `dispose`, and a throwing read or listener is
printed without breaking the chain. Upstream (and the BUG-3315 patch) awaited
the listener on the event loop, so a listener awaiting `getPropertyAsync` /
`setProperty` / `command` waited for a reply that only the blocked loop could
fetch. That player then never processed another event: `on_load` hooks were
never released, every `open` / write / read awaited forever, and with the
static `NativePlayer.lock` held by the stuck `open` every other player's
locked operations queued behind it. Fushi's music backend hit this after an
automatic track change with exclusive output on (`current-ao` listener reading
`aid`): playback stopped at 0:00 for good with nothing logged.

The `duration` branch no longer awaits `FallbackBitrateHandler.calculateBitrate`
(file I/O for local AAC / M4A / OGG / OPUS / FLAC files) either:
`_resolveFallbackBitrate` runs it beside the loop and publishes the bitrate only
while that media is still current. Upstream also looked the cache up by
`Media.normalizeURI(uri)` but stored the raw uri, so the cache never hit; both
sides use the normalized key now and one computation per key is in flight.

The one remaining await in `_handler` is `await future` on `idle-active`:
`_create` has received all its replies before it subscribes to `idle-active`
and what remains (hook registration on a helper isolate,
`NativeReferenceHolder`) never waits for the event loop or user code; holding
the loop there keeps the following events from being dropped as
pre-initialization (upstream behaviour).

Regression tests: `fushi/test/third_party/media_kit_observer_listener_await_test.dart`
(real libmpv; `FUSHI_TEST_LIBMPV` with its DLL directory on `PATH`: a listener
awaiting `getPropertyAsync` completes and later events keep coming) and the
source guard `fushi/test/third_party/media_kit_event_loop_never_waits_guard_test.dart`
(`_handler` has no other await, `_callback` awaits only the handler, observer
listeners are only called inside `_enqueueObserverCall`). Remove together with
the BUG-3315 / BUG-3507 patches, or when upstream stops awaiting callbacks on
its event loop.

## BUG-4730: libmpv callbacks are detached when the process starts exiting

`lib/src/player/native/core/initializer_native_callable.dart` (otherwise
upstream 1.2.6 apart from formatting) adds
`InitializerNativeCallable.quiesceForProcessExit()`, exposed as
`quiesceNativeCallbacksForProcessExit()` by the new public library
`lib/native_exit.dart`. It clears the libmpv wakeup callback of every live
handle and makes later handles skip registering one. Nothing is disposed or
closed, so commands still work and a later `Player.dispose` stays safe.

The release backend gives libmpv a `NativeCallable.listener` per player and
only unregisters it in `Player.dispose`. An app exit does not dispose players,
and the process can end without reaching Dart's `exit`: on macOS a second quit
request during the exit chain goes through `NSApp terminate`, where the Flutter
engine's `applicationWillTerminate:` shuts the engine down and frees the
callbacks while libmpv's core thread still posts property changes (feedback
H6Vou-6uYX: SIGSEGV at an unmapped address under
`mp_client_send_property_changes`). Fushi calls the entry point synchronously
from `AppExitCoordinator.begin`, the first step of every intentional exit.
`mpv_set_wakeup_callback` takes the lock libmpv holds while invoking the
callback, so no core thread can be inside or reach a Dart callback afterwards.

Regression test: the `quiesce` mode of
`fushi/test/third_party/media_kit_hot_restart_test.dart` (real libmpv: owner
isolate killed without dispose after quiescing; exits `-1073740791` with
`Callback invoked after it has been deleted` without the fix). Remove when
upstream unregisters its callbacks before the engine can free them.

## BUG-5413: libmpv wakeups go through a Dart port

`lib/src/player/native/core/initializer_native_callable.dart` also adds
`InitializerNativeCallable.usePortWakeup(trampoline)`, exposed as
`useNativePortWakeup()` by the new public library `lib/native_wakeup.dart`.
Handles created afterwards give libmpv a native `void (*)(void *d)` trampoline
instead of a `NativeCallable.listener`: `d` points at a calloc'ed
`PortWakeupData { post, port, value }` and the trampoline posts `value` (the
`mpv_handle` address) to `port` with `post` (`NativeApi.postCObject`). The
handle's `ReceivePort` runs the unchanged event drain. `dispose` clears the
libmpv callback first, then closes the port and frees the data; quiescing
works on both kinds. Without `useNativePortWakeup` the upstream callable is
used, as before.

A listener callable is deleted with its isolate, and libmpv's core thread
outlives the isolate whenever it dies without `Player.dispose`. On Android
audio_service destroys the FlutterEngine (`AudioService.onDestroy` ->
`AudioServicePlugin.disposeFlutterEngine`) once the Activity is gone while the
process stays cached, so the next wakeup made the VM abort the process
(feedback Wgbo462Sfc: SIGABRT "Callback invoked after it has been deleted"
about a second after `onTrimMemory(BACKGROUND)`). A port closes with its isolate
and a post to a closed port is dropped. Fushi installs `ffc_port_wakeup` from
fushi_compute (`native/fushi_compute/src/dart_port.rs`) in `main()` before any
player exists.

Regression test: the `port` mode of
`fushi/test/third_party/media_kit_hot_restart_test.dart` (real libmpv: owner
isolate killed with neither quiesce nor dispose, then wakeup / quit; without the
port wakeup the probe aborts with `Callback invoked after it has been
deleted`). Remove when upstream stops handing libmpv isolate-bound callbacks.

## BUG-5027: a locked screenshot holds the player lock for the capture only

`lib/src/player/native/player/real.dart` splits `NativePlayer.screenshot` in
two. `_screenshotRaw` (helper isolate, registered in `_offThreadNativeCalls`
like before) runs `screenshot-raw` and copies the BGRA frame into a
`TransferableTypedData`; only this step runs under `lock` when
`synchronized` is true. `_encodeScreenshot` (a second helper isolate) builds
the JPEG / PNG after the lock is released; it never touches the handle, so
`dispose` does not wait for it. `format: null` still returns the raw BGRA
bytes. `format: 'image/x-fushi-bgra'` (section below) skips both the
`TransferableTypedData` copy and the encode.

Upstream encodes inside the locked section, on the same isolate as the
capture. The pure-Dart encode takes hundreds of ms for a 1080p frame, and
every `play()` / `pause()` / `seek()` queued behind a screenshot waited for
it: mining a card and resuming right away resumed only after the JPEG was
done. The captured frame is unchanged (the capture still runs in lock order).

Regression tests: `fushi/test/third_party/media_kit_screenshot_lock_test.dart`
(real libmpv + ffmpeg: `FUSHI_TEST_LIBMPV`, `FUSHI_TEST_FFMPEG`; a `pause()`
queued right after a JPEG screenshot completes first) and the structural
guard in `fushi/test/media/video/video_mpv_ui_thread_native_calls_guard_test.dart`.
Remove when upstream encodes outside its lock.

## BUG-4911: property writes report libmpv's result

`lib/src/player/native/player/real.dart` adds
`NativePlayer.setPropertyWithResult(property, value)`: the body of the
patched async `setProperty` (BUG-3507), returning the
`MPV_EVENT_SET_PROPERTY_REPLY` error (or the immediate `mpv_set_property_async`
error, or the synchronous `mpv_set_property_string` result when
`configuration.async` is off). `setProperty` now delegates to it and still
returns nothing. Upstream drops the code, so a rejected write (unknown name,
bad value, not settable at runtime) left no trace; Fushi's single batch helper
`setMpvPropertiesInOrder` (`fushi/lib/src/media/video/video_mpv_config.dart`)
logs it. Returns `MPV_ERROR_UNINITIALIZED` when the player got disposed while
waiting for initialization; a write still pending at `dispose` resolves to 0.

Regression test: `fushi/test/media/video/video_mpv_property_batch_test.dart`
(helper contract) and the guard above (`setProperty` delegates, the write
stays async). Remove together with the BUG-3507 property patch.

## BUG-6269: screenshots report libmpv's result

`lib/src/player/native/player/real.dart` adds
`NativePlayer.screenshotWithResult(...)` (same parameters, locking and dispose
contract as `screenshot`), returning a `NativeScreenshotResult`: the bytes,
libmpv's `screenshot-raw` result code and its `mpv_error_string` text.
`screenshot` delegates to it and still returns only the bytes. Upstream drops
the code, so a refused capture (no configured video output, a hardware-decoded
frame libmpv could not download) and "no frame yet" were the same silent
`null`; Fushi's single capture helper
(`fushi/lib/src/media/video/native_frame_capture.dart`) logs the refusal with
`hwdec-current`.

`_screenshotRaw` also allocates the `mpv_command_ret` argument array as
`args.length + 1` pointers ending in `nullptr`. Upstream allocated
`args.join().length` bytes (19 for `screenshot-raw video`), so part of the
NULL terminator libmpv reads lay outside the allocation.

Regression tests: `fushi/test/third_party/media_kit_screenshot_lock_test.dart`
(real libmpv: refused before any video, code `0` with a frame, both
`video` / `subtitles` modes) and the structural guard in
`fushi/test/media/video/video_mpv_ui_thread_native_calls_guard_test.dart`.
Remove when upstream returns the command result.

## Raw BGRA screenshot transform (`image/x-fushi-bgra`)

`lib/src/player/native/player/real.dart`: `screenshot` accepts
`format: 'image/x-fushi-bgra'` together with a `fushiRawTransform` callback
(carried to the capture isolate in `_ScreenshotData.rawTransform`; a missing
callback is an `ArgumentError`). The callback runs inside `_screenshotRaw` on
the capture helper isolate with the `screenshot-raw` frame size, row stride and
a view of mpv's BGRA buffer, before the node is freed — the view is valid only
during the call, so the transform copies what it keeps. Its returned bytes are
the screenshot result as is: no `TransferableTypedData` copy of the whole
frame, no `_encodeScreenshot`. Because it must run before the node is freed it
is part of the capture call, so with `synchronized: true` it runs under `lock`
(both Fushi callers pass `synchronized: false`), and `dispose` waits for it
through `_offThreadNativeCalls` like any capture. Upstream's `null` format
copies the whole frame and drops the dimensions, and the JPEG / PNG formats run
a pure-Dart encode (hundreds of ms per 1080p frame). The smart subtitle mask
(`fushi/lib/src/media/video/smart_subtitle_mask_sampler.dart`) samples frames
continuously during playback and only needs a small RGBA crop: the transform
(`fushi/lib/src/media/video/raw_video_frame.dart`) copies just those rows on
the capture isolate, so no full frame is copied or sent between isolates.
Pause OCR (`VideoPlayerController.captureFrameWithSubtitles`, with
`includeLibassSubtitles: true`) uses the same transform for the whole frame:
`rawVideoFrameRgbaTransform` swaps BGRA to opaque RGBA on the capture isolate
and the pixels go straight to the OCR engines, replacing the `image/png`
encode that took ~0.9 s per 1080p frame (#3828 measurement, ~95% of the
recognition chain). Additive: no existing format changes. Remove if upstream
offers a raw screenshot with dimensions (and a cropped one).

## BUG-4941: the mpv handle is destroyed on a helper isolate

`lib/src/player/native/player/real.dart` runs the delayed
`mpv_terminate_destroy` of `dispose` through `compute` (top-level
`_terminateDestroy`), after the in-flight helper-isolate calls finish, exactly
like `_hookContinue` / `_screenshotRaw`.

`mpv_terminate_destroy` blocks until the mpv core thread has exited
(`mp_destroy_client` in `player/client.c`: `mp_dispatch_lock`, then
`mp_thread_join`). Upstream calls it on the isolate that disposed the player,
i.e. the Flutter UI isolate, which on Android is the platform main thread. With
the core stuck on a stream that never opens (`Failed to recognize file
format`), feedback wcOJwX-sHh got two ANRs whose main-thread stacks sat in
`pthread_join` and `pthread_cond_wait` inside that one libmpv function, under
the same Dart frame.

Regression test: the source guard
`fushi/test/media/video/video_mpv_ui_thread_native_calls_guard_test.dart`
(`destroys the mpv handle off the UI thread`). Remove when upstream stops
destroying the handle on the caller's thread.

## Seek lifecycle events (architecture redesign H4)

`lib/native_seek.dart` (new) and `lib/src/player/native/player/real.dart` add
`NativePlayer.seekEvents`: what became of each absolute `seek` command, as
libmpv reported it on the handle's own event queue.

libmpv already delivers, in order and on the queue media_kit drains: the reply
to every async command, `MPV_EVENT_SEEK` when the core starts executing the
queued seek, and `MPV_EVENT_PLAYBACK_RESTART` when playback has reinitialised
at the new position (paused or not). Upstream drops all three. Without them the
app could only guess "has this seek landed" from the polled `time-pos`, which
still shows the pre-seek value until the seek lands and never moves while
paused; it kept four separate tick-quota guards for that (BUG-179 / 378 / 796 /
1288 / 2731 / 3313 / 3488).

`NativeSeekPipeline` attributes the events: a restart settles a command only if
a `MPV_EVENT_SEEK` came after that command's reply (several queued absolute
seeks collapse into one; a restart between a reply and the next seek event
still belongs to the previous seek). Every command is settled by exactly one
event: when several queued absolute seeks collapse into one, the earlier ones
are reported as `superseded` (oldest first) right before the restart of the one
that ran, whether that later command was tagged or not (a progress-bar drag or
the resume-from-background decode refresh sends untagged seeks; without this a
tagged request merged into one of them would never be settled). A rejected command, or a file replaced /
closed before the seek ran (`MPV_EVENT_START_FILE` / `MPV_EVENT_END_FILE`,
dispose), is reported as failed. The landing position is read with a queued
`time-pos` request after the restart, never a blocking `mpv_get_property` from
the event handler. No second mpv client is created: the main queue has the
events, so an independent weak-client queue is unnecessary.

Every event names the request it is about, never just a position. A caller
that wants to follow its own seek calls `NativePlayer.tagNextSeek(tag)` right
before `seek()`; the tag is claimed synchronously at `seek()` entry and comes
back on that command's `NativeSeekEvent.tag`, together with a per-player
`serial`. Two seeks to the same millisecond are therefore distinguishable, and
a failure of an older request cannot be mistaken for the newer one (the app
reconciles with `identical(request, event.tag)`). A `MPV_EVENT_PLAYBACK_RESTART`
that belongs to no tracked command (relative seek, file start, track switch) is
still emitted as landed with `serial == null` / `tag == null`: it is the "a new
frame is on screen" signal the paused-frame OCR overlay waits for instead of a
retry timer.

Nothing upstream changes behaviour: `seek()` sends the same command, the two
extra event ids were previously ignored, and `seekEvents` / `tagNextSeek` are
new API.

Regression tests: `fushi/test/third_party/media_kit_seek_events_test.dart`
(real libmpv; `FUSHI_TEST_LIBMPV` with its DLL directory on `PATH`, or a
Windows Debug build) and the pure pipeline cases in
`fushi/test/media/video/seek_tracker_test.dart`. Remove when upstream exposes
seek / playback-restart events.

## BUG-6302: no sidecar auto-loading

`lib/src/player/native/player/real.dart` adds `sub-auto=no` and
`cover-art-auto=no` to the properties set on every player at creation. libmpv's
defaults (`exact`) attach files named like the media: a `song.lrc` FFmpeg cannot
parse (NetEase exports start with JSON lines) logs `Can not open external file`
at error level, which `stream.error` reports exactly like a media that failed to
open -- the music player showed "playback failed" and `just_audio_media_kit`
failed the load. Fushi attaches every external track explicitly (`sub-add`,
`audio-add`, `video-add`), so the default belongs here, where it also covers
players created by third-party packages, and not in each backend.

Regression test: `fushi/test/third_party/media_kit_sidecar_autoload_test.dart`
(real libmpv; `FUSHI_TEST_LIBMPV` or a Windows Debug build). Keep unless
upstream makes auto-loading opt-in.

## BUG-7044: `completed` follows `eof-reached` back to false

`lib/src/player/native/player/real.dart` only handled `eof-reached` = true.
`PlayerState.completed` was cleared by `seek()` / `open()` alone, so playback
that left the end any other way kept it set, and the next `play()` /
`playOrPause()` restarted from zero. A Blu-ray menu does exactly that: its
one-second clip ends without pausing, then the disc VM starts the movie inside
the same load. `_onEndOfFileLeft` now clears `completed` when mpv reports
`eof-reached` = false, and restores `playing` when mpv never paused at the end
(no `pause` change arrives in that case). Pressing play while really at the end
still restarts the media.

Regression test: `fushi/test/third_party/media_kit_eof_left_test.dart` (real
libmpv). Remove when upstream handles `eof-reached` = false.
