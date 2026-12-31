// 自定义主题编辑页「让 AI 帮忙」区的行为守卫。
//
// AI 路径只打假 http.Client，不打真网；没配提供商时必须**一个请求都不发**；
// 拿到结果只进编辑页草稿（角色覆盖 + 名字 + 开关），主题列表在按「应用」前一条
// 都不写；「撤销 AI 改动」把草稿（含全局音频高亮色）整份拉回生成前。
import 'dart:convert';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi/src/pages/implementations/custom_theme_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

class _RecordingAppModel extends AppModel {
  _RecordingAppModel() : super(testPlatformServices()) {
    themeNotifier = _RecordingAppModelTheme(this);
  }

  final List<CustomThemeEntry> upserts = <CustomThemeEntry>[];
  final List<Color?> audioHighlightWrites = <Color?>[];
}

/// [_RecordingAppModel] 覆写的 [ThemeNotifier] 成员。
class _RecordingAppModelTheme extends Fake implements ThemeNotifier {
  _RecordingAppModelTheme(this._app);

  final _RecordingAppModel _app;

  @override
  List<CustomThemeEntry> get customThemes => const <CustomThemeEntry>[];

  @override
  CustomThemeEntry? customThemeById(String id) => null;

  @override
  CustomThemeEntry? get activeCustomThemeEntry => null;

  @override
  Future<void> upsertCustomTheme(CustomThemeEntry entry) async {
    _app.upserts.add(entry);
  }

  @override
  Future<void> selectCustomTheme(String id) async {}

  @override
  Future<void> setAppThemeKey(String key) async {}

  @override
  Future<void> pickAppThemeKey(String key) async {}

  @override
  ThemeAccentOverrideSource? get activeAccentOverrideSource => null;

  @override
  Future<void> setAudioHighlightColor(Color? color) async {
    _app.audioHighlightWrites.add(color);
  }

  @override
  Color? get audioHighlightColor => null;

  @override
  String get brightnessMode => 'light';

  @override
  bool get isDarkMode => false;

  @override
  bool get einkMode => false;

  // 4c32e76e6e4：编辑页把「纯黑深色背景」开关计入配色缓存键。
  @override
  bool get pureBlackDark => false;

  @override
  Color? get systemPrimaryColor => null;
}

AiProviderConfig _usableProvider() => AiProviderConfig(
  id: 'p1',
  presetId: 'openai',
  name: 'Fake',
  baseUrl: Uri.parse('https://example.invalid/v1'),
  apiKey: 'k',
  model: 'm',
);

http.Response _openAiReply(String content) => http.Response(
  jsonEncode(<String, Object?>{
    'choices': <Object?>[
      <String, Object?>{
        'message': <String, Object?>{'content': content},
      },
    ],
  }),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

Future<Widget> _host(
  WidgetTester tester,
  _RecordingAppModel appModel,
  Widget home,
) async {
  await ensureMemoryPrefs(appModel, tester: tester);
  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
    child: TranslationProvider(
      child: MaterialApp(
        // 与生产根同构：取色器（flutter_colorpicker）的 hex 输入框仍是 SDK 旧
        // Material TextField，靠根上的 LegacyDesignCompatibility（446e7b695a2）。
        builder: (BuildContext context, Widget? child) =>
            LegacyDesignCompatibility(child: child!),
        theme: ThemeData.light(useMaterial3: true),
        home: home,
      ),
    ),
  );
}

final Finder _verticalScrollable = find
    .byWidgetPredicate(
      (Widget w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    )
    .first;

Future<void> _pumpAndRunAi(
  WidgetTester tester,
  _RecordingAppModel appModel, {
  required AiProviderConfig? provider,
  required AiChatClient Function() aiClientFactory,
}) async {
  await tester.pumpWidget(
    await _host(
      tester,
      appModel,
      CustomThemePage(
        resolveAiProvider: () => provider,
        aiClientFactory: aiClientFactory,
      ),
    ),
  );
  await tester.pumpAndSettle();

  final Finder request = find.byKey(
    const ValueKey<String>('custom-theme-ai-request'),
  );
  await _revealUnobscured(tester, request);
  await tester.enterText(request, '暖色纸张，主题色深绿');
  final Finder generate = find.byKey(
    const ValueKey<String>('custom-theme-ai-generate'),
  );
  await _revealUnobscured(tester, generate);
  await tester.tap(generate);
  await tester.pumpAndSettle();
}

/// c981bcf1533 起编辑列表滚到浮动页头与（窄屏）吸顶预览底下：
/// `scrollUntilVisible` 只保证进了视口，目标可能正被页头 / 预览压着，
/// 点下去落在叠放层上。再把它对到视口中下部、露出叠放层之外再点。
Future<void> _revealUnobscured(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(target, 120, scrollable: _verticalScrollable);
  await tester.pumpAndSettle();
  await Scrollable.ensureVisible(tester.element(target.first), alignment: 0.7);
  await tester.pumpAndSettle();
}

Future<void> _tapApply(WidgetTester tester) async {
  final Finder apply = find.byKey(const ValueKey<String>('custom-theme-apply'));
  await _revealUnobscured(tester, apply);
  await tester.tap(apply);
  await tester.pumpAndSettle();
}

String _messageText(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey<String>('custom-theme-ai-message')))
    .data!;

