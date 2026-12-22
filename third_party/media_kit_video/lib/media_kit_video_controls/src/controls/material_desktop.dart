/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
// ignore_for_file: non_constant_identifier_names
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'package:media_kit_video/media_kit_video_controls/src/controls/methods/video_state.dart';
import 'package:media_kit_video/media_kit_video_controls/src/controls/extensions/duration.dart';
import 'package:media_kit_video/media_kit_video_controls/src/controls/widgets/video_controls_theme_data_injector.dart';

/// {@template material_desktop_video_controls}
///
/// [Video] controls which use Material design.
///
/// {@endtemplate}
Widget MaterialDesktopVideoControls(VideoState state) {
  return const VideoControlsThemeDataInjector(
    child: _MaterialDesktopVideoControls(),
  );
}

/// [MaterialDesktopVideoControlsThemeData] available in this [context].
MaterialDesktopVideoControlsThemeData _theme(BuildContext context) =>
    FullscreenInheritedWidget.maybeOf(context) == null
        ? MaterialDesktopVideoControlsTheme.maybeOf(context)?.normal ??
            kDefaultMaterialDesktopVideoControlsThemeData
        : MaterialDesktopVideoControlsTheme.maybeOf(context)?.fullscreen ??
            kDefaultMaterialDesktopVideoControlsThemeDataFullscreen;

/// Default [MaterialDesktopVideoControlsThemeData].
const kDefaultMaterialDesktopVideoControlsThemeData =
    MaterialDesktopVideoControlsThemeData();

/// Default [MaterialDesktopVideoControlsThemeData] for fullscreen.
const kDefaultMaterialDesktopVideoControlsThemeDataFullscreen =
    MaterialDesktopVideoControlsThemeData();

/// {@template material_desktop_video_controls_theme_data}
///
/// Theming related data for [MaterialDesktopVideoControls]. These values are used to theme the descendant [MaterialDesktopVideoControls].
///
/// {@endtemplate}
class MaterialDesktopVideoControlsThemeData {
  // BEHAVIOR

  /// Whether to display seek bar.
  final bool displaySeekBar;

  /// Whether a skip next button should be displayed if there are more than one videos in the playlist.
  final bool automaticallyImplySkipNextButton;

  /// Whether a skip previous button should be displayed if there are more than one videos in the playlist.
  final bool automaticallyImplySkipPreviousButton;

  /// Modify volume on mouse scroll.
  final bool modifyVolumeOnScroll;

  /// Whether to toggle fullscreen on double press.
  final bool toggleFullscreenOnDoublePress;

  /// Whether to hide mouse on controls removal.(will need to move the mouse to be hidden check issue: https://github.com/flutter/flutter/issues/76622) works on macos without moving the mouse
  final bool hideMouseOnControlsRemoval;

  /// Whether to toggle play and pause on tap.
  final bool playAndPauseOnTap;

  /// Fushi patch (touch on desktop): when true, a tap from a touch / stylus
  /// pointer toggles the controls (like the mobile controls' `onTap`) instead
  /// of play / pause — fingers never hover, so hover is not available to reveal
  /// the bar. Mouse clicks keep [playAndPauseOnTap]. Default false = upstream
  /// behaviour. See [MaterialDesktopTapRouter] and PATCHES.md.
  final bool touchTapTogglesControls;

  /// Fushi patch (touch on desktop): the mobile controls' swipe gestures for
  /// touch / stylus pointers only ([TouchSwipeGestureLayer]); mouse drags never
  /// reach them. Horizontal drag scrubs (needs [horizontalSeekResolver]),
  /// right-half vertical drag sets the volume ([onVolumeChanged]), left-half
  /// vertical drag the brightness ([onBrightnessChanged]). All default off =
  /// upstream behaviour. Same semantics as the mobile theme's fields of the
  /// same names. See PATCHES.md.
  final bool touchSeekGesture;
  final bool touchVolumeGesture;
  final bool touchBrightnessGesture;
  final HorizontalSeekResolver? horizontalSeekResolver;
  final Duration Function()? relativeSeekBasePosition;
  final Widget Function(BuildContext, Duration)? seekIndicatorBuilder;
  final void Function(double)? onVolumeChanged;
  final double Function()? currentVolume;
  final void Function(double)? onBrightnessChanged;
  final double Function()? currentBrightness;
  final double verticalGestureSensitivity;

  /// Keyboards shortcuts.
  final Map<ShortcutActivator, VoidCallback>? keyboardShortcuts;

  /// Whether the controls are initially visible.
  final bool visibleOnMount;

  // GENERIC

  /// Padding around the controls.
  ///
  /// * Default: `EdgeInsets.zero`
  /// * Fullscreen: `MediaQuery.of(context).padding`
  final EdgeInsets? padding;

  /// [Duration] after which the controls will be hidden when there is no mouse movement.
  final Duration controlsHoverDuration;

  /// [Duration] for which the controls will be animated when shown or hidden.
  final Duration controlsTransitionDuration;

  /// Builder for the buffering indicator.
  final Widget Function(BuildContext)? bufferingIndicatorBuilder;

  // BUTTON BAR

  /// Buttons to be displayed in the primary button bar.
  final List<Widget> primaryButtonBar;

  /// Buttons to be displayed in the top button bar.
  final List<Widget> topButtonBar;

  /// Margin around the top button bar.
  final EdgeInsets topButtonBarMargin;

  /// Buttons to be displayed in the bottom button bar.
  final List<Widget> bottomButtonBar;

  /// Margin around the bottom button bar.
  final EdgeInsets bottomButtonBarMargin;

  /// Height of the button bar.
  final double buttonBarHeight;

  /// Size of the button bar buttons.
  final double buttonBarButtonSize;

  /// Color of the button bar buttons.
  final Color buttonBarButtonColor;

  // SEEK BAR

  /// [Duration] for which the seek bar will be animated when the user seeks.
  final Duration seekBarTransitionDuration;

  /// [Duration] for which the seek bar thumb will be animated when the user seeks.
  final Duration seekBarThumbTransitionDuration;

  /// Margin around the seek bar.
  final EdgeInsets seekBarMargin;

  /// Height of the seek bar.
  final double seekBarHeight;

  /// Height of the seek bar when hovered.
  final double seekBarHoverHeight;

  /// Height of the seek bar [Container].
  final double seekBarContainerHeight;

  /// Fushi patch (BUG-1224): how far the seek bar is pushed **down** so that it
  /// rides on the top edge of the bottom button bar (only applied when
  /// [bottomButtonBar] is non-empty). Upstream hard-coded this as
  /// `Transform.translate(offset: Offset(0, 16))`, which made the seek bar's
  /// [seekBarContainerHeight]-tall transparent hit area stick out
  /// `seekBarContainerHeight - 16` above the button bar with no way for the host
  /// to know about it. Fushi's subtitle overlay must lift the subtitle clear of
  /// that hit area (otherwise a click meant for the seek bar is absorbed by the
  /// subtitle's glyph-priority hit test and turns into a dictionary lookup), so
  /// the value has to be readable from the theme instead of buried in the widget
  /// tree. Default keeps the upstream 16.0 (no visual change).
  /// See third_party/media_kit_video/PATCHES.md.
  final double seekBarBottomButtonBarOverlap;

  /// [Color] of the seek bar.
  final Color seekBarColor;

  /// [Color] of the hovered section in the seek bar.
  final Color seekBarHoverColor;

  /// [Color] of the playback position section in the seek bar.
  final Color seekBarPositionColor;

  /// [Color] of the playback buffer section in the seek bar.
  final Color seekBarBufferColor;

  /// Size of the seek bar thumb.
  final double seekBarThumbSize;

  /// [Color] of the seek bar thumb.
  final Color seekBarThumbColor;

  /// Fushi patch (glass design system): corner radius of the seek bar track
  /// (and its buffer / position fills). `0` (default) keeps the upstream
  /// square-ended track pixel-for-pixel.
  final double seekBarRadius;

  /// Fushi patch (glass design system): colour of the top / bottom gradient
  /// scrims behind the button bars. Default = upstream `0x61000000`.
  final Color backdropColor;

  // VOLUME BAR

  /// [Color] of the volume bar.
  final Color volumeBarColor;

  /// [Color] of the active region in the volume bar.
  final Color volumeBarActiveColor;

  /// Size of the volume bar thumb.
  final double volumeBarThumbSize;

  /// [Color] of the volume bar thumb.
  final Color volumeBarThumbColor;

  /// [Duration] for which the volume bar will be animated when the user hovers.
  final Duration volumeBarTransitionDuration;

  // SUBTITLE

  /// Whether to shift the subtitles upwards when the controls are visible.
  final bool shiftSubtitlesOnControlsVisibilityChange;

  // VISIBILITY (Fushi patch)

  /// Optional notifier the controls push their real `visible` state into on
  /// every change (hover / enter / exit / auto-hide timer / seek-bar drag).
  ///
  /// Fushi renders its own subtitle overlay and dodges the bottom controls
  /// bar; it used to keep a *separate* mirror of visibility with its own timer,
  /// which drifted out of phase with this State's private `visible` + `_timer`
  /// and made the subtitle dodge reverse direction under concurrent input
  /// (TODO-364). Exposing the single authoritative `visible` here lets the host
  /// consume one source of truth instead of duplicating the state machine.
  /// Null (upstream default) = no publishing, behaviour identical to pub.dev.
  /// See third_party/media_kit_video/PATCHES.md.
  final ValueNotifier<bool>? visibilityNotifier;

