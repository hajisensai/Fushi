# Fushi macOS gamepad disconnect patch (OnotMzNmJ-)

`macos/Classes/GamepadsListener.swift` + `GamepadsDarwinPlugin.swift`: a
controller that disconnects mid-press (powers itself off, Bluetooth link
drops) never reports the release — GameController sends no final value, and
upstream simply dropped the pad from its list. The Dart side folds every
event into one frame state, so that button / stick stayed latched (stuck
auto-repeat, pinned stick) even after the pad came back.

The plugin now remembers, per controller, every key whose last reported value
is not at rest, and the listener tells it about a controller right before
dropping it; those keys are reported once more with value 0. Same contract as
the Windows (`packages/gamepads_windows`), Linux (`gamepads_linux` overlay) and
iOS (`packages/gamepads_ios`) backends: every press reported to Dart gets its
release.

Drop this patch once upstream reports releases on disconnect itself.
