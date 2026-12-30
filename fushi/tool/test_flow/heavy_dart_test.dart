// Every way to start Dart tests that is not `flutter test` / `dart test`
// itself (those two are in heavy_commands.dart kHeavyCommands), in one place:
//   * tool/heavy.dart turns one that means `dart test` into it
//     ([heavyCanonicalCommand]) before anything looks at the command, so its
//     booking, its cache key, whether other machines may take it and which
//     runner executes it all follow from the one canonical form; the others
//     it books by [heavyNeedOf] and runs as typed;
//   * the hook tool/claude_hooks/require_heavy_lease.mjs reads the same data
//     from heavy_commands.json (`dart tool/gen_heavy_commands.dart`), with
//     every program a run can stand behind ([kHeavyWrappers]) and every shell
//     that can be told it ([kHeavyShells]). What is not data is the shells'
//     own grammar (tool/claude_hooks/shell_segments.mjs, shell_inner.mjs):
//     keywords, assignments, redirections, `case`, heredocs, `|`;
//   * the table in docs/agent/heavy-lease.md, written by the same tool;
//   * tool/claude_hooks/heavy_spellings.json lists the known spellings with
//     the verdict each must get; heavy_commands_test.dart and
//     require_heavy_lease.test.mjs hold both sides to it.
//
// Why (2026-12-30): `dart run test:test`, `dart test/a_test.dart` and the like
// ran beside the scheduler, on a machine short of memory, until one was killed.
//
// Not part of heavy_commands.dart, which the resident scheduler is built from:
// the scheduler never sees a spelling, only what heavy.dart made of it.
import 'heavy_budget.dart';
import 'heavy_commands.dart' show kHeavyDartClients;

/// `<exe> [options] <words...>` starts Dart tests.
class HeavyTestForm {
  const HeavyTestForm(
    this.exe,
    this.words, {
    this.isDartTest = false,
    this.kind = HeavyKind.test,
  });

  /// `dart` or `flutter`.
  final String exe;

  /// Its first words that are no options, options between them allowed.
  final List<String> words;

  /// What follows is what `dart test` takes: the same run.
  final bool isDartTest;
  final HeavyKind kind;

  Map<String, Object?> toJson() => <String, Object?>{
    'exe': exe,
    'words': words,
    'kind': kind.name,
  };
}

const List<HeavyTestForm> kHeavyTestForms = <HeavyTestForm>[
  HeavyTestForm('dart', <String>['run', 'test'], isDartTest: true),
  HeavyTestForm('dart', <String>['run', 'test:test'], isDartTest: true),
  HeavyTestForm('dart', <String>['pub', 'run', 'test'], isDartTest: true),
  HeavyTestForm('dart', <String>['pub', 'run', 'test:test'], isDartTest: true),
  HeavyTestForm('flutter', <String>['pub', 'run', 'test'], isDartTest: true),
  HeavyTestForm('flutter', <String>[
    'pub',
    'run',
    'test:test',
  ], isDartTest: true),
  // It starts `dart test` itself and writes coverage/.
  HeavyTestForm('dart', <String>['run', 'coverage:test_with_coverage']),
  HeavyTestForm('dart', <String>[
    'pub',
    'global',
    'run',
    'coverage:test_with_coverage',
  ]),
  // An integration test on a device: what it costs is the app's build.
  HeavyTestForm('flutter', <String>['drive'], kind: HeavyKind.build),
];

/// `dart [run] [options] <file>` runs a test when the file is named so: the
/// name `dart test` itself goes by, and test_file_naming_guard_test.dart
/// keeps the repository's tests to it. The scheduler's own clients
/// ([kHeavyDartClients]: dist_test.dart) are tools with such a name.
const String kHeavyTestFileSuffix = '_test.dart';

/// Options of `dart` / `flutter` in front of the command, and of `dart run`,
/// that take the next word as their value.
const Set<String> kHeavyDartValueOptions = <String>{
  '--packages',
  '--define',
  '-D',
  '--enable-experiment',
  '--verbosity',
  '--device-id',
  '-d',
};

