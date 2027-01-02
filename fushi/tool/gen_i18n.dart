// Generates fushi/lib/i18n/strings.g.dart from the i18n source tree
// fushi/i18n_src/<domain>/<locale>.json (tool/i18n_source.dart): assembles
// one monolithic table per locale into fushi/.dart_tool/fushi_i18n/ (untracked,
// slang.yaml `input_directory`) and runs slang on those.
//
//   dart fushi/tool/gen_i18n.dart [--force|--input-hash] [--entry=<file under fushi/>]
//                                                             (from any directory)
//
// --entry keeps only the keys that code reachable from that root library names
// (fushi/tool/import_graph.dart). The iOS build uses --entry=lib/main_ios.dart so
// the texts of features left out of its binary are not in it either
// (docs/agent/ios-store-split.md). The result only compiles for that root library
// -- a missed key is a compile error, never a missing text -- and the next run
// without --entry regenerates the full file (the kept keys are part of the stamp).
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
// Slang supplies every signature and translation; literal getters are then
// shared. The output is not formatted: nobody reads or commits it, and
// formatting 18 MB took a good part of every run. A stamp in fushi/.dart_tool
// keyed by every input (slang.yaml, the source json files and their domain
// paths, the lockfile that pins slang, the Dart SDK that runs it, this script
// and i18n_source.dart) plus the output's own hash makes a repeat run a no-op;
// any change to inputs, a missing output or a hand-edited output regenerates it.
//
// What a run generates is also kept once per machine under the same key
// ([I18nOutputCache]): another worktree with the same sources copies it.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'baked_secrets.dart';
import 'i18n_source.dart';
import 'import_graph.dart';
import 'test_flow/said_lock.dart';
import 'test_flow/step_processes.dart';

const String _stampName = 'fushi_gen_i18n.stamp';
const String _output = 'lib/i18n/strings.g.dart';

