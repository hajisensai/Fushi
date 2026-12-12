// 删除词典时连带清掉词典翻阅里按词典名存的设置（隐藏前缀、竖排名单、默认词典），
// 见 spec docs/specs/2026-12-10-mdx-browse-mode.md「第 4 批实现偏差」D12。
//
// 层次理由：删除入口 [DictionaryMaintenanceService.deleteDictionary] /
// [deleteDictionaries] 接着真 Drift 库、文件系统与 FFI 引擎重载，flutter_test 里起不全
// （同 dictionary_delete_engine_reload_guard_test.dart 的取舍）。清理本身的行为由
// dict_browse_widgets_test.dart 的「M9」用例对 PreferencesRepository 直接测；这里守住
// 两条删除路径都调到它。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 从 [signature] 起到函数体配平的右花括号为止。
String _bodyOf(String src, String signature) {
  final int start = src.indexOf(signature);
  expect(start, greaterThanOrEqualTo(0), reason: '$signature not found');
  final int open = src.indexOf('{', src.indexOf(')', start));
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(start, i + 1);
  }
  fail('unbalanced body for $signature');
}

void main() {
  final String src = File(
    'lib/src/models/dictionary_maintenance_service.dart',
  ).readAsStringSync();

  test('删单本词典：清掉它的翻阅设置', () {
    final String body = _bodyOf(
      src,
      'Future<void> deleteDictionary(Dictionary dictionary)',
    );
    expect(body, contains('forgetDictBrowseDictionaries('));
    expect(
      body.indexOf('forgetDictBrowseDictionaries('),
      greaterThan(body.indexOf('deleteDictionaryMeta(')),
      reason: '词典行删掉之后再清（删失败时设置还在）',
    );
  });

  test('删全部词典：清掉所有被删词典的翻阅设置', () {
    final String body = _bodyOf(src, 'Future<void> deleteDictionaries()');
    expect(body, contains('forgetDictBrowseDictionaries('));
  });
}
