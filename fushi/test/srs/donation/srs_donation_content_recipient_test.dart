// 捐赠内容的收件人公钥（srs_donation_content_recipient.dart）：没提交时为 null、内容上传整体不可用；提交了就必须是
// 原生后量子 age 收件人 `age1pq1…`（不是私钥、不是经典 X25519 或别的格式），Rust 内核能用它加密出 age 文件。
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show FfiFsrsEngine, SrsAgeRecipientException;

/// 规范的后量子收件人形状：小写 HRP `age1pq` + bech32 数据部分，无空白。
final RegExp _pqRecipient = RegExp(r'^age1pq1[02-9ac-hj-np-z]+$');

void main() {
  test('app 内收件人公钥：null = 不可用；非 null 就必须是后量子收件人且能加密出 age 文件', () {
    const String? recipient = kSrsDonationContentRecipient;
    if (recipient == null) {
      // 训练账户的后量子密钥还没生成：页面显示「暂不可用」（srs_donation_widgets_test.dart 覆盖）。
      return;
    }
    expect(
      recipient,
      matches(_pqRecipient),
      reason:
          '只能是原生后量子收件人 age1pq1…（原样写 recipient.txt 的那一行，不带空白）；经典 X25519 age1… 不收',
    );
    final Uint8List sealed = FfiFsrsEngine.ageEncrypt(
      recipient,
      Uint8List.fromList(<int>[1, 2, 3]),
    );
    expect(
      String.fromCharCodes(sealed.sublist(0, 21)),
      'age-encryption.org/v1',
    );
  });

  test('内核拒收经典 X25519 收件人（常量写成 X25519 也加密不出来）', () {
    // age 规范示例里的 X25519 公钥：合法的经典收件人，但不是后量子。
    const String x25519 =
        'age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p';
    expect(x25519, isNot(matches(_pqRecipient)));
    expect(
      () => FfiFsrsEngine.ageEncrypt(x25519, Uint8List.fromList(<int>[1])),
      throwsA(isA<SrsAgeRecipientException>()),
    );
  });
}
