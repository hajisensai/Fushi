import 'dart:io';

import 'test_flow/pre_push_selection.dart' show kCiSkippedPackages;

/// Print the same package-loop exclusions used by local change selection.
void main() => stdout.writeln(kCiSkippedPackages.join(' '));
