import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/utils/misc/sha256_digest.dart';
import 'package:test/test.dart';

Map<String, dynamic> _release(
  String tag, {
  bool prerelease = false,
  bool draft = false,
}) => <String, dynamic>{
  'tag_name': tag,
  'prerelease': prerelease,
  'draft': draft,
};

void main() {
  group('normalizeSha256Digest（app / server / 推荐包共用）', () {
    test('剥 sha256: 前缀、转小写、去空白', () {
      final String hex = 'A' * 64;
      expect(normalizeSha256Digest('sha256:$hex'), 'a' * 64);
      expect(normalizeSha256Digest('  $hex  '), 'a' * 64);
      expect(normalizeSha256Digest('SHA256:$hex'), 'a' * 64);
    });

    test('不是 64 位 hex / 不是字符串 → null', () {
      expect(normalizeSha256Digest('sha256:abc'), isNull);
      expect(normalizeSha256Digest(42), isNull);
      expect(normalizeSha256Digest(null), isNull);
      expect(isSha256Hex('a' * 64), isTrue);
      expect(isSha256Hex('A' * 64), isFalse);
    });
  });

  group('releaseTrackOf：app 仓', () {
    test('正式版 / beta / 带提交号的 debug', () {
      expect(releaseTrackOf(_release('v3.4.0')), UpdateChannel.stable);
      expect(
        releaseTrackOf(_release('v3.4.0-beta.12', prerelease: true)),
        UpdateChannel.beta,
      );
      expect(
        releaseTrackOf(_release('v3.4.0-debug.12+abcdef0', prerelease: true)),
        UpdateChannel.debug,
      );
    });

    test('草稿、资产仓、标记与 tag 形状不符 → 不属于任何轨', () {
      expect(releaseTrackOf(_release('v3.4.0', draft: true)), isNull);
      expect(releaseTrackOf(_release('vendored-binaries')), isNull);
      expect(releaseTrackOf(_release('v3.4.0-beta.12')), isNull);
      expect(
        releaseTrackOf(_release('v3.4.0-debug.12', prerelease: true)),
        isNull,
        reason: 'app 的 debug tag 必带 +<commit>',
      );
      expect(
        releaseTrackOf(_release('debug-rolling', prerelease: true)),
        isNull,
      );
    });

    test('嵌套合集准入：debug 收三轨，stable 只收正式版', () {
      final Map<String, dynamic> beta = _release(
        'v3.4.0-beta.12',
        prerelease: true,
      );
      expect(releaseEligibleForChannel(beta, UpdateChannel.debug), isTrue);
      expect(releaseEligibleForChannel(beta, UpdateChannel.beta), isTrue);
      expect(releaseEligibleForChannel(beta, UpdateChannel.stable), isFalse);
      expect(releaseMatchesUpdateChannel(beta, UpdateChannel.debug), isFalse);
    });
  });

  group('releaseTrackOf：服务端发布仓（滚动 debug tag）', () {
    final ReleaseTrackPolicy server = ReleaseTrackPolicy.withRollingDebugTag(
      'debug-rolling',
    );

    test('滚动 tag 属 debug 轨，只给 debug 通道', () {
      final Map<String, dynamic> rolling = _release(
        'debug-rolling',
        prerelease: true,
      );
      expect(releaseTrackOf(rolling, policy: server), UpdateChannel.debug);
      expect(
        releaseEligibleForChannel(rolling, UpdateChannel.beta, policy: server),
        isFalse,
      );
      expect(
        releaseEligibleForChannel(rolling, UpdateChannel.debug, policy: server),
        isTrue,
      );
    });

    test('beta 预发布与正式版同 app 判据', () {
      expect(
        releaseTrackOf(
          _release('v0.1.0-beta.120', prerelease: true),
          policy: server,
        ),
        UpdateChannel.beta,
      );
      expect(
        releaseTrackOf(_release('v0.1.1'), policy: server),
        UpdateChannel.stable,
      );
    });
  });

  group('版本比较（三处换包交接 / 更新判定共用）', () {
    test('semver 全序：基版本 → 正式版 > 预发布 → 预发布段', () {
      expect(compareReleaseVersions('v1.2.0', '1.1.9'), greaterThan(0));
      expect(compareReleaseVersions('1.2.0', '1.2.0-beta.3'), greaterThan(0));
      expect(
        compareReleaseVersions('1.2.0-debug.10', '1.2.0-debug.9'),
        greaterThan(0),
      );
      expect(compareReleaseVersions('1.2.0+abc', 'v1.2.0'), 0);
      expect(isVersionNewer('1.2.1', '1.2.0'), isTrue);
    });

    test('isSameReleaseTarget 保留 +build（不同 debug 构建不是同一目标）', () {
      expect(
        isSameReleaseTarget('v1.2.0-debug.4+aaa', '1.2.0-debug.4+aaa'),
        isTrue,
      );
      expect(
        isSameReleaseTarget('1.2.0-debug.4+aaa', '1.2.0-debug.4+bbb'),
        isFalse,
      );
      expect(isSameReleaseTarget('', ''), isFalse);
    });

    test('通道感知「是否更新」：序号先于基版本，合集外不升', () {
      expect(
        isUpdateVersionNewer(
          '3.0.1',
          '3.0.0-debug.20320',
          UpdateChannel.debug,
          remoteSeq: 19816,
        ),
        isFalse,
        reason: '正式版构建更早（序号小），不推给调试版用户',
      );
      expect(
        isUpdateVersionNewer('3.0.0-debug.5', '2.0.0', UpdateChannel.stable),
        isFalse,
      );
      expect(
        releaseSequenceFromPlatformBuildNumber('${1000000000 + 100 * 42 + 1}'),
        42,
      );
    });
  });
}
