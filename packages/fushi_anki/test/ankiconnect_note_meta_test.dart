import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/src/ankiconnect/ankiconnect_service.dart';
import 'package:fushi_anki/src/mined_note_meta.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('noteMeta：标签来自 notesInfo，牌组来自 getDecks', () async {
    final List<String> actions = <String>[];
    AnkiConnectService service({required bool exists}) => AnkiConnectService(
      host: '127.0.0.1',
      port: 8765,
      client: MockClient((http.Request request) async {
        final Map<String, dynamic> body =
            jsonDecode(request.body) as Map<String, dynamic>;
        actions.add(body['action'] as String);
        final Object? result = switch (body['action']) {
          'notesInfo' => <Object?>[
            exists
                ? <String, Object?>{
                    'noteId': 7,
                    'modelName': 'Lapis',
                    'tags': <String>['fushi', '小说'],
                    'cards': <int>[70, 71],
                    'fields': <String, Object?>{},
                  }
                : <String, Object?>{},
          ],
          'getDecks' => <String, Object?>{
            '日语::词': <int>[70],
            '日语::句': <int>[71],
          },
          _ => null,
        };
        return http.Response(
          jsonEncode(<String, Object?>{'result': result, 'error': null}),
          200,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }),
    );
    final MinedNoteMeta? meta = await service(exists: true).noteMeta(7);
    expect(meta!.noteTypeName, 'Lapis');
    expect(meta.tags, <String>['fushi', '小说']);
    expect(meta.deckNames, <String>['日语::句', '日语::词']);
    expect(actions, <String>['notesInfo', 'getDecks']);
    expect(await service(exists: false).noteMeta(7), isNull);
  });
}
