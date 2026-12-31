// BUG-5538：AI 库管家自动路径的 AI 停用认「AI 配置指纹」——换提供商 / 模型 / 地址 /
// key 任一项就不再生效；设置页读到的「此刻是否停用着」与编排器同一判据。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/library_curate/library_curate_auto.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_key_rotation.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_settings.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/ai/web_search.dart';
import 'package:fushi_engine/media/library_curate/library_curate_run.dart';

AiProviderConfig _provider({
  String id = 'p1',
  String url = 'https://example.invalid/v1',
  String key = 'secret-key-1',
  String model = 'm1',
}) => AiProviderConfig(
  id: id,
  presetId: 'openai',
  name: 'Fake',
  baseUrl: Uri.parse(url),
  apiKey: key,
  model: model,
);

class _Settings implements AiSettingsSource {
  _Settings(this.aiProviders, {this.defaultId = 'p1'});

  @override
  final List<AiProviderConfig> aiProviders;

  final String? defaultId;

  @override
  AiFeatureAssignments get aiFeatureAssignments =>
      AiFeatureAssignments(defaultProviderId: defaultId);

  @override
  List<WebKnowledgeSite> get aiWebKnowledgeSites => const <WebKnowledgeSite>[];

  @override
  WebSearchConfig? get aiWebSearch => null;
}

String _config(AiProviderConfig provider, {bool aiModuleEnabled = true}) =>
    libraryCurateAiConfigOf(
      _Settings(<AiProviderConfig>[provider]),
      aiModuleEnabled: aiModuleEnabled,
    );

void main() {
  test('提供商指纹：id / 地址 / 模型 / key 任一变了就变，不含明文', () {
    final String base = aiProviderConfigFingerprint(_provider());
    expect(base, hasLength(16));
    expect(base, aiProviderConfigFingerprint(_provider()), reason: '同配置稳定');
    expect(base, isNot(contains('secret')));
    expect(aiProviderConfigFingerprint(null), '');
    expect(aiProviderConfigFingerprint(_provider(id: 'p2')), isNot(base));
    expect(
      aiProviderConfigFingerprint(_provider(url: 'https://other.invalid/v1')),
      isNot(base),
    );
    expect(aiProviderConfigFingerprint(_provider(model: 'm2')), isNot(base));
    expect(
      aiProviderConfigFingerprint(_provider(key: 'secret-key-2')),
      isNot(base),
      reason: '换了一把 key（例如充过值的那把）也算换了配置',
    );
  });

  test('库管家的 AI 配置指纹跟着三步的指派走；AI 模块关了为空串', () {
    final String base = _config(_provider());
    expect(base, isNotEmpty);
    expect(_config(_provider()), base);
    expect(_config(_provider(key: 'secret-key-2')), isNot(base));
    expect(_config(_provider(model: 'm2')), isNot(base));
    expect(_config(_provider(), aiModuleEnabled: false), '');
    // 换了指派的那一家。
    expect(
      libraryCurateAiConfigOf(
        _Settings(<AiProviderConfig>[
          _provider(),
          _provider(id: 'p2'),
        ], defaultId: 'p2'),
        aiModuleEnabled: true,
      ),
      isNot(base),
    );
  });

  test('外部 AI 自己做的那一趟，指纹仍是真实配置的', () {
    final String base = _config(_provider());
    expect(
      AiCallContext(
        origin: CtlCallOrigin.cli,
        routes: const <String, AiRoute>{
          'libraryOrganize': AiRoute.agent,
          'videoIdentify': AiRoute.agent,
          'mediaLinks': AiRoute.agent,
        },
      ).run(() => _config(_provider())),
      base,
    );
  });

  test('设置页读「此刻是否停用着」：配置没换且没到期才算', () {
    final _Settings settings = _Settings(<AiProviderConfig>[_provider()]);
    final String config = libraryCurateAiConfigOf(
      settings,
      aiModuleEnabled: true,
    );
    final LibraryCurateState state = LibraryCurateState()
      ..blockAi('quota_exhausted', config: config, nowMs: 1000);
    final String json = state.encode();
    final int until = state.aiBlock!.untilMs;

    LibraryCurateAiBlock? at(int ms, {AiSettingsSource? source}) =>
        libraryCurateActiveAiBlock(
          source ?? settings,
          stateJson: json,
          aiModuleEnabled: true,
          now: DateTime.fromMillisecondsSinceEpoch(ms),
        );

    expect(at(2000)?.code, 'quota_exhausted');
    expect(at(until), isNull, reason: '到期：下一趟自动跑会再试，不再说停用');
    expect(
      at(
        2000,
        source: _Settings(<AiProviderConfig>[_provider(key: 'secret-key-2')]),
      ),
      isNull,
      reason: '换了 key：停用不再生效',
    );
    expect(
      libraryCurateActiveAiBlock(
        settings,
        stateJson: '',
        aiModuleEnabled: true,
        now: DateTime.fromMillisecondsSinceEpoch(2000),
      ),
      isNull,
    );
  });
}
