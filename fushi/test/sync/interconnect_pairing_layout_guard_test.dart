import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import 'sync_settings_schema_source_corpus.dart';

/// 配对与设备页布局守卫（拍板 zkMTrSuzyy）：
///  (1)「词典查词」小节排在「添加 / 扫码配对」按钮行之后，不再夹在对端列表与按钮之间；
///  (2)「已连接」状态与「测试连接」按钮在同一个 Row 里（左状态右按钮）。
void main() {
  late String client;

  setUpAll(() {
    final String corpus = readSyncSettingsSchemaSource();
    final int start = corpus.indexOf('class _FushiServerConfigWidgetState');
    expect(start, greaterThanOrEqualTo(0), reason: '客户端配置 widget 丢失');
    final int end = corpus.indexOf('class _ServerModeWidget', start);
    expect(end, greaterThan(start));
    client = compactCode(corpus.substring(start, end));
  });

  int at(String needle) =>
      client.indexOf(needle.replaceAll(RegExp(r'\s+'), ''));

  test('词典查词小节在添加 / 配对按钮之后', () {
    final int add = at('t.sync_pair_link_paste');
    final int dict = at('t.interconnect_lookup_section_title');
    expect(add, greaterThanOrEqualTo(0));
    expect(dict, greaterThanOrEqualTo(0));
    expect(dict, greaterThan(add), reason: '词典查词小节又被挪回按钮之前。');
  });

  test('已连接状态与测试连接按钮同一行', () {
    final int pill = at('t.sync_client_connected');
    final int test = at('t.sync_test_connection');
    expect(pill, greaterThanOrEqualTo(0));
    expect(test, greaterThan(pill));
    final int row = client.lastIndexOf('Row(', pill);
    expect(row, greaterThanOrEqualTo(0));
    final String between = client.substring(row, test);
    expect(
      between.contains('ExpansionTile('),
      isFalse,
      reason: '状态与测试按钮之间隔了别的块，不在同一行。',
    );
    expect(
      between.contains('Align('),
      isFalse,
      reason: '测试按钮又被单独包进 Align 另起一行。',
    );
  });
}
