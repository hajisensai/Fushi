// A slow test file split into parts (tool/test_flow/suite_parts.dart): every
// part of it is run by some file, on the machines the whole of it was for; and
// what grew too slow for one file is told.
//
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/test/**
// tests-for-changes: fushi/tool/test_flow/suite_timings.json

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart' show kSchedCloudUnfit;
import '../../tool/test_flow/dist_plan.dart';
import '../../tool/test_flow/suite_parts.dart';
import '../../tool/test_flow/suite_timings.dart';
import '../helpers/ast_receiver.dart';

/// Over [kSuiteSplitMs] with more than one test, and why it stays one file.
/// Only ever shorter.
const Map<String, String> _whole = <String, String>{
  // One test each that takes nearly all of it: one walk over the whole repo with
  // the types resolved, or over every page of the settings.
  'test/build/regex_declaration_body_guard_test.dart': 'one test of it',
  'test/settings/settings_schema_coverage_test.dart': 'one test of it',
  'test/build/windows_junction_sites_guard_test.dart': 'one test of it',
  'test/tools/scan_scope_declaration_guard_test.dart': 'one test of it',
  'test/tools/sched_urgent_estimates_test.dart':
      'the last test is over the plays of all the seeds before it',
};

/// Parts that name a host program only as data: what it says they need is not
/// started. Only ever shorter.
const Map<String, Set<String>> _namedOnly = <String, Set<String>>{
  // `exes` of a fake node, and what a unit asks for.
  'test/tools/sched_daemon_jobs_test.dart': <String>{'node'},
  'test/tools/sched_urgent_elsewhere_test.dart': <String>{'ffmpeg'},
};

CompilationUnit _unit(String source) =>
    parseString(content: source, throwIfDiagnostics: false).unit;

/// The call `main` of [source] is made of: `void main() => xTests(...);`.
MethodInvocation? _mainCall(String source) {
  for (final FunctionDeclaration f in _unit(
    source,
  ).declarations.whereType<FunctionDeclaration>()) {
    if (f.name.lexeme != 'main') continue;
    if (f.functionExpression.body case ExpressionFunctionBody(
      expression: final MethodInvocation call,
    ) when isBareCall(call)) {
      return call;
    }
  }
  return null;
}

/// The values of enum [name] declared in [source]; null when it is not.
List<String>? _valuesIn(String source, String name) {
  if (!source.contains('enum $name')) return null;
  for (final EnumDeclaration e in _unit(
    source,
  ).declarations.whereType<EnumDeclaration>()) {
    if (e.namePart.typeName.lexeme != name) continue;
    return <String>[
      for (final EnumConstantDeclaration c in e.body.constants) c.name.lexeme,
    ];
  }
  return null;
}

/// What an argument chooses: (enum or parameter, value).
(String, String) _chosen(Argument a) {
  final Expression e = a.argumentExpression;
  return switch (e) {
    PrefixedIdentifier() => (e.prefix.name, e.identifier.name),
    _ => (a is NamedArgument ? a.name.lexeme : '', e.toSource()),
  };
}

/// The tests of function [name] of [source] that every part would run: under no
/// condition on which part it is. Only where that is an enum declared there; a
/// parameter of another kind says how, not which.
List<String> _inEveryPart(String source, String name) {
  final CompilationUnit unit = _unit(source);
  for (final FunctionDeclaration f
      in unit.declarations.whereType<FunctionDeclaration>()) {
    if (f.name.lexeme != name) continue;
    final Set<String> which = <String>{
      for (final FormalParameter p
          in f.functionExpression.parameters?.parameters ??
              const <FormalParameter>[])
        if (RegExp(r'^\w+').stringMatch(p.toSource()) case final String type
            when _valuesIn(source, type) != null)
          p.name!.lexeme,
    };
    if (which.isEmpty) return const <String>[];
    final _EveryPart v = _EveryPart(which);
    f.functionExpression.body.accept(v);
    return v.found;
  }
  return const <String>[];
}

class _EveryPart extends RecursiveAstVisitor<void> {
  _EveryPart(this.which);

  /// The parameters that say which part.
  final Set<String> which;
  final List<String> found = <String>[];

  bool _decides(AstNode of) =>
      which.any((String p) => RegExp('\\b$p\\b').hasMatch(of.toSource()));

  @override
  void visitIfStatement(IfStatement node) {
    if (!_decides(node.expression)) super.visitIfStatement(node);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    if (!_decides(node.expression)) super.visitSwitchStatement(node);
  }

  // Runs where it is called.
  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {}

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    final bool body = node.argumentList.arguments.any(
      (Argument a) => a.argumentExpression is FunctionExpression,
    );
    if (name == 'test' || name == 'testWidgets' || name == 'group' && !body) {
      found.add(node.argumentList.arguments.first.toSource());
      return;
    }
    super.visitMethodInvocation(node);
  }
}

/// What is wrong with the parts of [owner]. [files]: the text of the owner and
/// of every file that imports it. [enumValues]: of an enum the owner knows.
List<String> partProblems(
  String owner,
  Map<String, String> files,
  List<String>? Function(String name) enumValues,
) {
  final List<String> out = <String>[];
  final String stem = owner.substring(0, owner.length - '_test.dart'.length);
  final Map<String, String> callOf = <String, String>{};
  // What is run, each argument apart: `XPart.a`, `mode: Mode.b`, `apple: true`.
  final List<List<(String, String)>> calls = <List<(String, String)>>[];
  final String whole = files[owner]!;
  final Set<String> declared = <String>{
    for (final FunctionDeclaration f in _unit(
      whole,
    ).declarations.whereType<FunctionDeclaration>())
      f.name.lexeme,
  };
  for (final MapEntry<String, String> f in files.entries) {
    final MethodInvocation? call = _mainCall(f.value);
    if (call == null) {
      out.add('${f.key}: its main is not one call of a function of $owner');
      continue;
    }
    if (!declared.contains(call.methodName.name)) {
      out.add('${f.key}: ${call.methodName.name} is not declared in $owner');
    }
    if (f.key == owner) {
      for (final String t in _inEveryPart(whole, call.methodName.name)) {
        out.add('$owner: every part runs $t');
      }
    }
    if (callOf[call.toSource()] case final String other) {
      out.add('${f.key}: runs what $other runs');
    }
    callOf[call.toSource()] = f.key;
    calls.add(<(String, String)>[
      for (final Argument a in call.argumentList.arguments) _chosen(a),
    ]);
    if (f.key == owner) continue;
    if (!f.key.startsWith('${stem}_')) {
      out.add('${f.key}: a part is named after $owner');
    }
    for (final (String what, Set<String> Function(String) of)
        in <(String, Set<String> Function(String))>[
          ('@TestOn', (String s) => distSuiteTestOn(s).toSet()),
          ('@Tags', distSuiteLibraryTags),
        ]) {
      if (of(f.value).join(' ') != of(whole).join(' ')) {
        out.add('${f.key}: $what is not that of $owner');
      }
    }
    if (kSchedCloudUnfit[f.key] != kSchedCloudUnfit[owner]) {
      out.add('${f.key}: kSchedCloudUnfit says otherwise of $owner');
    }
    // A machine is chosen by what the file itself says it needs. Links and the
    // like are followed through the functions it calls.
    final Set<String> hidden = scanSuiteRequirement(whole).capabilities
        .difference(scanSuiteRequirement(f.value).capabilities)
        .difference(const <String>{'dir-links', 'dpapi', 'wmi'})
        .difference(_namedOnly[f.key] ?? const <String>{});
    if (hidden.isNotEmpty) {
      out.add('${f.key}: needs $hidden by $owner and does not say so');
    }
  }
  // Of each argument every value, beside each value of those before it that it
  // is given with.
  void complete(List<List<(String, String)>> of, int at, String where) {
    final List<List<(String, String)>> with_ = <List<(String, String)>>[
      for (final List<(String, String)> c in of)
        if (c.length > at) c,
    ];
    if (with_.isEmpty) return;
    final String type = with_.first[at].$1;
    final Set<String> used = <String>{
      for (final List<(String, String)> c in with_) c[at].$2,
    };
    final List<String>? all = used.every(<String>{'true', 'false'}.contains)
        ? const <String>['true', 'false']
        : enumValues(type);
    if (all == null) {
      out.add('$owner: no enum $type found');
      return;
    }
    for (final String v in all) {
      if (!used.contains(v)) {
        out.add('$owner: $where$type.$v is run by no file');
      }
    }
    for (final String v in used) {
      complete(
        <List<(String, String)>>[
          for (final List<(String, String)> c in with_)
            if (c[at].$2 == v) c,
        ],
        at + 1,
        '$where$type.$v with ',
      );
    }
  }

  complete(calls, 0, '');
  return out;
}

void main() {
  /// Every test file, by its path from `fushi/`.
  final Map<String, String> tests = <String, String>{
    for (final Directory root in <Directory>[
      Directory('test'),
      ...Directory('../packages').listSync().whereType<Directory>().map(
        (Directory d) => Directory('${d.path}/test'),
      ),
    ])
      if (root.existsSync())
        for (final File f in root.listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('_test.dart'))
            f.path.replaceAll(r'\', '/'): f.readAsStringSync(),
  };
  final Map<String, Map<String, String>> split =
      <String, Map<String, String>>{};
  for (final MapEntry<String, String> t in tests.entries) {
    final String dir = t.key.substring(0, t.key.lastIndexOf('/') + 1);
    for (final String o in suiteOwnersIn(t.value)) {
      final String owner = Uri.parse('$dir$o').normalizePath().path;
      // Others import a test file for a helper that is in it.
      final String stem = owner.substring(0, owner.length - 10);
      if (tests[owner] case final String source
          when _mainCall(source) != null &&
              (_mainCall(t.value) != null || t.key.startsWith('${stem}_'))) {
        (split[owner] ??= <String, String>{owner: source})[t.key] = t.value;
      }
    }
  }

  test('every part of a split file is run, where the whole of it was', () {
    expect(split.length, greaterThan(10));
    final List<String> wrong = <String>[
      for (final MapEntry<String, Map<String, String>> s in split.entries)
        ...partProblems(s.key, s.value, (String name) {
          final String source = s.value[s.key]!;
          final List<String>? here = _valuesIn(source, name);
          if (here != null) return here;
          for (final ImportDirective i in _unit(
            source,
          ).directives.whereType<ImportDirective>()) {
            final String uri = i.uri.stringValue ?? '';
            if (!uri.startsWith('package:fushi/')) continue;
            final File f = File('lib/${uri.substring(14)}');
            if (!f.existsSync()) continue;
            final List<String>? there = _valuesIn(f.readAsStringSync(), name);
            if (there != null) return there;
          }
          return null;
        }),
    ];
    expect(wrong, isEmpty, reason: wrong.join('\n'));
  });

  test('no test file of several tests is slower than $kSuiteSplitMs ms', () {
    final Map<String, int> timings = readSuiteTimings(File(kSuiteTimingsPath));
    expect(timings.length, greaterThan(5000));
    final Map<String, int> slow = suitesToSplit(
      timings,
      (String path) => tests[path],
    );
    expect(
      <String, int>{
        for (final MapEntry<String, int> e in slow.entries)
          if (!_whole.containsKey(e.key)) e.key: e.value,
      },
      isEmpty,
      reason:
          'The slowest file of a shard is the least the shard can take. Find '
          'what it does over and over and do that once; then split it by '
          'subject (tool/test_flow/suite_parts.dart).',
    );
    expect(
      _whole.keys.where((String p) => !slow.containsKey(p)),
      isEmpty,
      reason: 'no longer that slow: take it off the list',
    );
  });

  group('the judgment', () {
    const String owner = 'test/x_test.dart';
    const String whole =
        'enum XPart { a, b }\n'
        'void main() => xTests(XPart.a);\n'
        'void xTests(XPart part) {}\n';
    String part(String args) =>
        "import 'x_test.dart' show XPart, xTests;\n"
        'void main() => xTests($args);\n';
    List<String> of(String source, Map<String, String> parts) => partProblems(
      owner,
      <String, String>{owner: source, ...parts},
      (String name) => _valuesIn(
        '$source\nenum Mode {\n  /// One.\n  one(1),\n  two(2);\n  final int n;\n}',
        name,
      ),
    );

    test('all of it: nothing', () {
      expect(
        of(whole, <String, String>{'test/x_b_test.dart': part('XPart.b')}),
        isEmpty,
      );
    });

    test('a part no file runs, one that two run, one named otherwise', () {
      expect(
        of(whole, <String, String>{'test/x_b_test.dart': part('XPart.a')}),
        <Matcher>[contains('runs what'), contains('XPart.b is run by no')],
      );
      expect(
        of(whole, <String, String>{'test/y_test.dart': part('XPart.b')}),
        <Matcher>[contains('named after')],
      );
    });

    test('a test that no condition keeps to one part', () {
      List<String> withBody(String body) => of(
        whole.replaceFirst('(XPart part) {}', '(XPart part) {$body}'),
        <String, String>{'test/x_b_test.dart': part('XPart.b')},
      );
      expect(
        withBody(
          "if (part == XPart.a) { test('one', f); }"
          "group('g', () { if (part == XPart.b) { test('two', f); } });"
          "void rest() { test('three', f); }"
          "if (part == XPart.b) { group('h', rest); }",
        ),
        isEmpty,
      );
      expect(
        withBody("group('g', () { test('one', f); }); group('h', rest);"),
        <Matcher>[contains("runs 'one'"), contains("runs 'h'")],
      );
    });

    test('a second argument: every value beside each of the first', () {
      expect(
        of(whole, <String, String>{
          'test/x_b_test.dart': part('\n  XPart.b,\n  mode: Mode.one,\n'),
        }),
        <Matcher>[contains('XPart.b with Mode.two is run by no')],
      );
      expect(
        of(whole, <String, String>{
          'test/x_b_test.dart': part('XPart.b, mode: Mode.one'),
          'test/x_c_test.dart': part('XPart.b, mode: Mode.two'),
        }),
        isEmpty,
      );
      expect(
        of(whole, <String, String>{
          'test/x_b_test.dart': part('XPart.b, apple: true'),
        }),
        <Matcher>[contains('apple.false')],
      );
    });

    test('what only the whole of it says of the machine', () {
      expect(
        of("@TestOn('linux')\nlibrary;\n$whole", <String, String>{
          'test/x_b_test.dart': part('XPart.b'),
        }),
        <Matcher>[contains('@TestOn')],
      );
      expect(
        of(
          "${whole}void f() => Process.runSync('node', <String>[]);\n",
          <String, String>{'test/x_b_test.dart': part('XPart.b')},
        ),
        <Matcher>[contains('needs {node}')],
      );
    });

    test('a slow file is told, unless it is one test or gone', () {
      const String two = "void main() {\n  test('a', f);\n  test('b', f);\n}";
      const String one = "void main() {\n  test('a', f);\n}";
      expect(
        suitesToSplit(
          const <String, int>{
            'two': kSuiteSplitMs + 1,
            'quick': kSuiteSplitMs,
            'one': kSuiteSplitMs + 1,
            'part': kSuiteSplitMs + 1,
            'gone': kSuiteSplitMs + 1,
          },
          (String p) => switch (p) {
            'two' || 'quick' => two,
            'one' => one,
            'part' => part('XPart.b'),
            _ => null,
          },
        ).keys,
        <String>['two', 'part'],
      );
    });

    test('what a part starts is what the file it is of starts', () {
      const String starts = "void f() => Process.runSync('git', <String>[]);";
      final String source = suiteSourceWithOwner(
        'test/a/x_b_test.dart',
        (String p) => p == 'test/a/x_test.dart' ? starts : part('XPart.b'),
      );
      expect(distSuiteLoad(source), SuiteLoad.processes);
      expect(distSuiteLoad(part('XPart.b')), SuiteLoad.tester);
    });
  });
}
