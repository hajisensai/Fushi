@Timeout(Duration(minutes: 3))
library;

import 'package:test/test.dart';

import 'dist_shim_update_test.dart' show ShimUpdatePart, distShimUpdateTests;

/// 装新脚本：答不了 hello、断在中途、正被占用时。
void main() => distShimUpdateTests(ShimUpdatePart.install);
