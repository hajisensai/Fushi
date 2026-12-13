// Generates fushi/lib/i18n/strings.g.dart from the i18n source tree
// fushi/i18n_src/<domain>/<locale>.json (tool/i18n_source.dart): assembles
// one monolithic table per locale into fushi/.dart_tool/fushi_i18n/ (untracked,
// slang.yaml `input_directory`) and runs slang on those.
//
//   dart fushi/tool/gen_i18n.dart [--force]      (from any directory)
//
// strings.g.dart is NOT tracked in git (37 MB, rewritten by every key change);
// every place that analyzes, tests or builds the app runs this first, after
// pub get: tool/bootstrap.ps1, tool/bootstrap.sh, the melos bootstrap post
// hook, fushi/tool/dist_test/worker_prepare.sh, the .github/actions/gen-i18n
// composite action in each CI job that compiles the app, fushi/tool/heavy.dart
// before a local analyze / test / build in fushi/, and the post-checkout /
// post-merge git hooks tool/git_hooks/install.sh installs (guard:
// fushi/test/build/strings_g_dart_untracked_guard_test.dart).
//
// Because it runs everywhere the app compiles, it also materializes the other
// untracked sources the app imports: the baked-in secret files
// (`*_secret.dart` from their tracked `*_secret.example.dart`,
// fushi/tool/baked_secrets.dart). That step is cheap and always runs, before
// the stamp check.
//
// Slang supplies every signature and translation. Share literal getters before
// formatting. A stamp in fushi/.dart_tool keyed by every
// input (slang.yaml, the source json files and their domain paths, the
// lockfile that pins slang, the Dart SDK that formats, this script and
// i18n_source.dart) plus the output's own hash makes a repeat run a no-op; any
// change to inputs, a missing output or a hand-edited output regenerates it.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'baked_secrets.dart';
import 'i18n_source.dart';
import 'test_flow/step_processes.dart';

const String _stampName = 'fushi_gen_i18n.stamp';
const String _output = 'lib/i18n/strings.g.dart';

Future<void> main(List<String> args) async {
  final bool force = args.contains('--force');
  final List<String> unknown = args
      .where((String a) => a != '--force')
      .toList();
  if (unknown.isNotEmpty) {
    stderr.writeln('usage: dart fushi/tool/gen_i18n.dart [--force]');
    exit(64);
  }

  final Directory app = fushiAppDir();
  final File output = File('${app.path}/$_output');
  final File stamp = File('${app.path}/.dart_tool/$_stampName');
  final String inputs = inputsHash(app);

  // Two heavy commands / git hooks in one worktree may race here: hold an
  // exclusive OS lock (released by the OS if this process dies) across the
  // stamp check and the regeneration, so the second waits and then sees an
  // up-to-date stamp instead of rewriting the same 37 MB file concurrently.
  final File lockFile = File('${app.path}/.dart_tool/fushi_gen_i18n.lock');
  lockFile.parent.createSync(recursive: true);
  final RandomAccessFile lock = lockFile.openSync(mode: FileMode.append);
  lock.lockSync(FileLock.blockingExclusive);
  try {
    for (final File f in ensureBakedSecretFiles(app)) {
      stdout.writeln(
        'gen_i18n: wrote ${f.path} from its template (empty defaults)',
      );
    }
    await _generateIfStale(app, output, stamp, inputs, force: force);
  } finally {
    lock.unlockSync();
    lock.closeSync();
  }
}

Future<void> _generateIfStale(
  Directory app,
  File output,
  File stamp,
  String inputs, {
  required bool force,
}) async {
  if (!force && output.existsSync() && stamp.existsSync()) {
    final Object? saved = _tryDecode(stamp.readAsStringSync());
    if (saved is Map &&
        saved['inputs'] == inputs &&
        saved['output'] == _fileHash(output)) {
      stdout.writeln('gen_i18n: $_output up to date');
      return;
    }
  }

  final Stopwatch watch = Stopwatch()..start();
  // slang reads the assembled monolithic tables (slang.yaml input_directory).
  try {
    I18nSource(app.path).assemble();
  } on I18nSourceError catch (e) {
    stderr.writeln('gen_i18n: $e');
    exit(1);
  }
  // The Dart executable running this script: the same SDK pub get used.
  final String dart = Platform.resolvedExecutable;
  await _run(dart, <String>['run', 'slang'], app);
  if (!output.existsSync()) {
    stderr.writeln('gen_i18n: slang reported success but wrote no $_output');
    exit(1);
  }
  output.writeAsStringSync(compactLocaleLiterals(output.readAsStringSync()));
  await _run(dart, <String>['format', _output], app);
  stamp.parent.createSync(recursive: true);
  stamp.writeAsStringSync(
    jsonEncode(<String, String>{'inputs': inputs, 'output': _fileHash(output)}),
  );
  stdout.writeln('gen_i18n: generated $_output in ${watch.elapsed.inSeconds}s');
}

