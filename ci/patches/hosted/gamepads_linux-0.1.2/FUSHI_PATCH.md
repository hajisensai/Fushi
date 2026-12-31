# Fushi Linux gamepad startup-crash patch

`linux/gamepads_linux_plugin.cc`: the plugin starts its connection listener on a
detached `std::thread` (`event_loop_start`). Upstream's
`connection_listener::listen` throws `std::runtime_error` when `/dev/input/`
cannot be opened or watched — containers, Flatpak / Snap sandboxes without
device access, users not allowed to read input devices. An exception escaping a
thread entry calls `std::terminate`, so the **entire app aborted at startup**
(`terminate called after throwing an instance of 'std::runtime_error' / what():
Error reading existing connections`, reproduced in a Debian trixie container
running the release bundle). The patch wraps the listener in `try/catch` and
logs `Gamepad support disabled: ...`; the app runs on without gamepads, same as
a machine that simply has none plugged in.

Drop this patch once upstream catches the error (or stops throwing) itself.

## Controller lifecycle patch (OnotMzNmJ-)

Same class as the Windows "pad dead after a Bluetooth reconnect" report: the
backend must survive a controller disappearing and coming back, and every
press it reported must get its release. Upstream broke this in four places:

- `linux/connection_listener.cc`: `_wait_for_connections` did `break` on the
  first inotify name that is not `js*`. A (re)connecting controller creates
  `eventN` in the same burst as `jsN`, so whenever `eventN` came first the
  `jsN` arrival was dropped and the pad stayed dead until replugged. It also
  dereferenced an empty event type. Now every event in the batch is walked.
- `linux/gamepad.{h,cc}`: `listen` ignored `read()`'s result and forwarded the
  never-filled `js_event` in a tight loop once the device was gone (garbage
  presses, and an exception from the type parser on a detached thread =
  `std::terminate`). It now stops on `ENODEV` / short reads, and before
  returning reports a release for every button / axis still away from rest
  (axis rest values come from the driver's `JS_EVENT_INIT` burst — a trigger
  rests at its minimum, not 0).
- `linux/gamepads_linux_plugin.cc`: entries were held by value in a
  `std::map` and the reader got a raw pointer into it; a disconnect `erase`d
  the entry under the running reader (use-after-free), `alive` was a plain
  `bool` shared across threads, and `gamepads[key]` inserted empty entries on
  lookup. Entries are now `shared_ptr`-owned by registry and reader, `alive` is
  atomic, the registry is mutex-guarded, and channel calls are marshalled to
  the GLib main loop (`g_main_context_invoke_full`) instead of being made from
  the reader thread.

Drop with the rest of this overlay once upstream fixes the same points.

## Absolute pointers are not gamepads (BUG-7016)

`linux/gamepad_filter.h`, used by `open_gamepad`: the kernel gives a
`/dev/input/jsN` to every device with absolute X / Y, so the USB tablet of a
virtual machine (and some graphics tablets) was opened as a controller and its
pointer position arrived as a stick held in a corner; with focus navigation on,
the focus was pushed up / left every repeat interval. Nodes that have mouse or
pen buttons and no joystick / gamepad button are now left alone.
