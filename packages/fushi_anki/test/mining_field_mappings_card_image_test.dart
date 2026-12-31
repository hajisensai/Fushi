import 'package:fushi_anki/fushi_anki.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  bool consumes(Map<String, String> byField) => MiningFieldMappings(
    store: MiningCardStore.anki,
    byField: byField,
  ).consumesCardImage;

  test('字段引用卡片图片（含前后有别的内容）→ 要图片', () {
    expect(consumes(<String, String>{'Picture': '{card-image}'}), isTrue);
    expect(
      consumes(<String, String>{'Back': '{sentence}<br>{card-image}'}),
      isTrue,
    );
  });

  test('没有字段引用卡片图片 → 不要', () {
    expect(
      consumes(<String, String>{
        'Word': '{expression}',
        'Audio': '{sentence-audio}',
      }),
      isFalse,
    );
    expect(consumes(const <String, String>{}), isFalse);
  });
}
