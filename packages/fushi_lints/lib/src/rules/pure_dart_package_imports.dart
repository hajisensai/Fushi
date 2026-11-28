import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ratchet.dart';

/// 无头服务端闭包里的包不得碰 Flutter、method-channel 插件或反向 import app。
///
/// `packages/fushi_engine` 与 `packages/fushi_server` 会被 `dart build cli` 打成
/// 不含 Flutter 的 CLI bundle，`fushi_core` / `fushi_audio` 整包零 Flutter
/// （2026-09-30）。闭包里任何 `package:flutter/…`（含 foundation.dart，它传递
/// import `dart:ui`）、`dart:ui`、插件、或 `package:fushi/…` 都会让服务端编不过，
/// 但那要等 CI 的 Linux job 才炸，这条规则在 analyze 时就拦下。
///
/// 两层判据，用的是同一张 [forbiddenPrefixes]：
/// 1. 直接 import / export 命中禁用前缀（含三个内部包的全 barrel：引擎只准用
///    `fushi_audio_core` / `fushi_anki_core` / `fushi_dictionary_core` 这三个
///    纯 Dart 子 barrel）；
/// 2. 按 element 模型沿 import / export 走完整个传递闭包，闭包里任何一个库命中
///    禁用前缀就报，并给出路径链。旧文本守卫只沿相对路径走子 barrel，经
///    `package:` 进入别的包后就看不见；它对子 barrel 闭包查的是全部禁用前缀
///    （不只 Flutter：`package:riverpod/`、`package:win32/` 这类纯 Dart 包同样
///    不许进服务端闭包），这里对整个闭包一视同仁。
///
/// 设计：docs/specs/2026-09-08-fushi-server-headless-design.md §3.1。
class PureDartPackageImports extends RatchetedRule {
  PureDartPackageImports()
    : super(name: ruleName, description: '无头服务端闭包的 import 纯度');

  static const String ruleName = 'fushi_pure_dart_package_imports';

  static const LintCode code = LintCode(
    ruleName,
    'Headless-server code must not depend on {0}: {1}',
    correctionMessage:
        'Keep packages/fushi_engine, fushi_server, fushi_core and fushi_audio '
        'free of Flutter, plugins and package:fushi; import the pure-Dart '
        '*_core barrels instead of the full ones.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} import(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/rules/pure_dart_package_imports.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  /// 受约束的包（`packages/<名字>`），整包 `lib/` 与 `bin/`。
  static const Set<String> pureDartPackages = <String>{
    'fushi_engine',
    'fushi_server',
    'fushi_core',
    'fushi_audio',
  };

  static const List<String> forbiddenPrefixes = <String>[
    'package:flutter/',
    'package:flutter_riverpod/',
    'package:riverpod/',
    'package:fushi/',
    'package:path_provider/',
    'package:shared_preferences/',
    'package:flutter_onnxruntime/',
    'package:ffmpeg_kit_next_flutter',
    'package:bonsoir/',
    'package:file_picker/',
    'package:share_plus/',
    'package:url_launcher/',
    'package:flutter_charset_detector/',
    'package:package_info_plus/',
    'package:device_info_plus/',
    'package:permission_handler/',
    'package:media_kit',
    'package:flutter_inappwebview',
    'package:just_audio',
    'package:audio_session/',
    'package:flutter_archive/',
    'package:win32/',
    'package:sqlite3_flutter_libs/',
    'package:fushi_audio/fushi_audio.dart',
    'package:fushi_anki/fushi_anki.dart',
    'package:fushi_dictionary/fushi_dictionary.dart',
  ];

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<Allowance> get allowances => const <Allowance>[];

  @override
  Set<String> get managedKinds => <String>{dartUi, ...forbiddenPrefixes};

  @override
  bool appliesTo(String repoPath) {
    final List<String> parts = repoPath.split('/');
    return parts.length > 3 &&
        parts[0] == 'packages' &&
        pureDartPackages.contains(parts[1]) &&
        (parts[2] == 'lib' || parts[2] == 'bin');
  }

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final List<RuleSite> sites = <RuleSite>[];
    for (final Directive d in unit.directives) {
      if (d is! NamespaceDirective) continue;
      final String? uri = d.uri.stringValue;
      if (uri == null) continue;
      final String? direct = forbiddenKind(uri);
      if (direct != null) {
        sites.add(RuleSite(d, direct, uri));
        continue;
      }
      final LibraryElement? target = switch (d) {
        ImportDirective() => d.libraryImport?.importedLibrary,
        ExportDirective() => d.libraryExport?.exportedLibrary,
      };
      if (target == null) continue;
      final List<Uri>? chain = forbiddenChain(target);
      if (chain != null) {
        sites.add(
          RuleSite(
            d,
            forbiddenKind('${chain.last}')!,
            chain.map((Uri u) => '$u').join(' -> '),
          ),
        );
      }
    }
    return sites;
  }

