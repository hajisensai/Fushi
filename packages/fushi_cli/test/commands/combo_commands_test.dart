import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_cli/src/commands/combo_commands.dart';
import 'package:test/test.dart';

void main() {
  for (final CtlCommandSpec command in comboCommandGroups.single.commands) {
    test('combo ${command.name} 保留来源或状态，逐项显示接口返回的生效值', () {
      final bool work = command.name.startsWith('work');
      final Map<String, String> values = <String, String>{
        'pref.mode': 'A',
        'pref.empty': '',
        'pref.private': '<redacted>',
        'pref.lines': 'one\ntwo',
      };
      final Map<String, Object?> data = <String, Object?>{
        'name': 'Video',
        'id': 1,
        'leaves': <Map<String, Object?>>[
          for (final String node in <String>['first', 'second'])
            <String, Object?>{
              'node': node,
              'state': 'split',
              'source': <String, String>{
                'layer': 'mediaType',
                'profile': 'Video',
              },
              'values': node == 'first' ? values : <String, String>{},
            },
        ],
      };
      final String before = jsonEncode(data);
      final String output = command.render!(data);
      expect(jsonEncode(data), before);
      expect(output, contains(work ? 'mediaType「Video」' : '单独设置'));
      expect(output, contains(jsonEncode(values)));
      expect(output, endsWith('{}'));
      values['pref.mode'] = 'B';
      final String changed = command.render!(data);
      expect(changed, isNot(output));
      expect(changed, contains(jsonEncode(values)));
    });
  }
}
