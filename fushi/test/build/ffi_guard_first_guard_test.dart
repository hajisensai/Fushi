import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
///   `handle` / `callBytes` 判断：逐行查，不按文件豁免——不拿返回码和 `FfiStatus.ok` / `0` 比较（任一侧、
///   任一比较运算符、switch 模式），不抛只带返回码的 `StateError`；`fushi/lib` 里不拿 `FfiStatus.ok` 比较。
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

  test('Dart：绑定不自己判返回码成败，一律经 NativeCalls（逐行查，无豁免）', () {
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
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i];
          if (line.trimLeft().startsWith('//')) continue;
          final bool bad = bindings
              ? _selfJudgesStatus(line) || _throwsBareStatus(line)
              : _comparesOk(line);
          if (bad) stray.add('$rel:${i + 1}: ${line.trim()}');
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
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (RegExp(r'\bNativeCallException\s*\(').hasMatch(line)) {
            stray.add('$rel:${i + 1}');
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

/// 原生返回码习惯用的变量名（`status` / `rc` / `krc` / `code` / `ret`，或某个记录的 `.status`）。
const String _statusName = r'(?:\b(?:status|rc|krc|code|ret)\b|\.status\b)';

/// 拿 `FfiStatus.ok` 做比较（任一侧）或做 switch 模式。
bool _comparesOk(String line) => RegExp(
  r'FfiStatus\.ok\s*' +
      _cmp +
      r'(?!=)|(?<![=!<>])' +
      _cmp +
      r'\s*FfiStatus\.ok\b|FfiStatus\.ok\s*=>|\bcase\s+FfiStatus\.ok\b',
).hasMatch(line);

/// 自己判返回码成败：和 `FfiStatus.ok` 比较，或返回码变量和 `0` 比较（任一侧）。
bool _selfJudgesStatus(String line) =>
    _comparesOk(line) ||
    RegExp(
      _statusName +
          r'\s*' +
          _cmp +
          r'\s*0\b(?!\.)|\b0\s*' +
          _cmp +
          r'\s*' +
          _statusName,
    ).hasMatch(line);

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

String _stripLeadingComments(String body) {
  String s = body.trimLeft();
  while (true) {
    if (s.startsWith('//')) {
      final int nl = s.indexOf('\n');
      s = nl < 0 ? '' : s.substring(nl + 1).trimLeft();
    } else if (s.startsWith('/*')) {
      final int end = s.indexOf('*/');
      s = end < 0 ? '' : s.substring(end + 2).trimLeft();
    } else {
      return s.trimRight();
    }
  }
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
