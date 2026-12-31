// tests-for-changes: fushi/lib/src/ops/** fushi/lib/src/sync/** fushi/lib/src/settings/** fushi/lib/src/pages/** packages/fushi_cli/lib/** packages/fushi_server/lib/** packages/fushi_engine/lib/sync/downloads/** fushi/i18n_src/**
import 'package:flutter_test/flutter_test.dart';

import '../../tool/i18n_source.dart';
import '../helpers/source_corpus.dart';

/// 中文文案里互联的另一头只有一个叫法：「主机」（docs/agent/naming.md「互联对端的中文文案」）。
///
/// 界面、控制通道 / CLI / 服务端的中文提示里不得再出现「对端」或裸 `host`；命令名
/// （`peer host`）、占位符（`<host>`、`$host`）、`host:port`、标识符与注释不算。
final RegExp _cjk = RegExp('[\u4e00-\u9fff]');
final RegExp _banned = RegExp(
  '对端|對端|'
  r'(?<![A-Za-z0-9:/_.$<{\-])(?<!peer )[Hh]ost(?![A-Za-z0-9:/_.>}(\-])',
);

/// 「端對端加密」里夹着「對端」，先摘掉。
String? _hit(String text) =>
    _banned.firstMatch(text.replaceAll('端對端', ''))?.group(0);

final RegExp _literal = RegExp(
  r"'(?:[^'\\]|\\.)*'"
  r'|"(?:[^"\\]|\\.)*"',
);

/// 会把中文送到用户眼前的非 i18n 源码：控制通道、互联设置、CLI、服务端、下载失败文案。
const List<String> _sourceRoots = <String>[
  'lib/src/ops',
  'lib/src/sync',
  'lib/src/settings',
  'lib/src/pages',
  '../packages/fushi_cli/lib',
  '../packages/fushi_server/lib',
  '../packages/fushi_engine/lib/sync/downloads',
];

/// 不是给用户看的中文字面量：登记表的备注。
const Set<String> _notUserText = <String>{'lib/src/sync/host_keyed_state.dart'};

void main() {
  test('中文 i18n 文案把互联的另一头叫「主机」', () {
    final List<String> bad = <String>[
      for (final String locale in const <String>['zh-CN', 'zh-HK'])
        for (final MapEntry<String, String> e in appI18nTable(locale).entries)
          if (_hit(e.value) case final String word)
            '$locale ${e.key}（$word）：${e.value}',
    ];
    expect(bad, isEmpty, reason: '改成「主机 / 主機」，对方是客户端时写「设备」');
  });

  test('代码里的中文提示把互联的另一头叫「主机」', () {
    final List<String> bad = <String>[];
    int scanned = 0;
    for (final String root in _sourceRoots) {
      for (final SourceFile file in dartSourcesUnder(root)) {
        final String path = file.path;
        if (_notUserText.contains(path)) continue;
        scanned++;
        final List<String> lines = file.text.split('\n');
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          if (line.trimLeft().startsWith('//') || !_cjk.hasMatch(line)) {
            continue;
          }
          for (final RegExpMatch m in _literal.allMatches(line)) {
            final String text = m.group(0)!;
            if (!_cjk.hasMatch(text)) continue;
            if (_hit(text.substring(1, text.length - 1)) case final String w) {
              bad.add('$path:${i + 1}（$w）：$text');
            }
          }
        }
      }
    }
    expect(scanned, greaterThan(200), reason: '扫描根失效');
    expect(bad, isEmpty, reason: '见 docs/agent/naming.md');
  });

  test('判据认得出坏写法、放过命令名与占位符', () {
    expect(_hit('连不上对端'), '对端');
    expect(_hit('從對端下載'), '對端');
    expect(_hit('这台 host 不在线'), 'host');
    expect(_hit('端對端加密'), isNull);
    expect(_hit(r'先 peer host start；--device <host>；$host；host:port'), isNull);
    expect(_hit('填 hostId'), isNull);
  });
}
