// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_server/lib/src/self_update/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AdjacentStrings,
        ArgumentList,
        AstNode,
        BinaryExpression,
        ClassDeclaration,
        CompilationUnit,
        CompilationUnitMember,
        ConstructorDeclaration,
        EnumDeclaration,
        Expression,
        ExtensionDeclaration,
        ExtensionTypeDeclaration,
        FunctionDeclaration,
        InstanceCreationExpression,
        InterpolationElement,
        InterpolationExpression,
        InterpolationString,
        IsExpression,
        MethodInvocation,
        MixinDeclaration,
        NamedType,
        PrefixedIdentifier,
        PropertyAccess,
        SimpleIdentifier,
        SimpleStringLiteral,
        StringInterpolation,
        StringLiteral,
        TypeAlias;
import 'package:analyzer/dart/ast/token.dart' show Token;
import 'package:test/test.dart';

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart'
    show
        DartSource,
        declarationKind,
        declarationName,
        namedArgumentNodes,
        nodesOf,
        ownerOf;
import '../../helpers/product_source_roots.dart';
import '../../helpers/source_corpus.dart';
import '../../helpers/source_corpus_ast.dart';

/// 自更新栈合一（架构重构 Q1 / update-stack-fork）的结构守卫。
///
/// 收口之后每类事实只有一个**归属**，这里按「白名单归属」守，而不是黑名单字面量：
/// 扫描范围内凡是出现某类判据的痕迹就算违规，真正需要它的少数位置按「文件 + 符号」
/// 显式列进白名单（不按变量名、引号、字符类顺序放行）。
///
/// * release 模型（tag / 版本比较、通道准入、资产命名的轨道、digest 规范化）只在
///   `packages/fushi_engine/lib/updates/release_model.dart` 与
///   `packages/fushi_core/lib/sha256_digest.dart`。扫描范围 = app 与服务端的全部
///   自更新代码 + 所有消费 GitHub release JSON 的文件（`fushi/lib` 与
///   `packages/*/lib` 里出现 `'tag_name'` / `'prerelease'` / `'browser_download_url'`
///   字面量的文件；`'draft'` 与普通目录名重名，不作入口）。
/// * 版本串规范化（剥前导 v、剪 `+build`）全仓只有 release 模型一份：`fushi/lib`
///   与 `packages/*/lib` 里作用在 version / tag 上的 `replaceFirst(RegExp('^[vV]')`、
///   `startsWith('v')`、`split('+')` / `indexOf('+')` 一律违规。
/// * 64 位 hex（SHA-256）判据全仓只有一份：`fushi/lib/**` 与 `packages/*/lib/**`
///   不得自写 `[...]{64}`，改用 `isSha256Hex` / `normalizeSha256Digest` /
///   `kSha256HexPattern`。
/// * 下载只有一个引擎（`fushi_engine` 的 ResumableDownloader / SegmentedDownloader /
///   DownloadPlan / SourceSpeedLedger / probeDownloadSources）：更新代码不手写落盘、
///   不自写分片规划或 Range 请求、不再赛跑选源（BUG-5673）。
/// * 传输层 `update_transfer.dart` 不 import 任何 UI 包。
/// * 平台只在 `updaterForCurrentPlatform` 选一次：整个扫描范围里不写 `Platform.isX` /
///   `defaultTargetPlatform` / `TargetPlatform.`，全 app 不按安装器类型分派（`is
///   XxxUpdater`、`XxxUpdater()` 对象模式 / 构造、`runtimeType ==`），差异走
///   `PlatformUpdater` 的方法（含换包交接对账、安装后是否重启、下载目录区域）。
///   安装器自己的实现文件是这些事实的归属，不在此列。
///
/// 基于 `package:analyzer` 语法树：相邻字符串字面量（`AdjacentStrings`，如
/// `'pre' 'release'`）合并成同一个值再匹配，插值 `${...}` 里的表达式作为普通 AST
/// 子树被扫描（`'${r['prerelease']}'`）。
void main() {
  List<File> dartFilesUnder(String dir) => Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where(
        (File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'),
      )
      .toList();

  String rel(File f) => f.path.replaceAll(r'\', '/');

  // `lib` + 各包的 `lib`：经共享语料（生成文件不收）。
  final List<SourceFile> libFiles = productDartSources();

  final Map<String, _Scan> scans = <String, _Scan>{
    for (final SourceFile f in libFiles) f.path: _Scan(f.unit),
  };
  _Scan scanOf(String path) => scans[path] ?? _Scan(DartSource.file(path).unit);

  final Set<String> updateScope = <String>{
    for (final File f in Directory(
      'lib/src/utils/misc',
    ).listSync().whereType<File>())
      if (RegExp(r'[\\/]update_[^\\/]*\.dart$').hasMatch(f.path) ||
          f.path.endsWith('platform_updater.dart') ||
          f.path.endsWith('flatpak_updater.dart') ||
          f.path.endsWith('mac_update_handoff.dart'))
        rel(f),
    for (final File f in dartFilesUnder('lib/src/utils/misc/updaters')) rel(f),
    for (final File f in dartFilesUnder('lib/src/updates')) rel(f),
    for (final File f in dartFilesUnder(
      '../packages/fushi_server/lib/src/self_update',
    ))
      rel(f),
    // 所有消费 GitHub release JSON 的文件（whats_new 页 / 预发布徽标 …）。
    for (final MapEntry<String, _Scan> e in scans.entries)
      if (_consumesReleaseJson(e.value)) e.key,
  }..removeWhere((String p) => p.endsWith('updates/release_model.dart'));

  test('哪些更新来源可信只由 UpdateOrigin 定义，消费端都从它派生', () {
    const String home = 'lib/src/utils/misc/update_checker_net.dart';
    final Iterable<SourceFile> sources = libFiles.where(
      (SourceFile f) => updateScope.contains(f.path.replaceAll(r'\', '/')),
    );
    expect(sources.map((SourceFile f) => f.path), contains(home));

    // 盖可信印记的唯一关口：只许传来源的结论；写死 true 只有验签通过那一处。
    final List<String> stamps = <String>[
      for (final SourceFile f in sources)
        if (f.path != home)
          for (final Expression e in namedArgumentNodes(f.unit, 'trusted'))
            e.toSource(),
    ];
    expect(stamps.where((String s) => s == 'true'), hasLength(1));
    expect(
      stamps.where((String s) => s != 'true'),
      everyElement(endsWith('.origin.trusted')),
    );
    expect(stamps.length, greaterThan(3));

    // 别处不许自己认主机 / 镜像前缀来判断可信。
    final List<String> hosts = <String>[
      for (final SourceFile f in sources)
        if (f.path != home &&
            RegExp(
              r'\bisGitHubMirrorUrl\b|fushi\.moe/releases|UpdateOrigin\.\w+\(trusted',
            ).hasMatch(f.text))
          f.path,
    ];
    expect(hosts, isEmpty);
    expect(
      RegExp(
        r'\(trusted: true\)',
      ).allMatches(libFiles.firstWhere((SourceFile f) => f.path == home).text),
      hasLength(2),
    );
  });

  test('fixture sanity: the scanned sets are not empty', () {
    expect(updateScope.length, greaterThan(20));
    expect(
      updateScope,
      containsAll(<String>[
        'lib/src/pages/implementations/whats_new_page.dart',
        '../packages/fushi_server/lib/src/self_update/server_release.dart',
      ]),
    );
    expect(libFiles.length, greaterThan(500));
  });

  test('同一行的成员和换行声明按语法归属，局部函数不改变白名单边界', () {
    const String text =
        'class A { int a = 1; int b = 2;\n'
        'String\nread() { String local() => "tag"; return local(); } }';
    final _Scan scan = _scan(text);
    expect(scan.symbolAt(text.indexOf('1')), 'A.a');
    expect(scan.symbolAt(text.indexOf('2')), 'A.b');
    expect(scan.symbolAt(text.indexOf('tag')), 'A.read');
  });

  test(
    'scanner sanity: catches every spelling the reviews found bypassing it',
    () {
      const String mutants = r'''
bool a(Map r) => (r["prerelease"] as bool?) ?? false;
bool b(Map decoded) => decoded['draft'] == true;
final RegExp c = RegExp(r'^[a-f0-9]{64}$');
final RegExp d = RegExp('[0-9A-Fa-f]{64}');
bool e(String v) => v.startsWith("sha256:");
bool f(String tag) => tag.contains('-beta.');
String g(String v) => v.substring(0, v.indexOf('+'));
void h(File f, List<int> c) => f.writeAsBytesSync(c, mode: FileMode.append);
Object mutA(Object u) => switch (u) { WindowsUpdater() => 1, _ => 0 };
bool mutB() => defaultTargetPlatform == TargetPlatform.windows;
Map<String, String> mutC(int a, int b) => {HttpHeaders.rangeHeader: 'bytes=$a-$b'};
bool mutE(Map r) => r['pre' 'release'] == true;
bool mutI(Map r) => '${r['prerelease']}' == 'true';
bool mutR(Object u) => u.runtimeType == Object;
String mutV(String version) => version.trim().replaceFirst(RegExp('^[vV]'), '');
String mutW(String tag) => tag.startsWith('v') ? tag.substring(1) : tag;
String mutX(String version) =>
    version
        .split('+')
        .first;
String mutY(Map r) => r['tag_name'].toString().replaceFirst(RegExp('^v'), '');
String mutZ(String raw) {
  final String version = raw.replaceFirst(RegExp(r'^v'), '');
  return version;
}
List<int> _planDownloadSegments(int total) => <int>[total];
int _comparePrereleaseIds(String a, String b) => a.compareTo(b);
''';
      final _Scan scan = _scan(mutants);
      final List<String> hits = <String>[
        for (final _Rule rule in <_Rule>[
          ..._releaseRules,
          _hexRule,
          _sinkRule,
          _engineRule,
          _platformRule,
          _installerDispatchRule,
          _versionNormalizationRule,
        ])
          for (final _Hit hit in rule.find(scan)) '${rule.name}@${hit.symbol}',
      ];
      for (final String symbol in <String>[
        'a',
        'b',
        'c',
        'd',
        'e',
        'f',
        'g',
        'h',
        'mutA',
        'mutB',
        'mutC',
        'mutE',
        'mutI',
        'mutR',
        'mutV',
        'mutW',
        'mutX',
        'mutY',
        'mutZ',
        '_planDownloadSegments',
        '_comparePrereleaseIds',
      ]) {
        expect(
          hits.any((String h) => h.endsWith('@$symbol')),
          isTrue,
          reason: 'mutant $symbol must be caught; hits: $hits',
        );
      }
      // 只读 prerelease、不读 tag 的消费者（预发布徽标）也要被纳入扫描范围。
      expect(
        _consumesReleaseJson(
          _scan("bool mutD(Map r) => r['prerelease'] == true;"),
        ),
        isTrue,
      );
      expect(
        _consumesReleaseJson(_scan("final String dir = 'draft';")),
        isFalse,
        reason: "'draft' 与普通目录名重名，不作入口",
      );
    },
  );

  test(
    'release facts (track / version / digest / asset naming) have one owner',
    () {
      // 文件 + 符号 → 允许的规则。只有「造一个 release 形状的 map」的地方能写
      // prerelease / draft 键：tag 重定向合成正式版 release、透传清单字段。
      const Map<String, Set<String>> allow = <String, Set<String>>{
        'lib/src/utils/misc/update_checker_release.dart::buildStableReleaseFromTag':
            <String>{'release-json-flag'},
        'lib/src/utils/misc/update_checker_release.dart::buildReleaseFromManifest':
            <String>{'release-json-flag'},
      };
      final List<String> offenders = <String>[];
      for (final String path in updateScope) {
        final _Scan scan = scanOf(path);
        for (final _Rule rule in _releaseRules) {
          for (final _Hit hit in rule.find(scan)) {
            final Set<String>? ok = allow['$path::${hit.symbol}'];
            if (ok != null && ok.contains(rule.name)) continue;
            offenders.add('$path::${hit.symbol}: ${rule.name} (${hit.text})');
          }
        }
      }
      expect(offenders, isEmpty);
    },
  );

  test(
    'version-string normalization has one owner across fushi/lib and packages/*/lib',
    () {
      const Set<String> allow = <String>{
        '../packages/fushi_engine/lib/updates/release_model.dart::_stripLeadingV',
        '../packages/fushi_engine/lib/updates/release_model.dart::_stripBuildMetadata',
      };
      final List<String> offenders = <String>[
        for (final MapEntry<String, _Scan> e in scans.entries)
          for (final _Hit hit in _versionNormalizationRule.find(e.value))
            if (!allow.contains('${e.key}::${hit.symbol}'))
              '${e.key}::${hit.symbol}: ${hit.text}',
      ];
      expect(offenders, isEmpty);
    },
  );

  test(
    '64-hex (SHA-256) validation has one owner across fushi/lib and packages/*/lib',
    () {
      const Set<String> allow = <String>{
        '../packages/fushi_core/lib/sha256_digest.dart::kSha256HexPattern',
        // iroh NodeId 是 ed25519 公钥的 hex（与 base32 形态并列），不是 SHA-256 摘要。
        '../packages/fushi_engine/lib/sync/interconnect_p2p.dart::_nodeIdPattern',
      };
      final List<String> offenders = <String>[
        for (final MapEntry<String, _Scan> e in scans.entries)
          for (final _Hit hit in _hexRule.find(e.value))
            if (!allow.contains('${e.key}::${hit.symbol}'))
              '${e.key}::${hit.symbol}: ${hit.text}',
      ];
      expect(offenders, isEmpty);
    },
  );

  test('one download engine: no hand-rolled sink, planner, Range or race', () {
    const Set<String> allow = <String>{
      // 只读：校验 zip 魔数 / PE 头 / APK 签名区段，不写任何字节。
      'lib/src/utils/misc/updaters/mac_updater.dart::MacInstaller.runAndExit',
      'lib/src/utils/misc/updaters/windows_updater.dart::WindowsInstaller._readHeaderBytes',
      'lib/src/updates/build_info.dart::readApkSignerCertDigests',
    };
    final List<String> offenders = <String>[];
    for (final String path in updateScope) {
      final _Scan scan = scanOf(path);
      for (final _Hit hit in _sinkRule.find(scan)) {
        if (allow.contains('$path::${hit.symbol}')) continue;
        offenders.add('$path::${hit.symbol}: ${hit.text}');
      }
      for (final _Hit hit in _engineRule.find(scan)) {
        offenders.add('$path::${hit.symbol}: ${hit.text}');
      }
    }
    expect(offenders, isEmpty);
    final String download = File(
      'lib/src/utils/misc/update_checker_download.dart',
    ).readAsStringSync();
    expect(download, contains('ResumableDownloader('));
    expect(download, contains('SegmentedDownloader('));
    expect(download, contains('probeDownloadSources('));
    expect(
      download,
      contains('urls: candidateUrls'),
      reason: 'all candidates go into one plan; the ledger picks per part',
    );
    expect(
      download,
      contains('sourceProbe: probe'),
      reason: 'the probe seeds the ledger; no source pays a timeout twice',
    );
    final String server = File(
      '../packages/fushi_server/lib/src/self_update/server_self_updater.dart',
    ).readAsStringSync();
    expect(server, contains('ResumableDownloader('));
  });

  test('update_transfer.dart (network / download) imports no UI package', () {
    final String transfer = File(
      'lib/src/utils/misc/update_transfer.dart',
    ).readAsStringSync();
    for (final String ui in <String>[
      'package:material_ui/',
      'package:cupertino_ui/',
      'package:flutter/material.dart',
      'package:flutter/widgets.dart',
      'package:flutter/scheduler.dart',
      'package:flutter/services.dart',
      'package:flutter_markdown/',
      'package:url_launcher/',
      'src/utils/adaptive/',
      'src/utils/components/',
      'show_app_dialog.dart',
    ]) {
      expect(
        transfer,
        isNot(contains(ui)),
        reason: 'transfer must not import $ui',
      );
    }
  });

  test('platform is chosen once, in updaterForCurrentPlatform', () {
    // 安装器实现文件本身就是平台事实的归属（宿主检查、本平台专属的路径）。
    bool isInstallerImpl(String path) =>
        path.startsWith('lib/src/utils/misc/updaters/') ||
        path == 'lib/src/utils/misc/flatpak_updater.dart';
    // 文件 + 符号 → 与安装器无关的平台事实（理由见各行）。
    const Set<String> allow = <String>{
      'lib/src/utils/misc/platform_updater.dart::updaterForCurrentPlatform',
      // Windows 文件系统大小写不敏感：路径比较前的归一化，与装哪个包无关。
      'lib/src/utils/misc/update_checker_download.dart::_normalizeUpdatePathForCompare',
      'lib/src/utils/misc/update_checker_download.dart::_isStagingDirectoryUnderRoot',
      // iOS 安装来源（TestFlight / App Store / 侧载）只在 iOS 宿主上有意义。
      'lib/src/utils/misc/update_landing.dart::IosInstallSourceResolver.resolve',
      // 读本机 APK 的签名证书 / 构建清单：宿主检查，非 Android 无从读起。
      'lib/src/updates/build_info.dart::_loadBuildInfo',
      'lib/src/updates/build_listing.dart::_resolveId',
      // 安装身份 / 使用心跳的设备信息：按宿主取系统字段，与安装器无关。
      'lib/src/updates/install_attestation.dart::readPlatformInstallMachineId',
      'lib/src/updates/usage_heartbeat_device.dart::_collect',
      // 本地更新通知：通知插件按宿主平台分派权限与图标。
      'lib/src/updates/local_update_notifier.dart::<top>',
      'lib/src/updates/local_update_notifier.dart::LocalUpdateNotifier._resolveWindowsIconFile',
      'lib/src/updates/local_update_notifier.dart::LocalUpdateNotifier.isSupportedPlatform',
      // Apple 上 initialize 的返回值是授权结果，不是初始化结果（BUG-6297）。
      'lib/src/updates/local_update_notifier.dart::LocalUpdateNotifier._initialise',
      'lib/src/updates/local_update_notifier.dart::LocalUpdateNotifier.hasPermission',
      'lib/src/updates/local_update_notifier.dart::LocalUpdateNotifier.requestPermission',
      'lib/src/updates/local_update_notifier.dart::LocalUpdateNotifier._darwinDetails',
      // 服务端自更新：服务端自己的可执行名 / 解包工具，不是 app 的安装器。
      '../packages/fushi_server/lib/src/self_update/server_bundle_swap.dart::extractServerArchiveWithTar',
      '../packages/fushi_server/lib/src/self_update/server_self_updater.dart::ServerSelfUpdater._checkExtractedBundle',
    };
    final Set<String> used = <String>{};
    final List<String> offenders = <String>[];
    for (final String path in updateScope) {
      if (isInstallerImpl(path)) continue;
      for (final _Hit hit in _platformRule.find(scanOf(path))) {
        final String key = '$path::${hit.symbol}';
        if (allow.contains(key)) {
          used.add(key);
        } else {
          offenders.add('$key: ${hit.text}');
        }
      }
    }
    // 按具体安装器类型分派是「再选一次平台」：全 app 都不许。
    for (final MapEntry<String, _Scan> e in scans.entries) {
      if (!e.key.startsWith('lib/')) continue;
      for (final _Hit hit in _installerDispatchRule.find(e.value)) {
        if (hit.symbol == 'updaterForCurrentPlatform') continue;
        if (_isOwnDeclaration(hit)) continue;
        offenders.add('${e.key}::${hit.symbol}: ${hit.text}');
      }
    }
    expect(offenders, isEmpty);
    expect(
      allow.difference(used),
      isEmpty,
      reason: 'stale allowlist entries (the code moved or was fixed)',
    );
  });
}

// ---------------------------------------------------------------------------
// 规则（纯 AST，无 Dart 源码正则捕获）
// ---------------------------------------------------------------------------

/// 文件消费 GitHub release JSON 的入口字面量。
const Set<String> _releaseJsonKeys = <String>{
  'tag_name',
  'prerelease',
  'browser_download_url',
};

bool _consumesReleaseJson(_Scan scan) =>
    scan.literals.any((_Literal l) => _releaseJsonKeys.contains(l.value));

final List<_Rule> _releaseRules = <_Rule>[
  _Rule.literal(
    'release-json-flag',
    (String v) => v == 'prerelease' || v == 'draft',
  ),
  _Rule.literal('sha256-prefix', (String v) => v.contains('sha256:')),
  _Rule.literal(
    'track-by-name-shape',
    (String v) => v.contains('-beta.') || v.contains('-debug.'),
  ),
  _Rule.literal('build-metadata-split', (String v) => v == '+'),
  _Rule('semver-prerelease-compare', _findSemverPrereleaseCompare),
];

/// 源码顺序的全部词法单元；注释不在 token 流里，插值里的代码在。按标识符名字判的规则
/// 都走它：声明名、形参名、类型名在 AST 里是 Token 而不是 [SimpleIdentifier]，按节点
/// 类型逐个枚举会漏。
Iterable<Token> _tokensOf(_Scan scan) sync* {
  for (Token t = scan.unit.beginToken; !t.isEof; t = t.next!) {
    yield t;
  }
}

Iterable<_Hit> _findSemverPrereleaseCompare(_Scan scan) sync* {
  for (final Token t in _tokensOf(scan)) {
    if (t.isKeywordOrIdentifier && t.lexeme.contains('_comparePrerelease')) {
      yield _Hit(scan.symbolAt(t.offset), t.lexeme);
    }
  }
}

/// [call] 的 `.` 之前、同一语句里（到 `;` / `{` / `}` 为止）有没有提到 version / tag：
/// 接收者（`tag.split(…)`、`json['tag_name'].…`）、被赋值的变量
/// （`final String version = raw.replaceFirst(…)`）与箭头函数的名字 / 形参都算。
bool _statementMentionsVersionOrTag(MethodInvocation call) {
  for (
    Token? t = call.operator?.previous;
    t != null && !t.isEof;
    t = t.previous
  ) {
    final String text = t.lexeme;
    if (text == ';' || text == '{' || text == '}' || text == r'${') {
      return false;
    }
    if (text.contains('version') ||
        text.contains('Version') ||
        text.contains('tag') ||
        text.contains('Tag')) {
      return true;
    }
  }
  return false;
}

String? _constStringValue(Expression expr) => switch (expr) {
  SimpleStringLiteral() => expr.value,
  AdjacentStrings() => expr.stringValue,
  _ => null,
};

bool _isLeadingVRegExp(Expression expr) {
  final ArgumentList? args = switch (expr) {
    MethodInvocation(
      methodName: SimpleIdentifier(name: 'RegExp'),
      :final ArgumentList argumentList,
    ) =>
      argumentList,
    InstanceCreationExpression(:final ArgumentList argumentList)
        when constructedNameOf(expr).type == 'RegExp' =>
      argumentList,
    _ => null,
  };
  if (args == null || args.arguments.isEmpty) return false;
  final String? pattern = _constStringValue(
    args.arguments.first.argumentExpression,
  );
  if (pattern == null) return false;
  return pattern.startsWith('^[vV]') ||
      pattern.startsWith('^[Vv]') ||
      pattern.startsWith('^v') ||
      pattern.startsWith('^V');
}

/// 作用在 version / tag 上的剥前导 v、剪 `+build`（含跨行的链式调用）。
final _Rule _versionNormalizationRule = _Rule('version-normalization', (
  _Scan scan,
) sync* {
  for (final MethodInvocation call in nodesOf<MethodInvocation>(scan.unit)) {
    final String name = call.methodName.name;
    final ArgumentList args = call.argumentList;
    if (isBareCall(call) || args.arguments.isEmpty) continue;
    final Expression first = args.arguments.first.argumentExpression;
    bool hit = false;
    if (name == 'replaceFirst') {
      hit = _isLeadingVRegExp(first);
    } else if (name == 'startsWith') {
      final String? s = _constStringValue(first);
      hit = s == 'v' || s == 'V';
    } else if (name == 'split' || name == 'indexOf' || name == 'lastIndexOf') {
      final String? s = _constStringValue(first);
      hit = s == '+' || s == r'\+';
    }
    if (hit && _statementMentionsVersionOrTag(call)) {
      yield _Hit(
        scan.symbolAt(call.offset),
        call.toSource().replaceAll(RegExp(r'\s+'), ' '),
      );
    }
  }
});

/// 任何字符类（不论顺序、大小写、`\d` 写法）后跟 `{64}`。
final _Rule _hexRule = _Rule.literal(
  'sha256-hex',
  (String v) => v.contains(']{64}'),
);

/// 手写字节落盘（读写模式、追加、随机写一律算）。
final _Rule _sinkRule = _Rule('hand-rolled-sink', (_Scan scan) sync* {
  for (final MethodInvocation call in nodesOf<MethodInvocation>(scan.unit)) {
    if (isBareCall(call)) continue;
    final String name = call.methodName.name;
    if (name == 'openWrite' ||
        name == 'writeAsBytes' ||
        name == 'writeAsBytesSync') {
      yield _Hit(scan.symbolAt(call.offset), '.$name(');
    }
  }
  for (final Token t in _tokensOf(scan)) {
    if (t.lexeme == 'FileMode' && t.next!.lexeme == '.') {
      yield _Hit(scan.symbolAt(t.offset), 'FileMode.');
    } else if (t.lexeme == 'RandomAccessFile') {
      yield _Hit(scan.symbolAt(t.offset), 'RandomAccessFile');
    }
  }
});

bool _isRaceCandidateName(String name) {
  final int r1 = name.indexOf('Race');
  final int r2 = name.indexOf('race');
  final int r = (r1 >= 0 && (r2 < 0 || r1 < r2)) ? r1 : r2;
  return r >= 0 && name.indexOf('Candidate', r + 4) >= 0;
}

bool _isEngineIdentifier(String name) =>
    name.contains('planDownloadSegments') ||
    name.contains('_concatSegments') ||
    name == 'rangeHeader' ||
    name == 'ifRangeHeader' ||
    name.contains('orderedCandidates') ||
    _isRaceCandidateName(name);

/// 私有分片规划 / 拼接 / 赛跑选源 / 手写 Range 请求（探针、分片、选源都在引擎里；
/// 更新代码没有任何合法的 Range 头）。
final _Rule _engineRule = _Rule('private-engine', (_Scan scan) sync* {
  for (final Token t in _tokensOf(scan)) {
    if (!t.isKeywordOrIdentifier) continue;
    if (t.lexeme == 'class' && t.next!.lexeme == 'DownloadSegment') {
      yield _Hit(scan.symbolAt(t.offset), 'class DownloadSegment');
    } else if (_isEngineIdentifier(t.lexeme)) {
      yield _Hit(scan.symbolAt(t.offset), t.lexeme);
    }
  }
  for (final _Literal l in scan.literals) {
    final String v = l.value;
    if (v.split('\n').any((String line) => line.startsWith('bytes='))) {
      yield _Hit(scan.symbolAt(l.offset), 'bytes=');
    } else if (v.contains('planDownloadSegments') ||
        v.contains('_concatSegments') ||
        v.contains('class DownloadSegment') ||
        v.contains('orderedCandidates') ||
        v.contains('rangeHeader') ||
        v.contains('ifRangeHeader') ||
        _isRaceCandidateName(v)) {
      yield _Hit(scan.symbolAt(l.offset), v);
    }
  }
});

bool _isRuntimeTypeExpr(Expression expr) => switch (expr) {
  SimpleIdentifier(:final String name) => name == 'runtimeType',
  PrefixedIdentifier(:final SimpleIdentifier identifier) =>
    identifier.name == 'runtimeType',
  PropertyAccess(:final SimpleIdentifier propertyName) =>
    propertyName.name == 'runtimeType',
  _ => false,
};

/// 按宿主平台分支，或按运行时类型比较（`runtimeType ==` 换个写法的类型分派）。
final _Rule _platformRule = _Rule('platform-branch', (_Scan scan) sync* {
  for (final Token t in _tokensOf(scan)) {
    if (t.lexeme == 'defaultTargetPlatform') {
      yield _Hit(scan.symbolAt(t.offset), t.lexeme);
      continue;
    }
    if (t.next!.lexeme != '.') continue;
    if (t.lexeme == 'TargetPlatform') {
      yield _Hit(scan.symbolAt(t.offset), 'TargetPlatform.');
    } else if (t.lexeme == 'Platform') {
      final String member = t.next!.next!.lexeme;
      if (member.startsWith('is') && member.length > 2) {
        yield _Hit(scan.symbolAt(t.offset), 'Platform.$member');
      }
    }
  }
  for (final BinaryExpression b in nodesOf<BinaryExpression>(scan.unit)) {
    final String op = b.operator.lexeme;
    if (op != '==' && op != '!=') continue;
    if (_isRuntimeTypeExpr(b.leftOperand) ||
        _isRuntimeTypeExpr(b.rightOperand)) {
      yield _Hit(scan.symbolAt(b.offset), b.toSource());
    }
  }
});

const Set<String> _installerClasses = <String>{
  'AndroidUpdater',
  'WindowsUpdater',
  'MacUpdater',
  'IosUpdater',
  'FlatpakUpdater',
  'UnsupportedUpdater',
};

/// 按具体安装器类型分派：`is` / `is!`、对象模式与构造 `XxxUpdater(`。
final _Rule _installerDispatchRule = _Rule('installer-dispatch', (
  _Scan scan,
) sync* {
  for (final IsExpression e in nodesOf<IsExpression>(scan.unit)) {
    final AstNode t = e.type;
    if (t is NamedType && _installerClasses.contains(t.name.lexeme)) {
      yield _Hit(
        scan.symbolAt(e.offset),
        '${e.notOperator == null ? 'is' : 'is!'} ${t.name.lexeme}',
      );
    }
  }
  for (final Token t in _tokensOf(scan)) {
    if (_installerClasses.contains(t.lexeme) && t.next!.lexeme == '(') {
      yield _Hit(scan.symbolAt(t.offset), '${t.lexeme}(');
    }
  }
});

/// 安装器类在自己的声明里写自己的构造函数（`WindowsUpdater({…})`）不算分派。
bool _isOwnDeclaration(_Hit hit) {
  final String owner = hit.symbol.split('.').first;
  return _installerClasses.contains(owner) && hit.text == '$owner(';
}

class _Rule {
  _Rule(this.name, this._finder);

  factory _Rule.literal(String name, bool Function(String) test) =>
      _Rule(name, (_Scan scan) sync* {
        for (final _Literal l in scan.literals) {
          if (test(l.value)) yield _Hit(scan.symbolAt(l.offset), l.value);
        }
      });

  final String name;
  final Iterable<_Hit> Function(_Scan scan) _finder;

  Iterable<_Hit> find(_Scan scan) => _finder(scan);
}

class _Hit {
  const _Hit(this.symbol, this.text);
  final String symbol;
  final String text;
}

// ---------------------------------------------------------------------------
// AST 语料包装：从 CompilationUnit 提取合并后的字符串字面量，并按 AST 节点
// 的范围把偏移映射到所在的顶层 / 成员声明（`Top` 或 `Class.member`）。
// ---------------------------------------------------------------------------

class _Literal {
  const _Literal(this.offset, this.value);
  final int offset;
  final String value;
}

String _literalValueOf(StringLiteral literal) {
  if (literal is SimpleStringLiteral) return literal.value;
  if (literal is StringInterpolation) {
    final StringBuffer buf = StringBuffer();
    for (final InterpolationElement el in literal.elements) {
      if (el is InterpolationString) {
        buf.write(el.value);
      } else if (el is InterpolationExpression) {
        buf.write('\u0000');
      }
    }
    return buf.toString();
  }
  if (literal is AdjacentStrings) {
    final StringBuffer buf = StringBuffer();
    for (final StringLiteral part in literal.strings) {
      buf.write(_literalValueOf(part));
    }
    return buf.toString();
  }
  return '';
}

class _Scan {
  _Scan(this.unit);

  final CompilationUnit unit;

  /// 字符串字面量（相邻字面量已合并成一个值；插值部分记作 U+0000）。
  late final List<_Literal> literals = <_Literal>[
    for (final StringLiteral s in nodesOf<StringLiteral>(unit))
      if (s.parent is! AdjacentStrings) _Literal(s.offset, _literalValueOf(s)),
  ];

  String symbolAt(int offset) {
    AstNode node = unit;
    String name = '<top>';
    while (true) {
      final AstNode? child = node.childEntities
          .whereType<AstNode>()
          .where((AstNode n) => n.offset <= offset && offset < n.end)
          .firstOrNull;
      if (child == null) return name;
      node = child;
      if (node is FunctionDeclaration && node.parent is! CompilationUnit) {
        return name;
      }
      if (declarationKind(node) != null) {
        final String symbol = declarationName(node)!;
        if (node is ConstructorDeclaration) return symbol;
        final String? owner = ownerOf(node);
        return owner == null ? symbol : '$owner.$symbol';
      }
      if (node is CompilationUnitMember) {
        name = switch (node) {
          ClassDeclaration() => node.namePart.typeName.lexeme,
          EnumDeclaration() => node.namePart.typeName.lexeme,
          ExtensionTypeDeclaration() => node.namePart.typeName.lexeme,
          MixinDeclaration() => node.name.lexeme,
          ExtensionDeclaration() => node.name?.lexeme ?? name,
          TypeAlias() => node.name.lexeme,
          _ => name,
        };
      }
    }
  }
}

_Scan _scan(String rawSource) => _Scan(DartSource(rawSource).unit);
