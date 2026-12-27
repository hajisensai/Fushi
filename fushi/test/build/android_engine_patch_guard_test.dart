// tests-for-changes: ci/patches/flutter-engine/**
// tests-for-changes: tool/flutter_engine/**
// tests-for-changes: fushi/android/build.gradle
// tests-for-changes: fushi/android/gradle/**
// tests-for-changes: fushi/.fvmrc
// tests-for-changes: .github/workflows/flutter-engine-android.yml

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Android 补丁引擎（BUG-6484）的源码守卫：补丁 → 构建脚本 → workflow →
/// artifacts.json → Gradle，任何一环断开都不会编译失败，只会静默打回原版引擎。
///
/// Gradle 换版本的行为由 `fushi/android/gradle/engine-routing-test` 实跑，
/// 下载 / 校验 / 安装由 `test/tools/flutter_sdk_store_test.dart` 实跑。
void main() {
  final Directory fushi = Directory('android').existsSync()
      ? Directory.current
      : Directory('fushi');
  final String repo = fushi.absolute.parent.path;
  String read(String rel) =>
      File('$repo/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  final String flutterVersion =
      (jsonDecode(read('fushi/.fvmrc')) as Map<String, Object?>)['flutter']!
          as String;
  final String androidDir = 'ci/patches/flutter-engine/$flutterVersion/android';
  final List<File> patches =
      Directory('$repo/$androidDir')
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.patch'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  const String deadlockPatch =
      'engine-hybrid-composition-resize-deadlock.patch';

  test('补丁是 LF，且写明编进 libflutter.so 后必有的符号（构建脚本据此核对产物）', () {
    expect(patches, isNotEmpty);
    for (final File p in patches) {
      expect(p.readAsBytesSync().contains(13), isFalse, reason: p.path);
      expect(
        RegExp(
          r'^Fushi-verify-symbol: \S.*$',
          multiLine: true,
        ).allMatches(p.readAsStringSync()),
        hasLength(1),
        reason: p.path,
      );
    }
  });

  test('改窗口尺寸时 raster 线程不再等平台线程（上游 #196255）', () {
    final String patch = read('$androidDir/$deadlockPatch');
    expect(patch, contains('48f037491753a4df5bbe870e4afb825cdf5e18a9'));
    expect(
      patch,
      contains(
        '   if (frame_size_ != frame_size) {\n'
        '-    DestroySurfaces();\n'
        '+    ReleaseOverlayLayers();\n',
      ),
    );
    // 异步清理与合并线程后的新 overlay 抢先：GetLayer 先清掉待销毁的旧表面。
    expect(patch, contains('+  if (pending_java_destroy_) {\n'));
    expect(patch, contains('+  if (!frame) {\n+    return nullptr;\n'));
  });

  test('清理条件：升到带 #196255 的 Flutter（3.52 起）必须删掉这份补丁', () {
    final List<int> v = flutterVersion.split('.').map(int.parse).toList();
    final bool upstreamHasIt = v[0] > 3 || (v[0] == 3 && v[1] >= 52);
    expect(
      upstreamHasIt && File('$repo/$androidDir/$deadlockPatch').existsSync(),
      isFalse,
      reason:
          'Flutter $flutterVersion 已含 flutter/flutter#196255：删掉 $deadlockPatch；'
          'android/ 下没有别的补丁时连同 artifacts.json、构建脚本、workflow 与 '
          'flutter_engine_patched.gradle 一起删（见 $androidDir/README.md）',
    );
  });

  test('artifacts.json（发布后才有）：本仓 release、每个模块钉 SHA-256、补丁齐全', () {
    final File f = File('$repo/$androidDir/artifacts.json');
    if (!f.existsSync()) return; // 还没编出产物：Android 包用原版引擎。
    final Map<String, Object?> m =
        jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
    expect(m['engineVersion'], matches(RegExp(r'^[0-9a-f]{40}$')));
    expect(
      m['baseUrl'],
      'https://github.com/hajisensai/Fushi/releases/download/'
      'flutter-engine-android-$flutterVersion-${m['patchVersion']}',
    );
    expect(m['patches'], <String>[
      for (final File p in patches) p.uri.pathSegments.last,
    ], reason: '补丁集变了：重编引擎、换 patch_version，再更新 artifacts.json');
    final Map<String, Object?> modules = m['modules']! as Map<String, Object?>;
    expect(modules.keys, contains('arm64_v8a_release'));
    for (final MapEntry<String, Object?> e in modules.entries) {
      expect(
        e.key,
        matches(
          RegExp(r'^(arm64_v8a|armeabi_v7a|x86_64)_(release|profile|debug)$'),
        ),
      );
      expect(
        (e.value! as Map<String, Object?>)['sha256'],
        matches(RegExp(r'^[0-9a-f]{64}$')),
      );
    }
  });

  test('Android 构建接上补丁引擎，workflow 用同一个脚本编', () {
    expect(
      RegExp(
        r"^apply from: '(.+)'$",
        multiLine: true,
      ).allMatches(read('fushi/android/build.gradle')).map((Match m) => m[1]),
      <String>[
        'gradle/flutter_engine_repositories.gradle',
        'gradle/flutter_engine_patched.gradle',
      ],
    );
    expect(
      read('fushi/android/gradle/engine-routing-test/build.gradle'),
      contains("apply from: '../flutter_engine_patched.gradle'"),
    );
    final String script = read(
      'tool/flutter_engine/build_patched_android_engine.sh',
    );
    expect(script, contains(r'patches=("$patch_dir"/*.patch)'));
    expect(script, contains('Fushi-verify-symbol'));
    expect(
      read('.github/workflows/flutter-engine-android.yml'),
      allOf(
        contains('tool/flutter_engine/build_patched_android_engine.sh'),
        contains('--steps patch,build,stage'),
        contains('--prerelease --latest=false'),
      ),
    );
  });
}