/// Share the getters for Slang's flat, constant translations.
///
/// One declaration per key *per locale* puts hundreds of thousands of
/// methods into both the analyzer and the compiler. Keep Slang's original
/// Dart tokens (including escaping) in a const list per locale. The base
/// getters select the list by virtual dispatch. No map or runtime parsing.
///
/// Only a single quoted literal without interpolation in every locale
/// qualifies. Links, resolvers, parameters, fallbacks and inconsistent
/// shapes keep all of that key's original implementations.
String compactLocaleLiterals(String source) {
  final RegExp roots = RegExp(
    r'^class (_Strings\w+) (?:implements BaseTranslations<[^>\r\n]+>|extends (_Strings\w+)) \{$',
    multiLine: true,
  );
  final List<RegExpMatch> classes = roots.allMatches(source).toList();
  final RegExpMatch? count = RegExp(
    r'^/// Locales: (\d+)$',
    multiLine: true,
  ).firstMatch(source);
  if (count == null ||
      classes.length != int.parse(count[1]!) ||
      classes.isEmpty ||
      classes.first[2] != null ||
      classes.skip(1).any((RegExpMatch c) => c[2] != classes.first[1])) {
    throw StateError(
      'Unexpected Slang locale hierarchy. Check the generator before compiling.',
    );
  }
  final RegExp literal = RegExp(
    r"^[ \t]+(?:@override )?String get (\w+) => ('(?:[^'\\$\r\n]|\\[^\r\n])*');$",
    multiLine: true,
  );
  final List<Map<String, String>> translations = <Map<String, String>>[];
  final List<String> bodies = <String>[];
  for (final RegExpMatch root in classes) {
    final int end = source.indexOf('\n}', root.end);
    if (end == -1) throw StateError('Unterminated locale ${root[1]}');
    final String body = source.substring(root.end, end);
    final Map<String, String> row = <String, String>{};
    for (final RegExpMatch m in literal.allMatches(body)) {
      if (row.containsKey(m[1])) throw StateError('Duplicate getter ${m[1]}');
      row[m[1]!] = m[2]!;
    }
    translations.add(row);
    bodies.add(body);
  }

  final Map<String, int> index = <String, int>{};
  for (final String key in translations.first.keys) {
    if (translations.every((Map<String, String> row) => row.containsKey(key))) {
      index[key] = index.length;
    }
  }
  final StringBuffer out = StringBuffer();
  int start = 0;
  for (int i = 0; i < bodies.length; i++) {
    out.write(source.substring(start, classes[i].end));
    final String body = bodies[i];
    start = classes[i].end + body.length;
    out.writeln();
    if (i != 0) out.write('@override ');
    out.writeln('List<String> get _literalTable => const <String>[');
    for (final String key in index.keys) {
      out.writeln('${translations[i][key]!},');
    }
    out.writeln('];');
    out.write(
      body.replaceAllMapped(literal, (Match match) {
        final String key = match[1]!;
        final int? slot = index[key];
        if (slot == null) return match[0]!;
        return i == 0 ? 'String get $key => _literalTable[$slot];' : '';
      }),
    );
  }
  out.write(source.substring(start));
  return out.toString();
}

/// fushi/ (the app package), from this script's location.
Directory fushiAppDir() {
  final File script = File.fromUri(Platform.script);
  return script.parent.parent.absolute;
}

/// Hash over everything that decides the generated bytes.
String inputsHash(Directory app) {
  final List<String> sources;
  try {
    sources = I18nSource(app.path).sourceFiles();
  } on I18nSourceError catch (e) {
    stderr.writeln('gen_i18n: $e');
    exit(1);
  }
  final List<String> files = <String>[
    'slang.yaml',
    '../pubspec.lock',
    'tool/gen_i18n.dart',
    'tool/i18n_source.dart',
    ...sources,
  ];
  final AccumulatorSink<Digest> sink = AccumulatorSink<Digest>();
  final ByteConversionSink input = sha256.startChunkedConversion(sink);
  input.add(utf8.encode('dart ${Platform.version}\n'));
  for (final String rel in files) {
    final File f = File('${app.path}/$rel');
    if (!f.existsSync()) {
      stderr.writeln('gen_i18n: missing input ${f.path}');
      exit(1);
    }
    // The path, not just the name: a key's domain directory is part of the
    // source (en.json exists once per domain).
    input.add(utf8.encode('$rel\n'));
    input.add(f.readAsBytesSync());
  }
  input.close();
  return sink.events.single.toString();
}

String _fileHash(File f) => sha256.convert(f.readAsBytesSync()).toString();

Object? _tryDecode(String s) {
  try {
    return jsonDecode(s);
  } on FormatException {
    return null;
  }
}

Future<void> _run(String exe, List<String> args, Directory cwd) async {
  // Tied to all it starts (test_flow/step_processes.dart).
  final int code = await inStepProcesses((StepProcesses steps) async {
    final Process p = await steps.start(
      exe,
      args,
      workingDirectory: cwd.path,
      mode: ProcessStartMode.inheritStdio,
    );
    return p.exitCode;
  });
  if (code != 0) {
    stderr.writeln('gen_i18n: `dart ${args.join(' ')}` failed (exit $code)');
    exit(code);
  }
}

/// A sink that collects what a chunked hash emits (package:convert's
/// AccumulatorSink, without adding that dependency).
class AccumulatorSink<T> implements Sink<T> {
  final List<T> events = <T>[];

  @override
  void add(T event) => events.add(event);

  @override
  void close() {}
}