/// Options that change nothing for `dart test`: it loads every suite with
/// asserts on whatever its own VM has. With any other one the command stays
/// as typed.
const Set<String> _saysNothing = <String>{
  '--enable-asserts',
  '--suppress-analytics',
  '--disable-analytics',
  '--no-color',
  '--color',
  '-v',
  '--verbose',
};

/// How to find what a wrapper runs, behind it on the same line.
class HeavyWrapper {
  const HeavyWrapper({
    this.valueOptions = const <String>{},
    this.after = const <String>{},
    this.asks = const <String>{},
    this.skip = 0,
    this.input = false,
    this.line = false,
  });

  /// Its options that take the next word as their value.
  final Set<String> valueOptions;

  /// The command starts after one of these words; empty: after its options
  /// and [skip] more words.
  final Set<String> after;

  /// With one of these it runs nothing: `command -v dart`.
  final Set<String> asks;
  final int skip;

  /// It appends words of its input: the command may be without its file. Not
  /// `find`, which writes `{}` where they go.
  final bool input;

  /// One quoted word is a command line it gives to a shell.
  final bool line;

  Map<String, Object?> toJson() => <String, Object?>{
    'valueOptions': valueOptions.toList()..sort(),
    'after': after.toList()..sort(),
    'asks': asks.toList()..sort(),
    'skip': skip,
    'input': input,
    'line': line,
  };
}

const HeavyWrapper _timeout = HeavyWrapper(
  valueOptions: <String>{'-k', '-s', '--kill-after', '--signal'},
  skip: 1,
);

const Map<String, HeavyWrapper> kHeavyWrappers = <String, HeavyWrapper>{
  'timeout': _timeout,
  // Homebrew's coreutils.
  'gtimeout': _timeout,
  'env': HeavyWrapper(valueOptions: <String>{'-u', '-C', '--unset', '--chdir'}),
  'time': HeavyWrapper(
    valueOptions: <String>{'-f', '-o', '--format', '--output'},
  ),
  'nohup': HeavyWrapper(),
  'exec': HeavyWrapper(valueOptions: <String>{'-a'}),
  'command': HeavyWrapper(asks: <String>{'-v', '-V'}),
  'eval': HeavyWrapper(line: true),
  'xargs': HeavyWrapper(
    valueOptions: <String>{'-I', '-n', '-P', '-L', '-s', '-a', '-d', '-E'},
    input: true,
  ),
  'find': HeavyWrapper(after: <String>{'-exec', '-execdir', '-ok', '-okdir'}),
  'nice': HeavyWrapper(valueOptions: <String>{'-n'}),
  'ionice': HeavyWrapper(valueOptions: <String>{'-c', '-n'}),
  'stdbuf': HeavyWrapper(valueOptions: <String>{'-i', '-o', '-e'}),
  'setsid': HeavyWrapper(),
  'winpty': HeavyWrapper(),
  'unbuffer': HeavyWrapper(),
  'caffeinate': HeavyWrapper(),
  'sudo': HeavyWrapper(valueOptions: <String>{'-u', '-g'}),
  'watch': HeavyWrapper(valueOptions: <String>{'-n'}, line: true),
  'taskset': HeavyWrapper(skip: 1),
  'flock': HeavyWrapper(valueOptions: <String>{'-w', '-E'}, skip: 1),
  'strace': HeavyWrapper(valueOptions: <String>{'-o', '-e', '-p', '-s'}),
  // `melos exec -- "flutter test"`, one run per package.
  'melos': HeavyWrapper(after: <String>{'--'}, line: true),
  // Makes the native libraries match and runs the rest; no scheduler in it.
  // `[--name=value ...] -- <command>`: nothing but options in front of it.
  'ensure_native_libs.dart': HeavyWrapper(),
};

/// A program that is given commands as text.
class HeavyShell {
  const HeavyShell(
    this.text, {
    this.valueOptions = const <String>{},
    this.clusters = false,
    this.abbreviated = false,
    this.reads = false,
  });

