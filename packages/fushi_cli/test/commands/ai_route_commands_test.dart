import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

void main() {
  CtlCommandSpec command(String name) => <CtlCommandSpec>[
    for (final CtlCommandGroup g in kCtlCommandGroups)
      if (g.name == 'ai') ...g.commands,
  ].firstWhere((CtlCommandSpec c) => c.name == name);

  CtlRequestSpec request(String name, List<String> args) {
    final CtlCommandSpec spec = command(name);
    final ArgParser parser = ArgParser();
    spec.configureParser(parser);
    return spec.request(CtlCommandContext(parser.parse(args)));
  }

  test('ai route-ls / route-set / route-clear 落到 settings.ai.route.*', () {
    expect(command('route-ls').op?.id, AiRouteOps.list.id);
    expect(command('route-set').op?.id, AiRouteOps.set.id);
    expect(command('route-clear').op?.id, AiRouteOps.clear.id);
    expect(
      request('route-set', <String>[
        'agent',
        '--feature',
        'mangaAudio',
      ]).body.toString(),
      allOf(contains('agent'), contains('mangaAudio')),
    );
    expect(request('route-ls', <String>[]).method, 'GET');
  });
}
