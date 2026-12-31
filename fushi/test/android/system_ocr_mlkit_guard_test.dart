// tests-for-changes: fushi/android/app/build.gradle fushi/android/app/src/main/AndroidManifest.xml fushi/android/app/src/main/java/app/fushi/reader/SystemOcrChannel.java fushi/android/app/src/main/java/app/fushi/reader/SystemOcrScript.java

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_mask.dart';

/// Android 系统 OCR（unbundled ML Kit）三处登记的同步守卫：
/// 1. `build.gradle` 依赖（unbundled GMS 壳，版本对齐）；
/// 2. `AndroidManifest.xml` 的 `com.google.mlkit.vision.DEPENDENCIES` 安装时模型清单；
/// 3. `SystemOcrChannel.java` + `SystemOcrScript.java` 的识别器选项路由。
///
/// 漏掉任意一处都会变成「安装时不预取模型 / 找不到识别器类 / 静默退回拉丁识别器」。
void main() {
  final String gradle = maskComments(
    File('android/app/build.gradle').readAsStringSync(),
  );
  final String manifest = File(
    'android/app/src/main/AndroidManifest.xml',
  ).readAsStringSync().replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
  final String channel = maskComments(
    File(
      'android/app/src/main/java/app/fushi/reader/SystemOcrChannel.java',
    ).readAsStringSync(),
  );

  test('build.gradle 声明全部五套 unbundled ML Kit 文字识别依赖（不打 bundled 模型）', () {
    for (final String artifact in const <String>[
      'com.google.android.gms:play-services-mlkit-text-recognition:19.0.1',
      'com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.1',
      'com.google.android.gms:play-services-mlkit-text-recognition-chinese:16.0.1',
      'com.google.android.gms:play-services-mlkit-text-recognition-korean:16.0.1',
      'com.google.android.gms:play-services-mlkit-text-recognition-devanagari:16.0.1',
    ]) {
      expect(gradle, contains(artifact), reason: 'missing $artifact');
    }
    expect(
      gradle,
      isNot(contains('com.google.mlkit:text-recognition')),
      reason: 'must stay on unbundled play-services-mlkit artifacts',
    );
  });

  test('AndroidManifest.xml 声明全部五套 ML Kit 安装期依赖模型', () {
    final RegExp metaDataTag = RegExp(r'<meta-data\b[^>]*/>');
    final RegExp attrName = RegExp(r'android:name="([^"]+)"');
    final RegExp attrValue = RegExp(r'android:value="([^"]+)"');
    String? depsValue;
    for (final RegExpMatch tag in metaDataTag.allMatches(manifest)) {
      final String block = tag.group(0)!;
      if (attrName.firstMatch(block)?.group(1) ==
          'com.google.mlkit.vision.DEPENDENCIES') {
        depsValue = attrValue.firstMatch(block)?.group(1);
        break;
      }
    }
    expect(
      depsValue,
      isNotNull,
      reason: 'missing ML Kit DEPENDENCIES meta-data',
    );
    final Set<String> deps = depsValue!
        .split(',')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toSet();
    expect(
      deps,
      containsAll(const <String>[
        'ocr',
        'ocr_japanese',
        'ocr_chinese',
        'ocr_korean',
        'ocr_devanagari',
      ]),
    );
  });

  test('SystemOcrChannel 经 SystemOcrScript 统一路由全部五套识别器选项', () {
    final File scriptFile = File(
      'android/app/src/main/java/app/fushi/reader/SystemOcrScript.java',
    );
    expect(scriptFile.existsSync(), isTrue);
    final String script = maskComments(scriptFile.readAsStringSync());
    expect(script, contains('DEVA'));
    expect(script, contains('"hi"'));
    expect(script, contains('"mr"'));
    expect(script, contains('"ne"'));
    expect(script, contains('"sa"'));

    expect(
      channel,
      contains(
        'com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions',
      ),
    );
    expect(channel, contains('SystemOcrScript.forLanguage('));
    expect(channel, contains('new EnumMap<>(SystemOcrScript.class)'));
    expect(channel, contains('new DevanagariTextRecognizerOptions.Builder()'));
    expect(channel, contains('case DEVA:'));
    expect(channel, contains('case JA:'));
    expect(channel, contains('case ZH:'));
    expect(channel, contains('case KO:'));
    expect(channel, contains('case LATN:'));
  });
}
