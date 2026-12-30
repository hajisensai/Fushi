// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_server/lib/src/self_update/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AstNode,
        CompilationUnit,
        CompilationUnitMember,
        ConstructorDeclaration,
        Expression,
        FunctionDeclaration,
        ClassDeclaration,
        MixinDeclaration,
        EnumDeclaration,
        ExtensionDeclaration,
        ExtensionTypeDeclaration,
        TypeAlias;
import 'package:test/test.dart';

import '../../helpers/dart_decl_ast.dart'
    show
        namedArgumentNodes,
        DartSource,
        declarationKind,
        declarationName,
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
/// 词法器把相邻字符串字面量合并成一个值再匹配（`'pre' 'release'`），插值 `${...}`
/// 里的代码按代码递归扫描（`'${r['prerelease']}'`）。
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
    for (final SourceFile f in libFiles) f.path: _scan(f.text),
  };
  _Scan scanOf(String path) =>
      scans[path] ?? _scan(File(path).readAsStringSync());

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
// 规则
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
  _Rule.code('semver-prerelease-compare', RegExp(r'_comparePrerelease')),
];

/// 作用在 version / tag 上的剥前导 v、剪 `+build`（含跨行的链式调用）。
final _Rule _versionNormalizationRule = _Rule.source(
  'version-normalization',
  RegExp(
    r'\b\w*(?:[vV]ersion|[tT]ag)\w*\b[^;{}]*?\.(?:'
    r'''replaceFirst\(\s*RegExp\(\s*r?['"]\^(?:\[vV\]|\[Vv\]|v|V)|'''
    r'''startsWith\(\s*['"][vV]['"]\s*\)|'''
    r'''(?:split|indexOf|lastIndexOf)\(\s*['"]\\?\+['"]\s*\))''',
  ),
);

/// 任何字符类（不论顺序、大小写、`\d` 写法）后跟 `{64}`。
final _Rule _hexRule = _Rule.literal(
  'sha256-hex',
  (String v) => RegExp(r'\]\{64\}').hasMatch(v),
);

/// 手写字节落盘（读写模式、追加、随机写一律算）。
final _Rule _sinkRule = _Rule.code(
  'hand-rolled-sink',
  RegExp(
    r'\.openWrite\(|\.writeAsBytes(Sync)?\(|\bFileMode\.|\bRandomAccessFile\b',
  ),
);

/// 私有分片规划 / 拼接 / 赛跑选源 / 手写 Range 请求（探针、分片、选源都在引擎里；
/// 更新代码没有任何合法的 Range 头）。
final _Rule _engineRule = _Rule.code(
  'private-engine',
  RegExp(
    r'planDownloadSegments|class DownloadSegment\b|_concatSegments|'
    r'\w*[Rr]ace\w*Candidate\w*|orderedCandidates\w*|'
    r'\b(?:rangeHeader|ifRangeHeader)\b|^bytes=',
    multiLine: true,
  ),
  alsoLiterals: true,
);

/// 按宿主平台分支，或按运行时类型比较（`runtimeType ==` 换个写法的类型分派）。
final _Rule _platformRule = _Rule.code(
  'platform-branch',
  RegExp(
    r'\bPlatform\.is\w+|\bdefaultTargetPlatform\b|\bTargetPlatform\.|'
    r'\bruntimeType\s*[!=]=|[!=]=\s*\w+\.runtimeType\b',
  ),
);

const String _installers =
    r'(?:Android|Windows|Mac|Ios|Flatpak|Unsupported)Updater';

/// 按具体安装器类型分派：`is` / `is!`、对象模式与构造 `XxxUpdater(`。
final _Rule _installerDispatchRule = _Rule.code(
  'installer-dispatch',
  RegExp('\\bis!?\\s+$_installers\\b|\\b$_installers\\s*\\('),
);