Future<void> main(List<String> args) async {
  // The cache and stamp use the exact same input closure. A key lookup
  // must not materialize any generated files or secret stubs.
  final Directory app = fushiAppDir();
  String? entry;
  final List<String> rest = <String>[];
  for (final String arg in args) {
    if (arg.startsWith('--entry=')) {
      entry = arg.substring('--entry='.length);
    } else {
      rest.add(arg);
    }
  }
  if (entry != null && !File('${app.path}/$entry').existsSync()) {
    stderr.writeln('gen_i18n: --entry $entry does not exist under fushi/');
    exit(64);
  }
  final Set<String>? keep = entry == null
      ? null
      : reachableI18nKeys(app, entry);
  if (rest.length == 1 && rest.single == '--input-hash') {
    stdout.writeln(inputsHash(app, keep: keep));
    return;
  }
  final bool force = rest.contains('--force');
  final List<String> unknown = rest
      .where((String a) => a != '--force')
      .toList();
  if (unknown.isNotEmpty) {
    stderr.writeln(
      'usage: dart fushi/tool/gen_i18n.dart [--force|--input-hash] '
      '[--entry=<file under fushi/>]',
    );
    exit(64);
  }

  final File output = File('${app.path}/$_output');
  final File stamp = File('${app.path}/.dart_tool/$_stampName');
  final String inputs = inputsHash(app, keep: keep);

  // Two heavy commands / git hooks in one worktree may race here: hold an
  // exclusive OS lock (released by the OS if this process dies) across the
  // stamp check and the regeneration, so the second waits and then sees an
  // up-to-date stamp instead of rewriting the same 37 MB file concurrently.
  final File lockFile = File('${app.path}/.dart_tool/fushi_gen_i18n.lock');
  lockFile.parent.createSync(recursive: true);
  final RandomAccessFile lock = lockFile.openSync(mode: FileMode.append);
  lockSaying(
    lock,
    path: lockFile.path,
    what: 'the i18n sources of this checkout being generated',
  );
  try {
    for (final File f in ensureBakedSecretFiles(app)) {
      stdout.writeln(
        'gen_i18n: wrote ${f.path} from its template (empty defaults)',
      );
    }
    await _generateIfStale(
      app,
      output,
      stamp,
      inputs,
      force: force,
      keep: keep,
    );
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
  Set<String>? keep,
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

  void writeStamp() {
    stamp.parent.createSync(recursive: true);
    stamp.writeAsStringSync(
      jsonEncode(<String, String>{
        'inputs': inputs,
        'output': _fileHash(output),
      }),
    );
  }

  final I18nOutputCache cache = I18nOutputCache(
    Directory(defaultI18nOutputCache(Platform.environment)),
  );
  if (!force && cache.restore(inputs, output)) {
    writeStamp();
    stdout.writeln('gen_i18n: $_output copied from ${cache.dir.path}');
    return;
  }

  final Stopwatch watch = Stopwatch()..start();
  // slang reads the assembled monolithic tables (slang.yaml input_directory).
  try {
    I18nSource(app.path).assemble(keep: keep);
    if (keep != null) stdout.writeln('gen_i18n: keeping ${keep.length} keys');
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
  output.writeAsStringSync(
    compactLocaleLiterals(output.readAsStringSync(), minSharedRatio: 0.9),
  );
  writeStamp();
  cache.store(inputs, output);
  stdout.writeln('gen_i18n: generated $_output in ${watch.elapsed.inSeconds}s');
}

/// Where this machine keeps generated outputs, next to the SDK entries.
String defaultI18nOutputCache(Map<String, String> e) {
  if ((e['FUSHI_I18N_OUTPUT_CACHE'] ?? '').isNotEmpty) {
    return File(e['FUSHI_I18N_OUTPUT_CACHE']!).absolute.path;
  }
  if (Platform.isWindows && (e['LOCALAPPDATA'] ?? '').isNotEmpty) {
    return '${e['LOCALAPPDATA']}\\fushi\\i18n-output';
  }
  return '${e['HOME'] ?? Directory.systemTemp.path}/.cache/fushi/i18n-output';
}

/// Generated outputs by the hash of their inputs, shared by the worktrees of
/// one machine. A file's name also carries the hash of its bytes, so one cut
/// short or edited is never used. Only a cache: whatever goes wrong with it
/// means generating, never a failed run.
class I18nOutputCache {
  I18nOutputCache(this.dir, {this.keep = 8});

  final Directory dir;

  /// How many outputs stay, the last used first (about 18 MB each).
  final int keep;

  /// Writes the output of [inputs] to [output]; false when there is none.
  bool restore(String inputs, File output) {
    try {
      for (final File f in _entries()) {
        final List<String> name = _nameOf(f).split('.');
        if (name.first != inputs) continue;
        if (_fileHash(f) != name[1]) {
          f.deleteSync();
          continue;
        }
        output.parent.createSync(recursive: true);
        final File part = f.copySync('${output.path}.$pid.part');
        part.renameSync(output.path);
        f.setLastModifiedSync(DateTime.now());
        return true;
      }
    } on FileSystemException catch (e) {
      stderr.writeln('gen_i18n: cache not read ($e)');
    }
    return false;
  }

  /// Keeps [output] as what [inputs] generates.
  void store(String inputs, File output) {
    try {
      dir.createSync(recursive: true);
      final File part = output.copySync('${dir.path}/$pid.part');
      part.renameSync('${dir.path}/$inputs.${_fileHash(part)}.dart');
      final List<File> byAge = _entries()
        ..sort(
          (File a, File b) =>
              b.lastModifiedSync().compareTo(a.lastModifiedSync()),
        );
      for (final File old in byAge.skip(keep)) {
        old.deleteSync();
      }
    } on FileSystemException catch (e) {
      stderr.writeln('gen_i18n: cache not written ($e)');
    }
  }

  static final RegExp _entryName = RegExp(
    r'^[0-9a-f]{64}\.[0-9a-f]{64}\.dart$',
  );

  static String _nameOf(File f) => f.uri.pathSegments.last;

  List<File> _entries() => !dir.existsSync()
      ? <File>[]
      : dir
            .listSync()
            .whereType<File>()
            .where((File f) => _entryName.hasMatch(_nameOf(f)))
            .toList();
}

// Match escapes first so '\${x}' stays text and '\\${x}' still
// interpolates. Slang emits simple placeholders as ${name}.
final RegExp _token = RegExp(r'\\.|(\$\{(\w+)\})');

/// Only share a method when its signature and the sequence of parameter
/// evaluations agree across locales. Preserve Dart interpolation itself,
/// including repeated arguments and their toString call order.
(String, int)? _shareTemplate(
  String signature,
  List<String> texts,
  List<StringBuffer> tables,
  int start,
) {
  final Set<String> declared = RegExp(
    r'required Object (\w+)',
  ).allMatches(signature).map((RegExpMatch m) => m[1]!).toSet();
  final List<List<String>> rows = <List<String>>[];
  final List<String> parameters = <String>[];
  for (final String text in texts) {
    final List<String> row = <String>[];
    int offset = 0;
    for (final RegExpMatch m in _token.allMatches(text)) {
      final String? token = m[1];
      if (token == null) continue;
      if (rows.isEmpty) {
        if (!declared.contains(m[2])) return null;
        parameters.add(token);
      } else if (row.length >= parameters.length ||
          parameters[row.length] != token) {
        return null;
      }
      row.add(text.substring(offset, m.start));
      offset = m.end;
    }
    if (row.length != parameters.length) return null;
    row.add(text.substring(offset));
    rows.add(row);
  }
  if (parameters.isEmpty) return null;
  // No table writes until every locale matched.
  final StringBuffer expression = StringBuffer("'");
  int slot = start;
  for (int i = 0; i <= parameters.length; i++) {
    if (rows.any((List<String> row) => row[i].isNotEmpty)) {
      for (int j = 0; j < rows.length; j++) {
        tables[j].writeln("'${rows[j][i]}',");
      }
      expression.write('\${_literalTable[${slot++}]}');
    }
    if (i < parameters.length) expression.write(parameters[i]);
  }
  expression.write("'");
  return (expression.toString(), slot);
}

/// Share Slang's flat translations via one constant table per locale and
/// inherited getters or methods. Unsupported forms (links, fallbacks,
/// complex expressions, differing signatures) keep their implementations.
/// Use the generated Dart tokens verbatim. No runtime template parsing.
///
/// [minSharedRatio] is the floor of shared keys over the base class's String
/// members. A Slang output format drift makes the regexes silently match
/// fewer members while generation still succeeds, and the compile memory is
/// back at the 14 GB level; below the floor that throws instead. Measured:
/// 16,365 of 16,438 (99.5%).
String compactLocaleLiterals(String source, {double minSharedRatio = 0}) {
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
    r"^[ \t]+(?:@override )?String (get \w+) => '((?:[^'\\$\r\n]|\\[^\r\n])*)';$"
    r"|^[ \t]+(?:@override )?String (\w+\(\{required Object \w+(?:, required Object \w+)*\}\)) => '((?:[^'\\$\r\n]|\\[^\r\n]|\$\{\w+\})*)';$",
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
      final String signature = m[1] ?? m[3]!;
      if (row.containsKey(signature)) {
        throw StateError('Duplicate translation $signature');
      }
      row[signature] = m[2] ?? m[4]!;
    }
    translations.add(row);
    bodies.add(body);
  }

  final List<StringBuffer> tables = <StringBuffer>[
    for (final _ in translations) StringBuffer(),
  ];
  final Map<String, String> shared = <String, String>{};
  int next = 0;
  for (final String signature in translations.first.keys) {
    final List<String> texts = <String>[
      for (final Map<String, String> row in translations)
        if (row[signature] case final String text) text,
    ];
    if (texts.length != translations.length) continue;
    if (signature.startsWith('get ')) {
      for (int i = 0; i < tables.length; i++) {
        tables[i].writeln("'${texts[i]}',");
      }
      shared[signature] = '_literalTable[${next++}]';
    } else {
      final (String, int)? result = _shareTemplate(
        signature,
        texts,
        tables,
        next,
      );
      if (result == null) continue;
      shared[signature] = result.$1;
      next = result.$2;
    }
  }
  final int total = RegExp(
    r'^[ \t]+String (?:get )?\w+',
    multiLine: true,
  ).allMatches(bodies.first).length;
  if (shared.length < total * minSharedRatio) {
    throw StateError(
      'Only ${shared.length} of $total Slang translations were shared '
      '(floor ${(minSharedRatio * 100).round()}%). The Slang output format '
      'probably changed; update compactLocaleLiterals.',
    );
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
    out.write(tables[i]);
    out.writeln('];');
    out.write(
      body.replaceAllMapped(literal, (Match match) {
        final String signature = match[1] ?? match[3]!;
        final String? expression = shared[signature];
        if (expression == null) return match[0]!;
        return i == 0 ? 'String $signature => $expression;' : '';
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

/// The UI string keys code reachable from [entry] (relative to [app]) names.
///
/// Every access is a member access on the generated strings object (`t.<key>`,
/// `Translations.of(context).<key>`; there is no lookup by name, slang.yaml
/// `flat_map: false`), so a key counts when `.<key>` occurs outside a comment
/// line. That over-counts keys that are also ordinary member names, never
/// under-counts.
Set<String> reachableI18nKeys(Directory app, String entry) {
  final Set<String> members = <String>{};
  final RegExp member = RegExp(r'\.\s*([a-zA-Z]\w*)');
  final RegExp commentLine = RegExp(r'^\s*//.*$', multiLine: true);
  final String repo = app.parent.path;
  for (final String file in reachableDartFiles(
    'fushi/$entry',
    repo: repo,
  ).keys) {
    if (file == 'fushi/$_output') continue;
    final String source = File(
      '$repo/$file',
    ).readAsStringSync().replaceAll(commentLine, '');
    for (final RegExpMatch match in member.allMatches(source)) {
      members.add(match[1]!);
    }
  }
  return I18nSource(
    app.path,
  ).readLocale(kI18nBaseLocale).keys.toSet().intersection(members);
}

/// Hash over everything that decides the generated bytes. [keep]: the subset of
/// keys an --entry run generates.
String inputsHash(Directory app, {Set<String>? keep}) {
  final List<String> sources;
  try {
    sources = I18nSource(app.path).sourceFiles();
  } on I18nSourceError catch (e) {
    stderr.writeln('gen_i18n: $e');
    exit(1);
  }
  final List<String> files = <String>[
    ...kI18nGeneratorInputs,
    if (keep != null) 'tool/import_graph.dart',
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
  if (keep != null) {
    input.add(utf8.encode('keep ${(keep.toList()..sort()).join(' ')}\n'));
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
