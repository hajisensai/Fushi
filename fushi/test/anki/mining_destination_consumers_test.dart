// 制卡目标的各个消费方该读哪个 getter（架构重构 K2 拍板语义）：卡真落进本机复习
// （landsInLocalReview）与「复习在 Fushi 复习里」（reviewsInFushi）只在「制卡到已配对设备」开着、
// 本机挖词目标是复习时（PairedHostDestination(reviewsInFushi: true)）分岔。这里用这个分岔点逐个
// 钉住：弹窗 ↗、设置 schema 的 Anki 专属项、制卡设置正文的复习分组、小组件 provider。把任一
// 消费方的 getter 换成另一个，这里就红。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/anki_settings_page.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi/src/platform/widget_snapshot.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi_engine/mining/mining_destination.dart';

void main() {
  const PairedHostDestination pairedReview = PairedHostDestination(
    reviewsInFushi: true,
  );
  const PairedHostDestination pairedAnki = PairedHostDestination(
    reviewsInFushi: false,
  );

  test('弹窗 ↗：只在卡落进本机复习时打开复习笔记', () {
    expect(popupOpensReviewNote(const ReviewDestination()), isTrue);
    expect(popupOpensReviewNote(const AnkiDestination()), isFalse);
    // 转发给已配对设备：保留「在 Anki 中打开」。
    expect(popupOpensReviewNote(pairedReview), isFalse);
    expect(popupOpensReviewNote(pairedAnki), isFalse);
  });

  test('设置 › 制卡：Anki 专属项只在卡落进本机复习时隐藏', () {
    expect(cardCreationHidesAnkiOnlyItems(const ReviewDestination()), isTrue);
    expect(cardCreationHidesAnkiOnlyItems(const AnkiDestination()), isFalse);
    expect(cardCreationHidesAnkiOnlyItems(pairedReview), isFalse);
    expect(cardCreationHidesAnkiOnlyItems(pairedAnki), isFalse);
  });

  test('制卡设置正文：分段行读挖词目标，复习分组只在落本机复习时展开', () {
    expect(ankiSettingsReviewLayoutFor(const ReviewDestination()), (
      targetRowSelectsReview: true,
      showsReviewSection: true,
    ));
    expect(ankiSettingsReviewLayoutFor(const AnkiDestination()), (
      targetRowSelectsReview: false,
      showsReviewSection: false,
    ));
    expect(ankiSettingsReviewLayoutFor(pairedReview), (
      targetRowSelectsReview: true,
      showsReviewSection: false,
    ));
    expect(ankiSettingsReviewLayoutFor(pairedAnki), (
      targetRowSelectsReview: false,
      showsReviewSection: false,
    ));
  });

  test('小组件：复习在 Fushi 复习里就读 Fushi 的数（含转发给已配对设备）', () {
    expect(
      widgetSrsProviderFor(const ReviewDestination()),
      WidgetSrsProvider.fushi,
    );
    expect(
      widgetSrsProviderFor(const AnkiDestination()),
      WidgetSrsProvider.anki,
    );
    expect(widgetSrsProviderFor(pairedReview), WidgetSrsProvider.fushi);
    expect(widgetSrsProviderFor(pairedAnki), WidgetSrsProvider.anki);
  });
}
