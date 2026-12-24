import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/per_item_multi.dart';

/// 牌组 / 笔记类型拉到了但写设置失败：两个后端都要回 [AnkiFetchError]，不许把异常抛给
/// 调用方（设置页没有 try，会停在「正在获取」）。
class _FailingWriteConnectRepo extends AnkiConnectRepository {
  _FailingWriteConnectRepo({required super.service});

  @override
  Future<AnkiSettings> updateSettings(
    AnkiSettings Function(AnkiSettings current) transform,
  ) async => throw StateError('settings write boom');
}

class _FailingWriteDroidRepo extends AnkiRepository {
  @override
  Future<AnkiSettings> updateSettings(
    AnkiSettings Function(AnkiSettings current) transform,
  ) async => throw PlatformException(code: 'WRITE', message: 'write boom');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('AnkiConnect：写设置失败回 AnkiFetchError', () async {
    final http.Client client = MockClient((http.Request request) async {
      final Map<String, dynamic> body =
          jsonDecode(request.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode(
          answerAnkiRequest(
            body,
            (String action, Map<String, dynamic> _) => switch (action) {
              'version' => 6,
              'deckNames' => <String>['Mining'],
              'modelNames' => <String>['Fushi'],
              'modelFieldNames' => <String>['Expression'],
              _ => null,
            },
          ),
        ),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final AnkiFetchResult result = await _FailingWriteConnectRepo(
      service: AnkiConnectService(client: client),
    ).fetchConfiguration();
    expect(result, isA<AnkiFetchError>());
  });

  test('AnkiDroid：写设置失败回 AnkiFetchError', () async {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      FushiChannels.anki,
      (MethodCall call) async => switch (call.method) {
        'requestAnkidroidPermissions' => true,
        'getDecks' => <Object, Object>{1: 'Mining'},
        'getModelList' => <Object, Object>{2: 'Fushi'},
        'getFieldList' => <String>['Expression'],
        _ => null,
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(FushiChannels.anki, null),
    );
    final AnkiFetchResult result = await _FailingWriteDroidRepo()
        .fetchConfiguration();
    expect(
      result,
      isA<AnkiFetchError>().having(
        (AnkiFetchError e) => e.message,
        'message',
        'write boom',
      ),
    );
  });
}
