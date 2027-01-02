// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
@Tags(<String>['mem-heavy'])
library;

import 'package:flutter_test/flutter_test.dart';

import 'native_always_no_fallback_guard_test.dart'
    show NoFallbackPart, nativeAlwaysNoFallbackTests;

/// 经 Future 链、转手函数与别的包转交之后的变异。
void main() => nativeAlwaysNoFallbackTests(NoFallbackPart.forwarded);
