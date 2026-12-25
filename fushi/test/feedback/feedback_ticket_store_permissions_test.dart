// 反馈单文件与排行榜私钥同一口径：先收紧到 0600 再写内容（BUG-6492）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/feedback/feedback_store.dart';

import '../helpers/pre_write_mode_spy.dart';

void main() {
  test('反馈单写下去的那一刻文件已经是 0600', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'fushi_feedback_mode_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    final PreWriteModeSpy spy = PreWriteModeSpy(root);
    final FeedbackTicketStore store = FeedbackTicketStore(root);
    await IOOverrides.runWithIOOverrides(
      () => store.write(const <FeedbackTicket>[]),
      spy,
    );
    expect(spy.modesBeforeWrite, <int?>[0x180]);
    expect(File(store.file.path).statSync().mode & 0x1ff, 0x180);
    expect(await store.read(), isEmpty);
  }, testOn: '!windows');
}
