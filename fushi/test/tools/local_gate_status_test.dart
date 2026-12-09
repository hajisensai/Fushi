// tests-for-changes: fushi/tool/**
// Writing the merge gate's statuses (tool/test_flow/local_gate_status.dart):
// a lost POST is retried, and what GitHub shows is read back and written
// again until it is what the gate concluded -- or the gate says which one
// it could not write.
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

import '../../tool/test_flow/local_gate_status.dart';
import '../helpers/ast_receiver.dart' show receiverOf;

const String _repo = 'o/r';
const String _sha = '0123456789abcdef0123456789abcdef01234567';

List<String> _post(String context, String state) => <String>[
  'api',
  '--method',
  'POST',
  'repos/$_repo/statuses/$_sha',
  '-f',
  'state=$state',
  '-f',
  'context=$context',
];

String _combined(Map<String, String> states) => jsonEncode(<String, Object?>{
  'state': 'pending',
  'statuses': <Object?>[
    for (final MapEntry<String, String> e in states.entries)
      <String, Object?>{'context': e.key, 'state': e.value},
  ],
});

/// A fake `gh`: POSTs answer from [posts] in turn (true = ok, false = EOF),
/// reads from [reads] in turn (null = fails); every call is recorded.
class _FakeGh {
  _FakeGh({List<bool>? posts, List<String?>? reads})
    : _posts = <bool>[...?posts],
      _reads = <String?>[...?reads];

  final List<bool> _posts;
  final List<String?> _reads;
  final List<List<String>> calls = <List<String>>[];

  Future<ProcessResult> call(List<String> args) async {
    calls.add(args);
    if (args.contains('POST')) {
      final bool ok = _posts.isEmpty || _posts.removeAt(0);
      return ProcessResult(
        0,
        ok ? 0 : 1,
        ok ? '{}' : '',
        ok ? '' : 'Post "https://api.github.com/...": EOF',
      );
    }
    final String? body = _reads.removeAt(0);
    return ProcessResult(0, body == null ? 1 : 0, body ?? '', 'EOF');
  }

  int get postCount =>
      calls.where((List<String> c) => c.contains('POST')).length;
}

GateStatusBook _book(_FakeGh gh, List<String> log) =>
    GateStatusBook(gh.call, delay: (int n) => Duration.zero, log: log.add);

