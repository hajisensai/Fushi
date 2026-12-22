/// 守卫：更新中心的每一种通知都声明了「已读 / 清除状态跨不跨设备」，且声明与标识一致
/// （反馈 Zb7o3jYFLb）。
///
/// 声明本身是枚举的必填构造参数（`UpdateFeedKind.syncScope` /
/// `ExtensionAutoUpdateOutcome.syncScope`），标识函数对枚举穷举——漏写编不过。这里再守编译器
/// 守不住的三件事：新增一种要在下面的对照表里一并登记（逼着想一遍判据）；声明 shared 的真有
/// 与设备无关的标识、deviceLocal 的没有；改条目已读 / 删条目的写口只有记账的那两处会用。
library;

import 'dart:io';

import 'package:fushi_engine/updates/notice_sync_identity.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:test/test.dart';

/// 每种通知的范围，与一条样例的域内身份。
const Map<UpdateFeedKind, (NoticeSyncScope, String)> _kinds =
    <UpdateFeedKind, (NoticeSyncScope, String)>{
      UpdateFeedKind.videoEpisode: (NoticeSyncScope.shared, '1|video/ep'),
      UpdateFeedKind.mangaChapter: (NoticeSyncScope.shared, 'mihon-x|/c/1'),
      UpdateFeedKind.mangaExtension: (NoticeSyncScope.shared, 'pkg|9'),
      UpdateFeedKind.appRelease: (NoticeSyncScope.shared, '2.8.0'),
      UpdateFeedKind.animeExtension: (NoticeSyncScope.shared, 'pkg|9'),
      UpdateFeedKind.novelExtension: (NoticeSyncScope.shared, 'plug|1.2'),
    };

const Map<ExtensionAutoUpdateOutcome, NoticeSyncScope> _outcomes =
    <ExtensionAutoUpdateOutcome, NoticeSyncScope>{
      ExtensionAutoUpdateOutcome.installed: NoticeSyncScope.deviceLocal,
      ExtensionAutoUpdateOutcome.failed: NoticeSyncScope.deviceLocal,
    };

void main() {
  test('每种通知都登记了范围，且 shared ⇔ 有跨设备标识', () {
    expect(
      _kinds.keys.toSet(),
      UpdateFeedKind.values.toSet(),
      reason: '新增通知种类：按 NoticeSyncScope 的判据定范围，并登记进这张表',
    );
    expect(
      _outcomes.keys.toSet(),
      ExtensionAutoUpdateOutcome.values.toSet(),
      reason: '新增自动更新结局：同上',
    );
    final Set<String> keys = <String>{};
    for (final UpdateFeedKind kind in UpdateFeedKind.values) {
      final (NoticeSyncScope scope, String targetKey) = _kinds[kind]!;
      expect(kind.syncScope, scope, reason: kind.name);
      final List<String> got = noticeSyncKeys(kind: kind, targetKey: targetKey);
      expect(got.isNotEmpty, scope == NoticeSyncScope.shared);
      for (final String key in got) {
        expect(isNoticeSyncKey(key), isTrue, reason: key);
        expect(keys.add(key), isTrue, reason: '${kind.name} 与别的域撞标识');
      }
    }
  });

  test('扩展自动更新的结局只属于本机；「有新版」那条照样同步', () {
    for (final UpdateFeedKind kind in <UpdateFeedKind>[
      UpdateFeedKind.mangaExtension,
      UpdateFeedKind.animeExtension,
      UpdateFeedKind.novelExtension,
    ]) {
      for (final ExtensionAutoUpdateOutcome outcome
          in ExtensionAutoUpdateOutcome.values) {
        expect(outcome.syncScope, _outcomes[outcome]);
        expect(
          noticeSyncKeys(
            kind: kind,
            targetKey: extensionAutoUpdateTargetKey(
              extensionId: 'pkg',
              versionKey: '9',
              outcome: outcome,
            ),
          ),
          isEmpty,
        );
      }
      expect(
        noticeSyncKeys(
          kind: kind,
          targetKey: extensionTargetKey(
            extensionId: 'pkg',
            versionKey: 'installed',
          ),
        ),
        hasLength(1),
      );
    }
  });

  test('番剧：不看本机合集 id；文件不同时按作品 + 季 / 集认同一集', () {
    List<String> keys(String targetKey, {Map<String, Object?>? work}) =>
        noticeSyncKeys(
          kind: UpdateFeedKind.videoEpisode,
          targetKey: targetKey,
          detailJson: work == null
              ? null
              : '{"work":{"provider":"${work['provider']}",'
                    '"id":"${work['id']}","season":${work['season']},'
                    '"episode":${work['episode']}}}',
        );
    final Map<String, Object?> work = noticeEpisodeWork(
      provider: 'anidb',
      externalId: '42',
      season: null,
      episode: 2,
    )!;
    expect(keys('1|video/a|b'), keys('77|video/a|b'));
    final Set<String> groupA = keys('1|video/[A] Show 02', work: work).toSet();
    final Set<String> groupB = keys('5|video/[B] Show 02', work: work).toSet();
    expect(groupA, hasLength(2));
    expect(groupA.intersection(groupB), hasLength(1));
    // 集号认不出时不按作品认（会把整部作品的每一集当成同一条）。
    expect(
      noticeEpisodeWork(
        provider: 'anidb',
        externalId: '42',
        season: 1,
        episode: null,
      ),
      isNull,
    );
  });

  test('标已读 / 删条目的写口只有更新中心服务与同步落地用（绕过它们就不记账）', () {
    final RegExp write = RegExp(
      r'\b(markUpdateFeedEntriesSeen|deleteUpdateFeedEntries)\(',
    );
    final Directory repo = Directory('../..');
    final Set<String> users = <String>{};
    for (final String root in <String>[
      'fushi/lib',
      'packages/fushi_engine/lib',
      'packages/fushi_server',
    ]) {
      for (final FileSystemEntity f in Directory(
        '${repo.path}/$root',
      ).listSync(recursive: true, followLinks: false)) {
        final String path = f.path.replaceAll(r'\', '/');
        if (f is! File || !path.endsWith('.dart')) continue;
        if (path.contains('/.dart_tool/')) continue;
        if (write.hasMatch(f.readAsStringSync())) {
          users.add(path.substring(repo.path.length + 1));
        }
      }
    }
    expect(users, <String>{
      'fushi/lib/src/updates/update_feed_service.dart',
      'packages/fushi_engine/lib/sync/notice_state_sync.dart',
    });
  });
}
