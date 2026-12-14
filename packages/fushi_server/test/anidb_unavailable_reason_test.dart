import 'dart:io';

import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';
import 'package:fushi_server/src/commands/video_commands.dart';
import 'package:test/test.dart';

void main() {
  const AnidbUdpConfig complete = AnidbUdpConfig(
    username: 'user_1',
    password: 'pw',
    apiKey: 'key',
    clientName: 'fushi',
    clientVersion: 1,
  );

  test('配齐时可用，原因为 null', () {
    expect(aniDbUnavailableReason(complete), isNull);
  });

  test('缺项逐项来自 credentialGaps，顺序与之一致', () {
    const AnidbUdpConfig empty = AnidbUdpConfig(
      username: '',
      password: '',
      apiKey: '',
      clientName: 'fushi',
      clientVersion: 1,
    );
    final String reason = aniDbUnavailableReason(empty)!;
    expect(empty.credentialGaps, <AnidbUdpCredentialGap>[
      AnidbUdpCredentialGap.username,
      AnidbUdpCredentialGap.password,
      AnidbUdpCredentialGap.apiKey,
    ]);
    final int u = reason.indexOf('AniDB 用户名');
    final int p = reason.indexOf('AniDB 密码');
    final int k = reason.indexOf('AniDB UDP API Key');
    if (u >= 0) {
      expect(u < p && p < k, isTrue);
    } else {
      expect(reason.indexOf('an AniDB username') >= 0, isTrue);
    }
  });

  test('非法客户端身份映射为 client 缺项', () {
    const AnidbUdpConfig bad = AnidbUdpConfig(
      username: 'user_1',
      password: 'pw',
      apiKey: 'key',
      clientName: 'Bad',
      clientVersion: 1,
    );
    expect(bad.credentialGaps, <AnidbUdpCredentialGap>[
      AnidbUdpCredentialGap.client,
    ]);
    expect(aniDbUnavailableReason(bad), isNotNull);
  });

  test('守卫：AniDB 凭据正则只许出现在 engine 的 anidb_udp_file_client.dart', () {
    final Directory server = Directory('lib');
    for (final FileSystemEntity f in server.listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final String text = f.readAsStringSync();
      expect(
        text.contains(r'^[a-z]{4,16}$') || text.contains(r'^[a-zA-Z0-9_-]+$'),
        isFalse,
        reason: '${f.path} 自备了 AniDB 凭据判据，应改用 credentialGaps',
      );
    }
  });
}