void main() {
  test(
    'a write that loses its connection is tried again, up to the limit',
    () async {
      final List<String> log = <String>[];
      final _FakeGh gh = _FakeGh(posts: <bool>[false, false, true]);
      final GateStatusBook book = _book(gh, log);
      expect(
        await book.write(
          'local-gate/tests',
          'success',
          _post('local-gate/tests', 'success'),
        ),
        isTrue,
      );
      expect(gh.postCount, 3);
      expect(book.failed, isEmpty);
      expect(log, hasLength(2));
      expect(log.first, contains('EOF'));

      final _FakeGh down = _FakeGh(
        posts: List<bool>.filled(kStatusWriteAttempts + 1, false),
      );
      final GateStatusBook lost = _book(down, <String>[]);
      expect(
        await lost.write('gate', 'success', _post('gate', 'success')),
        isFalse,
      );
      expect(down.postCount, kStatusWriteAttempts);
      expect(lost.failed, <String>{'gate'});
    },
  );

  test('read back: a context GitHub shows otherwise is written again; '
      'all agreeing is nothing to do', () async {
    final _FakeGh gh = _FakeGh(
      posts: <bool>[true, true, false, true, true],
      reads: <String?>[
        // The tests success was lost on the way: GitHub still says pending.
        _combined(<String, String>{
          'local-gate/tests': 'pending',
          'local-gate/format': 'success',
          'gate': 'success',
          'ci/other': 'failure',
        }),
        _combined(<String, String>{
          'local-gate/tests': 'success',
          'local-gate/format': 'success',
          'gate': 'success',
        }),
      ],
    );
    final GateStatusBook book = _book(gh, <String>[]);
    await book.write(
      'local-gate/tests',
      'pending',
      _post('local-gate/tests', 'pending'),
    );
    await book.write(
      'local-gate/format',
      'success',
      _post('local-gate/format', 'success'),
    );
    // The success write fails once, then "succeeds" without reaching GitHub.
    await book.write(
      'local-gate/tests',
      'success',
      _post('local-gate/tests', 'success'),
    );
    await book.write('gate', 'success', _post('gate', 'success'));
    expect(book.wanted, <String, String>{
      'local-gate/tests': 'success',
      'local-gate/format': 'success',
      'gate': 'success',
    });
    final int before = gh.postCount;
    expect(await book.reconcile(repo: _repo, sha: _sha), isEmpty);
    // Exactly the differing one, with its newest command, once.
    expect(gh.postCount, before + 1);
    expect(
      gh.calls.where((List<String> c) => c.contains('POST')).last,
      _post('local-gate/tests', 'success'),
    );
    expect(
      gh.calls.where((List<String> c) => !c.contains('POST')).first,
      <String>['api', 'repos/$_repo/commits/$_sha/status?per_page=100'],
    );
  });

  test('read back: still wrong after writing again is named; unreadable is '
      'null', () async {
    final _FakeGh stuck = _FakeGh(
      posts: <bool>[true, ...List<bool>.filled(kStatusWriteAttempts, false)],
      reads: <String?>[
        _combined(<String, String>{'gate': 'pending'}),
        _combined(<String, String>{}),
      ],
    );
    final GateStatusBook book = _book(stuck, <String>[]);
    await book.write('gate', 'success', _post('gate', 'success'));
    expect(await book.reconcile(repo: _repo, sha: _sha), <String>['gate']);
    expect(book.failed, <String>{'gate'});

    final _FakeGh blind = _FakeGh(
      reads: List<String?>.filled(kStatusWriteAttempts, null),
    );
    final GateStatusBook unread = _book(blind, <String>[]);
    await unread.write('gate', 'success', _post('gate', 'success'));
    expect(await unread.reconcile(repo: _repo, sha: _sha), isNull);

    // Nothing written: nothing to read.
    expect(
      await _book(_FakeGh(), <String>[]).reconcile(repo: _repo, sha: _sha),
      isEmpty,
    );
  });

  test('the combined status and the comparison', () {
    expect(
      parseCombinedStatuses(
        _combined(<String, String>{'a': 'success', 'b': 'pending'}),
      ),
      <String, String>{'a': 'success', 'b': 'pending'},
    );
    expect(parseCombinedStatuses('{}'), isEmpty);
    expect(
      statusMismatches(
        <String, String>{'b': 'success', 'a': 'success', 'c': 'failure'},
        <String, String>{'a': 'success', 'b': 'pending'},
      ),
      <String>['b', 'c'],
    );
    expect(kLocalGateStatusNotWritten, isNot(anyOf(0, 1, 64, 70, 75, 77)));
  });

  test(
    'every gh call under fushi/tool decodes its output as UTF-8 (runGh)',
    () {
      // gh writes UTF-8; Process.run's default decoding is the ANSI code page
      // on Windows, and a mangled status description crashed the gate before
      // it wrote `gate`. Only the helper itself names the executable.
      // Calls are found in the syntax tree (comments and strings are not
      // nodes), not by a regex over the source text.
      final List<String> offenders = <String>[
        for (final File f
            in Directory('tool')
                .listSync(recursive: true)
                .whereType<File>()
                .where((File f) => f.path.endsWith('.dart')))
          for (final MethodInvocation call
              in (_Calls()..visitAll(
                    parseString(
                      content: f.readAsStringSync(),
                      throwIfDiagnostics: false,
                    ).unit,
                  ))
                  .found)
            if (receiverOf(call) case SimpleIdentifier(name: 'Process'))
              if (call.methodName.name == 'run' ||
                  call.methodName.name == 'runSync')
                if (call.argumentList.arguments.firstOrNull
                    case SimpleStringLiteral(value: 'gh'))
                  '${f.path.replaceAll(r'\', '/')}@${call.offset}',
      ];
      final List<String> outside = offenders
          .where(
            (String o) =>
                !o.startsWith('tool/test_flow/local_gate_status.dart@'),
          )
          .toList();
      expect(outside, isEmpty, reason: 'call runGh / runGhSync instead');
      // Self-check: the scan sees the helper's own two calls (async + sync).
      expect(offenders, hasLength(2), reason: 'the helper itself: $offenders');
    },
  );
}

/// Every method call in a unit.
class _Calls extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> found = <MethodInvocation>[];

  void visitAll(CompilationUnit unit) => unit.accept(this);

  @override
  void visitMethodInvocation(MethodInvocation node) {
    found.add(node);
    super.visitMethodInvocation(node);
  }
}
