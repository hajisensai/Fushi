// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/fushi_server/bin/**
// tests-for-changes: packages/fushi_cli/bin/**

/// 守卫（BUG-5994）：**出站 TLS 信任根只有一处装配**。
///
/// ## 为什么要守
///
/// Windows 上 dart:io 只信任启动时从本机证书存储枚举到的根，不走系统链验证（没有按需下载
/// 根证书）；本机存储缺 `USERTrust ECC` 的机器上 github.com 的全部下载握手失败。修法是
/// `packages/fushi_net_trust`：随包 Mozilla 根快照，每个 isolate 第一次出站前追加进
/// `SecurityContext.defaultContext`。它只在两条路上生效：
///
/// 1. client 经唯一构造点 `createTrustedHttpClient()` 建——它先装本 isolate 的根；
/// 2. 进程 / 根 isolate 入口调 `ensureAppTlsTrust()`——本 isolate 里第三方库自己建的默认
///    client 也用上。
///
/// 修之前全仓有 20 多处各自 `HttpClient()`：任何一处在没装过根的后台 isolate 里出站，就是
/// 同一个 bug 换个地方再长出来。所以守的是机制，不是某几个调用点：
///
/// * 产品代码里 `HttpClient(` 构造只许出现在构造点本身（代理、超时等装配叠在它之上，
///   见 `outbound_http_discipline_guard_test.dart`）；
/// * 客户端信任集合不许另起：`SecurityContext(withTrustedRoots: true)` 只用系统存储，
///   绕过随包根；
/// * app 的入口装配 `installEntryPointHostBindings()` 与各包 `bin/` 的 `main` 都装根
///   （入口必经前者由 analyzer 规则 `fushi_process_entry_claims_scratch_session` 守）。
///
/// vendored 上游插件（`flutter_inappwebview_*`）不改写：它们的 `HttpClient()` 跑在主
/// isolate，入口已经装过根，默认上下文就是带根的那一份。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 唯一构造点（仓库相对路径）。
const String kTrustedFactoryFile =
    'packages/fushi_net_trust/lib/src/app_tls_trust.dart';

/// vendored 上游插件：路径前缀 → 为什么不改写。
const Map<String, String> kVendoredPrefixes = <String, String>{
  'packages/flutter_inappwebview_linux/':
      '上游 flutter_inappwebview_linux 原样 vendored（逐字节对上游，见 UPSTREAM.md）；'
      '它的 HttpClient() 在主 isolate 跑，入口已装根。',
  'packages/flutter_inappwebview_windows/':
      '上游 flutter_inappwebview_windows vendored fork；它的 HttpClient() 在主 isolate '
      '跑，入口已装根。',
};

/// 各包的进程入口目录（`bin/`）：每个 `main` 都要装根。新增带 `bin/` 的包时这里要加
/// （「完整性」用例会红）。
const List<String> kBinRoots = <String>[
  '../packages/fushi_cli/bin',
  '../packages/fushi_server/bin',
];

/// `HttpClient(` 构造：左边界排除标识符字符与成员访问（`createTrustedHttpClient(`、
/// `yt.YoutubeHttpClient(`、`HttpClient.findProxyFromEnvironment(` 都不算），
/// 容忍 `dart format` 折行。
final RegExp kHttpClientConstruction = RegExp(
  r'(?<![A-Za-z0-9_$.])HttpClient\s*\(',
);

/// 只用系统存储的客户端信任集合。
final RegExp kSystemOnlyTrust = RegExp(r'withTrustedRoots\s*:\s*true');

/// 本仓自有的、要装根的入口调用。
final RegExp kEnsureCall = RegExp(r'(?<![A-Za-z0-9_$.])ensureAppTlsTrust\s*\(');

String _repoPath(String corpusPath) => corpusPath.startsWith('../')
    ? corpusPath.substring(3)
    : 'fushi/$corpusPath';

List<SourceFile> _scanned() => <SourceFile>[
  ...productDartSources(),
  for (final String root in kBinRoots) ...dartSourcesUnder(root),
];

String? _vendoredPrefixOf(String repoPath) {
  for (final String prefix in kVendoredPrefixes.keys) {
    if (repoPath.startsWith(prefix)) return prefix;
  }
  return null;
}

/// 文件 → 命中的判据名（注释与字符串已掩掉）。
Map<String, Set<String>> _violations(Iterable<SourceFile> files) {
  final Map<String, Set<String>> out = <String, Set<String>>{};
  for (final SourceFile f in files) {
    final String repo = _repoPath(f.path);
    if (repo.startsWith('packages/fushi_net_trust/')) continue;
    if (_vendoredPrefixOf(repo) != null) continue;
    final Set<String> hit = _matched(f.maskedCode);
    if (hit.isNotEmpty) out[repo] = hit;
  }
  return out;
}

Set<String> _matched(String code) => <String>{
  if (kHttpClientConstruction.hasMatch(code)) 'HttpClient(',
  if (kSystemOnlyTrust.hasMatch(code)) 'withTrustedRoots: true',
};

/// 合成语料：与真实扫描同一套掩码 + 判据。
Set<String> _matchedIn(String source) =>
    _matched(maskCommentsAndStrings(source));