  /// The options the text follows.
  final Set<String> text;

  /// Its options that take the next word as their value.
  final Set<String> valueOptions;

  /// Several one-letter options may be one word, `-xec`, the last one with a
  /// value of its own, `-eo pipefail`; `+` instead of `-` takes one back.
  final bool clusters;

  /// Any beginning of an option's name is the option: `-Com`. What the text
  /// then is written in is PowerShell.
  final bool abbreviated;

  /// Without a script it runs what it reads: a heredoc, `<<<`, a pipe.
  final bool reads;

  Map<String, Object?> toJson() => <String, Object?>{
    'text': text.toList(),
    'valueOptions': valueOptions.toList()..sort(),
    'clusters': clusters,
    'abbreviated': abbreviated,
    'reads': reads,
  };
}

const HeavyShell _posixShell = HeavyShell(
  <String>{'-c'},
  valueOptions: <String>{'-o'},
  clusters: true,
  reads: true,
);
const HeavyShell _powershell = HeavyShell(<String>{
  '-command',
}, abbreviated: true);

const Map<String, HeavyShell> kHeavyShells = <String, HeavyShell>{
  'bash': _posixShell,
  'sh': _posixShell,
  'zsh': _posixShell,
  'dash': _posixShell,
  'powershell': _powershell,
  'pwsh': _powershell,
  // Git Bash turns `/c` into a path: `//c` is what reaches cmd.exe as `/c`.
  'cmd': HeavyShell(<String>{'/c', '//c', '/k', '//k'}),
  // `env -S "A=1 dart test"`: a command line in one word.
  'env': HeavyShell(
    <String>{'-S', '--split-string'},
    valueOptions: <String>{'-u', '-C', '--unset', '--chdir'},
  ),
};

/// What [kHeavyTestForms] and the rest are in heavy_commands.json.
Map<String, Object?> heavyDartTestsJson() => <String, Object?>{
  'forms': <Object?>[for (final HeavyTestForm f in kHeavyTestForms) f.toJson()],
  'fileSuffix': kHeavyTestFileSuffix,
  'valueOptions': kHeavyDartValueOptions.toList()..sort(),
  'wrappers': <String, Object?>{
    for (final MapEntry<String, HeavyWrapper> e in kHeavyWrappers.entries)
      e.key: e.value.toJson(),
  },
  'shells': <String, Object?>{
    for (final MapEntry<String, HeavyShell> e in kHeavyShells.entries)
      e.key: e.value.toJson(),
  },
};

/// The Dart tests a command line starts by one of these ways.
class HeavyDartTest {
  const HeavyDartTest({required this.kind, required this.command});

  final HeavyKind kind;

  /// The `dart test` it is the same as; null: it runs as typed, without the
  /// repository knowing how many tests ran.
  final List<String>? command;
}

