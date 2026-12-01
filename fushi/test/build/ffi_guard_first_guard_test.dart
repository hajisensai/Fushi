import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_mask.dart';

/// 守卫：第一方 Rust 原生库的报错通道两头都接上（审计 rust-ffi-core-crate 复审）。
///
/// - Rust：接了 `fushi_ffi_core::ffi_exports!` 的 crate 里，每个返回 `i32` 状态码的 `extern "C" fn`
///   函数体第一句必须是 `guard(` / `guard_result(`（参数校验、切片构造都写在业务体里），或者整个函数体只是
///   转调本 crate 里满足同一条要求的函数。guard 进门清掉本线程最近错误，失败时写这一次的原因；在 guard
///   外面先返回失败码的导出既不清旧错误也不写新错误，`<p>_last_error` 会读到上一次调用留下的原因。
///   返回值不是状态码的 `i32` 导出（下标、版本号）登记在 [notStatus]，只减不增。返回指针（句柄）的
///   `extern "C" fn` 函数体第一句必须是 `guard_ptr(`：进门清旧错误，失败 / panic 时空指针与原因同时出现。
/// - Dart：每个接了 `ffi_exports!` 的库，Dart 侧的 spec 都声明 `exportsPrefix: '<p>'`（加载期查齐
///   `<p>_free_bytes` / `_free_string` / `_last_error`，[NativeCalls] 由它构造），失败原因不会只停在 Rust 那一半。
/// - Dart：这些库的绑定（spec 带 `exportsPrefix` 的包）里，返回码的成败只经 `NativeCalls.check` / `failure` /
///   `handle` / `callBytes` 判断。按语句查（`dartStatements`，`dart format` 折行的条件照样拼回一段），
///   不按文件豁免——不拿返回码和 `FfiStatus.ok` / `0` 比较（任一侧、任一比较运算符、switch 模式、`.isNegative`），不抛只带返回码的
///   `StateError`，不按原始返回码分流后直接抛（`if (status == FfiStatus.badInput) throw ...`、`r.status`
///   这种原生调用返回的记录字段同样算，if / else / switch / 三元都查；读不到原因，要先 `calls.failure`、
///   按 `failed.status` 分流）；`fushi/lib` 里不拿 `FfiStatus.ok` 比较。
///   判定式自身的覆盖面由「判定式自检」用例钉住。
/// - Dart：`NativeCallException(` 只许在 `NativeCalls` 内部构造（`fushi_ffi_view/lib/src/native_call.dart`），
///   绑定一律经 `NativeCalls` 抛，异常里总带着 `<p>_last_error` 的原因。
void main() {
  final String repo = p.normalize(p.absolute('..'));

  /// 返回值不是状态码的 `i32` 导出：`<crate>:<fn>` → 说明。只减不增。
  const Map<String, String> notStatus = <String, String>{
    'fushi_compute:ffc_pano_pick': '返回命中的卡片下标（-1 = 没命中），不是状态码',
    'fushi_music:ffm_scan_parser_revision': '返回扫描解析修订号常量',
    'fushi_music:ffm_plugin_api_version': '返回插件宿主 API 版本常量',
  };

  final List<Directory> exportCrates = <Directory>[
    for (final Directory dir in Directory(
      p.join(repo, 'native'),
    ).listSync().whereType<Directory>())
      if (File(p.join(dir.path, 'src', 'lib.rs')).existsSync() &&
          File(
            p.join(dir.path, 'src', 'lib.rs'),
          ).readAsStringSync().contains('fushi_ffi_core::ffi_exports!'))
        dir,
  ];

  test('接了 ffi_exports! 的 crate 至少有 compute / corpus / music', () {
    expect(
      exportCrates.map((Directory d) => p.basename(d.path)).toSet(),
      containsAll(<String>['fushi_compute', 'fushi_corpus', 'fushi_music']),
    );
  });

  final List<_RustFn> pointerExports = <_RustFn>[];

  test('Rust：返回状态码的导出函数体第一句就是 guard', () {
    final List<String> stray = <String>[];
    final Set<String> seenNotStatus = <String>{};
    for (final Directory crate in exportCrates) {
      final String name = p.basename(crate.path);
      final Map<String, List<_RustFn>> fns = <String, List<_RustFn>>{};
      final List<_RustFn> exports = <_RustFn>[];
      for (final File f in Directory(
        p.join(crate.path, 'src'),
      ).listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.rs')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        for (final _RustFn fn in _functions(f.readAsStringSync(), rel)) {
          (fns[fn.name] ??= <_RustFn>[]).add(fn);
          if (fn.isExternC && fn.returnsI32) exports.add(fn);
          if (fn.isExternC && fn.returnsPtr) pointerExports.add(fn);
        }
      }
      final Map<_RustFn, bool> memo = <_RustFn, bool>{};
      bool guarded(_RustFn fn, Set<_RustFn> visiting) {
        final bool? known = memo[fn];
        if (known != null) return known;
        if (!visiting.add(fn)) return false;
        final String body = fn.body;
        bool ok = RegExp(
          r'^(?:fushi_ffi_core::|crate::)?guard(?:_result)?\s*\(',
        ).hasMatch(body);
        if (!ok) {
          // 整个函数体只是一个转调：`callee(...)`，顶层没有分号。同名函数先找同一文件里的。
          final RegExpMatch? call = RegExp(
            r'^(?:(?:crate|self|super|[a-z_][a-z0-9_]*)::)*([a-z_][a-z0-9_]*)\s*\(',
          ).firstMatch(body);
          final List<_RustFn> callees = call == null
              ? const <_RustFn>[]
              : fns[call[1]!] ?? const <_RustFn>[];
          if (callees.isNotEmpty && !_hasTopLevelSemicolon(body)) {
            final _RustFn callee = callees.firstWhere(
              (_RustFn c) => c.file == fn.file,
              orElse: () => callees.first,
            );
            ok = guarded(callee, visiting);
          }
        }
        memo[fn] = ok;
        return ok;
      }

      for (final _RustFn fn in exports) {
        final String key = '$name:${fn.name}';
        if (notStatus.containsKey(key)) {
          seenNotStatus.add(key);
          continue;
        }
        if (!guarded(fn, <_RustFn>{})) {
          stray.add('${fn.file}: ${fn.name}');
        }
      }
    }
    expect(
      stray,
      isEmpty,
      reason:
          '这些导出在进 guard 之前就可能返回（参数校验 / 切片构造写在 guard 外面）：既不清本线程的旧错误，'
          '也不写这一次的原因。把整个函数体包进 guard / guard_result（业务体里再做校验）',
    );
    expect(
      notStatus.keys.toSet().difference(seenNotStatus),
      isEmpty,
      reason: 'notStatus 里的项已经不存在了，删掉（只减不增）',
    );
    // 上面的扫描同时收集了返回指针的导出。
    final List<String> unguarded = <String>[
      for (final _RustFn fn in pointerExports)
        if (!RegExp(
          r'^(?:fushi_ffi_core::|crate::)?guard_ptr\s*\(',
        ).hasMatch(fn.body))
          '${fn.file}: ${fn.name}',
    ];
    expect(
      pointerExports.map((_RustFn f) => f.name),
      contains('ffc_hash_ed2k_new'),
      reason: '返回指针的导出扫描失效',
    );
    expect(
      unguarded,
      isEmpty,
      reason:
          '返回句柄的导出函数体第一句必须是 guard_ptr(|| ...)：自己写 catch_unwind 既不清旧错误，失败 / panic '
          '时也不写原因，Dart 侧 NativeCalls.handle 拿到空指针却读不到 <p>_last_error',
    );
  });

  test('Dart：每个接了 ffi_exports! 的库的 spec 都声明 exportsPrefix', () {
    final StringBuffer dart = StringBuffer();
    for (final Directory pkg in Directory(
      p.join(repo, 'packages'),
    ).listSync().whereType<Directory>()) {
      final Directory lib = Directory(p.join(pkg.path, 'lib'));
      if (!lib.existsSync()) continue;
      for (final File f in lib.listSync(recursive: true).whereType<File>()) {
        if (f.path.endsWith('.dart')) dart.writeln(f.readAsStringSync());
      }
    }
    final String all = dart.toString();
    final List<String> missing = <String>[];
    for (final Directory crate in exportCrates) {
      final String lib = File(
        p.join(crate.path, 'src', 'lib.rs'),
      ).readAsStringSync();
      final RegExpMatch? m = RegExp(
        r'last_error:\s*([a-z0-9]+)_last_error;',
      ).firstMatch(lib);
      expect(m, isNotNull, reason: '${p.basename(crate.path)} 的 ffi_exports!');
      final String prefix = m![1]!;
      if (!RegExp(
        "exportsPrefix:\\s*'${RegExp.escape(prefix)}'",
      ).hasMatch(all)) {
        missing.add('${p.basename(crate.path)}（${prefix}_last_error）');
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          "这些库的失败原因 Rust 写了、Dart 没人读：该库的 NativeLibrarySpec 写 `exportsPrefix: '<p>'`，"
          '入口类持有 `_loaded.nativeCalls()`，状态码调用经它的 check / failure / callBytes 判断',
    );
  });

  test('Dart 判定式自检：各种写法的自比成败都认得出，按名字判失败码的不误报', () {
    const List<String> selfJudged = <String>[
      'if (status != FfiStatus.ok) throw StateError(\'x\');',
      'if (FfiStatus.ok != status) return null;',
      'if (status < FfiStatus.ok) {',
      'if (status >= FfiStatus.ok) return status;',
      'return code == FfiStatus.ok;',
      'FfiStatus.ok => FfcThing.queued,',
      'case FfiStatus.ok:',
      'if (status < 0) {',
      'if (0 > rc) throw x;',
      'if (rc != 0) return const <String>[];',
      'if (r.status == 0) return null;',
      'bool get ok => status == 0;',
      'if (krc >= 0) return;',
      'if (result < 0) throw StateError(\'x\');',
      'if (status.isNegative) throw StateError(\'x\');',
      'if (r.status.isNegative) return null;',
    ];
    const List<String> statusOnlyThrows = <String>[
      "throw StateError('ffm_scan_next failed with status \$rc');",
      "throw StateError('\$symbol failed: \${r.status}');",
      "_ => throw StateError('ffc_upscale_query failed: status \$status'),",
    ];
    const List<String> fine = <String>[
      'if (failed.status == FfiStatus.ioError) {',
      'if (status == FfiStatus.computeUpscaleNotReady) {',
      'errorCode > 0 &&',
      'final int found = calls.check(op, status);',
      'if (found == 0) return null;',
      'int get status => failure?.status ?? FfiStatus.ok;',
      "throw StateError('ffc_upscale_query: unknown key state \$state');",
    ];
    for (final String line in selfJudged) {
      expect(_selfJudgesStatus(line), isTrue, reason: line);
    }
    for (final String line in statusOnlyThrows) {
      expect(_throwsBareStatus(line), isTrue, reason: line);
    }
    for (final String line in fine) {
      expect(
        _selfJudgesStatus(line) || _throwsBareStatus(line),
        isFalse,
        reason: line,
      );
    }
  });

  /// 整段源码按语句切开后，任一条被判中（扫描时用的就是这一路）。
  bool flagged(String source) =>
      dartStatements(source).any(
        (SourceStatement s) =>
            _selfJudgesStatus(s.code) || _throwsBareStatus(s.text),
      ) ||
      _rawStatusThrowLines(source).isNotEmpty;

  test('Dart 判定式自检：dart format 折行后的写法同样认得出，按原始返回码分流后直接抛也认得出', () {
    const List<String> bad = <String>[
      "if (status !=\n      FfiStatus.ok) {\n  throw StateError('x');\n}",
      'if (FfiStatus.ok\n    == status) return;',
      'if (rc <\n    0) return;',
      "throw StateError(\n  'ffm_scan_next failed with status \$rc',\n);",
      "if (status == FfiStatus.badInput) {\n  throw const FormatException('x');\n}",
      'if (code ==\n    FfiStatus.invalidArgument) throw ArgumentError();',
      'if (status == FfiStatus.badInput) throw _error();',
      "if (a) {\n} else if (rc == FfiStatus.ioError) {\n  throw FileSystemException('x');\n}",
      'if (status == FfiStatus.badInput) {\n  if (kind == 2) throw const A();\n  throw B(offset);\n}',
      "if (status == FfiStatus.badInput ||\n    status == FfiStatus.invalidArgument) {\n  throw StateError('x');\n}",
      // 原生调用返回的记录字段同样是原始返回码（歌词 parse / embedded 曾这样写）。
      'if (r.status == FfiStatus.badInput) throw X();',
      "void mutB(({int status, Uint8List bytes}) r) {\n  if (r.status == FfiStatus.badInput) {\n    throw FormatException('mutB');\n  }\n}",
      'if (res?.status != FfiStatus.ioError) return;\nelse throw X();',
      'if (status case FfiStatus.badInput) throw X();',
      // else 分支里抛同样是按原始码分流。
      'if (status != FfiStatus.badInput) {\n  return;\n} else {\n  throw X();\n}',
      'if (status != FfiStatus.badInput) {\n  return;\n} else if (kind == 2) {\n  throw X();\n}',
      // switch 语句 / 表达式、三元。
      'switch (status) {\n  case FfiStatus.badInput:\n    throw X();\n}',
      'final int v = switch (r.status) {\n  FfiStatus.badInput => throw X(),\n  _ => 0,\n};',
      'final int v = status == FfiStatus.badInput ? throw X() : 0;',
      'f(code != FfiStatus.badInput ? 0 : throw X(), 1);',
      // guard-clause：分支以 return / continue / break 收尾、紧随其后的同层 throw 与 else 等价。
      "if (r.status != FfiStatus.badInput) {\n  calls.check(op, r.status);\n  return 0;\n}\nthrow LyricsParseException('x');",
      'if (status == FfiStatus.badInput) return null;\nfinal String m = f();\nthrow X(m);',
      'for (final int x in xs) {\n  if (rc == FfiStatus.ioError) continue;\n  throw X();\n}',
      // 换个变量名（含链式别名）照样是原始码。
      'final int st = r.status;\nif (st == FfiStatus.badInput) throw X();',
      'final int a = rc;\nfinal int b = a;\nswitch (b) {\n  case FfiStatus.badInput:\n    throw X();\n}',
      // 记录模式按 status 字段匹配。
      'if (r case (status: FfiStatus.ioError, bytes: _)) throw X();',
      'switch (r) {\n  case (status: FfiStatus.badInput, bytes: _):\n    throw X();\n}',
    ];
    const List<String> fine = <String>[
      'final NativeCallException? failed = calls.failure(op, status);\nif (failed == null) return v;\nif (status == FfiStatus.badInput) return null;\nthrow failed;',
      "final NativeCallException failed = f();\nif (status == FfiStatus.musicUnsupported) return null;\nthrow X(failed.explain('y'));",
      'final NativeCallException failed = f();\nfinal int st = failed.status;\nif (st == FfiStatus.badInput) throw X();',
      'final NativeCallException failed = f();\nif (failed case NativeCallException(status: FfiStatus.badInput)) throw X(failed.error);',
      "final NativeCallException? failed = calls.failure(op, status);\nif (failed.status == FfiStatus.ioError) {\n  throw FileSystemException('x');\n}",
      'final NativeCallException? failed = FushiCompute.require().calls.failure(\n  op,\n  status,\n);\nif (failed != null) {\n  if (failed.status == FfiStatus.badInput) throw X();\n  throw failed;\n}',
      'try {\n  f();\n} on NativeCallException catch (e) {\n  if (e.status == FfiStatus.ioError) throw X(e.error);\n  rethrow;\n}',
      'void g(NativeCallException failed) {\n  switch (failed.status) {\n    case FfiStatus.badInput:\n      throw X();\n  }\n}',
      'final int v = status == FfiStatus.badInput ? 1 : 0;\nthrow failed;',
      'if (status == FfiStatus.badInput) {\n  return null;\n}\nif (x) throw y;',
      'switch (kind) {\n  case 1:\n    throw X();\n}',
      // calls.check 的返回值是成功结果，不是返回码。
      "final int result = _lib.calls.check('op', status);\nreturn switch (result) {\n  1 => A.queued,\n  _ => throw StateError('unknown \$result'),\n};",
      'bool get unsupported => status == FfiStatus.musicUnsupported;',
      'final NativeCallException? failed = calls.failure(op, status);\nif (failed == null) return v;\nif (status == FfiStatus.computeUpscaleNotReady) {\n  return null;\n}\nthrow failed;',
      'if (status == FfiStatus.badInput) return null;\nreturn decode(bytes);',
      '// if (status != FfiStatus.ok) throw StateError(\'x\');',
      "final String s = 'status != FfiStatus.ok';",
      "_ => throw StateError('ffc_upscale_submit: unknown result \$result'),",
    ];
    for (final String source in bad) {
      expect(flagged(source), isTrue, reason: source);
    }
    for (final String source in fine) {
      expect(flagged(source), isFalse, reason: source);
    }
  });

  test('dartStatements：按 ; { } 切、折叠空白、行号指回起始行、注释不进语料', () {
    final List<SourceStatement> statements = dartStatements(
      "a();\n// x;\nif (b !=\n    c) {\n  d('; {'); /* e; */\n}",
    );
    expect(
      statements.map((SourceStatement s) => (s.line, s.text)),
      <(int, String)>[(1, 'a()'), (3, 'if (b != c)'), (5, "d('; {')")],
    );
    expect(statements.last.code, isNot(contains(';')));
  });

  test('Dart：绑定不自己判返回码成败，一律经 NativeCalls（按语句查，无豁免）', () {
    final List<String> stray = <String>[];
    final List<String> bindingRoots = <String>[];
    for (final Directory pkg in Directory(
      p.join(repo, 'packages'),
    ).listSync().whereType<Directory>()) {
      final Directory lib = Directory(p.join(pkg.path, 'lib'));
      if (!lib.existsSync()) continue;
      final bool declaresExports = lib
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .any(
            (File f) =>
                RegExp(r"exportsPrefix:\s*'").hasMatch(f.readAsStringSync()),
          );
      if (declaresExports) {
        bindingRoots.add(p.relative(lib.path, from: repo));
      }
    }
    expect(
      bindingRoots.map((String r) => r.replaceAll(r'\', '/')),
      containsAll(<String>[
        'packages/fushi_compute/lib',
        'packages/fushi_corpus/lib',
        'packages/fushi_music/lib',
      ]),
    );
    void scan(String root, {required bool bindings}) {
      final Directory dir = Directory(p.join(repo, root));
      if (!dir.existsSync()) return;
      for (final File f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
        final String source = f.readAsStringSync();
        for (final SourceStatement s in dartStatements(source)) {
          final bool bad = bindings
              ? _selfJudgesStatus(s.code) || _throwsBareStatus(s.text)
              : _comparesOk(s.code);
          if (bad) stray.add('$rel:${s.line}: ${s.text}');
        }
        if (bindings) {
          for (final int line in _rawStatusThrowLines(source)) {
            stray.add('$rel:$line: 按原始返回码分流后抛');
          }
        }
      }
    }

    for (final String root in bindingRoots) {
      scan(root, bindings: true);
    }
    scan('fushi/lib', bindings: false);
    expect(
      stray,
      isEmpty,
      reason:
          '返回码的成败只经该库的 NativeCalls 判断：`calls.check(op, status)`（失败抛带 <p>_last_error 原因的 '
          '异常，成功返回非负值）、`calls.failure(op, status)`（要按失败码分支或抛领域异常时，带上 '
          '`failed.error`）、`calls.handle(op, ptr)`（返回句柄的调用）；不要自己和 FfiStatus.ok / 0 比较，'
          '不要抛只带返回码的 StateError',
    );
  });

  test('Dart：NativeCallException 只在 NativeCalls 里构造', () {
    final List<String> stray = <String>[];
    final List<String> roots = <String>[
      'fushi/lib',
      for (final Directory pkg in Directory(
        p.join(repo, 'packages'),
      ).listSync().whereType<Directory>())
        p.relative(p.join(pkg.path, 'lib'), from: repo),
    ];
    for (final String root in roots) {
      final Directory dir = Directory(p.join(repo, root));
      if (!dir.existsSync()) continue;
      for (final File f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
        for (final SourceStatement s in dartStatements(f.readAsStringSync())) {
          if (RegExp(r'\bNativeCallException\s*\(').hasMatch(s.code)) {
            stray.add('$rel:${s.line}');
          }
        }
      }
    }
    expect(
      stray,
      isEmpty,
      reason:
          '绑定里别自己 `throw NativeCallException(op, status)`（会丢掉 <p>_last_error 的原因）：'
          '用该库的 `calls.check(op, status)`',
    );
  });
}

const String _cmp = r'(?:==|!=|<=|>=|<|>)';

/// 原生返回码习惯用的变量名（`status` / `rc` / `krc` / `code` / `ret` / `result`，或某个记录的 `.status`）。
const String _statusName =
    r'(?:\b(?:status|rc|krc|code|ret|result)\b|\.status\b)';

/// 拿 `FfiStatus.ok` 做比较（任一侧）或做 switch 模式。
bool _comparesOk(String line) => RegExp(
  r'FfiStatus\.ok\s*' +
      _cmp +
      r'(?!=)|(?<![=!<>])' +
      _cmp +
      r'\s*FfiStatus\.ok\b|FfiStatus\.ok\s*=>|\bcase\s+FfiStatus\.ok\b',
).hasMatch(line);

/// 自己判返回码成败：和 `FfiStatus.ok` 比较，返回码变量和 `0` 比较（任一侧），或取 `.isNegative`。
bool _selfJudgesStatus(String line) =>
    _comparesOk(line) || _statusVsZero.hasMatch(line);

final RegExp _statusVsZero = RegExp(
  <String>[
    '$_statusName\\s*$_cmp\\s*0\\b(?!\\.)',
    '\\b0\\s*$_cmp\\s*$_statusName',
    '$_statusName\\s*\\.\\s*isNegative\\b',
  ].join('|'),
);

/// 按原始返回码分流后抛的分流点所在行（从 1 起）：`<p>_last_error` 的原因没人读，丢了。要分流先
/// `calls.failure(op, status)`，按 `failed.status` 分支，异常里带上 `failed.error`。
///
/// 原始返回码是 `status` / `rc` / `krc` / `code` / `ret` / `result` 变量本身，或任意 `<x>.status` 字段
/// （例如原生调用返回的记录 `r.status`）；只有本文件里确实是 [NativeCallException] 的变量（见
/// [_failureNames]）的 `.status` 除外，那上面已经带着原因；由 `calls.check(` 赋值的变量（[_checkedNames]，
/// 成功时的非负结果）也不是返回码。分流点认三类（条件 / 分支体怎么折行都算）：
/// - `if (<码> ==/!= FfiStatus.x)` / `if (<码> case FfiStatus.x)` / `if (<x> case (status: FfiStatus.x, …))`：
///   then 分支或 else 分支（含 else-if 链）里有 `throw`；没有 else、then 分支以 `return` / `continue` /
///   `break` 收尾时，同一块里后续的同层 `throw …;` 与 else 等价，也算（抛的东西带着 [_failureNames]
///   里的变量的除外，那上面已经有原因）；
/// - `switch (<码>)`（语句与表达式），或 case 里按 `status:` 字段匹配的 `switch (<记录>)`：整个 switch 体里有 `throw`；
/// - `<码> ==/!= FfiStatus.x ? a : b`：两个分支里有 `throw`。
/// 由原始码赋值的别名变量（[_rawAliases]）同样是原始码。分支里只 `return` / `continue`、后面也不抛的
/// 分流（「这种失败当作没有」）不算。
List<int> _rawStatusThrowLines(String source) {
  final String code = maskCommentsAndStrings(source);
  final Set<String> failureNames = _failureNames(code);
  final String raw = _rawStatusPattern(
    failureNames,
    _checkedNames(code),
    _rawAliases(code, failureNames, _checkedNames(code)),
  );
  final String compared =
      '(?:$raw\\s*(?:==|!=)\\s*FfiStatus\\.\\w+'
      '|FfiStatus\\.\\w+\\s*(?:==|!=)\\s*$raw)';
  final RegExp condition = RegExp('$compared|$raw\\s+case\\s+FfiStatus\\.\\w+');
  final RegExp throws = RegExp(r'\bthrow\b');
  bool throwsIn(int start, int end) =>
      end >= start && throws.hasMatch(code.substring(start, end + 1));
  final Set<int> at = <int>{};

  for (final RegExpMatch m in RegExp(r'\bif\s*\(').allMatches(code)) {
    final int condEnd = _closing(code, m.end - 1, '(', ')');
    if (condEnd < 0) continue;
    final String cond = code.substring(m.end, condEnd);
    if (!condition.hasMatch(cond) &&
        !_casesOnRecordStatus(cond, failureNames)) {
      continue;
    }
    final int thenEnd = _statementEnd(code, condEnd + 1);
    if (thenEnd < 0) continue;
    final (int, int)? orElse = _elseBranch(code, thenEnd + 1);
    if (throwsIn(condEnd + 1, thenEnd) ||
        (orElse != null && throwsIn(orElse.$1, orElse.$2)) ||
        (orElse == null &&
            _exits(code, condEnd + 1, thenEnd) &&
            _fallsThroughToThrow(code, thenEnd + 1, failureNames))) {
      at.add(m.start);
    }
  }

  final RegExp subject = RegExp('^\\s*$raw\\s*\$');
  for (final RegExpMatch m in RegExp(r'\bswitch\s*\(').allMatches(code)) {
    final int subjectEnd = _closing(code, m.end - 1, '(', ')');
    if (subjectEnd < 0) continue;
    final int bodyStart = code.indexOf('{', subjectEnd);
    if (bodyStart < 0) continue;
    final int bodyEnd = _closing(code, bodyStart, '{', '}');
    final bool rawSubject = subject.hasMatch(code.substring(m.end, subjectEnd));
    final bool recordCases =
        bodyEnd > bodyStart &&
        !failureNames.contains(code.substring(m.end, subjectEnd).trim()) &&
        _recordStatusPattern.hasMatch(code.substring(bodyStart, bodyEnd));
    if (!rawSubject && !recordCases) continue;
    if (throwsIn(bodyStart, bodyEnd)) {
      at.add(m.start);
    }
  }

  for (final RegExpMatch m in RegExp(
    '$compared[\\s)]*\\?(?![?.\\[])',
  ).allMatches(code)) {
    if (throwsIn(m.end, _expressionEnd(code, m.end))) at.add(m.start);
  }

  return <int>[
    for (final int i in at.toList()..sort())
      '\n'.allMatches(code.substring(0, i)).length + 1,
  ];
}

/// 本文件里确实是 [NativeCallException] 的变量名：由 `….failure(` 赋值、类型写成
/// `NativeCallException` / `NativeCallException?`（局部变量、参数、字段），或由
/// `on NativeCallException catch (x)` 绑定。
Set<String> _failureNames(String code) => <String>{
  for (final RegExpMatch m in RegExp(
    r'\b([A-Za-z_]\w*)\s*=\s*(?:[A-Za-z_]\w*(?:\([^()]*\))?\??\.)*failure\s*\(',
  ).allMatches(code))
    m[1]!,
  for (final RegExpMatch m in RegExp(
    r'\bNativeCallException\??\s+([A-Za-z_]\w*)',
  ).allMatches(code))
    m[1]!,
  for (final RegExpMatch m in RegExp(
    r'\bon\s+NativeCallException\s+catch\s*\(\s*([A-Za-z_]\w*)',
  ).allMatches(code))
    m[1]!,
};

/// 本文件里由 `….check(` 赋值的变量名：已经过 `NativeCalls.check` 判过成败，是成功时的非负结果，不是返回码。
Set<String> _checkedNames(String code) => <String>{
  for (final RegExpMatch m in RegExp(
    r'\b([A-Za-z_]\w*)\s*=\s*(?:[A-Za-z_]\w*(?:\([^()]*\))?\??\.)*check\s*\(',
  ).allMatches(code))
    m[1]!,
};

/// 原始返回码的正则片段：不属于 [checkedNames] 的返回码变量本身（习惯名或 [aliases]），或不属于
/// [failureNames] 的任意 `<x>.status`（`a.b.status`、`r?.status` 同样算）。名字按文件收集，不分作用域。
String _rawStatusPattern(
  Set<String> failureNames,
  Set<String> checkedNames, [
  Set<String> aliases = const <String>{},
]) {
  String not(Set<String> names, String suffix) => names.isEmpty
      ? ''
      : '(?!(?:${names.map(RegExp.escape).join('|')})$suffix)';
  final String names = <String>[
    'status',
    'rc',
    'krc',
    'code',
    'ret',
    'result',
    ...aliases.map(RegExp.escape),
  ].join('|');
  return '(?:(?<![.\\w])${not(checkedNames, r'\b')}'
      '(?:$names)\\b'
      '|(?<![.\\w])${not(failureNames, r'\??\.status\b')}'
      '[A-Za-z_]\\w*(?:\\??\\.[A-Za-z_]\\w*)*\\??\\.status\\b)';
}

/// 本文件里由原始返回码赋值的别名变量（`final int st = r.status;`，链式别名同样收），换个名字照样是原始码。
Set<String> _rawAliases(
  String code,
  Set<String> failureNames,
  Set<String> checkedNames,
) {
  final Set<String> aliases = <String>{};
  while (true) {
    final String raw = _rawStatusPattern(failureNames, checkedNames, aliases);
    final Set<String> found = <String>{
      for (final RegExpMatch m in RegExp(
        '\\b([A-Za-z_]\\w*)\\s*=(?!=)\\s*$raw\\s*;',
      ).allMatches(code))
        m[1]!,
    }..removeAll(<String>{...aliases, ...failureNames, ...checkedNames});
    if (found.isEmpty) return aliases;
    aliases.addAll(found);
  }
}

/// 记录 / 对象模式里按 `status:` 字段匹配失败码（`case (status: FfiStatus.x, …)`）。
final RegExp _recordStatusPattern = RegExp(r'\bstatus\s*:\s*FfiStatus\.\w+');

/// `if (<x> case (status: FfiStatus.x, …))`：按记录的原始码字段分流；[failureNames] 里的变量或
/// `NativeCallException(…)` 对象模式除外。
bool _casesOnRecordStatus(String condition, Set<String> failureNames) {
  final Match? m = RegExp(
    r'^\s*([A-Za-z_][\w.?]*)\s+case\b',
  ).matchAsPrefix(condition);
  if (m == null) return false;
  final String rest = condition.substring(m.end);
  if (!_recordStatusPattern.hasMatch(rest)) return false;
  if (RegExp(r'\bNativeCallException\s*\(').hasMatch(rest)) return false;
  return !failureNames.contains(m[1]!.split(RegExp(r'\??\.')).last);
}

/// [start]..[end]（含）这条语句（单句或 `{…}` 块）以 `return` / `continue` / `break` 收尾：不往下走。
bool _exits(String code, int start, int end) {
  int i = start;
  while (i <= end && code[i].trim().isEmpty) {
    i++;
  }
  if (i > end) return false;
  String last = code.substring(i, end + 1);
  if (code[i] == '{') {
    last = '';
    int pos = i + 1;
    while (true) {
      while (pos < end && code[pos].trim().isEmpty) {
        pos++;
      }
      if (pos >= end) break;
      final int e = _statementEnd(code, pos);
      if (e < 0 || e >= end) break;
      last = code.substring(pos, e + 1);
      pos = e + 1;
    }
  }
  return RegExp(r'^\s*(?:return|continue|break)\b').hasMatch(last);
}

/// 从 [from] 起、同一块里（到闭合外层的 `}` 为止）后续的同层语句有 `throw …;`，且抛的东西不带
/// [failureNames] 里的变量（带着的已经有 `<p>_last_error` 的原因）。
bool _fallsThroughToThrow(String code, int from, Set<String> failureNames) {
  final RegExp carriesReason = failureNames.isEmpty
      ? RegExp(r'(?!)')
      : RegExp('\\b(?:${failureNames.map(RegExp.escape).join('|')})\\b');
  int pos = from;
  while (true) {
    while (pos < code.length && code[pos].trim().isEmpty) {
      pos++;
    }
    if (pos >= code.length || code[pos] == '}') return false;
    final int e = _statementEnd(code, pos);
    if (e < 0) return false;
    final String statement = code.substring(pos, e + 1);
    if (RegExp(r'^throw\b').hasMatch(statement) &&
        !carriesReason.hasMatch(statement)) {
      return true;
    }
    pos = e + 1;
  }
}

/// [code]（注释、字符串已掩掉）里从 [start] 起的那一条语句的末下标（含）：`{…}` 块、带 else 链的
/// `if`、或到深度 0 的分号为止的单条语句；找不到返回 -1。
int _statementEnd(String code, int start) {
  int i = start;
  while (i < code.length && code[i].trim().isEmpty) {
    i++;
  }
  if (i >= code.length) return -1;
  if (code[i] == '{') return _closing(code, i, '{', '}');
  final Match? ifHead = RegExp(r'if\s*\(').matchAsPrefix(code, i);
  if (ifHead != null) {
    final int condEnd = _closing(code, ifHead.end - 1, '(', ')');
    if (condEnd < 0) return -1;
    final int thenEnd = _statementEnd(code, condEnd + 1);
    if (thenEnd < 0) return -1;
    return _elseBranch(code, thenEnd + 1)?.$2 ?? thenEnd;
  }
  int depth = 0;
  for (int j = i; j < code.length; j++) {
    final String c = code[j];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    if (c == ';' && depth == 0) return j;
  }
  return -1;
}

/// [from] 之后紧跟 `else` 时，else 分支语句的 `(起, 末)` 下标（含）；没有 else 返回 null。
(int, int)? _elseBranch(String code, int from) {
  final Match? head = RegExp(r'\s*else\b').matchAsPrefix(code, from);
  if (head == null) return null;
  final int end = _statementEnd(code, head.end);
  return end < 0 ? null : (head.end, end);
}

/// 三元表达式 `?` 之后（[start]）到整个表达式结束的末下标（含）：深度 0 的 `;` / `,`，或闭合了外层括号的
/// `)` / `]` / `}` 之前。
int _expressionEnd(String code, int start) {
  int depth = 0;
  for (int j = start; j < code.length; j++) {
    final String c = code[j];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return j - 1;
      depth--;
    }
    if ((c == ';' || c == ',') && depth == 0) return j - 1;
  }
  return code.length - 1;
}

/// [code]（注释、字符串已掩掉）里 [open] 处的开括号配对的闭括号下标；找不到返回 -1。
int _closing(String code, int open, String o, String c) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    if (code[i] == o) depth++;
    if (code[i] == c && --depth == 0) return i;
  }
  return -1;
}

