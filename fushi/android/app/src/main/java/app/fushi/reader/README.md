# Android Native Code

## Language Convention

This directory contains both Java and Kotlin files. The split is historical:

- **Java (13 files + 4 constant classes):** Original activities, services, and
  channel handlers. All new Java code should match the existing style.
- **Kotlin:** newer files such as `PopupDictFlutterActivity.kt` /
  `PopupEngineHolder.kt` (the `:popup` Flutter popup) and the screen-OCR helpers.

**Convention for new files:** Use Kotlin. Java files are not being migrated
proactively — migration only happens when a file needs significant rework for
other reasons.

## Constant Classes (`constants/`)

Shared constants are centralized here:

- `ChannelNames.java` / `FushiEngineChannels.java` — GENERATED from the channel
  manifest `fushi/tool/platform_channels/manifest.dart` (`dart tool/gen_platform_channels.dart`),
  together with the Dart counterpart `packages/fushi_platform/lib/src/channels/channel_constants.dart`
  (`FushiChannels`, imported as `package:fushi_platform/fushi_channels.dart`). Never edit by hand.
- `PreferenceKeys.java` — SharedPreferences key strings. These name the same
  keys the Flutter side persists, so renames must be coordinated.
- `FloatingColors.java` — ARGB color values for the floating overlay services
  (native-only, no counterpart).
- `NotificationIds.java` — Foreground-service notification + channel IDs
  (native-only, no counterpart).

## Architecture

- `MainActivity.java` — Main Flutter activity; registers all MethodChannels.
- `BaseFloatingService.java` — Abstract base for floating overlay windows.
  - `FloatingDictService.java` — Clipboard dictionary overlay (free drag).
  - `FloatingLyricService.java` — Audiobook lyric overlay (vertical drag, lockable).
- `FloatingDictTile.java` — Quick-settings tile that toggles the dict overlay.
- `FloatingDictPluginRegistrant.java` — Registers plugins for the floating engine.
- `DictAccessibilityService.java` — Accessibility-based text lookup.
- `PopupDictFlutterActivity.kt` + `PopupEngineHolder.kt` — External lookup
  popup (`:popup` process, warm Flutter engine running `popupMain`; lookups go
  through the same Dart FFI path as the main app). The former native WebView
  popup (`PopupDictActivity` / `PopupDbReader` / JNI bridge) has been removed.
- `TtsChannelHandler.java` — TTS + audio extraction channel.
- `AnkiChannelHandler.java` + `AnkiDroidHelper.java` — AnkiDroid API bridge.
- `FushiFileProvider.java` — FileProvider for sharing exported files.
- `IconSwitchHelper.java` — Runtime launcher-icon alias switching.

## Cross-Language Sync Points

When changing any of the following, update both sides in the same change:

| Native (this dir)        | Dart / Drift counterpart                         |
|--------------------------|--------------------------------------------------|
| `ChannelNames.java`      | generated with `FushiChannels` (fushi_platform) |
