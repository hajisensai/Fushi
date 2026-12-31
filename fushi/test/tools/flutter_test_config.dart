import 'dart:async';

/// The tests of the tools run without the app's suite-wide defaults
/// (../flutter_test_config.dart): those import the app, and with them every
/// suite here was compiled with all of `fushi/lib` -- 6376 files for a test of
/// one script -- and ran again after any edit of the app
/// (tool/test_flow/suite_results.dart).
///
/// The Flutter tool takes the nearest configuration only. A suite here that
/// does use the app installs the defaults itself:
/// `main() => app_defaults.testExecutable(_tests)`
/// (suite_inputs_test.dart checks that each one does).
Future<void> testExecutable(FutureOr<void> Function() testMain) async =>
    testMain();