  /// Optional host-driven wake signal (Fushi patch, BUG-2453): every
  /// notification behaves exactly like a pointer hover over the controls —
  /// [onHover] runs, i.e. the bar is shown (`mount`/`visible` = true) and the
  /// auto-hide timer is restarted with [controlsHoverDuration].
  ///
  /// The host used to drive this path by dispatching a *synthetic*
  /// [PointerHoverEvent] on a fake mouse device into the controls'
  /// [MouseRegion]. That fake device is a real entry in Flutter's
  /// `MouseTracker` and outlives the player page: after leaving the player it
  /// kept "hovering" whatever widget sat at the screen centre (library cards
  /// lifted with no mouse over them). An explicit signal reaches the same
  /// State method without inventing input devices. Desktop counterpart of the
  /// mobile controls' `restartHideTimerSignal`, except that this one un-hides
  /// (keyboard seek / panel close on desktop is expected to reveal the bar; the
  /// host gates "only keep alive while visible" itself).
  /// Null (upstream default) = no signal, behaviour identical to pub.dev.
  final Listenable? wakeSignal;

  /// Optional [Listenable] the host fires to deliver one touch tap on the
  /// picture (Fushi patch). A host overlay above the controls (tappable subtitle
  /// words) absorbs pointers so the seek bar's raw [Listener] cannot see them;
  /// when such a tap turns out not to be for the overlay, the host hands it back
  /// here and the controls react exactly as to their own touch tap.
  /// Null (upstream default) = no signal, behaviour identical to pub.dev.
  /// See third_party/media_kit_video/PATCHES.md.
  final Listenable? surfaceTapSignal;

  /// Optional host-driven "keep the controls up" hold (Fushi patch): while its
  /// value is `true` neither the pointer leaving the controls' [MouseRegion]
  /// nor the auto-hide timer hides the bar; when it drops back to `false` the
  /// controls behave as after a hover (shown, auto-hide timer restarted).
  ///
  /// A popup route the host opens *from* a control-bar button (the "⋮"
  /// overflow menu) puts a modal barrier over the whole page: the
  /// `MouseTracker` re-hit-tests the still pointer, the controls'
  /// [MouseRegion] fires `onExit` and the bar — including the button the
  /// menu is anchored to — vanished the instant the menu opened.
  /// Null (upstream default) = no hold, behaviour identical to pub.dev.
  /// See third_party/media_kit_video/PATCHES.md.
  final ValueListenable<bool>? holdVisible;

  // SEEK START (Fushi patch)

  /// Optional callback fired the moment the user starts dragging / tapping the
  /// seek bar. The seek bar drives `player.seek` directly inside media_kit and
  /// exposes no host-level seek hook, so Fushi uses this to invalidate its
  /// "active jump target" snapshot (TODO-565): without it, dragging the bar to
  /// an earlier cue during the brief in-flight grace window of a list tap would
  /// be mis-detected as the in-flight seek and snap the highlight back to the
  /// stale target. Null (upstream default) = no callback, behaviour identical to
  /// pub.dev. See third_party/media_kit_video/PATCHES.md.
  final void Function()? onSeekStart;

  /// Fushi patch (BUG-796 follow-up): fires when the user **commits** a seek-bar
  /// seek (drag release / tap), with the target [Duration] the bar just seeked to.
  /// The seek bar drives `player.seek` directly inside media_kit, bypassing the
  /// host's `VideoPlayerController.seekMs` (which authoritatively re-syncs the
  /// subtitle to the destination and suppresses the lagging post-seek position).
  /// Fushi uses this to apply the *same* in-flight protection to progress-bar
  /// seeks — otherwise seeking (esp. while paused) to a gap leaves the previous
  /// subtitle on screen because the 125ms tick keeps reading the stale old
  /// position. Null (upstream default) = no callback, behaviour identical to
  /// pub.dev. See third_party/media_kit_video/PATCHES.md.
  final void Function(Duration)? onSeekEnd;

  /// Fushi patch (BUG-2731 follow-up): fires right after a **committed** seek
  /// has been handed to `player.seek`, with that call's [Future]. `player.seek`
  /// first waits on the player's internal lock (and video-controller
  /// initialisation) before the mpv command is actually issued; until then the
  /// old content keeps playing normally. Fushi waits on this future before it
  /// starts treating "playing, not buffering, advancing" as evidence that the
  /// seek has finished, so a slow dispatch can't clear the in-flight target
  /// early. Null (upstream default) = no callback, behaviour identical to
  /// pub.dev. See third_party/media_kit_video/PATCHES.md.
  final void Function(Future<void> seek)? onSeekDispatched;

  /// Fushi patch (seek-on-drag): whether dragging the seek bar issues a
  /// `player.seek` on every pointer move. `true` (upstream behaviour) keeps the
  /// live scrub. `false` only moves the thumb while dragging and seeks once on
  /// pointer up -- the web-site backend sets this, because every move event is
  /// a page round-trip and a long drag flooded Netflix's player with large
  /// seeks until it stalled. See third_party/media_kit_video/PATCHES.md.
  final bool seekOnDrag;

  // SEEK BAR HOVER POSITION (Fushi patch)

  /// Optional callback fired with the current hover position (fraction `[0,1]`
  /// of the seek-bar track width) as the pointer moves over the seek bar, and
  /// with `null` when the pointer leaves it. media_kit computes this fraction
  /// internally (`localPosition.dx / constraints.maxWidth`, the track inner
  /// width after `seekBarMargin`) but never surfaces it; Fushi uses it to drive
  /// the progress-bar hover thumbnail preview (TODO-669) — the fraction comes
  /// straight from the seek bar's own coordinate space, so the host never has to
  /// re-derive the 16px margin. Null (upstream default) = no callback, behaviour
  /// identical to pub.dev. See third_party/media_kit_video/PATCHES.md.
  final void Function(double? fraction)? onHoverPosition;

  /// Fushi patch (M3 Expressive chrome): host-painted seek-bar track. Null
  /// (upstream default) = upstream track. Gestures stay in the fork. See
  /// PATCHES.md.
  final VideoSeekBarTrackBuilder? seekBarTrackBuilder;

  /// Fushi patch (glass chrome fade): replaces the controls' show / hide
  /// fade. Null (upstream default) = one `Opacity` over the whole layer. See
  /// [VideoControlsFadeBuilder] and PATCHES.md.
  final VideoControlsFadeBuilder? controlsFadeBuilder;

  /// {@macro material_desktop_video_controls_theme_data}
  const MaterialDesktopVideoControlsThemeData({
    this.displaySeekBar = true,
    this.automaticallyImplySkipNextButton = true,
    this.automaticallyImplySkipPreviousButton = true,
    this.toggleFullscreenOnDoublePress = true,
    this.playAndPauseOnTap = false,
    this.touchTapTogglesControls = false,
    this.touchSeekGesture = false,
    this.touchVolumeGesture = false,
    this.touchBrightnessGesture = false,
    this.horizontalSeekResolver,
    this.relativeSeekBasePosition,
    this.seekIndicatorBuilder,
    this.onVolumeChanged,
    this.currentVolume,
    this.onBrightnessChanged,
    this.currentBrightness,
    this.verticalGestureSensitivity = 100.0,
    this.modifyVolumeOnScroll = true,
    this.keyboardShortcuts,
    this.visibleOnMount = false,
    this.hideMouseOnControlsRemoval = false,
    this.padding,
    this.controlsHoverDuration = const Duration(seconds: 3),
    this.controlsTransitionDuration = const Duration(milliseconds: 150),
    this.bufferingIndicatorBuilder,
    this.primaryButtonBar = const [],
    this.topButtonBar = const [],
    this.topButtonBarMargin = const EdgeInsets.symmetric(horizontal: 16.0),
    this.bottomButtonBar = const [
      MaterialDesktopSkipPreviousButton(),
      MaterialDesktopPlayOrPauseButton(),
      MaterialDesktopSkipNextButton(),
      MaterialDesktopVolumeButton(),
      MaterialDesktopPositionIndicator(),
      Spacer(),
      MaterialDesktopFullscreenButton(),
    ],
    this.bottomButtonBarMargin = const EdgeInsets.symmetric(horizontal: 16.0),
    this.buttonBarHeight = 56.0,
    this.buttonBarButtonSize = 28.0,
    this.buttonBarButtonColor = const Color(0xFFFFFFFF),
    this.seekBarTransitionDuration = const Duration(milliseconds: 300),
    this.seekBarThumbTransitionDuration = const Duration(milliseconds: 150),
    this.seekBarMargin = const EdgeInsets.symmetric(horizontal: 16.0),
    this.seekBarHeight = 3.2,
    this.seekBarHoverHeight = 5.6,
    this.seekBarContainerHeight = 36.0,
    // Fushi patch (BUG-1224): was a hard-coded `Offset(0, 16)` in build().
    this.seekBarBottomButtonBarOverlap = 16.0,
    this.seekBarColor = const Color(0x3DFFFFFF),
    this.seekBarHoverColor = const Color(0x3DFFFFFF),
    this.seekBarPositionColor = const Color(0xFFFF0000),
    this.seekBarBufferColor = const Color(0x3DFFFFFF),
    this.seekBarThumbSize = 12.0,
    this.seekBarThumbColor = const Color(0xFFFF0000),
    this.seekBarRadius = 0.0,
    this.backdropColor = const Color(0x61000000),
    this.volumeBarColor = const Color(0x3DFFFFFF),
    this.volumeBarActiveColor = const Color(0xFFFFFFFF),
    this.volumeBarThumbSize = 12.0,
    this.volumeBarThumbColor = const Color(0xFFFFFFFF),
    this.volumeBarTransitionDuration = const Duration(milliseconds: 150),
    this.shiftSubtitlesOnControlsVisibilityChange = true,
    this.visibilityNotifier,
    this.wakeSignal,
    this.surfaceTapSignal,
    this.holdVisible,
    this.onSeekStart,
    this.onSeekEnd,
    this.onSeekDispatched,
    this.seekOnDrag = true,
    this.onHoverPosition,
    this.seekBarTrackBuilder,
    this.controlsFadeBuilder,
  });

