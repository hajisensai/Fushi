import 'dart:io';

import 'package:test/test.dart';

/// 自更新栈合一（架构重构 Q1 / update-stack-fork）的结构守卫。
///
/// 收口之后每类事实只有一个**归属**，这里按「白名单归属」守，而不是黑名单字面量：
/// 扫描范围内凡是出现某类判据的痕迹就算违规，真正需要它的少数位置按「文件 + 符号」
/// 显式列进白名单（不按变量名、引号、字符类顺序放行）。
///
/// * release 模型（tag / 版本比较、通道准入、资产命名的轨道、digest 规范化）只在
///   `packages/fushi_engine/lib/updates/release_model.dart` 与
///   `packages/fushi_core/lib/sha256_digest.dart`。扫描范围 = app 与服务端的全部
///   自更新代码 + 所有消费 GitHub release JSON 的文件（以 `'tag_name'` 出现为入口）。
/// * 64 位 hex（SHA-256）判据全仓只有一份：`fushi/lib/**` 与 `packages/*/lib/**`
///   不得自写 `[...]{64}`，改用 `isSha256Hex` / `normalizeSha256Digest` /
///   `kSha256HexPattern`。
/// * 下载只有一个引擎（`fushi_engine` 的 ResumableDownloader / SegmentedDownloader /
///   DownloadPlan / SourceSpeedLedger）：更新代码不手写落盘、不自写分片规划、不再
///   赛跑选源（BUG-5673：候选全进一份计划，由选源账本按偏好档 + 实测吞吐派片）。
/// * 传输层 `update_transfer.dart` 不 import 任何 UI 包。
/// * 平台只在 `updaterForCurrentPlatform` 选一次：别处不写 `Platform.isX`，也不按
///   `is XxxUpdater` 分派，差异走 `PlatformUpdater` 的方法（含换包交接对账）。
void main() {
  List<File> dartFilesUnder(String dir) => Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where(
        (File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'),
      )
      .toList();

  String rel(File f) => f.path.replaceAll(r'\', '/');

  final List<File> libFiles = <File>[
    ...dartFilesUnder('lib'),
    for (final Directory pkg in Directory(
      '../packages',
    ).listSync().whereType<Directory>())
      if (Directory('${pkg.path}/lib').existsSync())
        ...dartFilesUnder('${pkg.path}/lib'),
  ];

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
    // 所有消费 GitHub release JSON 的文件（changelog / whats_new 页 …）。
    for (final File f in libFiles)
      if (_scan(
        f.readAsStringSync(),
      ).literals.any((_Literal l) => l.value == 'tag_name'))
        rel(f),
  }..removeWhere((String p) => p.endsWith('updates/release_model.dart'));

  final Map<String, _Scan> scans = <String, _Scan>{
    for (final File f in libFiles) rel(f): _scan(f.readAsStringSync()),
  };
  _Scan scanOf(String path) =>
      scans[path] ?? _scan(File(path).readAsStringSync());

  test('fixture sanity: the scanned sets are not empty', () {
    expect(updateScope.length, greaterThan(20));
    expect(
      updateScope,
      containsAll(<String>[
        'lib/src/pages/implementations/changelog_page.dart',
        'lib/src/pages/implementations/whats_new_page.dart',
        '../packages/fushi_server/lib/src/self_update/server_release.dart',
      ]),
    );
    expect(libFiles.length, greaterThan(500));
  });

  test(
    'scanner sanity: catches every spelling the review found bypassing it',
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
''';
      final _Scan scan = _scan(mutants);
      final List<String> hits = <String>[
        for (final _Rule rule in _releaseRules)
          for (final _Hit hit in rule.find(scan)) '${rule.name}@${hit.symbol}',
        for (final _Hit hit in _hexRule.find(scan)) 'hex@${hit.symbol}',
        for (final _Hit hit in _sinkRule.find(scan)) 'sink@${hit.symbol}',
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
      ]) {
        expect(
          hits.any((String h) => h.endsWith('@$symbol')),
          isTrue,
          reason: 'mutant $symbol must be caught; hits: $hits',
        );
      }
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

  test('one download engine: no hand-rolled sink, planner or source race', () {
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
    expect(
      download,
      contains('urls: candidateUrls'),
      reason: 'all candidates go into one plan; the ledger picks per part',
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
    for (final String part in <String>[
      'lib/src/utils/misc/update_checker_release.dart',
      'lib/src/utils/misc/update_checker_ui.dart',
      'lib/src/utils/misc/update_checker_headless.dart',
    ]) {
      expect(
        scanOf(part).code,
        isNot(contains('Platform.is')),
        reason:
            '$part: ask the PlatformUpdater instead of branching on Platform',
      );
    }
    final String base = scanOf('lib/src/utils/misc/platform_updater.dart').code;
    final int factory = base.indexOf(
      'PlatformUpdater updaterForCurrentPlatform()',
    );
    expect(factory, isNonNegative);
    final int factoryEnd = base.indexOf('\n}\n', factory);
    final String outside =
        base.substring(0, factory) + base.substring(factoryEnd);
    expect(outside, isNot(contains('Platform.is')));

    // 换成具体安装器类型判断也是「再选一次平台」。
    final RegExp typeDispatch = RegExp(
      r'\bis!?\s+(Android|Windows|Mac|Ios|Flatpak|Unsupported)Updater\b',
    );
    final List<String> offenders = <String>[
      for (final MapEntry<String, _Scan> e in scans.entries)
        if (e.key.startsWith('lib/'))
          for (final RegExpMatch m in typeDispatch.allMatches(e.value.code))
            if (e.value.symbolAt(m.start) != 'updaterForCurrentPlatform')
              '${e.key}::${e.value.symbolAt(m.start)}: ${m[0]}',
    ];
    expect(offenders, isEmpty);
  });
}

// ---------------------------------------------------------------------------
// 规则
// ---------------------------------------------------------------------------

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

/// 私有分片规划 / 拼接 / 赛跑选源（探针在引擎里，择源在选源账本里）。
final _Rule _engineRule = _Rule.code(
  'private-engine',
  RegExp(
    r'planDownloadSegments|class DownloadSegment\b|_concatSegments|'
    r'\w*[Rr]ace\w*Candidate\w*|orderedCandidates\w*|bytes=0-0',
  ),
  alsoLiterals: true,
);

class _Rule {
  _Rule.literal(this.name, bool Function(String) test)
    : _literal = test,
      _code = null,
      _alsoLiterals = false;

  _Rule.code(this.name, RegExp pattern, {bool alsoLiterals = false})
    : _literal = null,
      _code = pattern,
      _alsoLiterals = alsoLiterals;

  final String name;
  final bool Function(String)? _literal;
  final RegExp? _code;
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
  }
}

class _Hit {
  const _Hit(this.symbol, this.text);
  final String symbol;
  final String text;
}

// ---------------------------------------------------------------------------
// 词法：把源码拆成「代码（字符串字面量与注释挖空）」+ 字面量表，再按 dart format
// 的缩进把偏移映射到所在的顶层 / 成员声明（`Top` 或 `Class.member`）。
// ---------------------------------------------------------------------------

class _Literal {
  const _Literal(this.offset, this.value);
  final int offset;
  final String value;
}

class _Scan {
  _Scan(this.code, this.literals, this._lineStarts, this._lines);

  /// 源码，字符串字面量内容与注释替换成空格（偏移不变）。
  final String code;
  final List<_Literal> literals;
  final List<int> _lineStarts;
  final List<String> _lines;

  String symbolAt(int offset) {
    int line = 0;
    while (line + 1 < _lineStarts.length && _lineStarts[line + 1] <= offset) {
      line++;
    }
    String? member;
    for (int i = line; i >= 0; i--) {
      final String l = _lines[i];
      if (l.trim().isEmpty) continue;
      final int indent = l.length - l.trimLeft().length;
      if (indent == 2 && member == null) {
        member = _declName(l.trimLeft());
      } else if (indent == 0) {
        final String? top = _declName(l);
        if (top == null) continue;
        // 只有类型声明的缩进 2 才是成员；顶层函数体的缩进 2 是语句。
        return member == null || !_isTypeDecl(l) ? top : '$top.$member';
      }
    }
    return member ?? '<top>';
  }
}

final RegExp _typeDecl = RegExp(
  r'^(?:(?:abstract|final|sealed|base|interface)\s+)*'
  r'(?:class|enum|mixin|extension(?:\s+type)?)\s+(\w+)',
);

bool _isTypeDecl(String line) => _typeDecl.hasMatch(line);

String? _declName(String line) {
  if (RegExp(r'^[})\]@/]|^(import|export|part|library)\b').hasMatch(line)) {
    return null;
  }
  final RegExpMatch? type = _typeDecl.firstMatch(line);
  if (type != null) return type[1];
  final RegExpMatch? getter = RegExp(r'\b(?:get|set)\s+(\w+)').firstMatch(line);
  if (getter != null) return getter[1];
  final int paren = line.indexOf('(');
  final int assign = line.indexOf(' =');
  final int semi = line.indexOf(';');
  final List<int> cuts = <int>[
    paren,
    assign,
    semi,
  ].where((int i) => i > 0).toList()..sort();
  if (cuts.isEmpty) return null;
  final RegExpMatch? name = RegExp(
    r'(\w+)\s*(?:<[^>]*>)?\s*$',
  ).firstMatch(line.substring(0, cuts.first));
  return name?[1];
}

_Scan _scan(String src) {
  final StringBuffer code = StringBuffer();
  final List<_Literal> literals = <_Literal>[];
  int i = 0;
  void blank(int from, int to) {
    for (int k = from; k < to; k++) {
      code.write(src[k] == '\n' ? '\n' : ' ');
    }
  }

  while (i < src.length) {
    final String ch = src[i];
    if (src.startsWith('//', i)) {
      final int end = src.indexOf('\n', i);
      final int stop = end < 0 ? src.length : end;
      blank(i, stop);
      i = stop;
      continue;
    }
    if (src.startsWith('/*', i)) {
      final int end = src.indexOf('*/', i + 2);
      final int stop = end < 0 ? src.length : end + 2;
      blank(i, stop);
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
      final String quote = src[q];
      final bool triple = src.startsWith(quote * 3, q);
      final String delim = triple ? quote * 3 : quote;
      int j = q + delim.length;
      final StringBuffer value = StringBuffer();
      while (j < src.length && !src.startsWith(delim, j)) {
        if (!raw && src[j] == r'\' && j + 1 < src.length) {
          value.write(src[j + 1]);
          j += 2;
          continue;
        }
        value.write(src[j]);
        j++;
      }
      final int stop = j >= src.length ? src.length : j + delim.length;
      code.write(src.substring(i, q + delim.length));
      blank(q + delim.length, j < src.length ? j : src.length);
      code.write(src.substring(j < src.length ? j : src.length, stop));
      literals.add(_Literal(i, value.toString()));
      i = stop;
      continue;
    }
    code.write(ch);
    i++;
  }
  final List<String> lines = src.split('\n');
  final List<int> starts = <int>[0];
  for (int k = 0; k < src.length; k++) {
    if (src[k] == '\n') starts.add(k + 1);
  }
  return _Scan(code.toString(), literals, starts, lines);
}