void main() {
  test('扫描规模哨兵：app 与全部包的 lib、各包 bin 都被枚举到了', () {
    expectScanScale(
      _scanned().length,
      what: '产品代码 .dart（fushi/lib、packages/*/lib、packages/*/bin）',
      atLeast: 7000,
      measured: 8858,
    );
  });

  test('产品代码只经 createTrustedHttpClient 构造 HttpClient、不另起系统信任集合', () {
    expect(
      _violations(_scanned()),
      isEmpty,
      reason:
          '这些文件绕过了唯一构造点：裸 HttpClient(...) 在没装过随包根的后台 isolate 里出站，'
          'Windows 本机存储缺根时握手失败（BUG-5994）。\n'
          '公网出站用 fushi_engine 的 createAppHttpClient / createAppHttpIoClient / '
          'createAppDio（代理 + 信任根）；直连本机 / 局域网用 fushi_net_trust 的 '
          'createTrustedHttpClient(context: ...)（再去 outbound_http_discipline_guard_test '
          '登记为什么不走代理）。不要用 SecurityContext(withTrustedRoots: true) 另建客户端信任集合。',
    );
  });

  test('构造点本身确实构造 HttpClient（守卫没有虚挂）', () {
    final String src = File('../$kTrustedFactoryFile').readAsStringSync();
    expect(
      kHttpClientConstruction.hasMatch(maskCommentsAndStrings(src)),
      isTrue,
    );
    expect(
      topLevelFunctionBody(src, 'createTrustedHttpClient'),
      allOf(isNotNull, contains('ensureAppTlsTrust()')),
      reason: '唯一构造点必须先装本 isolate 的信任根再构造',
    );
  });

  test('vendored 豁免不虚挂：每个前缀下仍有 HttpClient 构造', () {
    final Map<String, bool> seen = <String, bool>{
      for (final String p in kVendoredPrefixes.keys) p: false,
    };
    for (final SourceFile f in productDartSources()) {
      final String? prefix = _vendoredPrefixOf(_repoPath(f.path));
      if (prefix != null && kHttpClientConstruction.hasMatch(f.maskedCode)) {
        seen[prefix] = true;
      }
    }
    seen.forEach((String prefix, bool hit) {
      expect(
        hit,
        isTrue,
        reason: '$prefix 下已没有 HttpClient 构造，把它从 kVendoredPrefixes 删掉',
      );
    });
  });

  test('app 的入口装配先装信任根', () {
    final String src = File('lib/src/engine_bindings.dart').readAsStringSync();
    final String? body = topLevelFunctionBody(
      src,
      'installEntryPointHostBindings',
    );
    expect(body, isNotNull);
    expect(
      kEnsureCall.hasMatch(body!),
      isTrue,
      reason:
          'installEntryPointHostBindings() 是每个 app 入口（main / popupMain / '
          'secondScreenMain / 后台引擎）必经的装配，必须调 ensureAppTlsTrust()',
    );
  });

  test('各包 bin/ 的 main 都装信任根', () {
    final List<SourceFile> mains = <SourceFile>[
      for (final String root in kBinRoots)
        for (final SourceFile f in dartSourcesUnder(root))
          if (topLevelFunctionBody(f.text, 'main') != null) f,
    ];
    expect(mains.length, greaterThanOrEqualTo(kBinRoots.length));
    for (final SourceFile f in mains) {
      expect(
        kEnsureCall.hasMatch(topLevelFunctionBody(f.text, 'main')!),
        isTrue,
        reason: '${f.path} 的 main 没调 ensureAppTlsTrust()',
      );
    }
  });

  test('kBinRoots 完整：每个带 bin/ 的产品包都登记了', () {
    final Set<String> listed = kBinRoots.toSet();
    for (final String root in productSourceRoots()) {
      if (!root.startsWith('../packages/')) continue;
      final String bin = '${root.substring(0, root.length - 'lib'.length)}bin';
      if (_vendoredPrefixOf(_repoPath('$bin/')) != null) continue;
      if (!Directory(bin).existsSync()) continue;
      expect(listed, contains(bin), reason: '$bin 是进程入口目录，加进 kBinRoots');
    }
  });

  group('判据自校验（合成语料）', () {
    test('裸构造各种写法都抓到', () {
      expect(_matchedIn('final c = HttpClient();'), <String>{'HttpClient('});
      expect(_matchedIn('final c = HttpClient(context: ctx);'), <String>{
        'HttpClient(',
      });
      expect(_matchedIn('final c = HttpClient\n(\n);'), <String>{
        'HttpClient(',
      });
      expect(
        _matchedIn('final c = x ?? HttpClient()..connectionTimeout = t;'),
        <String>{'HttpClient('},
      );
    });

    test('系统信任集合另起也抓到', () {
      expect(
        _matchedIn('final s = SecurityContext(withTrustedRoots: true);'),
        <String>{'withTrustedRoots: true'},
      );
      expect(
        _matchedIn('final s = SecurityContext(withTrustedRoots:true);'),
        <String>{'withTrustedRoots: true'},
      );
    });

    test('构造点调用、同名后缀类型、静态成员、注释与字符串不误伤', () {
      expect(_matchedIn('final c = createTrustedHttpClient();'), isEmpty);
      expect(_matchedIn('final c = createAppHttpClient();'), isEmpty);
      expect(_matchedIn('final y = yt.YoutubeHttpClient(inner);'), isEmpty);
      expect(_matchedIn('HttpClient.findProxyFromEnvironment(uri);'), isEmpty);
      expect(_matchedIn('final HttpClient c = make();'), isEmpty);
      expect(_matchedIn('// 以前是 HttpClient()\nfinal x = 1;'), isEmpty);
      expect(_matchedIn("const s = 'HttpClient()';"), isEmpty);
      expect(
        _matchedIn('final s = SecurityContext(withTrustedRoots: false);'),
        isEmpty,
      );
    });

    test('入口装根判据认调用、不认同名前缀', () {
      expect(kEnsureCall.hasMatch('  ensureAppTlsTrust();'), isTrue);
      expect(kEnsureCall.hasMatch('  x.ensureAppTlsTrust();'), isFalse);
      expect(kEnsureCall.hasMatch('  _ensureAppTlsTrust();'), isFalse);
    });
  });
}
