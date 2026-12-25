import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/mining/popup_mining_scheme_summary.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show AnkiDeck, AnkiSettings, BaseAnkiRepository, CardType;

/// 额外制卡按钮「做什么」的文字：设置列表行的说明与查词弹窗按钮的提示共用这一份
/// （拍板台 pr5389b）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));
  tearDown(() => LocaleSettings.setLocale(AppLocale.en));

  const PopupMiningScheme full = PopupMiningScheme(
    id: 'a',
    label: '音频卡',
    deckName: '日语学习::挖词::听力',
    noteTypeName: 'Fushi 卡片',
    cardType: CardType.audio,
    fieldTemplates: <String, String>{'例句': '{sentence}', '提示': ''},
    omitImage: true,
  );
  const PopupMiningScheme plain = PopupMiningScheme(id: 'p', label: '备用');

  test('分行：只列单独设了的项，标签各自一格；牌组总有一行', () {
    expect(popupMiningSchemeRows(full), <({String label, String value})>[
      (label: t.anki_note_type, value: 'Fushi 卡片'),
      (
        label: t.popup_mining_scheme_card_type,
        value: cardTypeLabel(CardType.audio),
      ),
      (label: t.popup_mining_scheme_fields_changed, value: '例句、提示'),
      (label: t.popup_mining_scheme_media, value: '不要卡图'),
    ]);
    expect(popupMiningSchemeRows(plain), isEmpty);
    expect(popupMiningSchemeTipJson(plain)['deck'], <String, Object?>{
      'value': '',
      'note': '跟随设置',
    });
    expect(popupMiningSchemeTipJson(full)['deck'], <String, Object?>{
      'value': '日语学习 › 挖词 › 听力',
      'note': '',
    });
  });

  test('改写字段最多列 3 个，其余写总数', () {
    const PopupMiningScheme many = PopupMiningScheme(
      id: 'm',
      label: 'M',
      fieldTemplates: <String, String>{'甲': '', '乙': '', '丙': '', '丁': ''},
      omitAudio: true,
      omitImage: true,
    );
    expect(
      popupMiningSchemeRows(
        many,
      ).map((({String label, String value}) r) => r.value),
      <String>['甲、乙、丙等 4 个', '不要句子音频、不要卡图'],
    );
  });

  test('设置列表行：同一份数据一行写完，跟随设置的牌组注明', () {
    expect(
      popupMiningSchemeLine(full, PopupMiningSchemeDeck.unresolved(full)),
      '日语学习 › 挖词 › 听力 · Fushi 卡片 · ${cardTypeLabel(CardType.audio)}'
      ' · 改写例句、提示 · 不要卡图',
    );
    expect(
      popupMiningSchemeLine(
        plain,
        const PopupMiningSchemeDeck(name: '日语学习::挖词', inherited: true),
      ),
      '日语学习 › 挖词（跟随设置）',
    );
    expect(
      popupMiningSchemeLine(plain, PopupMiningSchemeDeck.unresolved(plain)),
      '跟随设置',
    );
  });

  test('点按先打开高级制卡：列表行与按钮提示都写出来', () {
    const PopupMiningScheme advanced = PopupMiningScheme(
      id: 'v',
      label: '先调整',
      omitImage: true,
      openAdvanced: true,
    );
    expect(
      popupMiningSchemeLine(
        advanced,
        PopupMiningSchemeDeck.unresolved(advanced),
      ),
      '跟随设置 · 不要卡图 · 点按先打开高级制卡',
    );
    expect(popupMiningSchemeTipJson(advanced)['rows'], <Map<String, Object?>>[
      <String, Object?>{'label': '媒体', 'value': '不要卡图'},
      <String, Object?>{'label': '制卡前', 'value': '点按先打开高级制卡'},
    ]);
  });

  test('牌组按真正制卡的落点答：点名的找不到时是回落的那个', () async {
    final PopupHeaderButtonsConfig config = PopupHeaderButtonsConfig.defaults
        .withScheme(plain)
        .withScheme(full);
    final _Repo repo = _Repo();
    Future<Map<String, Object?>> ask({bool paired = false}) =>
        popupMiningSchemeDecksBridgeReply(
          config: config,
          repository: repo,
          pairedHost: paired,
        );
    expect(await ask(), <String, Object?>{
      plain.slot: <String, Object?>{'value': '默认', 'note': '跟随设置'},
      full.slot: <String, Object?>{'value': '默认', 'note': ''},
    });
    repo.decks.add(const AnkiDeck(id: 2, name: '日语学习::挖词::听力'));
    expect((await ask())[full.slot], <String, Object?>{
      'value': '日语学习 › 挖词 › 听力',
      'note': '',
    });
  });

  test('转发给已配对设备且没点名牌组：说明由那台设备决定', () {
    const PopupMiningSchemeDeck deck = PopupMiningSchemeDeck(
      name: null,
      inherited: true,
      pairedHost: true,
    );
    expect(deck.value, '由已配对设备决定');
    expect(deck.note, isEmpty);
  });
}

class _Repo extends BaseAnkiRepository {
  final List<AnkiDeck> decks = <AnkiDeck>[const AnkiDeck(id: 1, name: '默认')];

  @override
  Future<AnkiSettings> loadSettings() async => AnkiSettings(
    availableDecks: decks,
    selectedDeckId: 1,
    selectedDeckName: '默认',
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
