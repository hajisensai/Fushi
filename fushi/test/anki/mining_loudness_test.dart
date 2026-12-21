import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/mining_loudness.dart';

void main() {
  test('linear gain respects loudness target and true peak ceiling', () {
    expect(
      miningLoudnessGainDb('{"input_i":"-24.00","input_tp":"-12.00"}', -19),
      5,
    );
    expect(
      miningLoudnessGainDb('{"input_i":"-24.00","input_tp":"-3.00"}', -19),
      1,
    );
    expect(
      miningLoudnessGainDb('{"input_i":"-10.00","input_tp":"-0.10"}', -19),
      -9,
    );
  });
  test('silence and very short clips remain unchanged', () {
    expect(
      miningLoudnessGainDb('{"input_i":"-inf","input_tp":"-inf"}', -19),
      isNull,
    );
    expect(
      miningLoudnessGainDb('{"input_i":"-inf","input_tp":"-3.00"}', -19),
      isNull,
    );
    expect(() => miningLoudnessGainDb('', -19), throwsFormatException);
  });
}
