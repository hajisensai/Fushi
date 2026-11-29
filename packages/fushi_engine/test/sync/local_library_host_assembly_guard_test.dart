import 'dart:io';

import 'package:test/test.dart';

/// 架构重构 A3 / A4（审计 capability-from-type-test、host-lifecycle-runtime-fork）：装配期依赖只有
/// 「给了」与「明说没给」两种，宿主周围那一圈只有引擎一份。这里守「同类问题再写就红」：
///
/// 1. [LocalLibraryHostService] 的主构造器里没有可空参数、没有缺省值——以前 21 个可空回调里漏接一个，
///    能力位照报、请求到了才抛 `UnsupportedError`（BUG-714、BUG-2815）；
/// 2. 库服务的各域实现里不再有「回调是 null 就抛 `UnsupportedError`」这种运行时兜底；
/// 3. 生产代码不走 `.partial` 测试入口；
/// 4. 配对落库、凭据加载、P2P 挂接只在引擎的 `InterconnectHostRuntime` 里：宿主不直接碰配对表的
///    写口，也不自己调 server 的 P2P 监听口。
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// 从 [source] 的 [open] 处（一个左括号之前的文本）起，取到与之配对的右括号为止的参数表。
String _parameterList(String source, String open) {
  final int at = source.indexOf(open);
  expect(at, isNonNegative, reason: '找不到 $open');
  int depth = 0;
  for (int i = at + open.length - 1; i < source.length; i++) {
    final String c = source[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return source.substring(at + open.length, i);
    }
  }
  fail('$open 的括号没配上');
}

/// 把参数表按顶层逗号切开（泛型 / 函数类型 / 花括号里的逗号不算）。
List<String> _topLevelParameters(String list) {
  final List<String> out = <String>[];
  final StringBuffer current = StringBuffer();
  int depth = 0;
  // 去掉最外层的命名参数花括号。
  final String body = list.trim();
  final String inner = body.startsWith('{')
      ? body.substring(1, body.lastIndexOf('}'))
      : body;
  for (int i = 0; i < inner.length; i++) {
    final String c = inner[i];
    if (c == '(' || c == '<' || c == '{') depth++;
    if (c == ')' || c == '>' || c == '}') depth--;
    if (c == ',' && depth == 0) {
      out.add(current.toString().trim());
      current.clear();
      continue;
    }
    current.write(c);
  }
  if (current.toString().trim().isNotEmpty) out.add(current.toString().trim());
  return out;
}

Iterable<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

void main() {
  const String service = 'lib/sync/local_library_host_service.dart';

  test('LocalLibraryHostService 主构造器：每个参数 required、不可空、没有缺省值', () {
    final List<String> parameters = _topLevelParameters(
      _parameterList(_read(service), '  LocalLibraryHostService('),
    );
    expect(parameters.length, greaterThan(15));
    for (final String parameter in parameters) {
      expect(
        parameter,
        startsWith('required '),
        reason: '主构造器的参数必须 required：$parameter',
      );
      expect(
        // 参数自己的类型可空 = 类型以 `?` 收尾、后面跟参数名（返回值 / 泛型实参里的 `?` 不算）。
        RegExp(r'\?\s+\w+$').hasMatch(parameter),
        isFalse,
        reason:
            '主构造器里不许有可空类型：宿主可以没有的依赖用 required HostSlot<T> 明说'
            '「接了 / 不适用 / 未接」：$parameter',
      );
      expect(
        parameter.contains('='),
        isFalse,
        reason: '主构造器里不许有缺省值：$parameter',
      );
    }
  });

  test('库服务各域实现里没有「依赖是 null 就抛 UnsupportedError」的运行时兜底', () {
    final List<String> offenders = <String>[];
    for (final File f in _dartFiles('lib/sync/local_library_host_service')) {
      final List<String> lines = _read(f.path).split('\n');
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        if (!line.contains('UnsupportedError(')) continue;
        // 协议外的调用如实拒绝（没装 PDF 模块的 host 收到 PDF 原件）是唯一留下的一处：那个模块没给时
        // 能力位也没报，新旧 client 都不会推。
        if (line.contains('this host cannot import PDF books')) continue;
        offenders.add('${f.path}:${i + 1}: ${line.trim()}');
      }
    }
    expect(offenders, isEmpty, reason: '装配期依赖不齐就不该构造得出来；不要到请求时才抛');
  });

  test('生产代码不走 LocalLibraryHostService.partial / FushiHostAssembly.partial', () {
    final List<String> offenders = <String>[];
    for (final String dir in <String>[
      'lib',
      '../fushi_server/lib',
      '../../fushi/lib',
    ]) {
      for (final File f in _dartFiles(dir)) {
        final String normalized = f.path.replaceAll('\\', '/');
        // 定义处与测试入口之间的互相调用不算。
        if (normalized.endsWith('lib/sync/local_library_host_service.dart') ||
            normalized.endsWith('lib/sync/fushi_sync_server.dart') ||
            normalized.endsWith(
              'lib/sync/fushi_sync_server/host_assembly.part.dart',
            )) {
          continue;
        }
        final String source = _read(f.path);
        if (RegExp(
          r'\b(LocalLibraryHostService|FushiHostAssembly|FushiSyncServer)\.partial\(',
        ).hasMatch(source)) {
          offenders.add(normalized);
        }
      }
    }
    expect(offenders, isEmpty, reason: '生产装配只用主构造器，逐个明说');
  });

  test('配对落库 / 凭据 / P2P 挂接只在 InterconnectHostRuntime 里', () {
    const String runtime = 'lib/sync/interconnect_host_runtime.dart';
    expect(File(runtime).existsSync(), isTrue);
    final RegExp hostOnly = RegExp(
      r'\.upsertPairedPeer\(|\.revokePairedPeer\(|\.startP2pListener\(|'
      r'\.stopP2pListener\(|\bp2pPeerResolver\s*=|\.recordPairing\(|'
      r'FushiTlsIdentityStore\([^)]*\)\s*\.loadOrCreate\(|'
      r'\bpruneDeadInterconnectFileBox\(',
    );
    final List<String> offenders = <String>[];
    for (final String dir in <String>[
      '../fushi_server/lib',
      '../../fushi/lib',
    ]) {
      for (final File f in _dartFiles(dir)) {
        final List<String> lines = _read(f.path).split('\n');
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          if (line.trimLeft().startsWith('//')) continue;
          if (hostOnly.hasMatch(line)) {
            offenders.add(
              '${f.path.replaceAll('\\', '/')}:${i + 1}: ${line.trim()}',
            );
          }
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些是互联 host 运行时的事（app 与无头服务端共用一份）：宿主经 '
          'InterconnectHostRuntime 的 persistPairedPeer / revokePeer / reconcileP2p / '
          'start / InterconnectHostTls.load 办，不各写一份',
    );
  });
}
