// BUG-5994：随包 Mozilla 根快照的完整性与时效。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:test/test.dart';

/// 快照最长可用天数。Mozilla 每年会撤掉 / 新增若干根（撤掉的是被判不可信的 CA），快照
/// 太旧就等于继续信任已被撤销的 CA、且不认新根。到期判红，按提示一条命令重建。
const int kMaxSnapshotAgeDays = 540;

void main() {
  test('快照正文与记下的 SHA-256 一致（没人手改过）', () {
    expect(
      sha256.convert(utf8.encode(kMozillaRootsPem)).toString(),
      kMozillaRootsSha256,
      reason:
          'mozilla_roots_snapshot.dart 是生成文件，不手改：'
          'cd packages/fushi_net_trust && dart run tool/update_mozilla_roots.dart',
    );
  });

  test('证书个数与记下的一致，且是完整的根集合量级', () {
    expect(
      '-----BEGIN CERTIFICATE-----'.allMatches(kMozillaRootsPem).length,
      kMozillaRootsCertificateCount,
    );
    expect(kMozillaRootsCertificateCount, greaterThanOrEqualTo(100));
  });

  test('含报告里那条链的根与常用主流根', () {
    for (final String label in <String>[
      // github.com：Sectigo E46 → USERTrust ECC（BUG-5994 用户机器缺的那一个）。
      'USERTrust ECC Certification Authority',
      'USERTrust RSA Certification Authority',
      'ISRG Root X1',
      'DigiCert Global Root G2',
      'Starfield Services Root Certificate Authority - G2',
    ]) {
      expect(kMozillaRootsPem, contains('\n$label\n'), reason: '快照缺 $label');
    }
  });

  test('快照能被 BoringSSL 整份解析成信任根', () {
    expect(
      () => addTrustRootsPem(
        SecurityContext(withTrustedRoots: false),
        kMozillaRootsPem,
      ),
      returnsNormally,
    );
  });

  test('快照没有过期（超过 $kMaxSnapshotAgeDays 天就重建）', () {
    final int ageDays = DateTime.now()
        .toUtc()
        .difference(kMozillaRootsAsOf)
        .inDays;
    expect(
      ageDays,
      lessThanOrEqualTo(kMaxSnapshotAgeDays),
      reason:
          'Mozilla 根快照已有 $ageDays 天（数据日期 $kMozillaRootsAsOf）。重建：'
          'cd packages/fushi_net_trust && dart run tool/update_mozilla_roots.dart',
    );
  });
}
