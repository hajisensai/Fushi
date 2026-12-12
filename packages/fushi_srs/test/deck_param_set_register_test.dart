// 牌组视图里的参数组寄存器（f6 / f7）是内核原样透传的库内数据：坏形状按没写，不让整个牌组物化失败。
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

Map<String, Object?> _view(Object? f6, Object? f7) => <String, Object?>{
  'r': const <Object?>[],
  'v': <String, Object?>{
    'nm': 'Deck',
    'np': 20,
    'rp': 200,
    'ret': 0.9,
    'mi': 36500,
    'ca': 1,
    'f6': f6,
    'f7': f7,
  },
};

void main() {
  test('f6 的 params 混进 null / 字符串、n 写成 3.0：牌组视图照常返回，坏项按没写', () {
    final SrsDeckView deck = srsDeckViewOfKernel(
      'd1',
      const <SrsEditItem>[],
      _view(<String, Object?>{
        'params': <Object?>[1, null, 'x', 2.5],
        'n': 3.0,
        'rev': 7,
        'at': 'yesterday',
        'logLoss': '0.3',
      }, null),
    );
    final SrsParamSet? fsrs6 = deck.fsrs6;
    expect(fsrs6, isNotNull);
    expect(fsrs6!.params, <double>[1, 2.5]);
    expect(fsrs6.trainCount, 0);
    expect(fsrs6.algorithmRev, isNull);
    expect(fsrs6.optimizedAt, isNull);
    expect(fsrs6.logLoss, isNull);
    expect(deck.fsrs7, isNull);
  });

  test('f6 整个不是对象（数组）、f7 的 params 不是数组：退化成 null / 空参数', () {
    final SrsDeckView deck = srsDeckViewOfKernel(
      'd1',
      const <SrsEditItem>[],
      _view(<Object?>[1, 2], <String, Object?>{'params': 'bad', 'n': 4}),
    );
    expect(deck.fsrs6, isNull);
    expect(deck.fsrs7!.params, isEmpty);
    expect(deck.fsrs7!.trainCount, 4);
  });

  test('形状正确的寄存器原样读出', () {
    final SrsParamSet set = SrsParamSet.fromValue(<String, Object?>{
      'params': <Object?>[0.1, 2],
      'rev': 'r1',
      'at': 10,
      'n': 5,
      'logLoss': 0.25,
    })!;
    expect(set.params, <double>[0.1, 2]);
    expect(set.algorithmRev, 'r1');
    expect(set.optimizedAt, 10);
    expect(set.trainCount, 5);
    expect(set.logLoss, 0.25);
  });
}