/// 抛只带返回码、不带原生原因的异常（`StateError('… $status')`）。
bool _throwsBareStatus(String line) => RegExp(
  r'\b(?:StateError|Exception|Error)\s*\(\s*'
  "['\"]"
  r'[^\n]*\$\{?(?:status|rc|krc|code|\w+\.status)\b',
).hasMatch(line);

/// 一个 Rust 函数：名字、所在文件、是否 `extern "C"`、是否返回 `i32` / 指针、函数体（去掉首尾空白与开头注释）。
final class _RustFn {
  const _RustFn({
    required this.name,
    required this.file,
    required this.isExternC,
    required this.returnsI32,
    required this.returnsPtr,
    required this.body,
  });

  final String name;
  final String file;
  final bool isExternC;
  final bool returnsI32;
  final bool returnsPtr;
  final String body;
}

/// 找出 [src] 里全部带函数体的 `fn`。
List<_RustFn> _functions(String src, String file) {
  final List<_RustFn> out = <_RustFn>[];
  final RegExp head = RegExp(r'\bfn\s+([a-z_][a-z0-9_]*)\s*(?:<[^>]*>)?\s*\(');
  for (final RegExpMatch m in head.allMatches(src)) {
    if (_insideLiteralOrComment(src, m.start)) continue;
    final int paramsEnd = _matching(src, m.end - 1, '(', ')');
    if (paramsEnd < 0) continue;
    // 签名剩下的部分到函数体 `{` 或声明结尾 `;`。
    int i = paramsEnd + 1;
    while (i < src.length && src[i] != '{' && src[i] != ';') {
      i++;
    }
    if (i >= src.length || src[i] == ';') continue;
    final String sig = src.substring(paramsEnd + 1, i);
    final int bodyEnd = _matching(src, i, '{', '}');
    if (bodyEnd < 0) continue;
    final String before = src.substring(
      src.lastIndexOf('\n', m.start) + 1,
      m.start,
    );
    out.add(
      _RustFn(
        name: m[1]!,
        file: file,
        isExternC: before.contains('extern "C"'),
        returnsI32: RegExp(r'->\s*i32\s*$').hasMatch(sig.trim()),
        returnsPtr: RegExp(r'->\s*\*(?:mut|const)\b').hasMatch(sig.trim()),
        body: _stripLeadingComments(src.substring(i + 1, bodyEnd)),
      ),
    );
  }
  return out;
}

