import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_handlebar_picker.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_anki/fushi_anki.dart';

import '../../tool/i18n_source.dart';

/// TODO-843：占位符友好标签映射守卫。
///
/// picker 现在显示本地化友好标签（接 `t.handlebar_*`），但写进 fieldMappings 的仍是
/// 字面量。本测试锁定：coreOptions 里每个非 `-` 字面量都有友好标签（无漏接），未知 /
/// 动态占位符按规则回退，绝不返回空白。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  test('every coreOptions literal maps to a non-literal friendly label', () {
    for (final String option in AnkiHandlebarOptions.coreOptions) {
      if (option == '-') continue;
      final String label = ankiHandlebarLabel(option);
      expect(label, isNotEmpty, reason: 'no label for $option');
      expect(
        label,
        isNot(equals(option)),
        reason:
            '$option still shows the raw literal — friendly label not wired',
      );
    }
  });

  test('{video-clip} keeps its label but is marked deprecated', () {
    expect(
      ankiHandlebarLabel('{video-clip}'),
      t.handlebar_deprecated_label(label: t.handlebar_video_clip),
    );
  });

  test('{book-cover} keeps its label but is marked deprecated', () {
    expect(
      ankiHandlebarLabel('{book-cover}'),
      t.handlebar_deprecated_label(label: t.handlebar_book_cover),
    );
  });

  test('retired {sasayaki-audio} falls back to the raw literal', () {
    // 句子音频旧别名已退役（载入期迁移改写为 {sentence-audio}，i18n key 已删）：
    // ankiHandlebarLabel 走 default 分支原样返回字面量，不再有专属标签。
    expect(ankiHandlebarLabel('{sasayaki-audio}'), '{sasayaki-audio}');
  });

  test('{card-image} maps to t.handlebar_card_image (TODO-1298)', () {
    expect(ankiHandlebarLabel('{card-image}'), t.handlebar_card_image);
  });

  test('canonical keys are never marked deprecated', () {
    // 新键（含刚接管 {book-cover} 的 {card-image}）不该带弃用标注。
    final Map<String, String> canonical = <String, String>{
      '{card-image}': t.handlebar_card_image,
      '{sentence-audio}': t.handlebar_sentence_audio,
      '{sentence}': t.handlebar_sentence,
      '{audio}': t.handlebar_audio,
    };
    canonical.forEach((String option, String expected) {
      expect(
        AnkiHandlebarOptions.deprecatedAliases.contains(option),
        isFalse,
        reason: '$option 是新键，不该进 deprecatedAliases',
      );
      expect(ankiHandlebarLabel(option), expected);
    });
  });

  test('every deprecated alias still has a real label under the marker', () {
    for (final String alias in AnkiHandlebarOptions.deprecatedAliases) {
      final String label = ankiHandlebarLabel(alias);
      expect(label, isNotEmpty);
      expect(label, isNot(equals(alias)), reason: '$alias 不该退化成裸字面量');
      expect(
        label,
        isNot(equals(t.handlebar_deprecated_label(label: ''))),
        reason: '$alias 只剩弃用标记、丢了本体标签',
      );
    }
  });

  test('unknown placeholder falls back to the raw literal', () {
    expect(ankiHandlebarLabel('{bogus}'), '{bogus}');
  });

  test('{single-glossary-<dict>} falls back to the dictionary name', () {
    expect(ankiHandlebarLabel('{single-glossary-広辞苑}'), '広辞苑');
  });

  // 反馈 LEPeka3Y1s：主释义按「长按选中 → 划选所在 → 第一本」取，说明里漏了划选。
  test('主释义类占位符的说明写明划选文字也算选中词典，且全部语言都有译文', () {
    final Map<String, String> en = appI18nTable('en');
    for (final String key in <String>[
      'handlebar_glossary_first',
      'handlebar_glossary_first_n',
      'handlebar_selected_glossary',
      'handlebar_glossary_first_hint',
      'handlebar_popup_selection_hint',
    ]) {
      for (final String locale in appI18nLocales()) {
        final String value = appI18nTable(locale)[key]!;
        if (locale != 'en') {
          expect(value, isNot(en[key]), reason: '$locale $key 没翻译');
        }
        if (key == 'handlebar_glossary_first_hint') {
          expect(value, contains('{single-glossary-'), reason: locale);
        }
      }
    }
    final Map<String, String> zh = appI18nTable('zh-CN');
    expect(zh['handlebar_glossary_first'], contains('划选'));
    expect(zh['handlebar_glossary_first_n'], contains('划选'));
    expect(zh['handlebar_selected_glossary'], contains('划选'));
    expect(
      ankiHandlebarNote('{glossary-first}'),
      t.handlebar_glossary_first_hint,
    );
    expect(
      ankiHandlebarNote('{popup-selection-html}'),
      t.handlebar_popup_selection_hint,
    );
    expect(ankiHandlebarNote('{expression}'), isNull);
  });
}
