// How a command compiles, and the number of threads written into the ones
// that take a number (heavy_budget.dart HeavyCompile, sched/sched_compile.dart).
import 'dart:math' as math;

import 'heavy_budget.dart';
import 'heavy_commands.dart';

String _tool(String path) => path
    .replaceAll(r'\', '/')
    .split('/')
    .last
    .toLowerCase()
    .replaceFirst(RegExp(r'\.(exe|cmd|bat)$'), '');

const Set<String> _numbered = <String>{'cmake', 'ctest', 'ninja', 'make'};

/// How [argv], a run of [kind], compiles; null: not at all. [exists] says
/// whether a file is there, by a path as [argv] writes it.
HeavyCompile? heavyCompileOf(
  List<String> argv,
  HeavyKind kind, {
  required bool Function(String path) exists,
}) {
  final HeavyCompile? byKind = heavyCompileForKind(kind);
  if (argv.isEmpty) return byKind;
  if (_numbered.contains(_tool(argv.first))) {
    return byKind == HeavyCompile.shared
        ? HeavyCompile.sharedFixed
        : byKind == null
        ? null
        : HeavyCompile.fixed;
  }
  if (kind != HeavyKind.native) return byKind;
  // What it built runs on in it, for as long as it likes: whoever waited for
  // its thread could wait for good.
  if (_tool(argv.first) == 'cargo' &&
      const <String>{'run', 'r'}.contains(heavyVerbOf(argv))) {
    return HeavyCompile.shared;
  }
  final ({String path, int args})? script = heavyScriptOperand(argv);
  final HeavyScript? known = script == null ? null : heavyScriptAt(script.path);
  if (known == null) return byKind;
  if (known.compile case final HeavyCompile c) return c;
  // A build script of one library: cargo's where there is a Cargo.toml.
  final String path = script!.path;
  final int slash = path.lastIndexOf('/');
  final String dir = slash < 0 ? '.' : path.substring(0, slash);
  return exists('$dir/Cargo.toml')
      ? HeavyCompile.jobserver
      : HeavyCompile.fixed;
}

final RegExp _joined = RegExp(r'^(-j|--parallel=|--jobs=)(\d+)$');

/// [argv] held to [threads] where it would not be: a number of its own is
/// kept when it is the lower one, and ninja, which reads no environment and
/// takes every core, is told one. cmake and ctest without a number read
/// CMAKE_BUILD_PARALLEL_LEVEL / CTEST_PARALLEL_LEVEL; make without one
/// compiles one file at a time.
List<String> heavyCompileArgv(List<String> argv, int threads) {
  if (argv.isEmpty) return argv;
  final String tool = _tool(argv.first);
  if (!_numbered.contains(tool)) return argv;
  final List<String> out = <String>[argv.first];
  bool said = false;
  for (int i = 1; i < argv.length; i++) {
    final String a = argv[i];
    final RegExpMatch? m = _joined.firstMatch(a);
    if (m != null) {
      said = true;
      out.add('${m[1]}${math.min(int.parse(m[2]!), threads)}');
    } else if (a == '-j' || a == '--parallel' || a == '--jobs') {
      said = true;
      final int? n = i + 1 < argv.length ? int.tryParse(argv[i + 1]) : null;
      if (n != null) i++;
      out
        ..add(a)
        ..add('${n == null ? threads : math.min(n, threads)}');
    } else {
      out.add(a);
    }
  }
  if (tool == 'ninja' && !said) out.insertAll(1, <String>['-j', '$threads']);
  return out;
}