  /// Creates a copy of this [MaterialDesktopVideoControlsThemeData] with the given fields replaced by the non-null parameter values.
  MaterialDesktopVideoControlsThemeData copyWith({
    bool? displaySeekBar,
    bool? automaticallyImplySkipNextButton,
    bool? automaticallyImplySkipPreviousButton,
    bool? toggleFullscreenOnDoublePress,
    bool? playAndPauseOnTap,
    bool? touchTapTogglesControls,
    bool? touchSeekGesture,
    bool? touchVolumeGesture,
    bool? touchBrightnessGesture,
    HorizontalSeekResolver? horizontalSeekResolver,
    Duration Function()? relativeSeekBasePosition,
    Widget Function(BuildContext, Duration)? seekIndicatorBuilder,
    void Function(double)? onVolumeChanged,
    double Function()? currentVolume,
    void Function(double)? onBrightnessChanged,
    double Function()? currentBrightness,
    double? verticalGestureSensitivity,
    bool? modifyVolumeOnScroll,
    Map<ShortcutActivator, VoidCallback>? keyboardShortcuts,
    bool? visibleOnMount,
    bool? hideMouseOnControlsRemoval,
    Duration? controlsHoverDuration,
    Duration? controlsTransitionDuration,
    Widget Function(BuildContext)? bufferingIndicatorBuilder,
    List<Widget>? topButtonBar,
    EdgeInsets? topButtonBarMargin,
    List<Widget>? bottomButtonBar,
    EdgeInsets? bottomButtonBarMargin,
    double? buttonBarHeight,
    double? buttonBarButtonSize,
    Color? buttonBarButtonColor,
    Duration? seekBarTransitionDuration,
    Duration? seekBarThumbTransitionDuration,
    EdgeInsets? seekBarMargin,
    double? seekBarHeight,
    double? seekBarHoverHeight,
    double? seekBarContainerHeight,
    double? seekBarBottomButtonBarOverlap,
    Color? seekBarColor,
    Color? seekBarHoverColor,
    Color? seekBarPositionColor,
    Color? seekBarBufferColor,
    double? seekBarThumbSize,
    Color? seekBarThumbColor,
    double? seekBarRadius,
    Color? backdropColor,
    Color? volumeBarColor,
    Color? volumeBarActiveColor,
    double? volumeBarThumbSize,
    Color? volumeBarThumbColor,
    Duration? volumeBarTransitionDuration,
    bool? shiftSubtitlesOnControlsVisibilityChange,
    ValueNotifier<bool>? visibilityNotifier,
    Listenable? wakeSignal,
    Listenable? surfaceTapSignal,
    ValueListenable<bool>? holdVisible,
    void Function()? onSeekStart,
    void Function(Duration)? onSeekEnd,
    void Function(Future<void> seek)? onSeekDispatched,
    bool? seekOnDrag,
    void Function(double? fraction)? onHoverPosition,
    VideoSeekBarTrackBuilder? seekBarTrackBuilder,
    VideoControlsFadeBuilder? controlsFadeBuilder,
  }) {
    return MaterialDesktopVideoControlsThemeData(
      displaySeekBar: displaySeekBar ?? this.displaySeekBar,
      automaticallyImplySkipNextButton: automaticallyImplySkipNextButton ??
          this.automaticallyImplySkipNextButton,
      automaticallyImplySkipPreviousButton:
          automaticallyImplySkipPreviousButton ??
              this.automaticallyImplySkipPreviousButton,
      toggleFullscreenOnDoublePress:
          toggleFullscreenOnDoublePress ?? this.toggleFullscreenOnDoublePress,
      playAndPauseOnTap: playAndPauseOnTap ?? this.playAndPauseOnTap,
      touchTapTogglesControls:
          touchTapTogglesControls ?? this.touchTapTogglesControls,
      touchSeekGesture: touchSeekGesture ?? this.touchSeekGesture,
      touchVolumeGesture: touchVolumeGesture ?? this.touchVolumeGesture,
      touchBrightnessGesture:
          touchBrightnessGesture ?? this.touchBrightnessGesture,
      horizontalSeekResolver:
          horizontalSeekResolver ?? this.horizontalSeekResolver,
      relativeSeekBasePosition:
          relativeSeekBasePosition ?? this.relativeSeekBasePosition,
      seekIndicatorBuilder: seekIndicatorBuilder ?? this.seekIndicatorBuilder,
      onVolumeChanged: onVolumeChanged ?? this.onVolumeChanged,
      currentVolume: currentVolume ?? this.currentVolume,
      onBrightnessChanged: onBrightnessChanged ?? this.onBrightnessChanged,
      currentBrightness: currentBrightness ?? this.currentBrightness,
      verticalGestureSensitivity:
          verticalGestureSensitivity ?? this.verticalGestureSensitivity,
      modifyVolumeOnScroll: modifyVolumeOnScroll ?? this.modifyVolumeOnScroll,
      keyboardShortcuts: keyboardShortcuts ?? this.keyboardShortcuts,
      visibleOnMount: visibleOnMount ?? this.visibleOnMount,
      hideMouseOnControlsRemoval:
          hideMouseOnControlsRemoval ?? this.hideMouseOnControlsRemoval,
      controlsHoverDuration:
          controlsHoverDuration ?? this.controlsHoverDuration,
      bufferingIndicatorBuilder:
          bufferingIndicatorBuilder ?? this.bufferingIndicatorBuilder,
      controlsTransitionDuration:
          controlsTransitionDuration ?? this.controlsTransitionDuration,
      topButtonBar: topButtonBar ?? this.topButtonBar,
      topButtonBarMargin: topButtonBarMargin ?? this.topButtonBarMargin,
      bottomButtonBar: bottomButtonBar ?? this.bottomButtonBar,
      bottomButtonBarMargin:
          bottomButtonBarMargin ?? this.bottomButtonBarMargin,
      buttonBarHeight: buttonBarHeight ?? this.buttonBarHeight,
      buttonBarButtonSize: buttonBarButtonSize ?? this.buttonBarButtonSize,
      buttonBarButtonColor: buttonBarButtonColor ?? this.buttonBarButtonColor,
      seekBarTransitionDuration:
          seekBarTransitionDuration ?? this.seekBarTransitionDuration,
      seekBarThumbTransitionDuration:
          seekBarThumbTransitionDuration ?? this.seekBarThumbTransitionDuration,
      seekBarMargin: seekBarMargin ?? this.seekBarMargin,
      seekBarHeight: seekBarHeight ?? this.seekBarHeight,
      seekBarHoverHeight: seekBarHoverHeight ?? this.seekBarHoverHeight,
      seekBarContainerHeight:
          seekBarContainerHeight ?? this.seekBarContainerHeight,
      seekBarBottomButtonBarOverlap:
          seekBarBottomButtonBarOverlap ?? this.seekBarBottomButtonBarOverlap,
      seekBarColor: seekBarColor ?? this.seekBarColor,
      seekBarHoverColor: seekBarHoverColor ?? this.seekBarHoverColor,
      seekBarPositionColor: seekBarPositionColor ?? this.seekBarPositionColor,
      seekBarBufferColor: seekBarBufferColor ?? this.seekBarBufferColor,
      seekBarThumbSize: seekBarThumbSize ?? this.seekBarThumbSize,
      seekBarThumbColor: seekBarThumbColor ?? this.seekBarThumbColor,
      seekBarRadius: seekBarRadius ?? this.seekBarRadius,
      backdropColor: backdropColor ?? this.backdropColor,
      volumeBarColor: volumeBarColor ?? this.volumeBarColor,
      volumeBarActiveColor: volumeBarActiveColor ?? this.volumeBarActiveColor,
      volumeBarThumbSize: volumeBarThumbSize ?? this.volumeBarThumbSize,
      volumeBarThumbColor: volumeBarThumbColor ?? this.volumeBarThumbColor,
      volumeBarTransitionDuration:
          volumeBarTransitionDuration ?? this.volumeBarTransitionDuration,
      shiftSubtitlesOnControlsVisibilityChange:
          shiftSubtitlesOnControlsVisibilityChange ??
              this.shiftSubtitlesOnControlsVisibilityChange,
      visibilityNotifier: visibilityNotifier ?? this.visibilityNotifier,
      wakeSignal: wakeSignal ?? this.wakeSignal,
      surfaceTapSignal: surfaceTapSignal ?? this.surfaceTapSignal,
      holdVisible: holdVisible ?? this.holdVisible,
      onSeekStart: onSeekStart ?? this.onSeekStart,
      onSeekEnd: onSeekEnd ?? this.onSeekEnd,
      onSeekDispatched: onSeekDispatched ?? this.onSeekDispatched,
      seekOnDrag: seekOnDrag ?? this.seekOnDrag,
      onHoverPosition: onHoverPosition ?? this.onHoverPosition,
      seekBarTrackBuilder: seekBarTrackBuilder ?? this.seekBarTrackBuilder,
      controlsFadeBuilder: controlsFadeBuilder ?? this.controlsFadeBuilder,
    );
  }
}