/// 去掉 Rust 函数体开头的注释（行注释、块注释）与首尾空白：用本文件的 Rust 词法 [_skipLiteralOrComment]
/// （test/helpers 的 maskComments 按 Dart 词法认 `'`，Rust 的生命周期会被当成串）。
String _stripLeadingComments(String body) {
  String s = body.trimLeft();
  while (s.isNotEmpty && s[0] == '/') {
    final int end = _skipLiteralOrComment(s, 0);
    if (end == 0) break;
    s = s.substring(end).trimLeft();
  }
  return s.trimRight();
}

/// [body] 顶层（不在括号 / 字符串里）有没有分号。
bool _hasTopLevelSemicolon(String body) {
  int depth = 0;
  for (int i = 0; i < body.length;) {
    final int skipped = _skipLiteralOrComment(body, i);
    if (skipped != i) {
      i = skipped;
      continue;
    }
    final String c = body[i];
    if (c == '(' || c == '{' || c == '[') depth++;
    if (c == ')' || c == '}' || c == ']') depth--;
    if (c == ';' && depth == 0) return true;
    i++;
  }
  return false;
}

/// 从 [open] 处的开括号找配对的闭括号（跳过字符串、字符字面量、注释）；找不到返回 -1。
int _matching(String s, int open, String o, String c) {
  int depth = 0;
  for (int i = open; i < s.length;) {
    final int skipped = _skipLiteralOrComment(s, i);
    if (skipped != i) {
      i = skipped;
      continue;
    }
    if (s[i] == o) depth++;
    if (s[i] == c && --depth == 0) return i;
    i++;
  }
  return -1;
}