  static const String dartUi = 'dart:ui';

  /// URI [text] 命中的禁用项（[dartUi] 或 [forbiddenPrefixes] 里的那一条）；干净返回
  /// null。直接 import 与传递闭包都只用这一个判据。
  static String? forbiddenKind(String text) {
    if (text == dartUi || text.startsWith('$dartUi/')) return dartUi;
    for (final String prefix in forbiddenPrefixes) {
      if (text.startsWith(prefix)) return prefix;
    }
    return null;
  }

  /// 每个分析会话一份「库 → 结论」：null = 整个传递闭包干净，否则是到禁用库的
  /// 一条链。库图在一个会话内不变，所以结论可以跨编译单元复用（一个包几百个
  /// 文件共用同一个闭包，不必各走一遍）；会话被丢弃时这份缓存跟着回收。
  static final Expando<Map<LibraryElement, List<Uri>?>> _verdicts =
      Expando<Map<LibraryElement, List<Uri>?>>('fushi_pure_dart_verdicts');

  /// 从 [library] 出发沿 import / export 能到达禁用库时，返回一条
  /// `library -> … -> <禁用库>` 的链；到不了返回 null。
  static List<Uri>? forbiddenChain(LibraryElement library) {
    final Map<LibraryElement, List<Uri>?> verdicts =
        _verdicts[library.session] ??= <LibraryElement, List<Uri>?>{};
    return _search(library, verdicts);
  }

  /// 一次查询 = 一次带本次专用 visited 集的深度优先搜索；只把**确定**的结论写进
  /// [verdicts]：
  /// - 找到链：链上每个库都确定是脏的，各记自己到禁用库的后缀；
  /// - 没找到：本次访问过的库就是 [start] 的全部可达集，全都确定干净。
  ///
  /// 找到链时，访问过但不在链上的库不下结论——其中在环上被回边截断的那些，
  /// 「没从它走到禁用库」只说明搜索到它时别的节点还在栈上，不说明它干净。
  static List<Uri>? _search(
    LibraryElement start,
    Map<LibraryElement, List<Uri>?> verdicts,
  ) {
    if (verdicts.containsKey(start)) return verdicts[start];
    final Set<LibraryElement> visited = <LibraryElement>{};
    final List<LibraryElement> path = <LibraryElement>[];

    List<Uri>? visit(LibraryElement library) {
      if (verdicts.containsKey(library)) return verdicts[library];
      if (forbiddenKind('${library.uri}') != null) return <Uri>[library.uri];
      // SDK 里除 dart:ui 外都不会走到禁用库，不必展开。
      if (library.uri.isScheme('dart')) return null;
      if (!visited.add(library)) return null;
      path.add(library);
      for (final LibraryFragment fragment in library.fragments) {
        final List<LibraryElement?> next = <LibraryElement?>[
          for (final LibraryImport i in fragment.libraryImports)
            i.importedLibrary,
          for (final LibraryExport e in fragment.libraryExports)
            e.exportedLibrary,
        ];
        for (final LibraryElement? n in next) {
          if (n == null) continue;
          final List<Uri>? tail = visit(n);
          if (tail != null) return <Uri>[library.uri, ...tail];
        }
      }
      path.removeLast();
      return null;
    }

    final List<Uri>? chain = visit(start);
    if (chain == null) {
      for (final LibraryElement clean in visited) {
        verdicts[clean] = null;
      }
      return null;
    }
    // 找到链时 path 恰好是链上还没出栈的库，自 start 起依次对应 chain 的前缀。
    for (int i = 0; i < path.length; i++) {
      verdicts[path[i]] = chain.sublist(i);
    }
    return chain;
  }
}