String _file(String path) => path.replaceAll(r'\', '/').split('/').last;

String _tool(String exe) =>
    _file(exe).toLowerCase().replaceFirst(RegExp(r'\.(exe|bat|cmd)$'), '');

/// Whether `dart [run] <path>` runs a test.
bool heavyIsTestFile(String path) {
  final String name = _file(path.split('?').first);
  return name.endsWith(kHeavyTestFileSuffix) &&
      !kHeavyDartClients.contains(name);
}

/// [argv] as Dart tests started one of the ways above; null when it is not
/// (`flutter test` / `dart test` themselves included). [forms] is for tests.
HeavyDartTest? heavyDartTestOf(
  List<String> argv, {
  List<HeavyTestForm> forms = kHeavyTestForms,
}) {
  if (argv.isEmpty) return null;
  final String exe = _tool(argv.first);
  if (exe == 'fvm') {
    final HeavyDartTest? inner = heavyDartTestOf(argv.sublist(1), forms: forms);
    final List<String>? command = inner?.command;
    return inner == null || command == null
        ? inner
        : HeavyDartTest(
            kind: inner.kind,
            command: <String>[argv.first, ...command],
          );
  }
  if (exe != 'dart' && exe != 'flutter') return null;
  if (argv.any((String a) => a == '--help' || a == '-h')) return null;
  final List<int> words = <int>[];
  bool plain = true;
  // The words that are no options, up to the one that is the command's own.
  int most = 1;
  for (int i = 1; i < argv.length && words.length < most; i++) {
    final String a = argv[i];
    if (!a.startsWith('-')) {
      words.add(i);
      if (forms.any(
        (HeavyTestForm f) =>
            f.exe == exe &&
            f.words.length > words.length &&
            _starts(f.words, <String>[for (final int w in words) argv[w]]),
      )) {
        most++;
      } else if (exe == 'dart' && words.length == 1 && a == 'run') {
        most++;
      }
      continue;
    }
    if (!_saysNothing.contains(a)) plain = false;
    if (kHeavyDartValueOptions.contains(a)) i++;
  }
  if (words.isEmpty) return null;
  final List<String> said = <String>[for (final int w in words) argv[w]];
  for (final HeavyTestForm f in forms) {
    if (f.exe != exe || f.words.length != said.length) continue;
    if (!_starts(f.words, said)) continue;
    return HeavyDartTest(
      kind: f.kind,
      command: f.isDartTest && plain
          ? <String>[
              _dartBeside(argv.first),
              'test',
              ...argv.skip(words.last + 1),
            ]
          : null,
    );
  }
  final String file = said.last;
  if (exe != 'dart' || !heavyIsTestFile(file)) return null;
  if (said.length > 1 && said.first != 'run') return null;
  return const HeavyDartTest(kind: HeavyKind.test, command: null);
}

bool _starts(List<String> words, List<String> said) {
  for (int i = 0; i < said.length; i++) {
    if (words[i] != said[i]) return false;
  }
  return true;
}

/// The dart of the SDK [launcher] (a `flutter` or `dart`) is of, spelled the
/// same way.
String _dartBeside(String launcher) {
  final int slash = launcher.replaceAll(r'\', '/').lastIndexOf('/') + 1;
  final String name = launcher.substring(slash);
  return name.toLowerCase().startsWith('flutter')
      ? '${launcher.substring(0, slash)}dart${name.substring(7)}'
      : launcher;
}

/// [argv], or the `dart test` it is another spelling of.
List<String> heavyCanonicalCommand(List<String> argv) =>
    heavyDartTestOf(argv)?.command ?? argv;

/// What [argv] books: classifyHeavyCommand, with every way above known.
HeavyNeed heavyNeedOf(List<String> argv) {
  final HeavyDartTest? test = heavyDartTestOf(argv);
  return test == null
      ? classifyHeavyCommand(_verbFirst(argv))
      : heavyNeedFor(test.kind);
}

/// [argv] without the options in front of the verb of `dart` / `flutter` that
/// have a value: `flutter -d linux test` is a `test`, not a `linux`.
List<String> _verbFirst(List<String> argv) {
  if (argv.isEmpty) return argv;
  final int at = _tool(argv.first) == 'fvm' ? 1 : 0;
  if (at >= argv.length) return argv;
  if (!const <String>{'dart', 'flutter'}.contains(_tool(argv[at]))) return argv;
  int i = at + 1;
  final List<String> kept = <String>[];
  while (i < argv.length && argv[i].startsWith('-')) {
    if (kHeavyDartValueOptions.contains(argv[i])) {
      i += 2;
    } else {
      kept.add(argv[i++]);
    }
  }
  return <String>[...argv.take(at + 1), ...kept, ...argv.skip(i)];
}

/// Whether [argv] runs the build hooks of what its package depends on first:
/// every test run but a file handed to the VM itself (`dart x_test.dart`).
bool heavyRunsBuildHooks(List<String> argv) {
  final HeavyDartTest? test = heavyDartTestOf(argv);
  return test == null || test.command != null || argv.contains('run');
}
