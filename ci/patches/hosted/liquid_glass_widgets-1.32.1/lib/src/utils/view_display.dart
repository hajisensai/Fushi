// Added by Fushi (see FUSHI_PATCH.md).

import 'dart:ui' show Display, FlutterView;

/// The refresh rate assumed when none can be read, in Hz.
const double kFallbackDisplayRefreshRate = 60.0;

/// The refresh rate of the display [view] is on, in Hz.
///
/// The only place in this library that may read [FlutterView.display]. That
/// getter looks the view's display id up in `PlatformDispatcher.displays` and
/// throws when it is missing — an assert in debug, a null check in release —
/// and an engine may well leave a view on a display it doesn't list (one that
/// slept or was unplugged). Reading it bare in a build takes the whole
/// subtree down with it.
///
/// A display that isn't listed falls back to the largest listed one. No view,
/// no display at all, or an unusable reading gives
/// [kFallbackDisplayRefreshRate].
double displayRefreshRateOfView(FlutterView? view) {
  final rate = view == null ? null : _displayOfView(view)?.refreshRate;
  return rate != null && rate.isFinite && rate > 0.0
      ? rate
      : kFallbackDisplayRefreshRate;
}

/// The view's display id has no public getter, so whether it is listed can't
/// be asked first. Only the two ways that lookup fails are caught.
Display? _displayOfView(FlutterView view) {
  try {
    return view.display;
  } on AssertionError {
    return _largestDisplay(view.platformDispatcher.displays);
  } on TypeError {
    return _largestDisplay(view.platformDispatcher.displays);
  }
}

Display? _largestDisplay(Iterable<Display> displays) {
  Display? largest;
  var largestArea = -1.0;
  for (final display in displays) {
    final area = display.size.width * display.size.height;
    if (area > largestArea) {
      largest = display;
      largestArea = area;
    }
  }
  return largest;
}
