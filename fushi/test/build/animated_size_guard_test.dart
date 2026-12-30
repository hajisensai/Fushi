// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

const String _wrapper = 'lib/src/utils/components/fushi_animated_size.dart';

/// Every size animation goes through FushiAnimatedSize: the SDK widget dirties
/// itself during layout once e-ink / reduced motion turns its duration into zero
/// (BUG-6406).
void main() {
  test('scanner ignores comments, strings and prefixed component names', () {
    expect(
      _durations('''
// AnimatedSize(duration: Duration.zero, child: x)
final hint = 'AnimatedSize(duration: Duration.zero)';
FushiAnimatedSize(duration: Duration.zero, child: x);
AnimatedSize(key: key, duration: safe(context, Duration.zero), child: x);
AnimatedSize(duration: motion.duration, child: x);
'''),
      <String>['safe(context,Duration.zero)', 'motion.duration'],
    );
  });

  test('no raw AnimatedSize call outside the shared wrapper', () {
    final List<String> raw = <String>[];
    int scanned = 0;
    for (final SourceFile entry in dartSourcesUnder('lib')) {
      final String path = entry.path;
      scanned++;
      if (path == _wrapper) continue;
      for (final String duration in _durations(entry.text)) {
        raw.add('$path|$duration');
      }
    }
    expectScanScale(
      scanned,
      what: 'AnimatedSize lib sources',
      atLeast: 1200,
      measured: 1547,
    );
    expect(raw, isEmpty, reason: 'Use FushiAnimatedSize.');
  });

  test('shared wrapper animates only behind the zero-duration return', () {
    final String source = maskCommentsAndStrings(
      File(_wrapper).readAsStringSync(),
    );
    // 门控放在消费处（2026-12 动效时长白名单）：先经 fushiMotionDuration，
    // 归零时直接返回 child，不建 AnimatedSize。
    // SDK 的 AnimatedSize 中途搬家会停在半路，包装改用 RenderAnimatedSize 的子类
    // （_ResumingAnimatedSize），不再有原始 AnimatedSize 调用。
    expect(_durations(source), isEmpty);
    expect(
      RegExp(r'\breturn _ResumingAnimatedSize\(').allMatches(source),
      hasLength(1),
    );
    expect(
      RegExp(r'\bextends RenderAnimatedSize\b').allMatches(source),
      hasLength(1),
    );
    expect(
      source,
      matches(
        RegExp(
          r'final Duration duration = fushiMotionDuration\(\s*context,\s*'
          r'widget\.duration,?\s*\);\s*'
          r'if\s*\(duration\s*==\s*Duration\.zero\)\s*\{\s*'
          r'(?:\s*//[^\n]*\n)*\s*return child;\s*\}\s*return _ResumingAnimatedSize\(',
        ),
      ),
    );
  });
}

List<String> _durations(String source) {
  final String code = maskCommentsAndStrings(source);
  final List<String> result = <String>[];
  for (final RegExpMatch call in RegExp(
    r'\bAnimatedSize\s*\(',
  ).allMatches(code)) {
    int depth = 0;
    int start = call.end;
    String? duration;
    for (int i = start; i < code.length; i++) {
      final String character = code[i];
      if (depth == 0 && (character == ',' || character == ')')) {
        final String argument = code.substring(start, i).trim();
        final RegExpMatch? name = RegExp(r'^duration\s*:').firstMatch(argument);
        if (name != null) {
          duration = argument
              .substring(name.end)
              .replaceAll(RegExp(r'\s+'), '');
        }
        start = i + 1;
        if (character == ')') break;
      } else if ('([{'.contains(character)) {
        depth++;
      } else if (')]}'.contains(character)) {
        depth--;
      }
    }
    result.add(duration ?? '<missing-duration>');
  }
  return result;
}
