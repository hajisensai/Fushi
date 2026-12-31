// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*

/// 守卫（BUG-6984）：测试把 `HttpClient` 接到本机假服务器时，一律经
/// `package:fushi_net_trust/testing.dart` 的 `connectOnlyTo`，不自己设 `connectionFactory`。
///
/// Dart 的 `HttpClient` 默认读 `HTTPS_PROXY`：只换了 `connectionFactory`，在设了代理的
/// 机器上 https 请求会先对假服务器发 `CONNECT`，用例必红；没设代理的机器上照样绿，
/// 写的人看不出来。`connectOnlyTo` 把「直连」和「换连接」绑在一起。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';

/// 不经 `connectOnlyTo` 的文件与理由。
const Map<String, String> _exempt = <String, String>{
  'test/helpers/ai_route_e2e_kit.dart':
      '换的是整个 HttpOverrides；app 的客户端随后会自己设 findProxy，'
      '所以它在 findProxyFromEnvironment 上改成直连',
};

final RegExp _assignment = RegExp(r'\.\s*connectionFactory\s*=(?!=)');

void main() {
  final List<SourceFile> sources = <SourceFile>[
    ...dartSourcesUnder('test'),
    for (final Directory package in Directory(
      '../packages',
    ).listSync().whereType<Directory>())
      if (Directory('${package.path}/test').existsSync())
        ...dartSourcesUnder('${package.path}/test'),
  ];
  final Set<String> hits = <String>{
    for (final SourceFile f in sources)
      if (f.text.contains('connectionFactory') &&
          _assignment.hasMatch(f.maskedCode))
        f.path,
  };

  test('测试不直接设 connectionFactory', () {
    expect(
      sources.map((SourceFile f) => f.path),
      contains(startsWith('../packages/fushi_engine/test/')),
      reason: '没扫到各包的测试，下面的结论不作数',
    );
    expect(
      hits.difference(_exempt.keys.toSet()),
      isEmpty,
      reason:
          '改用 package:fushi_net_trust/testing.dart 的 connectOnlyTo，'
          '否则在设了 HTTPS_PROXY 的机器上必红',
    );
  });

  test('豁免清单没有过期条目', () {
    expect(_exempt.keys.toSet().difference(hits), isEmpty);
  });
}
