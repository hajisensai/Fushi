import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/srs_answer_timer.dart';

void main() {
  late int now;
  late SrsAnswerTimer timer;

  setUp(() {
    now = 1000;
    timer = SrsAnswerTimer(nowMs: () => now);
  });

  test('翻面前用时定格在翻面那一刻，总用时走到评分', () {
    timer.startCard();
    now += 3000;
    timer.flip();
    now += 2000;
    expect(timer.questionMs, 3000);
    expect(timer.totalMs, 5000);
    timer.finish();
    now += 9000;
    expect(timer.questionMs, 3000);
    expect(timer.totalMs, 5000, reason: '评分后读数不再走');
  });

  test('翻面前切走：两块表都停，回来接着走', () {
    timer.startCard();
    now += 1000;
    timer.setMayRun(false);
    now += 60000;
    expect(timer.running, isFalse);
    timer.setMayRun(true);
    now += 2000;
    timer.flip();
    now += 500;
    timer.finish();
    expect(timer.questionMs, 3000);
    expect(timer.totalMs, 3500);
  });

  test('翻面后切走：只少算总用时，翻面前用时不变', () {
    timer.startCard();
    now += 4000;
    timer.flip();
    now += 1000;
    timer.setMayRun(false);
    now += 30000;
    timer.setMayRun(true);
    now += 1000;
    timer.finish();
    expect(timer.questionMs, 4000);
    expect(timer.totalMs, 6000);
  });

  test('出题时已在后台：回前台才起表', () {
    timer.setMayRun(false);
    timer.startCard();
    now += 10000;
    expect(timer.totalMs, 0);
    timer.setMayRun(true);
    now += 1500;
    expect(timer.totalMs, 1500);
    expect(timer.questionMs, 1500);
  });

  test('换卡清零；重复翻面不重置；没出题时不走', () {
    now += 5000;
    expect(timer.running, isFalse);
    timer.startCard();
    now += 2000;
    timer.flip();
    now += 1000;
    timer.flip();
    expect(timer.questionMs, 2000);
    timer.finish();
    timer.startCard();
    expect(timer.totalMs, 0);
    expect(timer.questionMs, 0);
    now += 700;
    expect(timer.totalMs, 700);
  });
}
