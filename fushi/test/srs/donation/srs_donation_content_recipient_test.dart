// 捐赠内容的收件人公钥（srs_donation_content_recipient.dart）：没提交时为 null、内容上传整体不可用；提交了就必须是
// Rust 内核认得的 X25519 age 收件人（不是私钥、不是别的格式），加密出的是 age 文件。
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine;

void main() {
  test('app 内收件人公钥：null = 不可用；非 null 就必须能加密出 age 文件', () {
    const String? recipient = kSrsDonationContentRecipient;
    if (recipient == null) {
      // 训练账户的密钥还没生成：页面显示「暂不可用」（srs_donation_widgets_test.dart 覆盖）。
      return;
    }
    expect(recipient, startsWith('age1'));
    expect(recipient.trim(), recipient, reason: '原样写 recipient.txt 的那一行，不带空白');
    final Uint8List sealed = FfiFsrsEngine.ageEncrypt(
      recipient,
      Uint8List.fromList(<int>[1, 2, 3]),
    );
    expect(
      String.fromCharCodes(sealed.sublist(0, 21)),
      'age-encryption.org/v1',
    );
  });
}