/// 安装器类在自己的声明里写自己的构造函数（`WindowsUpdater({…})`）不算分派。
bool _isOwnDeclaration(_Hit hit) {
  final RegExpMatch? m = RegExp('^($_installers)').firstMatch(hit.text);
  return m != null && hit.symbol.split('.').first == m[1];
}

class _Rule {
  _Rule.literal(this.name, bool Function(String) test)
    : _literal = test,
      _code = null,
      _source = null,
      _alsoLiterals = false;

  _Rule.code(this.name, RegExp pattern, {bool alsoLiterals = false})
    : _literal = null,
      _code = pattern,
      _source = null,
      _alsoLiterals = alsoLiterals;

  /// 在「注释挖空、字面量保留」的源码上匹配：规则同时涉及代码形状与字面量内容。
  _Rule.source(this.name, RegExp pattern)
    : _literal = null,
      _code = null,
      _source = pattern,
      _alsoLiterals = false;

  final String name;
  final bool Function(String)? _literal;
  final RegExp? _code;
  final RegExp? _source;
  final bool _alsoLiterals;

  Iterable<_Hit> find(_Scan scan) sync* {
    final bool Function(String)? literal = _literal;
    if (literal != null) {
      for (final _Literal l in scan.literals) {
        if (literal(l.value)) yield _Hit(scan.symbolAt(l.offset), l.value);
      }
    }
    final RegExp? code = _code;
    if (code != null) {
      for (final RegExpMatch m in code.allMatches(scan.code)) {
        yield _Hit(scan.symbolAt(m.start), m[0]!);
      }
      if (_alsoLiterals) {
        for (final _Literal l in scan.literals) {
          final RegExpMatch? m = code.firstMatch(l.value);
          if (m != null) yield _Hit(scan.symbolAt(l.offset), m[0]!);
        }
      }
    }
    final RegExp? source = _source;
    if (source != null) {
      for (final RegExpMatch m in source.allMatches(scan.source)) {
        yield _Hit(
          scan.symbolAt(m.start),
          m[0]!.replaceAll(RegExp(r'\s+'), ' '),
        );
      }
    }
  }
}

class _Hit {
  const _Hit(this.symbol, this.text);
  final String symbol;
  final String text;
}

// ---------------------------------------------------------------------------
// 词法：把源码拆成「代码（字符串字面量与注释挖空）」+ 字面量表，再按 AST 节点
// 的范围把偏移映射到所在的顶层 / 成员声明（`Top` 或 `Class.member`）。
// ---------------------------------------------------------------------------

class _Literal {
  const _Literal(this.offset, this.end, this.value);
  final int offset;
  final int end;
  final String value;
}

class _Scan {
  _Scan(this.code, this.source, this.literals);

  /// 源码，字符串字面量内容与注释替换成空格（偏移不变）；插值 `${...}` 里的代码保留。
  final String code;

  /// 源码，只把注释替换成空格（偏移不变）。
  final String source;

  /// 字符串字面量（相邻字面量已合并成一个值；插值部分记作 U+0000）。
  final List<_Literal> literals;
  // 只有规则命中的文件需要建树。条件分支和局部函数沿用所属成员的白名单。
  late final CompilationUnit _unit = DartSource(source).unit;

