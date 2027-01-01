// Evaluates the GitHub Actions expressions of concurrency groups and job
// conditions for a given event, so a guard can ask what a workflow does ("which
// group is a closed PR in", "does a job run") instead of matching how it is
// written. Covers what .github/workflows uses there: literals, context lookups
// (`a.b.*.c`), `!`, `==`, `!=`, `>` of numbers, `&&`, `||`, parentheses, contains,
// startsWith, format, functions of the job status, and fromJSON of a literal. Anything
// else throws, so a new construct is noticed.
import 'dart:convert';

import 'package:yaml/yaml.dart';

/// `github` / `needs` / `inputs` … by name, as nested maps and lists.
typedef ExpressionContext = Map<String, Object?>;

/// [text] with every `${{ }}` replaced; the bare value when [text] is one
/// expression and nothing else.
Object? evaluateTemplate(String text, ExpressionContext context) {
  final RegExp marker = RegExp(r'\$\{\{.*?\}\}', dotAll: true);
  Object? value(Match m) {
    final String whole = m[0]!;
    return evaluateExpression(whole.substring(3, whole.length - 2), context);
  }

  final String trimmed = text.trim();
  final RegExpMatch? whole = marker.firstMatch(trimmed);
  if (whole != null && whole.start == 0 && whole.end == trimmed.length) {
    return value(whole);
  }
  return text.replaceAllMapped(marker, (Match m) => _text(value(m)));
}

Object? evaluateExpression(String source, ExpressionContext context) =>
    _Parser(source, context).run();

bool expressionTruthy(Object? value) =>
    value != null && value != false && value != '' && value != 0;

/// The jobs of [workflow] that run for an event with [github], in order. Needed
/// jobs count as green with empty outputs; a job whose needs were skipped is
/// skipped unless its condition calls a status function.
Set<String> jobsStarted(YamlMap workflow, Map<String, Object?> github) {
  final YamlMap jobs = workflow['jobs'] as YamlMap;
  final Map<String, bool> ran = <String, bool>{};
  bool runs(String id) => ran[id] ??= () {
    final YamlMap job = jobs[id] as YamlMap;
    final Object? raw = job['needs'];
    final List<String> needs = <String>[
      if (raw is String) raw,
      if (raw is YamlList) ...raw.cast<String>(),
    ];
    final bool success = needs.map(runs).toList().every((bool r) => r);
    final String condition = '${job['if'] ?? 'success()'}';
    final bool explicit = RegExp(
      r'\b(success|failure|always|cancelled)\(\)',
    ).hasMatch(condition);
    if (!explicit && !success) return false;
    return expressionTruthy(
      evaluateTemplate(
        condition.contains(r'${{') ? condition : '\${{ $condition }}',
        <String, Object?>{
          'github': github,
          'success()': success,
          'needs': <String, Object?>{
            for (final String n in needs)
              n: <String, Object?>{'result': runs(n) ? 'success' : 'skipped'},
          },
        },
      ),
    );
  }();
  return <String>{
    for (final String id in jobs.keys.cast<String>())
      if (runs(id)) id,
  };
}

String _text(Object? v) => v == null ? '' : '$v';

bool _equal(Object? a, Object? b) {
  if (a is bool || b is bool || a is num || b is num) {
    // GitHub coerces to numbers; null and '' are 0, as is false.
    num n(Object? v) => switch (v) {
      null || false || '' => 0,
      true => 1,
      final num x => x,
      _ => num.tryParse('$v') ?? double.nan,
    };
    return n(a) == n(b);
  }
  return _text(a).toLowerCase() == _text(b).toLowerCase();
}

class _Parser {
  _Parser(this.source, this.context)
    : tokens = <String>[
        for (final RegExpMatch m in _token.allMatches(source))
          if (m[0]!.trim().isNotEmpty) m[0]!,
      ] {
    if (tokens.join().replaceAll(' ', '') !=
        source.replaceAll(RegExp(r'\s'), '')) {
      throw FormatException('unsupported expression', source);
    }
  }

  static final RegExp _token = RegExp(
    r"'(?:[^']|'')*'|&&|\|\||==|!=|[!(),>]|[A-Za-z_][\w-]*(?:\.(?:[\w-]+|\*))*|\d+|\s+",
  );

  final String source;
  final ExpressionContext context;
  final List<String> tokens;
  int at = 0;

  String? get _next => at < tokens.length ? tokens[at] : null;
  bool _take(String t) {
    if (_next != t) return false;
    at++;
    return true;
  }

  Object? run() {
    final Object? value = _or();
    if (_next != null) throw FormatException('unexpected $_next', source);
    return value;
  }

  Object? _or() {
    Object? left = _and();
    while (_take('||')) {
      final Object? right = _and();
      if (!expressionTruthy(left)) left = right;
    }
    return left;
  }

  Object? _and() {
    Object? left = _comparison();
    while (_take('&&')) {
      final Object? right = _comparison();
      if (expressionTruthy(left)) left = right;
    }
    return left;
  }

  Object? _comparison() {
    final Object? left = _unary();
    if (_take('==')) return _equal(left, _unary());
    if (_take('!=')) return !_equal(left, _unary());
    if (_take('>')) return (left! as num) > (_unary()! as num);
    return left;
  }

  Object? _unary() => _take('!') ? !expressionTruthy(_unary()) : _primary();

  Object? _primary() {
    if (_take('(')) {
      final Object? value = _or();
      if (!_take(')')) throw FormatException('missing )', source);
      return value;
    }
    final String token = tokens[at++];
    if (token.startsWith("'")) {
      return token.substring(1, token.length - 1).replaceAll("''", "'");
    }
    if (num.tryParse(token) case final num n) return n;
    if (token == 'true' || token == 'false') return token == 'true';
    if (token == 'null') return null;
    if (!_take('(')) return _lookup(token);
    final List<Object?> args = <Object?>[];
    while (!_take(')')) {
      args.add(_or());
      _take(',');
    }
    return switch (token) {
      'success' => context['success()'] ?? true,
      'always' => true,
      'cancelled' || 'failure' => false,
      'format' => _text(args[0]).replaceAllMapped(RegExp(r'\{\d+\}'), (
        Match m,
      ) {
        final String slot = m[0]!;
        return _text(args[int.parse(slot.substring(1, slot.length - 1)) + 1]);
      }),
      'fromJSON' => jsonDecode(args.single! as String),
      'startsWith' => _text(
        args[0],
      ).toLowerCase().startsWith(_text(args[1]).toLowerCase()),
      'contains' => switch (args[0]) {
        final List<Object?> l => l.any((Object? e) => _equal(e, args[1])),
        final Object? s => _text(
          s,
        ).toLowerCase().contains(_text(args[1]).toLowerCase()),
      },
      _ => throw FormatException('unsupported function $token', source),
    };
  }

  Object? _lookup(String path) {
    Object? walk(Object? value, List<String> keys) {
      if (keys.isEmpty) return value;
      final List<String> rest = keys.sublist(1);
      if (keys.first == '*') {
        return <Object?>[
          if (value is List<Object?>)
            for (final Object? e in value) walk(e, rest),
        ];
      }
      return value is Map<String, Object?>
          ? walk(value[keys.first], rest)
          : null;
    }

    return walk(context, path.split('.'));
  }
}