bool _insideLiteralOrComment(String s, int at) {
  final int lineStart = s.lastIndexOf('\n', at) + 1;
  final String prefix = s.substring(lineStart, at);
  return prefix.contains('//');
}

final RegExp _rawString = RegExp(r'b?r(#*)"');
final RegExp _charLiteral = RegExp(r"'(?:\\.[^']*|[^\\'])'");

/// [i] 处是字符串 / 字符字面量 / 注释时返回它之后的下标，否则原样返回 [i]。
int _skipLiteralOrComment(String s, int i) {
  if (s.startsWith('//', i)) {
    final int nl = s.indexOf('\n', i);
    return nl < 0 ? s.length : nl;
  }
  if (s.startsWith('/*', i)) {
    final int end = s.indexOf('*/', i + 2);
    return end < 0 ? s.length : end + 2;
  }
  final bool wordBefore = i > 0 && RegExp(r'[A-Za-z0-9_]').hasMatch(s[i - 1]);
  if (!wordBefore) {
    final Match? raw = _rawString.matchAsPrefix(s, i);
    if (raw != null) {
      final String close = '"${raw[1]}';
      final int end = s.indexOf(close, raw.end);
      return end < 0 ? s.length : end + close.length;
    }
    if (s[i] == '"' || s.startsWith('b"', i)) {
      int j = i + (s[i] == 'b' ? 2 : 1);
      while (j < s.length && s[j] != '"') {
        j += s[j] == r'\' ? 2 : 1;
      }
      return j + 1;
    }
  }
  if (s[i] == "'") {
    final Match? ch = _charLiteral.matchAsPrefix(s, i);
    if (ch != null) return ch.end;
  }
  return i;
}
