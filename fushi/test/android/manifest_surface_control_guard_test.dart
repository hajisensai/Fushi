import 'dart:io';

import 'package:test/test.dart';

/// BUG-6881 / BUG-535：manifest 必须**明确**关掉 HCPP
/// （`io.flutter.embedding.android.EnableHcpp` = `false`）。
///
/// 不写不等于关：Flutter 工具按 SDK 通道给默认值，stable 关、其余通道（含从 git 检出、
/// 认不出通道的 SDK）开，并把结果写进构建产物。HCPP 下 Flutter 层被后一个平台视图盖住的
/// 部分会被裁掉，查词弹窗（Flutter 画的面板底 + 透明 WebView）叠在正文 WebView 上时底
/// 就没了，词条直接压在书页上。它也是引擎现在唯一的 SurfaceControl 开关：BUG-535 当年写的
/// `EnableSurfaceControl` 已经没有代码读它，留着只会让人以为关着。
///
/// 合成结果只有真机看得见，这里守 manifest 契约。
void main() {
  // Tests run with CWD = `fushi/`.
  final String manifest = File(
    'android/app/src/main/AndroidManifest.xml',
  ).readAsStringSync().replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');

  /// manifest 里名为 [name] 的 `<meta-data>` 的值（属性顺序不限），没有为 null。
  List<String?> metaValues(String name) => <String?>[
    for (final RegExpMatch tag in RegExp(
      r'<meta-data\b[^>]*>',
    ).allMatches(manifest))
      if (tag.group(0)!.contains('android:name="$name"'))
        RegExp(r'android:value="([^"]*)"').firstMatch(tag.group(0)!)?.group(1),
  ];

  test('manifest 明确关掉 HCPP', () {
    expect(metaValues('io.flutter.embedding.android.EnableHcpp'), <String>[
      'false',
    ], reason: '缺省时非 stable 通道的 SDK 会把它打开，查词弹窗就没有底');
  });

  test('不再写引擎已经不读的 EnableSurfaceControl', () {
    expect(
      metaValues('io.flutter.embedding.android.EnableSurfaceControl'),
      isEmpty,
      reason: '它不起作用，关 SurfaceControl 的是 EnableHcpp',
    );
  });
}