/// {@template material_desktop_video_controls_theme}
///
/// Inherited widget which provides [MaterialDesktopVideoControlsThemeData] to descendant widgets.
///
/// {@endtemplate}
class MaterialDesktopVideoControlsTheme extends InheritedWidget {
  final MaterialDesktopVideoControlsThemeData normal;
  final MaterialDesktopVideoControlsThemeData fullscreen;
  const MaterialDesktopVideoControlsTheme({
    super.key,
    required this.normal,
    required this.fullscreen,
    required super.child,
  });

  static MaterialDesktopVideoControlsTheme? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<
        MaterialDesktopVideoControlsTheme>();
  }

  static MaterialDesktopVideoControlsTheme of(BuildContext context) {
    final MaterialDesktopVideoControlsTheme? result = maybeOf(context);
    assert(
      result != null,
      'No [MaterialDesktopVideoControlsTheme] found in [context]',
    );
    return result!;
  }

  @override
  bool updateShouldNotify(MaterialDesktopVideoControlsTheme oldWidget) =>
      !identical(normal, oldWidget.normal) ||
      !identical(fullscreen, oldWidget.fullscreen);
}

/// {@macro material_desktop_video_controls}
class _MaterialDesktopVideoControls extends StatefulWidget {
  const _MaterialDesktopVideoControls();

  @override
  State<_MaterialDesktopVideoControls> createState() =>
      _MaterialDesktopVideoControlsState();
}