  String symbolAt(int offset) {
    AstNode node = _unit;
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

_Scan _scan(String rawSource) {
  // 词法命中和 AST 偏移必须使用相同的换行。
  final String src = rawSource.replaceAll('\r\n', '\n');
  final _Lexer lexer = _Lexer(src)..lexCode(0, nested: false);
  final String code = lexer.code.toString();
  final List<_Literal> raw = lexer.literals
    ..sort((_Literal a, _Literal b) => a.offset.compareTo(b.offset));
  // 相邻字面量（中间只有空白 / 注释）在 Dart 里就是一个字符串：合并后再匹配。
  final List<_Literal> merged = <_Literal>[];
  for (final _Literal l in raw) {
    if (merged.isNotEmpty) {
      final _Literal prev = merged.last;
      if (prev.end <= l.offset &&
          code.substring(prev.end, l.offset).trim().isEmpty) {
        merged[merged.length - 1] = _Literal(
          prev.offset,
          l.end,
          prev.value + l.value,
        );
        continue;
      }
    }
    merged.add(l);
  }
  return _Scan(code, lexer.source.toString(), merged);
}

/// 递归下降的小词法器：代码段里遇到字符串就进字符串，字符串里遇到 `${` 就回到代码段，
/// 直到配对的 `}`。两个输出缓冲与源码逐字符对齐（偏移不变）。
class _Lexer {
  _Lexer(this.src);

  final String src;
  final StringBuffer code = StringBuffer();
  final StringBuffer source = StringBuffer();
  final List<_Literal> literals = <_Literal>[];

  void _emit(int from, int to, {required bool keepCode}) {
    for (int k = from; k < to; k++) {
      final String c = src[k];
      code.write(keepCode || c == '\n' ? c : ' ');
      source.write(c);
    }
  }

  void _blankComment(int from, int to) {
    for (int k = from; k < to; k++) {
      final String c = src[k] == '\n' ? '\n' : ' ';
      code.write(c);
      source.write(c);
    }
  }

  /// 词法化代码段，返回停下的位置：[nested] 时停在配对的 `}` 上（不消费它）。
  int lexCode(int i, {required bool nested}) {
    int depth = 0;
    while (i < src.length) {
      final String ch = src[i];
      if (src.startsWith('//', i)) {
        final int end = src.indexOf('\n', i);
        final int stop = end < 0 ? src.length : end;
        _blankComment(i, stop);
        i = stop;
        continue;
      }
      if (src.startsWith('/*', i)) {
        final int end = src.indexOf('*/', i + 2);
        final int stop = end < 0 ? src.length : end + 2;
        _blankComment(i, stop);
        i = stop;
        continue;
      }
      final bool raw =
          ch == 'r' &&
          i + 1 < src.length &&
          (src[i + 1] == "'" || src[i + 1] == '"') &&
          (i == 0 || !RegExp(r'\w').hasMatch(src[i - 1]));
      final int q = raw ? i + 1 : i;
      if (q < src.length && (src[q] == "'" || src[q] == '"')) {
        i = _lexString(i, q, raw: raw);
        continue;
      }
      if (nested) {
        if (ch == '{') {
          depth++;
        } else if (ch == '}') {
          if (depth == 0) return i;
          depth--;
        }
      }
      _emit(i, i + 1, keepCode: true);
      i++;
    }
    return i;
  }

  int _lexString(int start, int q, {required bool raw}) {
    final String quote = src[q];
    final bool triple = src.startsWith(quote * 3, q);
    final String delim = triple ? quote * 3 : quote;
    _emit(start, q + delim.length, keepCode: true);
    int j = q + delim.length;
    final StringBuffer value = StringBuffer();
    while (j < src.length && !src.startsWith(delim, j)) {
      if (!raw && src[j] == r'\' && j + 1 < src.length) {
        value.write(src[j + 1]);
        _emit(j, j + 2, keepCode: false);
        j += 2;
        continue;
      }
      if (!raw && src.startsWith(r'${', j)) {
        value.write('\u0000');
        _emit(j, j + 2, keepCode: true);
        final int close = lexCode(j + 2, nested: true);
        if (close < src.length) _emit(close, close + 1, keepCode: true);
        j = close < src.length ? close + 1 : close;
        continue;
      }
      value.write(src[j]);
      _emit(j, j + 1, keepCode: false);
      j++;
    }
    final int stop = j >= src.length ? src.length : j + delim.length;
    _emit(j < src.length ? j : src.length, stop, keepCode: true);
    literals.add(_Literal(start, stop, value.toString()));
    return stop;
  }
}
