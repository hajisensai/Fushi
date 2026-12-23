import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/tts/providers/cloud_voice_providers.dart';
import 'package:fushi_engine/tts/tts_builtin_providers.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:test/test.dart';

import 'tts_test_helpers.dart';

/// 不改生产地址，截获真实请求并强制改道至本机假服务。
class _Loopback implements HttpClient {
  _Loopback(this.server);
  final HttpServer server;
  final List<Uri> urls = <Uri>[];
  final HttpClient _client = HttpClient()..findProxy = null;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    urls.add(url);
    return _client.openUrl(
      method,
      url.replace(scheme: 'http', host: '127.0.0.1', port: server.port),
    );
  }

  @override
  void close({bool force = false}) => _client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

typedef _Request = ({
  String? xi,
  String? auth,
  String? model,
  Map<String, dynamic> data,
});

void main() {
  const ElevenLabsTtsDescriptor eleven = ElevenLabsTtsDescriptor();
  const FishAudioTtsDescriptor fish = FishAudioTtsDescriptor();
  const TtsVoicePreset ep = TtsVoicePreset(
    id: 'a',
    providerId: ElevenLabsTtsDescriptor.providerId,
    name: 'Eleven',
    params: <String, String>{ElevenLabsTtsDescriptor.voiceIdKey: 'voice123'},
    secrets: <String, String>{
      'api_key': 'primary',
      kTtsBackupApiKey: 'standby',
    },
  );
  const TtsVoicePreset fp = TtsVoicePreset(
    id: 'b',
    providerId: FishAudioTtsDescriptor.providerId,
    name: 'Fish',
    params: <String, String>{
      FishAudioTtsDescriptor.voicesKey: ' alice \n\nbob',
      FishAudioTtsDescriptor.speedKey: '1.25',
      FishAudioTtsDescriptor.volumeKey: '-3.5',
    },
    secrets: <String, String>{
      'api_key': 'primary',
      kTtsBackupApiKey: 'standby',
    },
  );

  test('注册、密钥隔离、音色身份与非法参数', () {
    final TtsProviderRegistry registry = TtsProviderRegistry(
      kBuiltinTtsProviders,
    );
    for (final TtsVoicePreset preset in <TtsVoicePreset>[ep, fp]) {
      final TtsProviderDescriptor d = registry[preset.providerId]!;
      expect(d.category, TtsProviderCategory.online);
      expect(d.validate(preset), isEmpty);
      expect(
        d.validate(preset.copyWith(secrets: const <String, String>{})),
        contains('api_key'),
      );
      expect(
        d.params.where((TtsParamSpec spec) => spec.kind == TtsParamKind.secret),
        hasLength(2),
      );
      expect(
        d.audioIdentity(preset),
        d.audioIdentity(
          preset.copyWith(
            secrets: const <String, String>{'api_key': 'changed'},
          ),
        ),
      );
      expect(jsonEncode(d.audioIdentity(preset)), isNot(contains('standby')));
    }
    expect(
      eleven.validate(
        ep.copyWith(
          params: const <String, String>{
            ElevenLabsTtsDescriptor.voiceIdKey: '../oops',
          },
        ),
      ),
      isNotEmpty,
    );
    for (final String value in <String>['-1', '2.1', 'Infinity', 'NaN', '?']) {
      expect(
        fish.validate(
          fp.copyWith(
            params: <String, String>{
              ...fp.params,
              FishAudioTtsDescriptor.speedKey: value,
            },
          ),
        ),
        contains(FishAudioTtsDescriptor.speedKey),
      );
    }
    expect(
      fish.validate(
        fp.copyWith(
          params: <String, String>{
            ...fp.params,
            FishAudioTtsDescriptor.volumeKey: '21',
          },
        ),
      ),
      contains(FishAudioTtsDescriptor.volumeKey),
    );
  });

  group('本机 HTTP 服务', () {
    late HttpServer server;
    late File output;
    late _Loopback client;
    final List<_Request> requests = <_Request>[];
    final List<(int, String)> failures = <(int, String)>[];
    final List<int> mp3 = buildMp3(frames: 5);
    setUp(() async {
      requests.clear();
      failures.clear();
      final Directory tmp = Directory.systemTemp.createTempSync(
        'fushi-cloud-tts',
      );
      output = File('${tmp.path}/line.mp3');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      client = _Loopback(server);
      server.listen((HttpRequest request) async {
        final String raw = await utf8.decoder.bind(request).join();
        requests.add((
          xi: request.headers.value('xi-api-key'),
          auth: request.headers.value('authorization'),
          model: request.headers.value('model'),
          data: jsonDecode(raw) as Map<String, dynamic>,
        ));
        if (failures.isEmpty) {
          request.response.write(
            request.uri.path.startsWith('/v1/tts')
                ? fishSse(mp3, const <(String, double, double)>[])
                : jsonEncode(<String, Object?>{
                    'audio_base64': base64Encode(mp3),
                  }),
          );
        } else {
          final (int status, String body) = failures.removeAt(0);
          request.response.statusCode = status;
          request.response.write(body);
        }
        await request.response.close();
      });
      addTearDown(() async {
        client.close(force: true);
        await server.close(force: true);
        tmp.deleteSync(recursive: true);
      });
    });

    TtsProvider voice(TtsProviderDescriptor d, TtsVoicePreset preset) =>
        d.create(preset, TtsHost(httpClientFactory: () => client));
    Future<TtsResult> speak(TtsProvider p) =>
        p.synthesize('テスト', outputPath: output.path, cancel: TtsCancelToken());

    test('ElevenLabs 模型、音频和鉴权。备用密钥生效后不再轮询旧密钥', () async {
      failures.add((401, '{"detail":{"status":"invalid_api_key"}}'));
      final TtsProvider p = voice(eleven, ep);
      expect((await speak(p)).format, TtsAudioFormat.mp3);
      await speak(p);
      expect(output.readAsBytesSync(), mp3);
      expect(requests.map((_Request r) => r.xi), <String>[
        'primary',
        'standby',
        'standby',
      ]);
      expect(
        client.urls.first.toString(),
        'https://api.elevenlabs.io/v1/text-to-speech/voice123/with-timestamps?output_format=mp3_44100_128',
      );
      expect(requests.first.auth, isNull);
      expect(requests.first.data, <String, String>{
        'text': 'テスト',
        'model_id': 'eleven_multilingual_v2',
      });
    });

    test('Fish 按句随机取一个声音，切换凭据不改变请求体', () async {
      failures.add((401, '{"status":401,"reason":"Invalid API key"}'));
      await speak(voice(fish, fp));
      expect(
        client.urls.first.toString(),
        'https://api.fish.audio/v1/tts/stream/with-timestamp',
      );
      expect(requests.map((_Request r) => r.auth), <String>[
        'Bearer primary',
        'Bearer standby',
      ]);
      expect(requests.first.xi, isNull);
      expect(requests.first.model, 's3-pro');
      expect(requests.first.data, requests.last.data);
      expect(
        requests.first.data['reference_id'],
        isIn(<String>['alice', 'bob']),
      );
      expect(requests.first.data['prosody'], <String, double>{
        'speed': 1.25,
        'volume': -3.5,
      });
      expect(output.readAsBytesSync(), mp3);
    });

    test('配额、限速、未知鉴权、权限与临时错误均不切密钥，正文不回显', () async {
      for (final (int status, String body, TtsFailureCode code)
          in <(int, String, TtsFailureCode)>[
            (402, '{}', TtsFailureCode.quotaExceeded),
            (
              401,
              '{"detail":{"status":"quota_exceeded","message":"primary"}}',
              TtsFailureCode.quotaExceeded,
            ),
            (
              429,
              '{"detail":{"status":"invalid_api_key"}}',
              TtsFailureCode.rateLimited,
            ),
            (401, '{}', TtsFailureCode.unauthorized),
            (403, '{"reason":"Invalid API Key"}', TtsFailureCode.unauthorized),
            (503, '{}', TtsFailureCode.serverError),
          ]) {
        failures.add((status, body));
        await expectLater(
          speak(voice(eleven, ep)),
          throwsA(
            isA<TtsFailure>()
                .having((TtsFailure f) => f.code, 'code', code)
                .having(
                  (TtsFailure f) => f.toString(),
                  'sanitized',
                  isNot(contains('primary')),
                ),
          ),
        );
      }
      expect(requests, hasLength(6));
      expect(requests.every((_Request r) => r.xi == 'primary'), isTrue);
      expect(output.existsSync(), isFalse);
    });

    test('备用同样失效即返回，取消不发请求', () async {
      failures.addAll(
        List<(int, String)>.filled(2, (
          401,
          '{"detail":{"code":"invalid_api_key"}}',
        )),
      );
      final TtsProvider p = voice(eleven, ep);
      await expectLater(speak(p), throwsA(isA<TtsFailure>()));
      await expectLater(
        p.synthesize(
          'x',
          outputPath: output.path,
          cancel: TtsCancelToken()..cancel(),
        ),
        throwsA(
          isA<TtsFailure>().having(
            (TtsFailure f) => f.code,
            'code',
            TtsFailureCode.cancelled,
          ),
        ),
      );
      expect(requests.map((_Request r) => r.xi), <String>[
        'primary',
        'standby',
      ]);
    });
  });
}
