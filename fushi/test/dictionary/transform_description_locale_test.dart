// BUG-2038：界面语言标签 → 译文资产候选名的解析顺序。
//
// 17 种界面语言里有 `zh-CN` / `zh-HK` / `pt-BR` 这种带地区的标签，译文资产按需要
// 可以只放语言级的一份（`zh.json`），所以解析必须是「完整标签 → 仅语言」两级。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/dictionary/transform_description_locale.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(TransformDescriptionCatalog.clear);

  // 反馈 7IckviGExW：走真实 rootBundle 装载打进包里的 ja.json，再换回英文。
  test('日语界面装载日语译文，切到英文立即回落原文', () async {
    const DeinflectionTag polite = (
      name: 'causative',
      description:
          'Polite conjugation of verbs and adjectives.\n'
          'Usage: Attach ます to the continuative form (連用形) of verbs.',
    );
    await applyTransformDescriptionLocale('ja');
    expect(TransformDescriptionCatalog.localeTag, 'ja');
    expect(localizeDeinflectionTags(<DeinflectionTag>[polite]).single, (
      name: '使役形',
      description: '丁寧形を作る活用。\n用法：動詞の連用形に「ます」を付ける。',
    ));

    await applyTransformDescriptionLocale('en');
    expect(TransformDescriptionCatalog.localeTag, isNull);
    expect(localizeDeinflectionTags(<DeinflectionTag>[polite]).single, polite);
  });

  test('Hindi locale loads hi.json directly and for hi-IN', () async {
    const DeinflectionTag polite = (
      name: 'causative',
      description:
          'Polite conjugation of verbs and adjectives.\n'
          'Usage: Attach ます to the continuative form (連用形) of verbs.',
    );
    await applyTransformDescriptionLocale('hi');
    expect(TransformDescriptionCatalog.localeTag, 'hi');
    expect(localizeDeinflectionTags(<DeinflectionTag>[polite]).single, (
      name: 'प्रेरणार्थक',
      description:
          'क्रियाओं और विशेषणों का विनम्र रूपांतरण।\n'
          'प्रयोग: क्रियाओं के सातत्य रूप (連用形) के साथ ます जोड़ें।',
    ));

    TransformDescriptionCatalog.clear();
    await applyTransformDescriptionLocale('hi-IN');
    expect(TransformDescriptionCatalog.localeTag, 'hi');
    expect(
      localizeDeinflectionTags(<DeinflectionTag>[polite]).single.name,
      'प्रेरणार्थक',
    );
  });

  test('带地区的标签先找完整标签，再回落到语言级', () {
    expect(transformDescriptionLocaleCandidates('zh-CN'), <String>[
      'zh-CN',
      'zh',
    ]);
    expect(transformDescriptionLocaleCandidates('pt-BR'), <String>[
      'pt-BR',
      'pt',
    ]);
  });

  test('纯语言标签只有一个候选', () {
    expect(transformDescriptionLocaleCandidates('ja'), <String>['ja']);
  });

  test('容忍 Locale.toString() 的下划线写法', () {
    expect(transformDescriptionLocaleCandidates('zh_CN'), <String>[
      'zh-CN',
      'zh',
    ]);
  });

  test('空标签不产生候选（避免去加载 .json 这种路径）', () {
    expect(transformDescriptionLocaleCandidates(''), isEmpty);
    expect(transformDescriptionLocaleCandidates('   '), isEmpty);
  });
}
