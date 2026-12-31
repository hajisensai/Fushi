import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

CtlCommandSpec _spec(String command) => kCtlCommandGroups
    .singleWhere((CtlCommandGroup g) => g.name == 'peer')
    .find(command)!;

CtlOpCall _call(String command, List<String> args) {
  final CtlCommandSpec spec = _spec(command);
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return spec.call!(CtlCommandContext(parser.parse(args)));
}

void main() {
  test('book-ls：缺省全部来源，--source 只看一个', () {
    expect(_spec('book-ls').op, same(RemoteBookOps.list));
    expect(_call('book-ls', <String>[]).args, isEmpty);
    expect(
      _call('book-ls', <String>['--source', 'interconnect']).args,
      <String, Object?>{'source': 'interconnect'},
    );
  });

  test('book-download：id 必填、原样传（可带斜杠），记撤销', () {
    expect(_spec('book-download').op, same(RemoteBookOps.download));
    final CtlOpCall call = _call('book-download', <String>[
      'books/こころ',
      '--source',
      'cloud:webDav',
    ]);
    expect(call.args, <String, Object?>{
      'id': 'books/こころ',
      'source': 'cloud:webDav',
    });
    expect(call.recordUndo, isTrue);
    expect(
      () => _call('book-download', <String>[]),
      throwsA(isA<CtlUsageError>()),
    );
  });

  test('输出：连不上的来源写明原因，书带 id 与状态', () {
    final String text = _spec('book-ls').render!(<String, Object?>{
      'sources': <Object?>[
        <String, Object?>{'id': 'interconnect', 'books': 1},
        <String, Object?>{'id': 'cloud:webDav', 'error': '连不上'},
      ],
      'books': <Object?>[
        <String, Object?>{
          'id': 'k1',
          'title': 'Kokoro',
          'format': 'epub',
          'source': 'interconnect',
          'localKey': 'book:k1',
        },
      ],
    });
    expect(text, contains('cloud:webDav：连不上'));
    expect(text, contains('k1\tKokoro\tepub\t本机已有 book:k1\tinterconnect'));
  });
}
