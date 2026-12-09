// tests-for-changes: fushi/lib/**
// tests-for-changes: native/*
// tests-for-changes: native/*/src/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: native/*/*
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/raw_status_branch_scan.dart';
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
///   `StateError`，不按原始返回码分流后抛：这一条按 AST 的作用单元查（`raw_status_branch_scan.dart`），
///   同一个函数 / 成员里既有拿不出自 `NativeCallException` 的值对 `FfiStatus.<x>` 的比较 / 匹配 / 引用，
///   又有不带 `NativeCallException` 的 throw 就红，控制流形状（if / else / guard-clause / 条件抛 / switch /
///   三元 / 闭包）与别名写法（赋值、记录解构）都不影响判定；读不到原因，要先 `calls.failure(fn, …)`、按
///   `failed.status` 分流）；NativeCalls 只收 `NativeFn`、由它自己调用，调用点拿不到裸返回码（BUG-5776）；`fushi/lib` 里不拿 `FfiStatus.ok` 比较。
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

  /// 整段源码按语句切开后，任一条被判中，或按语法树判出「按原始返回码分流后抛」
  /// （扫描时用的就是这两路）。语句片段先包进一个函数再解析。
  bool flagged(String source) {
    final bool unit = parseString(
      content: source,
      throwIfDiagnostics: false,
    ).errors.isEmpty;
    return dartStatements(source).any(
          (SourceStatement s) =>
              _selfJudgesStatus(s.code) || _throwsBareStatus(s.text),
        ) ||
        rawStatusThrowLines(
          unit ? source : 'void probe() {\n$source\n}',
        ).isNotEmpty;
  }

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
      // 2026-12 复审变异：guard-clause 之后是条件抛、记录解构取别名（判据按作用单元算，
      // 控制流怎么拐、别名怎么取都一样）。
      'if (r.status != FfiStatus.badInput) return 0;\nif (r.bytes.isNotEmpty) throw X();',
      'if (status == FfiStatus.badInput) {\n  return null;\n}\nif (x) throw y;',
      'final (status: int s, bytes: _) = r;\nif (s == FfiStatus.badInput) throw X();',
      'var (status: s, bytes: b) = r;\nswitch (s) {\n  case FfiStatus.badInput:\n    throw X();\n}',
      // 失败码存进别的名字 / 集合、抛在闭包里、带 import 前缀。
      'const int bad = FfiStatus.badInput;\nif (s == bad) throw X();',
      'final bool bad = r.status == FfiStatus.badInput;\nif (bad) throw X();',
      'const int _bad = FfiStatus.badInput;\nint f(int s) {\n  if (s != _bad) return 0;\n  throw X();\n}',
      'for (final r in rs) {\n  {\n    if (r.status != FfiStatus.ioError) continue;\n  }\n  log(r);\n  throw X();\n}',
      'if (<int>{FfiStatus.badInput, FfiStatus.ioError}.contains(r.status)) throw X();',
      'if (r.status == FfiStatus.badInput) {\n  return () => throw X();\n}',
      'if (r.status == ffi.FfiStatus.badInput) throw X();',
      // 抛藏进返回 Never 的 helper（同文件声明的自动认）：与就地 throw 同罪（2026-12 复审）。
      'Never _fail(String op, int s) => throw StateError(op);\nvoid f(int status) {\n  if (status != FfiStatus.badInput) return;\n  _fail(\'op\', status);\n}',
      'Never _fail(int s) => throw StateError(\'x\');\nint g(int rc) {\n  if (rc == FfiStatus.ioError) _fail(rc);\n  return rc;\n}',
      // 「调了就抛」按体派生，不只认字面 Never（PR #4738 第五次复审）：void 块体里 throw、省略返回
      // 类型的 => throw、经另一个这类 helper 转一手的，都与就地 throw 同罪。
      'void _raise(int s) {\n  log(s);\n  throw StateError(\'x\');\n}\nvoid f(int s) {\n  if (s == FfiStatus.ioError) _raise(s);\n}',
      '_raise(int s) => throw StateError(\'x\');\nvoid f(int s) {\n  if (s == FfiStatus.ioError) _raise(s);\n}',
      'void _fail(int s) {\n  if (s > 0) {\n    throw StateError(\'a\');\n  } else {\n    throw StateError(\'b\');\n  }\n}\nvoid _raise(int s) {\n  _fail(s);\n}\nvoid f(int s) {\n  if (s == FfiStatus.ioError) _raise(s);\n}',
      "int g(({int status, Uint8List bytes}) r) {\n  if (r.status == FfiStatus.ok) return 0;\n  throw StateError('g');\n}",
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
      'final NativeCallException failed = f();\nfinal int v = status == FfiStatus.badInput ? 1 : 0;\nthrow failed;',
      // 「badInput 当作没有」：先 return，再交给 NativeCalls；之前的参数校验、之后成功路径上的
      // throw 都不在分流后的区域里。
      "if (q < 1) throw ArgumentError.value(q);\nfinal int status = f();\nif (status == FfiStatus.badInput) return null;\n_check('op', status);\nif (out.isEmpty) throw StateError('empty');\nreturn out;",
      "if (status == FfiStatus.computeUpscaleNotReady) {\n  return null;\n}\nfinal int result = _lib.calls.check('op', status);\nreturn switch (result) {\n  1 => A.queued,\n  _ => throw StateError('unknown'),\n};",
      // 分流与不带原因的 throw 在不同作用单元里。
      'int a(int status) => status == FfiStatus.badInput ? 1 : 0;\nvoid b() => throw X();',
      'try {\n  f();\n} on NativeCallException catch (e) {\n  switch (e) {\n    case NativeCallException(status: FfiStatus.badInput):\n      throw X(e.error);\n  }\n}',
      'final NativeCallException failed = f();\nif (failed.status case FfiStatus.badInput) throw StateError(\'x\');',
      'switch (kind) {\n  case 1:\n    throw X();\n}',
      // calls.check 的返回值是成功结果，不是返回码。
      "final int result = _lib.calls.check('op', status);\nreturn switch (result) {\n  1 => A.queued,\n  _ => throw StateError('unknown \$result'),\n};",
      'bool get unsupported => status == FfiStatus.musicUnsupported;',
      'final NativeCallException? failed = calls.failure(op, status);\nif (failed == null) return v;\nif (status == FfiStatus.computeUpscaleNotReady) {\n  return null;\n}\nthrow failed;',
      'if (status == FfiStatus.badInput) return null;\nreturn decode(bytes);',
      // 返回 Never 的 helper 收到的是 NativeCallException 对象：原因在。
      'Never _raise(NativeCallException failed) => throw failed;\nvoid f(int status) {\n  final NativeCallException? failed = calls.failure(op, status);\n  if (failed == null) return;\n  if (failed.status == FfiStatus.badInput) _raise(failed);\n}',
      // 有正常返回路径的 helper（条件抛、带 return）不是「调了就抛」，按普通调用算。
      'void _log(int s) {\n  if (s < 0) throw StateError(\'neg\');\n}\nvoid f(int s) {\n  if (s == FfiStatus.ioError) _log(s);\n}',
      'int _parse(int s) {\n  if (s < 0) throw StateError(\'neg\');\n  return s;\n}\nvoid f(int s) {\n  if (s == FfiStatus.badInput) _parse(s);\n}',
      // `inputStatuses:` 是交给 NativeCalls 定性的声明，不是绑定自己分流。
      "final NativeCallException? failed = calls.failure(\n  op,\n  status,\n  inputStatuses: const <int>{FfiStatus.invalidArgument},\n);\nif (failed == null) return;\nif (out.isEmpty) throw StateError('empty');\nthrow failed;",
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

  test('跨文件的「调了就抛」helper 与本文件声明在同一个不动点里收敛（PR #4738 第六次复审）', () {
    const String crossFile = "Never throwX(int s) => throw StateError('x');";
    // 跨文件 helper 之间互相转调：整张声明表上求不动点，不按文件各求一次。
    expect(
      neverReturningFunctions(<String>[
        crossFile,
        'void relay(int s) {\n  throwX(s);\n}',
        'void relay2(int s) => relay(s);',
      ]),
      containsAll(<String>['throwX', 'relay', 'relay2']),
    );
    final Set<String> helpers = <String>{'throwX'};
    // 本文件的私有函数只转调跨文件 helper：判码后调它必须报。
    expect(
      rawStatusThrowLines(
        'void _raise(int s) {\n  throwX(s);\n}\n'
        'void f(int s) {\n  if (s == FfiStatus.ioError) _raise(s);\n}',
        neverHelpers: helpers,
      ),
      <int>[5],
    );
    expect(
      rawStatusThrowLines(
        'void _a(int s) => throwX(s);\nvoid _b(int s) {\n  _a(s);\n}\n'
        'void f(int s) {\n  if (s == FfiStatus.ioError) _b(s);\n}',
        neverHelpers: helpers,
      ),
      <int>[6],
    );
    // 有正常返回路径的转手不算。
    expect(
      rawStatusThrowLines(
        'void _maybe(int s) {\n  if (s > 0) throwX(s);\n}\n'
        'void f(int s) {\n  if (s == FfiStatus.ioError) _maybe(s);\n}',
        neverHelpers: helpers,
      ),
      isEmpty,
    );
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
    final Set<String> neverHelpers = <String>{};
    void scan(String root, {required bool bindings}) {
      final Directory dir = Directory(p.join(repo, root));
      if (!dir.existsSync()) return;
      for (final File f in dir.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
        final String source = f.readAsStringSync();
        // app 侧只查「和 FfiStatus.ok 比较」（[_comparesOk]），它的每种写法都含这个字面量：
        // 文件里没有就不必切语句（切语句要把整份源码掩两遍）。
        if (!bindings && !source.contains('FfiStatus.ok')) continue;
        for (final SourceStatement s in dartStatements(source)) {
          final bool bad = bindings
              ? _selfJudgesStatus(s.code) || _throwsBareStatus(s.text)
              : _comparesOk(s.code);
          if (bad) stray.add('$rel:${s.line}: ${s.text}');
        }
        if (bindings) {
          for (final int line in rawStatusThrowLines(
            source,
            neverHelpers: neverHelpers,
          )) {
            stray.add('$rel:$line: 按原始返回码分流后抛');
          }
        }
      }
    }

    // 跨文件的「调了就抛」的 helper：各绑定包全部文件的声明合成一张表、求一个不动点（判码后调它
    // 等于就地 throw；跨文件互相转调的同样收进来）。
    neverHelpers.addAll(
      neverReturningFunctions(<String>[
        for (final String root in bindingRoots)
          for (final File f in Directory(
            p.join(repo, root),
          ).listSync(recursive: true).whereType<File>())
            if (f.path.endsWith('.dart')) f.readAsStringSync(),
      ]),
    );
    expect(
      neverHelpers,
      isNot(contains('throwFfcStatus')),
      reason: '返回码只经 NativeCalls.classify 定性，不另立按码抛的 helper',
    );
    for (final String root in bindingRoots) {
      scan(root, bindings: true);
    }
    scan('fushi/lib', bindings: false);
    expect(
      stray,
      isEmpty,
      reason:
          '返回码的成败只经该库的 NativeCalls 判断：`calls.check(fn, (f) => f(…))`（失败抛带 <p>_last_error '
          '原因的异常，成功返回非负值）、`calls.failure(fn, (f) => f(…))`（要按失败码分支或抛领域异常时，带上 '
          '`failed.error`）、`calls.handle(fn, (f) => f(…))`（返回句柄的调用），`fn` 是该导出的 NativeFn；'
          '不要自己和 FfiStatus.ok / 0 比较，不要抛只带返回码的 StateError',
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
        final String source = f.readAsStringSync();
        // 判据要语句里有 `NativeCallException(`：文件里没有这个字面量就不必切语句。
        if (!source.contains('NativeCallException')) continue;
        for (final SourceStatement s in dartStatements(source)) {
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
          '用该库的 `calls.check(fn, (f) => f(…))`（`fn` 是该导出的 NativeFn）',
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
