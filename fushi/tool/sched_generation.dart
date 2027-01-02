// Gives the scheduler its number:
//
//   dart fushi/tool/sched_generation.dart [--settle] [<tool directory>]
//
// 0: sched/sched_generation.json records the scheduler that is there. 1: it
// does not. --settle then gives it the next number: in the record, in
// kSchedGeneration, and wherever the code says kSchedSinceThis.
//
// Only .github/workflows/sched-generation-settle.yml settles, on the tip of
// develop, after each merge that touched the tools. A branch never writes a
// number. 2027-01-01: each did, 28 numbers went in a day and a half, and two
// pull requests at a time took the same one, so the one that came second was
// numbered, tested and reviewed again (#6157, #6180; BUG-7093).
import 'dart:convert';
import 'dart:io';

import 'sched/sched_source.dart';

/// Where [kSchedGenerationLine] stands.
const String _generationFile = 'sched/sched_protocol.dart';

const String _sinceThis = 'kSchedSinceThis';
const String _noNumberYet = 'kSchedNoNumberYet';
const String _sinceThisFile = 'sched_since_this.dart';

void main(List<String> args) {
  final bool settle = args.contains('--settle');
  final List<String> dirs = <String>[
    for (final String a in args)
      if (!a.startsWith('--')) a,
  ];
  final String tool = dirs.isEmpty
      ? File.fromUri(Platform.script).parent.path
      : dirs.single;
  final File protocol = File('$tool/$_generationFile');
  final int inCode = int.parse(
    kSchedGenerationLine.firstMatch(protocol.readAsStringSync())![1]!,
  );
  final File record = File('$tool/$kSchedGenerationFile');
  final Map<String, Object?> was =
      jsonDecode(record.readAsStringSync()) as Map<String, Object?>;
  final int recorded = was['generation']! as int;
  if (was['behaviourHash'] == schedBehaviourHash(tool) && recorded == inCode) {
    stdout.writeln('scheduler generation $recorded: nothing to settle');
    return;
  }
  if (!settle) {
    stdout.writeln(
      'scheduler generation: not the recorded one ($recorded). It gets its '
      'number on develop after the merge; there is nothing to do here.',
    );
    exitCode = 1;
    return;
  }
  // Also above a number that somebody wrote by hand.
  final int next = (recorded > inCode ? recorded : inCode) + 1;
  for (final String path in schedSourceFiles(tool)) {
    if (path.endsWith('/$_sinceThisFile')) continue;
    final File f = File(path);
    final String text = f.readAsStringSync();
    final String now = _settled(text, next);
    if (now != text) f.writeAsStringSync(now);
  }
  protocol.writeAsStringSync(
    protocol.readAsStringSync().replaceFirst(
      kSchedGenerationLine,
      'const int kSchedGeneration = $next;',
    ),
  );
  record.writeAsStringSync(
    '{\n  "generation": $next,\n'
    '  "behaviourHash": "${schedBehaviourHash(tool)}"\n}\n',
  );
  stdout.writeln('scheduler generation $next (was $recorded)');
}

/// [text] with [next] for every [_sinceThis] in its code, and without the
/// import that was there for it alone ([_noNumberYet] needs it as well).
String _settled(String text, int next) {
  final RegExp name = RegExp('\\b$_sinceThis\\b');
  if (!name.hasMatch(text)) return text;
  final bool needed = text
      .split('\n')
      .any(
        (String l) =>
            !l.trimLeft().startsWith('//') && l.contains(_noNumberYet),
      );
  return <String>[
    for (final String l in text.split('\n'))
      if (l.trimLeft().startsWith('//'))
        l
      else if (needed ||
          !(l.startsWith('import ') && l.contains(_sinceThisFile)))
        l.replaceAll(name, '$next'),
  ].join('\n');
}
