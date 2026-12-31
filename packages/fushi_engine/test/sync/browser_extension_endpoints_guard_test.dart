import 'dart:io';

import 'package:fushi_engine/sync/interconnect_credential_scope.dart';
import 'package:test/test.dart';

/// 签给浏览器扩展的凭据只到 [kBrowserExtensionEndpoints]。扩展多请求一个端点而这里没跟上，用扩展凭据
/// 连接的人就在那个功能上拿 403；扩展不再请求的端点留在清单里，就是白给的权限。所以两边逐条相等。
///
/// 另一条：按「配对表 = 设备」去读的地方会把扩展凭据当成设备。读原始表的调用点逐个登记。
String _read(File file) => file.readAsStringSync().replaceAll('\r\n', '\n');

/// 去掉块注释与整行注释（注释里会写端点说明）。
String _withoutComments(String source) => source
    .replaceAll(RegExp(r'^\s*/\*.*?\*/', multiLine: true, dotAll: true), '')
    .split('\n')
    .where((String line) => !line.trimLeft().startsWith('//'))
    .join('\n');

/// 字符串字面量里的端点：引号（或模板串里的 `}`）后面紧跟 `/api/…`，到引号、`?` 或 `$` 为止。
final RegExp _endpoint = RegExp(r'''['"`}](/api/[A-Za-z0-9/_-]+)''');

Set<String> _endpointsIn(String source) => <String>{
  for (final RegExpMatch m in _endpoint.allMatches(_withoutComments(source)))
    m.group(1)!,
};

void main() {
  test('抽取规则：认引号与模板串里的端点，跳过注释与别家网址', () {
    expect(
      _endpointsIn('''
// '/api/comment'
/* '/api/block' */
call('/api/a', x);
const u = `\${base}/api/b?id=1`;
fetch('/api/c/file?id=' + id);
const doc = 'https://developer.chrome.com/docs/extensions/reference/api/x';
'''),
      <String>{'/api/a', '/api/b', '/api/c/file'},
    );
  });

  test('扩展源码请求的端点与凭据的允许清单逐条相等', () {
    final Map<String, String> found = <String, String>{};
    final List<File> sources = <File>[
      for (final String dir in <String>['', '/vendor'])
        ...Directory(
          '../../tools/browser-extension$dir',
        ).listSync().whereType<File>().where(
          (File f) => f.path.endsWith('.js') && !f.path.endsWith('.test.js'),
        ),
    ];
    expect(sources.length, greaterThan(40), reason: '扩展源码目录没找到');
    for (final File file in sources) {
      for (final String path in _endpointsIn(_read(file))) {
        found[path] ??= file.uri.pathSegments.last;
      }
    }
    expect(
      <String>[
        for (final MapEntry<String, String> e in found.entries)
          if (!kBrowserExtensionEndpoints.contains(e.key))
            '${e.key}（${e.value}）',
      ],
      isEmpty,
      reason: '扩展请求了允许清单之外的端点：加进 kBrowserExtensionEndpoints 之前先确认扩展凭据该有这个权限',
    );
    expect(
      kBrowserExtensionEndpoints.difference(found.keys.toSet()),
      isEmpty,
      reason: '扩展已不再请求：从 kBrowserExtensionEndpoints 里删掉',
    );
  });

  test('读原始配对表的调用点逐个登记：列设备一律用 pairedInterconnectDevices', () {
    const Map<String, int> raw = <String, int>{
      // 定义与分类本身。
      'packages/fushi_core/lib/src/database/database_library.part.dart': 1,
      'packages/fushi_engine/lib/sync/interconnect_peer_kind.dart': 1,
      'packages/fushi_engine/lib/sync/interconnect_extension_tokens.dart': 1,
      // 按 token / peerId 找一行，或凭据本来就要全读。
      'packages/fushi_engine/lib/ai/agent/agent_session_archive.dart': 1,
      'packages/fushi_engine/lib/sync/interconnect_host_runtime.dart': 3,
      'packages/fushi_engine/lib/sync/interconnect_owner_devices.dart': 2,
      // `pair ls` 自己标出哪一行是浏览器扩展；`pair allow-note-purge` 按 peerId 找一行，
      // 给不给由 setSrsPurgePeer 再判（只有「我的设备」给得了）。
      'packages/fushi_server/lib/src/cli.dart': 2,
    };
    final Map<String, int> actual = <String, int>{};
    for (final String dir in <String>[
      'packages/fushi_core/lib',
      'packages/fushi_engine/lib',
      'packages/fushi_cli/lib',
      'packages/fushi_server/lib',
      'fushi/lib',
    ]) {
      for (final File file
          in Directory('../../$dir')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        final int count = RegExp(
          r'\bgetPairedPeers\(',
        ).allMatches(_withoutComments(_read(file))).length;
        if (count == 0) continue;
        actual[file.path.replaceAll(r'\', '/').replaceFirst('../../', '')] =
            count;
      }
    }
    expect(actual, raw);
  });
}
