// The label heavy.dart shows for an analyze run in its queue, history and
// status lines (BUG-6156). A pure function of the argv: kept apart from
// heavy_analyze_split.dart, which walks the package's directories, so what
// tests the label (heavy_entry_test.dart) does not import a directory walk.

import 'dist_plan.dart' show kDistAnalyzeOptions;
import 'heavy_commands.dart'
    show
        HeavyCommand,
        heavyScriptOperand,
        kHeavyCommands,
        kHeavyWorkspaceCommands;

/// Only catalogued words belong in a shared workspace history. In
/// particular, even the first option can be TOKEN=... or -p:Password=....
String heavyWorkspaceLabel(List<String> command) {
  final String tool = command.first
      .replaceAll(r'\', '/')
      .split('/')
      .last
      .toLowerCase()
      .replaceFirst(RegExp(r'\.(exe|com|bat|cmd|ps1)$'), '');
  final List<String>? tasks = kHeavyWorkspaceCommands[tool];
  final String? verb = command.elementAtOrNull(1);
  if (tasks != null) {
    final int start = verb == 'run' || verb == 'run-script' ? 2 : 1;
    for (final String task in tasks) {
      final List<String> words = task.split(' ');
      if (words.indexed.every(
        ((int, String) entry) =>
            command.elementAtOrNull(start + entry.$1) == entry.$2,
      )) {
        return <String>[tool, if (start == 2) 'run', task].join(' ');
      }
    }
    return tool;
  }
  for (final HeavyCommand entry in kHeavyCommands) {
    if (!entry.exe.contains(tool)) continue;
    if (entry.verbs.contains(verb)) return '$tool $verb';
  }
  return kHeavyCommands.any((HeavyCommand entry) => entry.exe.contains(tool))
      ? tool
      : 'workspace';
}

/// Any other run: its first three words, a script by its own name rather than
/// by the shell and the options that start it.
String heavyRunLabel(List<String> command) {
  final ({String path, int args})? script = heavyScriptOperand(command);
  return <String>[
    if (script == null || script.args == 1)
      ...command
    else ...<String>[
      script.path.split('/').last,
      ...command.sublist(script.args),
    ],
  ].take(3).join(' ');
}

/// A compact queue/history label. A prefix of three words alone made an
/// analyze of 29 paths look like one file. Count only arguments we know
/// are paths: an unfamiliar option may consume the next argument.
String heavyAnalyzeLabel(List<String> command, {String? part}) {
  final String suffix = part == null || part.isEmpty ? '' : ' [$part]';
  if (command.length <= 3) return '${command.join(' ')}$suffix';
  final Iterable<String> args = command.skip(2);
  if (command[1] != 'analyze' ||
      args.any(
        (String a) =>
            a.startsWith('-') &&
            a != '--no-pub' &&
            !kDistAnalyzeOptions.contains(a),
      )) {
    return '${command.take(3).join(' ')} … [${command.length - 3} more args]$suffix';
  }
  final List<String> paths = args
      .where((String a) => !a.startsWith('-'))
      .toList();
  if (paths.length <= 1) return '${command.join(' ')}$suffix';
  final String head = command
      .take(command.indexOf(paths.first, 2) + 1)
      .join(' ');
  return '$head … [${paths.length} paths]$suffix';
}
