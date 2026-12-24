import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/mining/popup_mining_scheme_summary.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi_anki/fushi_anki.dart' show CardType;

/// 额外制卡按钮「做什么」的文字：设置列表行的说明与查词弹窗按钮的悬停提示共用这一份。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('只列与当前设置不同的项，按卡组 · 笔记类型 · 卡型 · 字段 · 不要音频 / 图片', () {
    const PopupMiningScheme scheme = PopupMiningScheme(
      id: 'a',
      label: 'Audio',
      deckName: 'Listening',
      noteTypeName: 'Lapis',
      cardType: CardType.audio,
      fieldTemplates: <String, String>{'Sentence': '{sentence}'},
      omitImage: true,
    );
    expect(popupMiningSchemeDetails(scheme), <String>[
      'Listening',
      'Lapis',
      cardTypeLabel(CardType.audio),
      t.popup_mining_scheme_summary_fields(count: 1),
      t.popup_mining_scheme_omit_image,
    ]);
    expect(
      popupMiningSchemeTipDetails(scheme),
      popupMiningSchemeDetails(scheme).join(' · '),
    );
  });

  test('全跟随设置：没有说明', () {
    const PopupMiningScheme plain = PopupMiningScheme(id: 'p', label: 'P');
    expect(popupMiningSchemeDetails(plain), isEmpty);
    expect(popupMiningSchemeTipDetails(plain), isEmpty);
  });
}
