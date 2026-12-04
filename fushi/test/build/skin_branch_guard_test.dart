import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/scan_scale.dart';
import '../helpers/source_mask.dart';

/// 功能页不读设计系统皮肤（O2 skin-branch-leaks-into-features）。
///
/// 皮肤判据 `isGlassDesign` / `isGlassDesignTheme` / `FushiGlassTheme.glassDesign`
/// 只许在公共组件层（`lib/src/utils/components/**`、`lib/src/utils/adaptive/**`）
/// 与主题根（`lib/src/models/theme_notifier.dart`，皮肤在这里写进主题）读取。功能页要
/// 两套设计系统时走 `utils/components/fushi_skin.dart`：语义色读 `FushiRoleColors`，
/// 整块结构用 `FushiSkinSwitch` / `fushiPresentBySkin` 分派两套完整实现，其余差异
/// 进公共组件本身。
///
/// 存量按文件记在 `skin_branch_ledger.json`，只减不增：新文件为 0、存量文件不得
/// 超过账本；某文件减少后账本必须同步调低（否则红），清零的文件从账本删掉。
const String _ledgerPath = 'test/build/skin_branch_ledger.json';

final RegExp _skinRead = RegExp(
  r'(?<![\w$])isGlassDesign(Theme)?(?![\w$])|\.glassDesign(?![\w$])',
);

int skinReadCount(String source) =>
    _skinRead.allMatches(maskCommentsAndStrings(source)).length;

bool _exempt(String rel) =>
    rel.startsWith('lib/src/utils/components/') ||
    rel.startsWith('lib/src/utils/adaptive/') ||
    rel == 'lib/src/models/theme_notifier.dart';

void main() {
  test('计数只认代码里的皮肤读取，忽略注释与字符串', () {
    expect(
      skinReadCount('''
/// 旧写法 isGlassDesign(context)
final String s = 'isGlassDesign';
final bool a = isGlassDesign(context);
final bool b = isGlassDesignTheme(theme);
final bool c = theme.extension<FushiGlassTheme>()?.glassDesign == true;
final bool d = myIsGlassDesignHelper;
'''),
      3,
    );
  });

  test('棘轮：功能页的皮肤读取只减不增', () {
    final Map<String, dynamic> ledger =
        jsonDecode(File(_ledgerPath).readAsStringSync())
            as Map<String, dynamic>;
    final List<String> over = <String>[];
    final List<String> stale = <String>[];
    final Set<String> seen = <String>{};
    int scanned = 0;
    for (final FileSystemEntity f in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final String rel = f.path.replaceAll(r'\', '/');
      if (_exempt(rel)) continue;
      scanned++;
      final int n = skinReadCount(f.readAsStringSync());
      final int cap = (ledger[rel] as int?) ?? 0;
      if (ledger.containsKey(rel)) seen.add(rel);
      if (n > cap) over.add('$rel: $n > $cap');
      if (n < cap) stale.add('"$rel": $n（账本 $cap）');
    }
    for (final String rel in ledger.keys) {
      if (!seen.contains(rel)) stale.add('"$rel": 文件已不存在，删掉这一条');
    }
    expectScanScale(
      scanned,
      what: 'lib Dart files outside the design-system layer',
      atLeast: 2700,
      measured: 3365,
    );
    expect(
      over,
      isEmpty,
      reason:
          '功能页不读皮肤：语义色读 FushiRoleColors，整块结构用 FushiSkinSwitch / '
          'fushiPresentBySkin 分派两套实现，其余差异做进公共组件'
          '（lib/src/utils/components/fushi_skin.dart）。',
    );
    expect(
      stale,
      isEmpty,
      reason: '账本只减不增：这些文件的皮肤读取已减少，把 $_ledgerPath 调到实际值（0 就删掉）。',
    );
  });
}