/// {@macro material_desktop_video_controls}
class _MaterialDesktopVideoControlsState
    extends State<_MaterialDesktopVideoControls> {
  late bool mount;
  late bool visible;

  Timer? _timer;

  /// Fushi patch (BUG-2453): the host wake signal currently bound (see
  /// [MaterialDesktopVideoControlsThemeData.wakeSignal]); rebound whenever the
  /// theme hands over a different Listenable.
  Listenable? _wakeSignal;

  /// Fushi patch: see [MaterialDesktopVideoControlsThemeData.surfaceTapSignal].
  Listenable? _surfaceTapSignal;

  /// Fushi patch: the host hold currently bound (see
  /// [MaterialDesktopVideoControlsThemeData.holdVisible]).
  ValueListenable<bool>? _holdVisible;

  /// Fushi patch: the host currently holds the controls up — pointer exit and
  /// the auto-hide timer must not hide them.
  bool get _held => _holdVisible?.value ?? false;

  late /* private */ var playlist = controller(context).player.state.playlist;
  late bool buffering = controller(context).player.state.buffering;

  DateTime last = DateTime.now();

  final List<StreamSubscription> subscriptions = [];

  double get subtitleVerticalShiftOffset =>
      (_theme(context).padding?.bottom ?? 0.0) +
      (_theme(context).bottomButtonBarMargin.vertical) +
      (_theme(context).bottomButtonBar.isNotEmpty
          ? _theme(context).buttonBarHeight
          : 0.0);

  @override
  void setState(VoidCallback fn) {
    if (mounted) {
      super.setState(fn);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (subscriptions.isEmpty) {
      mount = _theme(context).visibleOnMount;
      visible = _theme(context).visibleOnMount;

      subscriptions.addAll(
        [
          controller(context).player.stream.playlist.listen(
            (event) {
              setState(() {
                playlist = event;
              });
            },
          ),
          controller(context).player.stream.buffering.listen(
            (event) {
              setState(() {
                buffering = event;
              });
            },
          ),
        ],
      );

      // Publish the initial visibility (visibleOnMount) so the host's mirror
      // starts in phase with this State (Fushi patch, TODO-364). Deferred to a
      // post-frame callback: didChangeDependencies runs during mount, and a
      // synchronous notifier write could re-enter a host listener's setState
      // mid-build.
      final ValueNotifier<bool>? notifier = _theme(context).visibilityNotifier;
      if (notifier != null) {
        final bool initialVisible = visible;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) notifier.value = initialVisible;
        });
      }

      if (_theme(context).visibleOnMount) {
        _timer = Timer(
          _theme(context).controlsHoverDuration,
          () {
            if (mounted && !_held) {
              setState(() {
                visible = false;
              });
              _publishVisibility();
              unshiftSubtitle();
            }
          },
        );
      }
    }

    // Fushi patch (BUG-2453): (re)bind the host's wake signal. Runs on every
    // didChangeDependencies (not gated by subscriptions.isEmpty) because the
    // theme — and thus the signal's identity — can change across rebuilds;
    // detach the old one and attach the current one when it differs. Mirrors
    // the mobile controls' restartHideTimerSignal binding.
    final Listenable? signal = _theme(context).wakeSignal;
    if (!identical(signal, _wakeSignal)) {
      _wakeSignal?.removeListener(_onWakeSignal);
      _wakeSignal = signal;
      _wakeSignal?.addListener(_onWakeSignal);
    }
    final Listenable? surfaceTap = _theme(context).surfaceTapSignal;
    if (!identical(surfaceTap, _surfaceTapSignal)) {
      _surfaceTapSignal?.removeListener(_onSurfaceTapSignal);
      _surfaceTapSignal = surfaceTap;
      _surfaceTapSignal?.addListener(_onSurfaceTapSignal);
    }
    // Fushi patch: (re)bind the host's hold, same lifecycle as the wake signal.
    final ValueListenable<bool>? hold = _theme(context).holdVisible;
    if (!identical(hold, _holdVisible)) {
      _holdVisible?.removeListener(_onHoldChanged);
      _holdVisible = hold;
      _holdVisible?.addListener(_onHoldChanged);
    }
  }

  /// Fushi patch: the hold was released — resume as after a hover (shown, a
  /// fresh auto-hide countdown), so the bar fades on its normal schedule
  /// instead of staying pinned or vanishing the instant the menu closes.
  void _onHoldChanged() {
    if (_held) return;
    _onWakeSignal();
  }

  void _runTapAction(DesktopControlsTapAction action) {
    // (if-chain, not a switch: this package's language version predates
    // implicit case break.)
    if (action == DesktopControlsTapAction.playOrPause) {
      controller(context).player.playOrPause();
    } else if (action == DesktopControlsTapAction.hideControls) {
      onExit();
    } else if (action == DesktopControlsTapAction.showControls ||
        action == DesktopControlsTapAction.keepControlsAlive) {
      onHover();
    }
  }

  /// Fushi patch: the host handed a touch tap on the picture back to the
  /// controls ([MaterialDesktopVideoControlsThemeData.surfaceTapSignal]).
  void _onSurfaceTapSignal() {
    if (!mounted) return;
    _runTapAction(resolveDesktopControlsTap(
      kind: PointerDeviceKind.touch,
      inPlayPauseRegion: true,
      controlsVisible: visible,
      playAndPauseOnTap: _theme(context).playAndPauseOnTap,
      touchTapTogglesControls: _theme(context).touchTapTogglesControls,
    ));
  }

  /// Fushi patch (BUG-2453): host asked to wake the controls — same effect as
  /// a pointer hover ([onHover]: show + restart the auto-hide timer). The host
  /// may fire the signal from inside a build/layout pass (e.g. a panel-close
  /// callback), where [setState] is illegal; in that case the wake is deferred
  /// to the end of the frame instead of being dropped.
  void _onWakeSignal() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) onHover();
      });
      return;
    }
    onHover();
  }

  @override
  void dispose() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
    // Fushi patch (BUG-2453): detach the host's wake-signal listener.
    _wakeSignal?.removeListener(_onWakeSignal);
    _wakeSignal = null;
    _surfaceTapSignal?.removeListener(_onSurfaceTapSignal);
    _surfaceTapSignal = null;
    _holdVisible?.removeListener(_onHoldChanged);
    _holdVisible = null;
    super.dispose();
  }

  void shiftSubtitle() {
    if (_theme(context).shiftSubtitlesOnControlsVisibilityChange) {
      state(context).setSubtitleViewPadding(
        state(context).widget.subtitleViewConfiguration.padding +
            EdgeInsets.fromLTRB(
              0.0,
              0.0,
              0.0,
              subtitleVerticalShiftOffset,
            ),
      );
    }
  }

  void unshiftSubtitle() {
    if (_theme(context).shiftSubtitlesOnControlsVisibilityChange) {
      state(context).setSubtitleViewPadding(
        state(context).widget.subtitleViewConfiguration.padding,
      );
    }
  }

  /// Push the current real [visible] into the host's single-source-of-truth
  /// notifier (Fushi patch, TODO-364). Called after every [visible] mutation so
  /// the host's subtitle dodge follows this State's authoritative visibility
  /// instead of a separate, drift-prone mirror. No-op when unmounted or when no
  /// notifier was injected (upstream default).
  void _publishVisibility() {
    if (!mounted) return;
    _theme(context).visibilityNotifier?.value = visible;
  }

  void onHover() {
    setState(() {
      mount = true;
      visible = true;
    });
    _publishVisibility();
    shiftSubtitle();
    _timer?.cancel();
    _timer = Timer(_theme(context).controlsHoverDuration, () {
      if (mounted && !_held) {
        setState(() {
          visible = false;
        });
        _publishVisibility();
        unshiftSubtitle();
      }
    });
  }

  void onEnter() {
    setState(() {
      mount = true;
      visible = true;
    });
    _publishVisibility();
    shiftSubtitle();
    _timer?.cancel();
    _timer = Timer(_theme(context).controlsHoverDuration, () {
      if (mounted && !_held) {
        setState(() {
          visible = false;
        });
        _publishVisibility();
        unshiftSubtitle();
      }
    });
  }

  void onExit() {
    setState(() {
      visible = false;
    });
    _publishVisibility();
    unshiftSubtitle();
    _timer?.cancel();
  }

  /// Fushi patch (touch on desktop): see [TouchSwipeGestureLayer].
  Widget _buildTouchSwipeLayer(BuildContext context) {
    final theme = _theme(context);
    return TouchSwipeGestureLayer(
      seekGesture: theme.touchSeekGesture,
      horizontalSeekResolver: theme.horizontalSeekResolver,
      duration: () => controller(context).player.state.duration,
      seekBase: () =>
          theme.relativeSeekBasePosition?.call() ??
          controller(context).player.state.position,
      onSeek: (Duration target) {
        // Same commit path as the seek bar / mobile swipe (BUG-796 follow-up,
        // BUG-2731): surface the target, then hand the dispatch to the host.
        _theme(context).onSeekEnd?.call(target);
        final Future<void> seek = controller(context).player.seek(target);
        _theme(context).onSeekDispatched?.call(seek);
      },
      seekIndicatorBuilder: theme.seekIndicatorBuilder,
      volumeGesture: theme.touchVolumeGesture,
      currentVolume: () =>
          theme.currentVolume?.call() ??
          controller(context).player.state.volume / 100.0,
      onVolumeChanged: theme.onVolumeChanged,
      brightnessGesture: theme.touchBrightnessGesture,
      currentBrightness: () => theme.currentBrightness?.call() ?? 0.5,
      onBrightnessChanged: theme.onBrightnessChanged,
      verticalGestureSensitivity: theme.verticalGestureSensitivity,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(
        focusColor: const Color(0x00000000),
        hoverColor: const Color(0x00000000),
        splashColor: const Color(0x00000000),
        highlightColor: const Color(0x00000000),
      ),
      child: CallbackShortcuts(
        bindings: _theme(context).keyboardShortcuts ??
            {
              // Default key-board shortcuts.
              // https://support.google.com/youtube/answer/7631406
              const SingleActivator(LogicalKeyboardKey.mediaPlay): () =>
                  controller(context).player.play(),
              const SingleActivator(LogicalKeyboardKey.mediaPause): () =>
                  controller(context).player.pause(),
              const SingleActivator(LogicalKeyboardKey.mediaPlayPause): () =>
                  controller(context).player.playOrPause(),
              const SingleActivator(LogicalKeyboardKey.mediaTrackNext): () =>
                  controller(context).player.next(),
              const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious):
                  () => controller(context).player.previous(),
              const SingleActivator(LogicalKeyboardKey.space): () =>
                  controller(context).player.playOrPause(),
              const SingleActivator(LogicalKeyboardKey.keyJ): () {
                final rate = controller(context).player.state.position -
                    const Duration(seconds: 10);
                controller(context).player.seek(rate);
              },
              const SingleActivator(LogicalKeyboardKey.keyI): () {
                final rate = controller(context).player.state.position +
                    const Duration(seconds: 10);
                controller(context).player.seek(rate);
              },
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
                final rate = controller(context).player.state.position -
                    const Duration(seconds: 2);
                controller(context).player.seek(rate);
              },
              const SingleActivator(LogicalKeyboardKey.arrowRight): () {
                final rate = controller(context).player.state.position +
                    const Duration(seconds: 2);
                controller(context).player.seek(rate);
              },
              const SingleActivator(LogicalKeyboardKey.arrowUp): () {
                final volume = controller(context).player.state.volume + 5.0;
                controller(context).player.setVolume(volume.clamp(0.0, 100.0));
              },
              const SingleActivator(LogicalKeyboardKey.arrowDown): () {
                final volume = controller(context).player.state.volume - 5.0;
                controller(context).player.setVolume(volume.clamp(0.0, 100.0));
              },
              const SingleActivator(LogicalKeyboardKey.keyF): () =>
                  toggleFullscreen(context),
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  exitFullscreen(context),
            },

        /// Add [Directionality] to ltr to avoid wrong animation of sides.
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Focus(
            focusNode: videoViewParametersNotifier(context).value.focusNode,
            autofocus: true,
            child: Material(
              elevation: 0.0,
              borderOnForeground: false,
              animationDuration: Duration.zero,
              color: const Color(0x00000000),
              shadowColor: const Color(0x00000000),
              surfaceTintColor: const Color(0x00000000),
              child: Listener(
                onPointerSignal: _theme(context).modifyVolumeOnScroll
                    ? (e) {
                        if (e is PointerScrollEvent) {
                          if (e.delta.dy > 0) {
                            final volume =
                                controller(context).player.state.volume - 5.0;
                            controller(context)
                                .player
                                .setVolume(volume.clamp(0.0, 100.0));
                          }
                          if (e.delta.dy < 0) {
                            final volume =
                                controller(context).player.state.volume + 5.0;
                            controller(context)
                                .player
                                .setVolume(volume.clamp(0.0, 100.0));
                          }
                        }
                      }
                    : null,
                child: MaterialDesktopTapRouter(
                  // BUG-374 (Fushi vendored patch): the router records in
                  // onTapDown whether this tap is eligible for play/pause
                  // (outside the bottom seek bar region) and only acts in
                  // onTap, which fires when this detector wins the gesture
                  // arena (no descendant button claimed the tap).
                  // Fushi patch (touch on desktop): a touch / stylus tap
                  // toggles the controls instead (fingers cannot hover-reveal
                  // them); mouse clicks keep play/pause. See
                  // [MaterialDesktopTapRouter].
                  playAndPauseOnTap: _theme(context).playAndPauseOnTap,
                  touchTapTogglesControls:
                      _theme(context).touchTapTogglesControls,
                  controlsVisible: visible,
                  isInPlayPauseRegion: (Offset globalPosition) {
                    // Fushi patch: a click on the controls (any bar, the
                    // seek bar's hit area, the gaps between buttons) is not a
                    // click on the picture. Decided by a real hit test against
                    // [VideoControlsChromeRegion] instead of a bottom strip
                    // height re-derived from the theme, which drifted from the
                    // real bar geometry. The seek bar takes pointers through a
                    // [Listener] (outside the arena), so without this check
                    // this router would still win a click on it.
                    return !mount ||
                        !VideoControlsChromeRegion.hitsRegion(
                          globalPosition: globalPosition,
                          viewId: View.of(context).viewId,
                        );
                  },
                  onAction: _runTapAction,
                  onTapUp: !_theme(context).toggleFullscreenOnDoublePress
                      ? null
                      : (e) {
                          final now = DateTime.now();
                          final difference = now.difference(last);
                          last = now;
                          if (difference < const Duration(milliseconds: 400)) {
                            toggleFullscreen(context);
                          }
                        },
                  // TODO-1097 (Fushi vendored patch): removed desktop
                  // onPanUpdate drag-to-adjust-volume handler. Holding the left
                  // mouse button and dragging vertically no longer changes the
                  // volume. Scroll-wheel volume (Listener.onPointerSignal above,
                  // gated by modifyVolumeOnScroll) is intentionally kept.
                  child: MouseRegion(
                    cursor:
                        (_theme(context).hideMouseOnControlsRemoval && !mount)
                            ? SystemMouseCursors.none
                            : SystemMouseCursors.basic,
                    onHover: (_) => onHover(),
                    onEnter: (_) => onEnter(),
                    // Fushi patch: a popup opened from the bar (overflow
                    // menu) covers the controls with its barrier; that exit
                    // must not hide the bar the menu is anchored to.
                    onExit: (_) {
                      if (_held) return;
                      onExit();
                    },
                    child: Stack(
                      children: [
                        // Fushi patch (touch on desktop): mobile-style swipe
                        // gestures for touch / stylus, below the bars so a
                        // gesture that starts on a button goes to that
                        // control. Same 16px edge + bottom-bar inset as the
                        // mobile drag layer: a fixed dead zone along the
                        // bottom edge (OS edge swipes, subtitles) that holds
                        // whether or not the bar is shown. A swipe that goes
                        // down on the visible chrome is additionally dropped
                        // by the layer's [VideoControlsChromeRegion] check.
                        // See PATCHES.md.
                        if (_theme(context).touchSeekGesture ||
                            _theme(context).touchVolumeGesture ||
                            _theme(context).touchBrightnessGesture)
                          Positioned.fill(
                            left: 16.0,
                            top: 16.0,
                            right: 16.0,
                            bottom: 16.0 + subtitleVerticalShiftOffset,
                            child: _buildTouchSwipeLayer(context),
                          ),
                        // Fushi patch (glass chrome fade): same curve /
                        // duration / onEnd as the upstream AnimatedOpacity,
                        // but the host may take the fade over
                        // ([controlsFadeBuilder]) so no OpacityLayer sits
                        // over its backdrop-filter glass. See PATCHES.md.
                        TweenAnimationBuilder<double>(
                          curve: Curves.easeInOut,
                          tween: Tween<double>(end: visible ? 1.0 : 0.0),
                          duration: _theme(context).controlsTransitionDuration,
                          onEnd: () {
                            if (!visible) {
                              setState(() {
                                mount = false;
                              });
                            }
                          },
                          builder: (context, opacity, child) =>
                              VideoControlsFade(
                            opacity: opacity,
                            builder: _theme(context).controlsFadeBuilder,
                            child: child!,
                          ),
                          child: Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.bottomCenter,
                            children: [
                              // Top gradient.
                              // Fushi patch (touch on desktop): the scrims are
                              // pure decoration; IgnorePointer so they no longer
                              // swallow hits meant for the touch swipe layer
                              // underneath (a gradient BoxDecoration hit-tests
                              // true). Ancestors (tap router / MouseRegion) are
                              // unaffected.
                              if (_theme(context).topButtonBar.isNotEmpty)
                                VideoControlsLeafFade(
                                    child: IgnorePointer(
                                        child: Container(
                                  // Fushi patch (glass design system): scrim
                                  // colour from the theme (default 0x61000000).
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      stops: const [
                                        0.0,
                                        0.2,
                                      ],
                                      colors: [
                                        _theme(context).backdropColor,
                                        const Color(0x00000000),
                                      ],
                                    ),
                                  ),
                                ))),
                              // Bottom gradient.
                              if (_theme(context).bottomButtonBar.isNotEmpty)
                                VideoControlsLeafFade(
                                    child: IgnorePointer(
                                        child: Container(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      stops: const [
                                        0.5,
                                        1.0,
                                      ],
                                      colors: [
                                        const Color(0x00000000),
                                        _theme(context).backdropColor,
                                      ],
                                    ),
                                  ),
                                ))),
                              if (mount)
                                Padding(
                                  padding: _theme(context).padding ??
                                      (
                                          // Add padding in fullscreen!
                                          isFullscreen(context)
                                              ? MediaQuery.of(context).padding
                                              : EdgeInsets.zero),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.start,
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      // Fushi patch: chrome hit-test marker,
                                      // see [VideoControlsChromeRegion].
                                      VideoControlsChromeRegion(
                                        child: Container(
                                          height:
                                              _theme(context).buttonBarHeight,
                                          margin: _theme(context)
                                              .topButtonBarMargin,
                                          child: Row(
                                            mainAxisSize: MainAxisSize.max,
                                            mainAxisAlignment:
                                                MainAxisAlignment.start,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.center,
                                            children:
                                                _theme(context).topButtonBar,
                                          ),
                                        ),
                                      ),
                                      // Only display [primaryButtonBar] if [buffering] is false.
                                      Expanded(
                                        child: AnimatedOpacity(
                                          curve: Curves.easeInOut,
                                          opacity: buffering ? 0.0 : 1.0,
                                          duration: _theme(context)
                                              .controlsTransitionDuration,
                                          child: Center(
                                            child: VideoControlsChromeRegion(
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.center,
                                                children: _theme(context)
                                                    .primaryButtonBar,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (_theme(context).displaySeekBar)
                                        Transform.translate(
                                          // Fushi patch (BUG-1224): the push-down
                                          // amount now comes from the theme
                                          // ([seekBarBottomButtonBarOverlap],
                                          // default = upstream 16.0) so the host
                                          // can compute the seek bar's real hit
                                          // area and lift subtitles clear of it.
                                          offset: _theme(context)
                                                  .bottomButtonBar
                                                  .isNotEmpty
                                              ? Offset(
                                                  0.0,
                                                  _theme(context)
                                                      .seekBarBottomButtonBarOverlap,
                                                )
                                              : Offset.zero,
                                          child: VideoControlsChromeRegion(
                                              child: VideoControlsLeafFade(
                                                  child: MaterialDesktopSeekBar(
                                            // Fushi patch (TODO-669): forward
                                            // the host hover-position callback so
                                            // the seek bar can drive the
                                            // thumbnail preview. See PATCHES.md.
                                            onHoverPosition:
                                                _theme(context).onHoverPosition,
                                            onSeekStart: () {
                                              _theme(context)
                                                  .onSeekStart
                                                  ?.call();
                                              _timer?.cancel();
                                            },
                                            onSeekEnd: (Duration target) {
                                              // Fushi patch (BUG-796 follow-up):
                                              // surface the committed seek target
                                              // to the host so it re-syncs the
                                              // subtitle + suppresses the lagging
                                              // post-seek position. See PATCHES.md.
                                              _theme(context)
                                                  .onSeekEnd
                                                  ?.call(target);
                                              _timer = Timer(
                                                _theme(context)
                                                    .controlsHoverDuration,
                                                () {
                                                  if (mounted && !_held) {
                                                    setState(() {
                                                      visible = false;
                                                    });
                                                    _publishVisibility();
                                                    unshiftSubtitle();
                                                  }
                                                },
                                              );
                                            },
                                          ))),
                                        ),
                                      if (_theme(context)
                                          .bottomButtonBar
                                          .isNotEmpty)
                                        VideoControlsChromeRegion(
                                          child: Container(
                                            height:
                                                _theme(context).buttonBarHeight,
                                            margin: _theme(context)
                                                .bottomButtonBarMargin,
                                            child: Row(
                                              mainAxisSize: MainAxisSize.max,
                                              mainAxisAlignment:
                                                  MainAxisAlignment.start,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              children: _theme(context)
                                                  .bottomButtonBar,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        // Buffering Indicator.
                        IgnorePointer(
                          child: Padding(
                            padding: _theme(context).padding ??
                                (
                                    // Add padding in fullscreen!
                                    isFullscreen(context)
                                        ? MediaQuery.of(context).padding
                                        : EdgeInsets.zero),
                            child: Column(
                              children: [
                                Container(
                                  height: _theme(context).buttonBarHeight,
                                  margin: _theme(context).topButtonBarMargin,
                                ),
                                Expanded(
                                  child: Center(
                                    child: Center(
                                      child: TweenAnimationBuilder<double>(
                                        tween: Tween<double>(
                                          begin: 0.0,
                                          end: buffering ? 1.0 : 0.0,
                                        ),
                                        duration: _theme(context)
                                            .controlsTransitionDuration,
                                        builder: (context, value, child) {
                                          // Only mount the buffering indicator if the opacity is greater than 0.0.
                                          // This has been done to prevent redundant resource usage in [CircularProgressIndicator].
                                          if (value > 0.0) {
                                            return Opacity(
                                              opacity: value,
                                              child: _theme(context)
                                                      .bufferingIndicatorBuilder
                                                      ?.call(context) ??
                                                  child!,
                                            );
                                          }
                                          return const SizedBox.shrink();
                                        },
                                        child: const CircularProgressIndicator(
                                          color: Color(0xFFFFFFFF),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                Container(
                                  height: _theme(context).buttonBarHeight,
                                  margin: _theme(context).bottomButtonBarMargin,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// SEEK BAR

/// Material design seek bar.
class MaterialDesktopSeekBar extends StatefulWidget {
  final VoidCallback? onSeekStart;

  /// Fushi patch (BUG-796 follow-up): retyped from `VoidCallback?` to carry the
  /// committed seek target [Duration] to the host (theme `onSeekEnd`). See
  /// third_party/media_kit_video/PATCHES.md.
  final void Function(Duration)? onSeekEnd;

  /// Fushi patch (TODO-669): hover position callback (fraction `[0,1]` of the
  /// track width, or null on exit). See third_party/media_kit_video/PATCHES.md.
  final void Function(double? fraction)? onHoverPosition;

  const MaterialDesktopSeekBar({
    super.key,
    this.onSeekStart,
    this.onSeekEnd,
    this.onHoverPosition,
  });

  @override
  MaterialDesktopSeekBarState createState() => MaterialDesktopSeekBarState();
}

class MaterialDesktopSeekBarState extends State<MaterialDesktopSeekBar> {
  bool hover = false;
  bool click = false;
  double slider = 0.0;

  late bool playing = controller(context).player.state.playing;
  late Duration position = controller(context).player.state.position;
  late Duration duration = controller(context).player.state.duration;
  late Duration buffer = controller(context).player.state.buffer;

  final List<StreamSubscription> subscriptions = [];

  @override
  void setState(VoidCallback fn) {
    if (mounted) {
      super.setState(fn);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (subscriptions.isEmpty) {
      subscriptions.addAll(
        [
          controller(context).player.stream.playing.listen((event) {
            setState(() {
              playing = event;
            });
          }),
          controller(context).player.stream.completed.listen((event) {
            setState(() {
              position = Duration.zero;
            });
          }),
          controller(context).player.stream.position.listen((event) {
            // Fushi patch (TODO-1243): drop redundant frame-rate rebuilds. The
            // drag path already suppresses position (uses `slider`), and while
            // not dragging we quantize to kPositionUiThrottleStep so the seek bar
            // fill re-rasters at ~5fps instead of the libmpv frame rate (the
            // integrated-GPU 100% load when controls are visible).
            if (click) return;
            final Duration next = event.floorTo(kPositionUiThrottleStep);
            if (next == position) return;
            setState(() {
              position = next;
            });
          }),
          controller(context).player.stream.duration.listen((event) {
            setState(() {
              duration = event;
            });
          }),
          controller(context).player.stream.buffer.listen((event) {
            setState(() {
              buffer = event;
            });
          }),
        ],
      );
    }
  }

  @override
  void dispose() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  void onPointerMove(PointerMoveEvent e, BoxConstraints constraints) {
    // Fushi patch (BUG-235): bail out if this State was already disposed.
    // `controller(context)` below dereferences `State.context`; after dispose
    // (Fushi tears down the controls subtree on fullscreen enter/exit and on
    // episode switch via VideoControlsFocusGate) that throws
    // "Null check operator used on a null value". Mirrors the existing
    // `if (mounted)` guard in `setState`. See third_party/media_kit_video/PATCHES.md.
    if (!mounted) return;
    final percent = e.localPosition.dx / constraints.maxWidth;
    setState(() {
      hover = true;
      slider = percent.clamp(0.0, 1.0);
    });
    // Fushi patch (seek-on-drag): see [seekOnDrag].
    if (!_theme(context).seekOnDrag) return;
    controller(context).player.seek(duration * slider);
  }

  void onPointerDown() {
    widget.onSeekStart?.call();
    setState(() {
      click = true;
    });
  }

  void onPointerUp() {
    // Fushi patch (BUG-235): guard against use-after-dispose. The pointer-up
    // event can arrive after the controls widget tree is unmounted (release the
    // seek bar drag right as the player exits fullscreen / switches episode),
    // and `controller(context)` below dereferences the now-null `State.context`,
    // crashing with "Null check operator used on a null value" at this line.
    // Bail out when unmounted, matching the State's existing `if (mounted)`
    // setState guard. See third_party/media_kit_video/PATCHES.md.
    if (!mounted) return;
    // Fushi patch (BUG-796 follow-up): carry the committed seek target so the
    // host can re-sync the subtitle to the destination + suppress the lagging
    // post-seek position (progress-bar seek bypasses seekMs). See PATCHES.md.
    widget.onSeekEnd?.call(duration * slider);
    setState(() {
      // Explicitly set the position to prevent the slider from jumping.
      click = false;
      position = duration * slider;
    });
    // Fushi patch (BUG-2731 follow-up): hand the dispatch future to the host.
    final Future<void> seek =
        controller(context).player.seek(duration * slider);
    _theme(context).onSeekDispatched?.call(seek);
  }

  void onHover(PointerHoverEvent e, BoxConstraints constraints) {
    final percent = e.localPosition.dx / constraints.maxWidth;
    setState(() {
      hover = true;
      slider = percent.clamp(0.0, 1.0);
    });
    // Fushi patch (TODO-669): surface the hover fraction to the host so it can
    // render the progress-bar thumbnail preview. See PATCHES.md.
    widget.onHoverPosition?.call(percent.clamp(0.0, 1.0));
  }

  void onEnter(PointerEnterEvent e, BoxConstraints constraints) {
    final percent = e.localPosition.dx / constraints.maxWidth;
    setState(() {
      hover = true;
      slider = percent.clamp(0.0, 1.0);
    });
    // Fushi patch (TODO-669): surface the hover fraction on enter too.
    widget.onHoverPosition?.call(percent.clamp(0.0, 1.0));
  }

  void onExit(PointerExitEvent e, BoxConstraints constraints) {
    setState(() {
      hover = false;
      slider = 0.0;
    });
    // Fushi patch (TODO-669): clear the host thumbnail preview on exit.
    widget.onHoverPosition?.call(null);
  }

  /// Returns the current playback position in percentage.
  double get positionPercent {
    if (position == Duration.zero || duration == Duration.zero) {
      return 0.0;
    } else {
      final value = position.inMilliseconds / duration.inMilliseconds;
      return value.clamp(0.0, 1.0);
    }
  }

  /// Returns the current playback buffer position in percentage.
  double get bufferPercent {
    if (buffer == Duration.zero || duration == Duration.zero) {
      return 0.0;
    } else {
      final value = buffer.inMilliseconds / duration.inMilliseconds;
      return value.clamp(0.0, 1.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Fushi patch (TODO-1243): isolate the seek bar into its own compositor
    // layer. Its fill advances every kPositionUiThrottleStep (~5fps), and the
    // seek bar shares a single picture layer with the two *full-video-area*
    // gradient scrims + button bars (no RepaintBoundary upstream), so without
    // this boundary every fill repaint re-records/re-rasters the entire
    // full-screen controls picture. That per-raster cost scales with window
    // size -- which is why the position throttle alone fixed small windows but
    // left maximized / fullscreen on integrated GPUs (HD Graphics 620) pinned
    // at 100% GPU. The boundary caps the re-raster to the thin seek bar bounds
    // regardless of window size. See third_party/media_kit_video/PATCHES.md.
    return RepaintBoundary(child: _buildSeekBarBody(context));
  }

  Widget _buildSeekBarBody(BuildContext context) {
    return Container(
      clipBehavior: Clip.none,
      margin: _theme(context).seekBarMargin,
      child: LayoutBuilder(
        builder: (context, constraints) => MouseRegion(
          cursor: SystemMouseCursors.click,
          onHover: (e) => onHover(e, constraints),
          onEnter: (e) => onEnter(e, constraints),
          onExit: (e) => onExit(e, constraints),
          child: Listener(
            onPointerMove: (e) => onPointerMove(e, constraints),
            onPointerDown: (e) => onPointerDown(),
            onPointerUp: (e) => onPointerUp(),
            child: Container(
              color: const Color(0x00000000),
              width: constraints.maxWidth,
              height: _theme(context).seekBarContainerHeight,
              // Fushi patch (M3 Expressive chrome): host-painted track.
              child: _theme(context).seekBarTrackBuilder != null
                  ? _theme(context).seekBarTrackBuilder!(
                      context,
                      VideoSeekBarVisual(
                        position: click ? slider : positionPercent,
                        buffer: bufferPercent,
                        hover: hover || click ? slider : null,
                        hovering: hover,
                        dragging: click,
                        playing: playing,
                        duration: duration,
                        alignment: Alignment.center,
                      ),
                    )
                  : Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.centerLeft,
                children: [
                  AnimatedContainer(
                    width: constraints.maxWidth,
                    height: hover
                        ? _theme(context).seekBarHoverHeight
                        : _theme(context).seekBarHeight,
                    alignment: Alignment.centerLeft,
                    duration: _theme(context).seekBarThumbTransitionDuration,
                    // Fushi patch (glass design system): rounded track. With
                    // the default radius 0 this is the upstream square track
                    // (same colour, no clip).
                    decoration: BoxDecoration(
                      color: _theme(context).seekBarColor,
                      borderRadius: _theme(context).seekBarRadius > 0
                          ? BorderRadius.circular(_theme(context).seekBarRadius)
                          : null,
                    ),
                    clipBehavior: _theme(context).seekBarRadius > 0
                        ? Clip.antiAlias
                        : Clip.none,
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.centerLeft,
                      children: [
                        Container(
                          width: constraints.maxWidth * slider,
                          color: _theme(context).seekBarHoverColor,
                        ),
                        Container(
                          width: constraints.maxWidth * bufferPercent,
                          color: _theme(context).seekBarBufferColor,
                        ),
                        Container(
                          width: click
                              ? constraints.maxWidth * slider
                              : constraints.maxWidth * positionPercent,
                          color: _theme(context).seekBarPositionColor,
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: click
                        ? (constraints.maxWidth -
                                _theme(context).seekBarThumbSize / 2) *
                            slider
                        : (constraints.maxWidth -
                                _theme(context).seekBarThumbSize / 2) *
                            positionPercent,
                    child: AnimatedContainer(
                      width: hover || click
                          ? _theme(context).seekBarThumbSize
                          : 0.0,
                      height: hover || click
                          ? _theme(context).seekBarThumbSize
                          : 0.0,
                      duration: _theme(context).seekBarThumbTransitionDuration,
                      decoration: BoxDecoration(
                        color: _theme(context).seekBarThumbColor,
                        borderRadius: BorderRadius.circular(
                          _theme(context).seekBarThumbSize / 2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// BUTTON: PLAY/PAUSE

/// A material design play/pause button.
class MaterialDesktopPlayOrPauseButton extends StatefulWidget {
  /// Overriden icon size for [MaterialDesktopSkipPreviousButton].
  final double? iconSize;

  /// Overriden icon color for [MaterialDesktopSkipPreviousButton].
  final Color? iconColor;

  const MaterialDesktopPlayOrPauseButton({
    super.key,
    this.iconSize,
    this.iconColor,
  });

  @override
  MaterialDesktopPlayOrPauseButtonState createState() =>
      MaterialDesktopPlayOrPauseButtonState();
}

class MaterialDesktopPlayOrPauseButtonState
    extends State<MaterialDesktopPlayOrPauseButton>
    with SingleTickerProviderStateMixin {
  late final animation = AnimationController(
    vsync: this,
    value: controller(context).player.state.playing ? 1 : 0,
    duration: const Duration(milliseconds: 200),
  );

  StreamSubscription<bool>? subscription;

  @override
  void setState(VoidCallback fn) {
    if (mounted) {
      super.setState(fn);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    subscription ??= controller(context).player.stream.playing.listen((event) {
      if (event) {
        animation.forward();
      } else {
        animation.reverse();
      }
    });
  }

  @override
  void dispose() {
    animation.dispose();
    subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: controller(context).player.playOrPause,
      iconSize: widget.iconSize ?? _theme(context).buttonBarButtonSize,
      color: widget.iconColor ?? _theme(context).buttonBarButtonColor,
      icon: AnimatedIcon(
        progress: animation,
        icon: AnimatedIcons.play_pause,
        size: widget.iconSize ?? _theme(context).buttonBarButtonSize,
        color: widget.iconColor ?? _theme(context).buttonBarButtonColor,
      ),
    );
  }
}

// BUTTON: SKIP NEXT

/// MaterialDesktop design skip next button.
class MaterialDesktopSkipNextButton extends StatelessWidget {
  /// Icon for [MaterialDesktopSkipNextButton].
  final Widget? icon;

  /// Overriden icon size for [MaterialDesktopSkipNextButton].
  final double? iconSize;

  /// Overriden icon color for [MaterialDesktopSkipNextButton].
  final Color? iconColor;

  const MaterialDesktopSkipNextButton({
    super.key,
    this.icon,
    this.iconSize,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    if (!_theme(context).automaticallyImplySkipNextButton ||
        (controller(context).player.state.playlist.medias.length > 1 &&
            _theme(context).automaticallyImplySkipNextButton)) {
      return IconButton(
        onPressed: controller(context).player.next,
        icon: icon ?? const Icon(Icons.skip_next),
        iconSize: iconSize ?? _theme(context).buttonBarButtonSize,
        color: iconColor ?? _theme(context).buttonBarButtonColor,
      );
    }
    return const SizedBox.shrink();
  }
}

// BUTTON: SKIP PREVIOUS

/// MaterialDesktop design skip previous button.
class MaterialDesktopSkipPreviousButton extends StatelessWidget {
  /// Icon for [MaterialDesktopSkipPreviousButton].
  final Widget? icon;

  /// Overriden icon size for [MaterialDesktopSkipPreviousButton].
  final double? iconSize;

  /// Overriden icon color for [MaterialDesktopSkipPreviousButton].
  final Color? iconColor;

  const MaterialDesktopSkipPreviousButton({
    super.key,
    this.icon,
    this.iconSize,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    if (!_theme(context).automaticallyImplySkipPreviousButton ||
        (controller(context).player.state.playlist.medias.length > 1 &&
            _theme(context).automaticallyImplySkipPreviousButton)) {
      return IconButton(
        onPressed: controller(context).player.previous,
        icon: icon ?? const Icon(Icons.skip_previous),
        iconSize: iconSize ?? _theme(context).buttonBarButtonSize,
        color: iconColor ?? _theme(context).buttonBarButtonColor,
      );
    }
    return const SizedBox.shrink();
  }
}

// BUTTON: FULL SCREEN

/// MaterialDesktop design fullscreen button.
class MaterialDesktopFullscreenButton extends StatelessWidget {
  /// Icon for [MaterialDesktopFullscreenButton].
  final Widget? icon;

  /// Overriden icon size for [MaterialDesktopFullscreenButton].
  final double? iconSize;

  /// Overriden icon color for [MaterialDesktopFullscreenButton].
  final Color? iconColor;

  const MaterialDesktopFullscreenButton({
    super.key,
    this.icon,
    this.iconSize,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: () => toggleFullscreen(context),
      icon: icon ??
          (isFullscreen(context)
              ? const Icon(Icons.fullscreen_exit)
              : const Icon(Icons.fullscreen)),
      iconSize: iconSize ?? _theme(context).buttonBarButtonSize,
      color: iconColor ?? _theme(context).buttonBarButtonColor,
    );
  }
}

// BUTTON: CUSTOM

/// MaterialDesktop design custom button.
class MaterialDesktopCustomButton extends StatelessWidget {
  /// Icon for [MaterialDesktopCustomButton].
  final Widget? icon;

  /// Icon size for [MaterialDesktopCustomButton].
  final double? iconSize;

  /// Icon color for [MaterialDesktopCustomButton].
  final Color? iconColor;

  /// The callback that is called when the button is tapped or otherwise activated.
  final VoidCallback onPressed;

  const MaterialDesktopCustomButton({
    super.key,
    this.icon,
    this.iconSize,
    this.iconColor,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      icon: icon ?? const Icon(Icons.settings),
      iconSize: iconSize ?? _theme(context).buttonBarButtonSize,
      color: iconColor ?? _theme(context).buttonBarButtonColor,
    );
  }
}

// BUTTON: VOLUME

/// MaterialDesktop design volume button & slider.
class MaterialDesktopVolumeButton extends StatefulWidget {
  /// Icon size for the volume button.
  final double? iconSize;

  /// Icon color for the volume button.
  final Color? iconColor;

  /// Mute icon.
  final Widget? volumeMuteIcon;

  /// Low volume icon.
  final Widget? volumeLowIcon;

  /// High volume icon.
  final Widget? volumeHighIcon;

  /// Width for the volume slider.
  final double? sliderWidth;

  const MaterialDesktopVolumeButton({
    super.key,
    this.iconSize,
    this.iconColor,
    this.volumeMuteIcon,
    this.volumeLowIcon,
    this.volumeHighIcon,
    this.sliderWidth,
  });

  @override
  MaterialDesktopVolumeButtonState createState() =>
      MaterialDesktopVolumeButtonState();
}

class MaterialDesktopVolumeButtonState
    extends State<MaterialDesktopVolumeButton>
    with SingleTickerProviderStateMixin {
  late double volume = controller(context).player.state.volume;

  StreamSubscription<double>? subscription;

  bool hover = false;

  bool mute = false;
  double _volume = 0.0;

  @override
  void setState(VoidCallback fn) {
    if (mounted) {
      super.setState(fn);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    subscription ??= controller(context).player.stream.volume.listen((event) {
      setState(() {
        volume = event;
      });
    });
  }

  @override
  void dispose() {
    subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (e) {
        setState(() {
          hover = true;
        });
      },
      onExit: (e) {
        setState(() {
          hover = false;
        });
      },
      child: Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            if (event.scrollDelta.dy < 0) {
              controller(context).player.setVolume(
                    (volume + 5.0).clamp(0.0, 100.0),
                  );
            }
            if (event.scrollDelta.dy > 0) {
              controller(context).player.setVolume(
                    (volume - 5.0).clamp(0.0, 100.0),
                  );
            }
          }
        },
        child: Row(
          children: [
            const SizedBox(width: 4.0),
            IconButton(
              onPressed: () async {
                if (mute) {
                  await controller(context).player.setVolume(_volume);
                  mute = !mute;
                }
                // https://github.com/media-kit/media-kit/pull/250#issuecomment-1605588306
                else if (volume == 0.0) {
                  _volume = 100.0;
                  await controller(context).player.setVolume(100.0);
                  mute = false;
                } else {
                  _volume = volume;
                  await controller(context).player.setVolume(0.0);
                  mute = !mute;
                }

                setState(() {});
              },
              iconSize: widget.iconSize ??
                  (_theme(context).buttonBarButtonSize * 0.8),
              color: widget.iconColor ?? _theme(context).buttonBarButtonColor,
              icon: AnimatedSwitcher(
                duration: _theme(context).volumeBarTransitionDuration,
                child: volume == 0.0
                    ? (widget.volumeMuteIcon ??
                        const Icon(
                          Icons.volume_off,
                          key: ValueKey(Icons.volume_off),
                        ))
                    : volume < 50.0
                        ? (widget.volumeLowIcon ??
                            const Icon(
                              Icons.volume_down,
                              key: ValueKey(Icons.volume_down),
                            ))
                        : (widget.volumeHighIcon ??
                            const Icon(
                              Icons.volume_up,
                              key: ValueKey(Icons.volume_up),
                            )),
              ),
            ),
            AnimatedOpacity(
              opacity: hover ? 1.0 : 0.0,
              duration: _theme(context).volumeBarTransitionDuration,
              child: AnimatedContainer(
                width:
                    hover ? (12.0 + (widget.sliderWidth ?? 52.0) + 18.0) : 12.0,
                duration: _theme(context).volumeBarTransitionDuration,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      const SizedBox(width: 12.0),
                      SizedBox(
                        width: widget.sliderWidth ?? 52.0,
                        child: SliderTheme(
                          data: SliderThemeData(
                            trackHeight: 1.2,
                            inactiveTrackColor: _theme(context).volumeBarColor,
                            activeTrackColor:
                                _theme(context).volumeBarActiveColor,
                            thumbColor: _theme(context).volumeBarThumbColor,
                            thumbShape: RoundSliderThumbShape(
                              enabledThumbRadius:
                                  _theme(context).volumeBarThumbSize / 2,
                              elevation: 0.0,
                              pressedElevation: 0.0,
                            ),
                            trackShape: _CustomTrackShape(),
                            overlayColor: const Color(0x00000000),
                          ),
                          child: Slider(
                            value: volume.clamp(0.0, 100.0),
                            min: 0.0,
                            max: 100.0,
                            onChanged: (value) async {
                              await controller(context).player.setVolume(value);
                              mute = false;
                              setState(() {});
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 18.0),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// POSITION INDICATOR

/// MaterialDesktop design position indicator.
class MaterialDesktopPositionIndicator extends StatefulWidget {
  /// Overriden [TextStyle] for the [MaterialDesktopPositionIndicator].
  final TextStyle? style;
  const MaterialDesktopPositionIndicator({super.key, this.style});

  @override
  MaterialDesktopPositionIndicatorState createState() =>
      MaterialDesktopPositionIndicatorState();
}

class MaterialDesktopPositionIndicatorState
    extends State<MaterialDesktopPositionIndicator> {
  late Duration position = controller(context).player.state.position;
  late Duration duration = controller(context).player.state.duration;

  final List<StreamSubscription> subscriptions = [];

  @override
  void setState(VoidCallback fn) {
    if (mounted) {
      super.setState(fn);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (subscriptions.isEmpty) {
      subscriptions.addAll(
        [
          controller(context).player.stream.position.listen((event) {
            // Fushi patch (TODO-1243): the clock text only shows whole seconds,
            // so quantizing to kPositionUiThrottleStep (which divides 1000ms)
            // yields the identical string while collapsing ~60fps rebuilds to
            // ~5fps. Skip setState entirely when the quantized value is unchanged.
            final Duration next = event.floorTo(kPositionUiThrottleStep);
            if (next == position) return;
            setState(() {
              position = next;
            });
          }),
          controller(context).player.stream.duration.listen((event) {
            setState(() {
              duration = event;
            });
          }),
        ],
      );
    }
  }

  @override
  void dispose() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Fushi patch (TODO-1243): isolate the mm:ss clock so its second-boundary
    // repaint does not re-raster the shared full-screen controls picture (same
    // integrated-GPU root cause as the seek bar). See PATCHES.md.
    return RepaintBoundary(
      child: Text(
        '${position.label(reference: duration)} / ${duration.label(reference: duration)}',
        style: widget.style ??
            TextStyle(
              height: 1.0,
              fontSize: 12.0,
              color: _theme(context).buttonBarButtonColor,
            ),
      ),
    );
  }
}

class _CustomTrackShape extends RoundedRectSliderTrackShape {
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final height = sliderTheme.trackHeight;
    final left = offset.dx;
    final top = offset.dy + (parentBox.size.height - height!) / 2;
    final width = parentBox.size.width;
    return Rect.fromLTWH(
      left,
      top,
      width,
      height,
    );
  }
}