void main() {
  testWidgets('没配 AI 提供商时提示去设置，且一个请求都不发', (WidgetTester tester) async {
    int requests = 0;
    final _RecordingAppModel appModel = _RecordingAppModel();
    await _pumpAndRunAi(
      tester,
      appModel,
      provider: null,
      aiClientFactory: () => AiChatClient(
        feature: AiFeature.customTheme,
        client: MockClient((http.Request request) async {
          requests += 1;
          return _openAiReply('{}');
        }),
      ),
    );

    expect(requests, 0);
    expect(_messageText(tester), t.ai_assist_no_provider);
    expect(
      find.byKey(const ValueKey<String>('custom-theme-ai-undo')),
      findsNothing,
    );
    expect(appModel.upserts, isEmpty);
  });

  testWidgets('假 client 返回 JSON → 颜色 / 名字进草稿，应用后才写进列表', (
    WidgetTester tester,
  ) async {
    final _RecordingAppModel appModel = _RecordingAppModel();
    await _pumpAndRunAi(
      tester,
      appModel,
      provider: _usableProvider(),
      aiClientFactory: () => AiChatClient(
        feature: AiFeature.customTheme,
        client: MockClient(
          (http.Request request) async => _openAiReply(
            '{"explanation":"暖纸配深绿",'
            '"name":"暖纸",'
            '"colors":{"accent":"#2E7D32","readerBackground":"#faf6ef",'
            '"readerText":"#3b2f2f","surface":"#80fffbf5","bogus":"#000000"}}',
          ),
        ),
      ),
    );

    expect(_messageText(tester), t.theme_ai_applied);
    expect(find.text('暖纸配深绿'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('custom-theme-ai-undo')),
      findsOneWidget,
    );
    // 名字进了 hero 标题；主题列表在按「应用」前一条都没写。
    // hero 在列表最上面（2026-10 M3E 重设计），滚回顶部再看。
    // 直接回到顶：视口中心正压在吸顶预览上，拖拽会落在预览而不是列表上。
    tester.state<ScrollableState>(_verticalScrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('custom-theme-name')),
        matching: find.text('暖纸'),
      ),
      findsOneWidget,
    );
    expect(appModel.upserts, isEmpty);
    // AI 没给音频高亮色：全局偏好保持原值（null），没有被清成别的。
    expect(appModel.audioHighlightWrites, <Color?>[null]);

    await _tapApply(tester);
    final CustomThemeEntry saved = appModel.upserts.single;
    expect(saved.name, '暖纸');
    expect(saved.seed, 0xFF2E7D32);
    expect(saved.primaryColor, 0xFF2E7D32, reason: 'AI 选的主题色钉死为 primary');
    expect(saved.bgColor, 0xFFFAF6EF);
    expect(saved.fontColor, 0xFF3B2F2F);
    expect(saved.surfaceColor, 0xFFFFFBF5, reason: '界面底色不允许透明度');
    expect(saved.linkColor, isNull, reason: '没给的角色继续跟随主题');
  });

  testWidgets('「撤销 AI 改动」把草稿拉回生成前', (WidgetTester tester) async {
    final _RecordingAppModel appModel = _RecordingAppModel();
    await _pumpAndRunAi(
      tester,
      appModel,
      provider: _usableProvider(),
      aiClientFactory: () => AiChatClient(
        feature: AiFeature.customTheme,
        client: MockClient(
          (http.Request request) async => _openAiReply(
            '{"colors":{"accent":"#2E7D32","audioHighlight":"#40ffeb3b"}}',
          ),
        ),
      ),
    );
    expect(appModel.audioHighlightWrites.last, const Color(0x40FFEB3B));

    final Finder undo = find.byKey(
      const ValueKey<String>('custom-theme-ai-undo'),
    );
    await _revealUnobscured(tester, undo);
    await tester.tap(undo);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('custom-theme-ai-undo')),
      findsNothing,
    );
    expect(appModel.audioHighlightWrites.last, isNull, reason: '音频高亮色也撤回');

    await _tapApply(tester);
    final CustomThemeEntry saved = appModel.upserts.single;
    expect(saved.seed, kCustomThemeDefaultSeed);
    expect(saved.primaryColor, kCustomThemeDefaultSeed);
    expect(saved.sentenceAudioHighlightColor, isNull);
  });

  testWidgets('AI 回复解析不出结构 → 提示空结果，草稿不动', (WidgetTester tester) async {
    final _RecordingAppModel appModel = _RecordingAppModel();
    await _pumpAndRunAi(
      tester,
      appModel,
      provider: _usableProvider(),
      aiClientFactory: () => AiChatClient(
        feature: AiFeature.customTheme,
        client: MockClient(
          (http.Request request) async => _openAiReply('I cannot do that.'),
        ),
      ),
    );
    expect(_messageText(tester), t.ai_assist_empty);
    expect(
      find.byKey(const ValueKey<String>('custom-theme-ai-undo')),
      findsNothing,
    );
    expect(appModel.audioHighlightWrites, isEmpty);
  });
}
